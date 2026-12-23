// Exercises the menu bar title logic without a window server.
// Built by test/run.sh, which compiles trafficlight.m with main() renamed away.

#import <AppKit/AppKit.h>
#import "../src/approval.h"
#import "../src/hud.h"

extern NSArray *WithApprovals(NSArray *, NSDictionary *);
extern NSString *BarTitle(NSArray<NSDictionary *> *sessions, BOOL flashOn);
extern NSString *Effective(NSString *raw, NSTimeInterval age);
extern NSInteger Rank(NSString *state);
extern NSString *DisplayName(NSDictionary *session);
extern NSString *DefaultName(NSDictionary *session);

static int failures = 0;

static void expect(NSString *what, NSString *got, NSString *want) {
    BOOL ok = [got isEqualToString:want];
    if (!ok) failures++;
    printf("%s %-34s got %-16s want %s\n", ok ? "ok  " : "FAIL",
           what.UTF8String, got.UTF8String, want.UTF8String);
}

/// Sessions come out of LoadSessions already sorted and decayed, so the fixture
/// mirrors that: pre-sorted, with "effective" filled in.
static NSArray *aged(NSArray<NSString *> *states, NSTimeInterval age) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *s in states)
        [out addObject:@{@"effective": s, @"age": @(age), @"held": @(age), @"project": @"p",
                         @"agent": @"claude", @"detail": @"", @"cwd": @"/tmp"}];
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSInteger ra = Rank(a[@"effective"]), rb = Rank(b[@"effective"]);
        return ra < rb ? NSOrderedAscending : (ra > rb ? NSOrderedDescending : NSOrderedSame);
    }];
    return out;
}

static NSArray *fixture(NSArray<NSString *> *states) { return aged(states, 1); }

int main(void) { @autoreleasepool {
    expect(@"the conversation is known by its class", IsTranscript(@[@"thread-scroll-container"],nil,@"AXGroup") ? @"yes":@"no", @"yes");
    expect(@"or by its label, in any language", IsTranscript(nil,@"对话",@"AXGroup") ? @"yes":@"no", @"yes");
    expect(@"ignore composer", IsTranscript(nil,@"对话",@"AXTextArea") ? @"yes":@"no", @"no");
    expect(@"ignore buttons", IsTranscript(nil,@"Conversation",@"AXButton") ? @"yes":@"no", @"no");
    expect(@"nothing at all", BarTitle(@[], YES), @"○");
    expect(@"only idle sessions", BarTitle(fixture(@[@"idle", @"idle"]), YES), @"⚪");
    expect(@"only stale sessions", BarTitle(fixture(@[@"stale"]), YES), @"⚪");
    // Green = still driving itself, yellow = stopped and wants you back.
    expect(@"one working", BarTitle(fixture(@[@"running"]), YES), @"🟢");

    // Attention order: waiting, error, done, running — idle never gets a dot.
    expect(@"mixed states sort by urgency",
           BarTitle(fixture(@[@"running", @"idle", @"waiting", @"done", @"error"]), YES),
           @"🔴🟣🟡🟢");

    // A fresh finish blinks, then settles into a steady yellow.
    expect(@"fresh finish blinks off", BarTitle(fixture(@[@"done", @"running"]), NO), @"⚪🟢");
    expect(@"fresh finish blinks on",  BarTitle(fixture(@[@"done", @"running"]), YES), @"🟡🟢");
    expect(@"older finish holds steady", BarTitle(aged(@[@"done"], 60), NO), @"🟡");

    // Nine busy sessions: eight dots plus a +1.
    NSMutableArray *many = [NSMutableArray array];
    for (int i = 0; i < 9; i++) [many addObject:@"running"];
    expect(@"more than eight collapse", BarTitle(fixture(many), YES),
           @"🟢🟢🟢🟢🟢🟢🟢🟢+1");

    // One agent's churn must not take the whole row. Nine Claude sessions and
    // one Cursor conversation: the Cursor light sorts last and would fall into
    // the +N, which is the one light you would actually have wanted to see.
    NSMutableArray *crowd = [NSMutableArray array];
    for (int i = 0; i < 9; i++)
        [crowd addObject:@{@"effective": @"running", @"held": @(1), @"agent": @"claude"}];
    [crowd addObject:@{@"effective": @"running", @"held": @(600), @"agent": @"cursor"}];
    expect(@"every agent keeps one dot", BarTitle(crowd, YES),
           @"🟢🟢🟢🟢🟢🟢🟢🟢+2");
    // And the light it keeps is that agent's most urgent one.
    NSMutableArray *mixed = [NSMutableArray array];
    for (int i = 0; i < 8; i++)
        [mixed addObject:@{@"effective": @"waiting", @"held": @(1), @"agent": @"claude"}];
    [mixed addObject:@{@"effective": @"done", @"held": @(60), @"agent": @"cursor"}];
    [mixed addObject:@{@"effective": @"running", @"held": @(60), @"agent": @"cursor"}];
    expect(@"and it is that agent's worst", BarTitle(mixed, YES),
           @"🔴🔴🔴🔴🔴🔴🔴🟡+2");

    // The panel divides its rows the same way. Ten Claude sessions and one
    // Cursor conversation, ten rows: spending the budget in order gives Claude
    // all ten and drops the Cursor block off the panel entirely.
    NSArray *ten = [@[] arrayByAddingObjectsFromArray:
                    [NSArray arrayWithObjects:@1,@1,@1,@1,@1,@1,@1,@1,@1,@1, nil]];
    NSArray *one = @[@1];
    NSArray *split = RowQuota(@[ten, one], 10);
    expect(@"the crowded block gives a row",   [split[0] stringValue], @"9");
    expect(@"so the other block keeps one",    [split[1] stringValue], @"1");
    // Nothing is taken from anyone while the panel still fits.
    NSArray *roomy = RowQuota(@[one, one], 10);
    expect(@"a panel with room takes nothing", [roomy[0] stringValue], @"1");
    // A block gets no more rows than it has lights, and the leftovers go back.
    NSArray *lopsided = RowQuota(@[ten, one], 6);
    expect(@"a short panel still shares",      [lopsided[0] stringValue], @"5");
    expect(@"and the small block survives",    [lopsided[1] stringValue], @"1");
    // More blocks than rows: the ones that get nothing get no header either.
    NSArray *starved = RowQuota(@[one, one, one], 2);
    expect(@"a block can still get nothing",   [starved[2] stringValue], @"0");

    // A finish holds its colour: only a Notification means "blocked on you".
    expect(@"finish stays a finish",    Effective(@"done", 2), @"done");
    expect(@"finish never goes red",    Effective(@"done", 9999), @"done");
    expect(@"running stays running",    Effective(@"running", 60), @"running");
    expect(@"silent running goes stale", Effective(@"running", 2000), @"stale");
    expect(@"waiting never decays",     Effective(@"waiting", 9999), @"waiting");

    // A renamed light shows the name you gave it; everything else shows the
    // directory it is running in.
    expect(@"unnamed shows the directory",
           DisplayName(@{@"project": @"trafficlight"}), @"trafficlight");
    expect(@"renamed shows the name",
           DisplayName(@{@"project": @"trafficlight", @"name": @"\u5b9e\u9a8c A"}), @"\u5b9e\u9a8c A");
    expect(@"an empty name falls back",
           DisplayName(@{@"project": @"trafficlight", @"name": @""}), @"trafficlight");
    expect(@"no name and no directory",  DisplayName(@{}), @"?");
    // A window with a title of its own is called by it — four sessions in one
    // repo are four rows called "dpsk" otherwise — and your own name still wins.
    expect(@"a titled window shows its title",
           DisplayName(@{@"project": @"dpsk", @"title": @"DeepSeek\u8bc4\u4f30"}), @"DeepSeek\u8bc4\u4f30");
    expect(@"your name beats the title",
           DisplayName(@{@"project": @"dpsk", @"title": @"t", @"name": @"mine"}), @"mine");
    expect(@"an empty title is no title",
           DisplayName(@{@"project": @"dpsk", @"title": @""}), @"dpsk");
    // Clearing a name goes back to the title, not past it to the directory.
    expect(@"the title is what a rename falls back to",
           DefaultName(@{@"project": @"dpsk", @"title": @"t", @"name": @"mine"}), @"t");

    // A Codex conversation that waits for an approval, as its window shows it.
    NSDictionary *job = @{@"agent":@"codex", @"title":@"Report", @"id":@"j", @"codexTurn":@"t",
                          @"state":@"running", @"effective":@"running", @"held":@20};
    NSDictionary *otherJob = @{@"agent":@"codex", @"title":@"Report", @"id":@"k"};
    expect(@"Chinese approval badge", ApprovalMatch(@[@"Report", @"需要批准"], @[job]), @"j");
    expect(@"English combined badge", ApprovalMatch(@[@"Report, Needs approval"], @[job]), @"j");
    expect(@"duplicate title is ambiguous", ApprovalMatch(@[@"Report", @"Needs approval"], @[job,otherJob]) ?: @"none", @"none");
    expect(@"auto reviewer stays green", ApprovalMatch(@[@"Report", @"Reviewing"], @[job]) ?: @"none", @"none");
    expect(@"browser approval pair", ApprovalButtons([NSSet setWithArray:@[@"Allow for this chat", @"Allow all relevant sites"]]) ? @"yes":@"no", @"yes");
    expect(@"single deny is insufficient", ApprovalButtons([NSSet setWithObject:@"Deny"]) ? @"yes":@"no", @"no");
    NSDictionary *finish = @{@"id":@"d", @"effective":@"done", @"held":@60};
    expect(@"approval goes first, in red", BarTitle(WithApprovals(@[finish,job], @{@"j":@"t"}), YES), @"🔴🟡");
    expect(@"answer restores green", BarTitle(WithApprovals(@[job], @{}), YES), @"🟢");
    expect(@"old approval cannot leak", BarTitle(WithApprovals(@[job], @{@"j":@"previous"}), YES), @"🟢");
    NSMutableDictionary *endedJob = [job mutableCopy];
    endedJob[@"state"] = endedJob[@"effective"] = @"done";
    expect(@"finish beats stale UI scan", BarTitle(WithApprovals(@[endedJob], @{@"j":@"t"}), YES), @"🟡");

    printf("\n%s\n", failures ? [[NSString stringWithFormat:@"%d FAILED", failures] UTF8String]
                              : "all passed");
    return failures ? 1 : 0;
}}
