// Exercises the menu bar title logic without a window server.
// Built by test/run.sh, which compiles trafficlight.m with main() renamed away.

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
extern void ScrollDetent(BOOL clockwise, void (^emit)(CGKeyCode, BOOL));
#import "../src/hud.h"
#import "../src/ring.h"
#import "../src/pad.h"
#import "../src/keyboards.h"

extern NSArray *WithApprovals(NSArray *, NSDictionary *);
extern BOOL ConfirmDismiss(NSDictionary *, NSDictionary *, NSTimeInterval);
extern NSString *BarTitle(NSArray<NSDictionary *> *sessions, BOOL flashOn);
extern NSString *NextPick(NSArray<NSDictionary *> *sessions, NSString *picked, NSInteger step);
extern NSString *PickLabel(NSArray<NSDictionary *> *sessions, NSString *picked);
extern NSString *RingNow(NSArray<NSDictionary *> *sessions, NSString *picked, NSUInteger quarter);
extern NSDictionary *RingSession(NSArray<NSDictionary *> *sessions, NSString *picked, NSUInteger quarter);
extern NSString *RingState(NSArray<NSDictionary *> *sessions, BOOL flashOn);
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

extern BOOL IsTranscript(NSArray *, NSString *, NSString *);
int main(void) { @autoreleasepool {
    expect(@"focus transcript", IsTranscript(@[@"thread-scroll-container"],nil,@"AXGroup") ? @"yes":@"no", @"yes");
    expect(@"localized transcript", IsTranscript(nil,@"对话",@"AXGroup") ? @"yes":@"no", @"yes");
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

    // The keyboard ring is one light for everything, so the loudest one wins.
    expect(@"the ring shows the most urgent",
           RingState(fixture(@[@"running", @"done", @"waiting"]), YES), @"waiting");
    expect(@"the ring blinks a fresh finish",
           RingState(fixture(@[@"done", @"running"]), NO), RingDark);
    expect(@"then holds it", RingState(aged(@[@"done"], 60), NO), @"done");
    expect(@"nothing busy is white, not dark",
           RingState(fixture(@[@"idle", @"stale"]), YES), RingIdle);
    expect(@"so is nothing at all", RingState(@[], YES), RingIdle);
    const uint8_t *white = RingReports(2, RingIdle)[1].bytes;
    expect(@"white is no saturation", [NSString stringWithFormat:@"%d %d", white[3], white[4]], @"0 0");
    const Keyboard *atm = KeyboardFor(0x6212, 0x0210);
    const uint8_t *lit = RingReports(atm->ringChannel, @"waiting").lastObject.bytes;
    expect(@"the ring is lit, but gently",
           [NSString stringWithFormat:@"%d:%d", lit[2], lit[3]], @"1:45");
    // Bytes 2.. of a report are the field and its value. The hue has to go back
    // before the effect does, because a rainbow effect ignores it.
    NSMutableArray *sent = [NSMutableArray array];
    for (NSData *r in RingRestoreReports(atm->ringChannel, @[@10, @9, @3, @100, @255])) {
        const uint8_t *b = r.bytes;
        [sent addObject:[NSString stringWithFormat:@"%d:%d", b[2], b[3]]];
    }
    expect(@"the old colour returns first", [sent componentsJoinedByString:@" "],
           @"2:1 4:100 2:9 3:3 1:10");

    // The knob steps through the busy lights and round again.
    NSArray *three = @[@{@"id": @"a", @"effective": @"waiting", @"project": @"one"},
                       @{@"id": @"b", @"effective": @"running", @"project": @"two"},
                       @{@"id": @"c", @"effective": @"running",
                         @"project": @"a-name-much-too-long-for-a-menu-bar"},
                       @{@"id": @"d", @"effective": @"idle", @"project": @"four"}];
    expect(@"a turn leaves the urgent one", NextPick(three, nil, 1), @"b");
    expect(@"the other way wraps past idle", NextPick(three, nil, -1), @"c");
    expect(@"forward wraps to the start",   NextPick(three, @"c", 1), @"a");
    expect(@"a vanished pick starts over",  NextPick(three, @"gone", 1), @"b");
    expect(@"nothing busy, nothing to pick",
           NextPick(@[three[3]], nil, 1) ?: @"nil", @"nil");
    expect(@"the menu bar names the pick",  PickLabel(three, @"b"), @"  two 2/3");
    expect(@"a long name is cut short",     PickLabel(three, @"c"), @"  a-name-much-too-lon… 3/3");
    expect(@"no pick, no name",             PickLabel(three, nil), @"");
    expect(@"a vanished pick, no name",     PickLabel(three, @"gone"), @"");

    // Only volume changes hands; whatever else the knob does is not ours.
    NSString *(^knob)(NSArray *, BOOL) = ^(NSArray *keys, BOOL ours) {
        NSMutableArray *a = [NSMutableArray array];
        for (NSData *r in KnobReports(keys, ours)) {
            const uint8_t *b = r.bytes;
            [a addObject:[NSString stringWithFormat:@"%d.%d=%02x", b[1], b[3], b[5]]];
        }
        return [a componentsJoinedByString:@" "];
    };
    expect(@"volume becomes ours", knob(@[@0xAA, @0xA9, @0x4E, @0x4B], YES), @"0.0=6b 0.1=6c");
    expect(@"and goes back", knob(@[@0x6B, @0x6C, @0x4E, @0x4B], NO), @"0.0=aa 0.1=a9");
    expect(@"twice is a no-op", knob(@[@0x6B, @0x6C], YES), @"");
    expect(@"leave F18 and F19 alone", knob(@[@0x6D, @0x6E], NO), @"");

    NSMutableString *strokes = [NSMutableString string];
    for (int i = 0; i < 100; i++) {
        [strokes setString:@""];
        ScrollDetent(i % 2, ^(CGKeyCode key, BOOL down) {
            [strokes appendFormat:@"%@%@", key == kVK_UpArrow ? @"U" : key == kVK_DownArrow ? @"D" : @"?", down ? @"+" : @"-"];
        });
        if (![strokes isEqual:i % 2 ? @"D+D-D+D-" : @"U+U-U+U-"]) { [strokes setString:@"bad"]; break; }
    }
    expect(@"100 alternating two-step turns", strokes, @"D+D-D+D-");
    NSArray *base = @[@0xAA,@0xA9,@0x4E,@0x4B,@0xAA,@0xA9,@0x4E,@0x4B];
    NSArray *pages = @[@0x52,@0x51,@0x4E,@0x4B,@0x52,@0x51,@0x4E,@0x4B];
    expect(@"upgrade Page Up/Down to arrows", PageReports(@[@0x4B,@0x4E], YES).count == 2 ? @"yes" : @"no", @"yes");
    expect(@"no repeat writes for arrows", PageReports(pages, YES).count ? @"no" : @"yes", @"yes");
    for (int enable = 0; enable <= 1; enable++) {
        NSMutableArray *actual = [(enable ? base : pages) mutableCopy];
        for (NSData *report in PageReports(actual, enable)) {
            const uint8_t *b = report.bytes;
            actual[2*b[1]+b[3]] = @(b[5]);
        }
        expect(enable ? @"page keys keep Fn intact" : @"page mode restores volume",
               [actual isEqual:(enable ? pages : base)] ? @"yes" : @"no", @"yes");
    }
    expect(@"migrate old knob pairs", PageReports(@[@0x6D,@0x6E,@0x4E,@0x4B,@0x6B,@0x6C], YES).count == 4 ? @"yes" : @"no", @"yes");
    expect(@"keep custom knob keys", PageReports(@[@0x6D,@0x40], YES).count ? @"no" : @"yes", @"yes");
    NSDictionary *light = @{@"id":@"a", @"codexTurn":@"one"};
    expect(@"first decimal only prompts", ConfirmDismiss(nil, light, 0) ? @"remove" : @"ask", @"ask");
    expect(@"second tap confirms", ConfirmDismiss(light, light, 2.9) ? @"yes" : @"no", @"yes");
    expect(@"prompt expires", ConfirmDismiss(light, light, 3) ? @"yes" : @"no", @"no");
    expect(@"never remove another light", ConfirmDismiss(light, @{@"id":@"b", @"codexTurn":@"one"}, 1) ? @"yes" : @"no", @"no");
    expect(@"protect the next turn", ConfirmDismiss(light, @{@"id":@"a", @"codexTurn":@"two"}, 1) ? @"yes" : @"no", @"no");

    // A key keeps meaning the same session, whatever the urgency order does.
    NSString *(^slots)(NSDictionary *, NSArray *) = ^(NSDictionary *old, NSArray *ids) {
        NSMutableArray *in = [NSMutableArray array], *a = [NSMutableArray array];
        for (NSString *i in ids) [in addObject:@{@"id": i}];
        NSDictionary *got = AssignSlots(old, in);
        for (NSString *i in ids) [a addObject:[NSString stringWithFormat:@"%@%@", i, got[i] ?: @"-"]];
        return [a componentsJoinedByString:@" "];
    };
    expect(@"numbers start at one",      slots(@{}, @[@"a", @"b"]), @"a1 b2");
    expect(@"reordering moves nothing",  slots(@{@"a": @1, @"b": @2}, @[@"b", @"a"]), @"b2 a1");
    expect(@"a newcomer fills the gap",  slots(@{@"a": @1, @"b": @2, @"c": @3}, @[@"n", @"c", @"a"]),
           @"n2 c3 a1");
    expect(@"the tenth gets no key",
           slots(@{}, @[@"a", @"b", @"c", @"d", @"e", @"f", @"g", @"h", @"i", @"j"]),
           @"a1 b2 c3 d4 e5 f6 g7 h8 i9 j-");
    expect(@"a bad record is ignored",   slots(@{@"a": @12, @"b": @"x"}, @[@"a", @"b"]), @"a1 b2");
    expect(@"the dots carry their keys",
           BarTitle(@[@{@"effective": @"waiting", @"slot": @3}, @{@"effective": @"running", @"slot": @1}], YES),
           @"🔴3 🟢1 ");

    NSString *(^link)(NSDictionary *, NSString *) = ^(NSDictionary *s, NSString *desktop) {
        return SessionLink(s, desktop).absoluteString ?: @"nil";
    };
    NSString *uuid = @"4b8f7bce-fe5f-415e-9d0b-6b4d0b629dfc";
    expect(@"a claude session has a link", link(@{@"agent": @"claude", @"session": uuid}, @"local_x1"),
           @"claude://code/continue?session=local_x1");
    expect(@"one in a terminal has none",  link(@{@"agent": @"claude", @"session": uuid}, nil), @"nil");
    expect(@"a codex thread has a link",   link(@{@"agent": @"codex", @"session": uuid}, nil),
           [@"codex://threads/" stringByAppendingString:uuid]);
    expect(@"but only a real thread id",   link(@{@"agent": @"codex", @"session": @"../x"}, nil), @"nil");
    expect(@"cursor has none",             link(@{@"agent": @"cursor", @"session": uuid}, nil), @"nil");

    // Your own brightness is never written back to the keys, only colour and effect.
    NSString *(^fields)(NSArray *) = ^(NSArray *reports) {
        NSMutableArray *a = [NSMutableArray array];
        for (NSData *r in reports) {
            const uint8_t *b = r.bytes;
            [a addObject:[NSString stringWithFormat:@"%d.%d:%d", b[1], b[2], b[3]]];
        }
        return [a componentsJoinedByString:@" "];
    };
    expect(@"the keys breathe in cyan",       fields(BacklightReports(atm->keysChannel, @[@57, @24, @128, @40, @255])), @"3.2:0 3.2:1 3.4:128 3.2:5 3.3:28 3.1:255");
    expect(@"and turn back",            fields(BacklightRestoreReports(atm->keysChannel, @[@57, @24, @128, @40, @255])),
           @"3.2:1 3.4:40 3.2:24 3.3:128 3.1:57");
    expect(@"even dark keys breathe bright", fields(BacklightReports(atm->keysChannel, @[@0, @24, @128, @40, @255])),
           @"3.2:0 3.2:1 3.4:128 3.2:5 3.3:28 3.1:255");
    // The keyboard reads back a touch less than it was given.
    expect(@"rounding does not add up",
           [SettleSaved(@[@55, @9, @0, @1, @2], @[@57, @9, @0, @1, @2])[0] stringValue], @"57");
    expect(@"a real change is believed",
           [SettleSaved(@[@20, @9, @0, @1, @2], @[@57, @9, @0, @1, @2])[0] stringValue], @"20");

    // Keyboards are found by their USB id, and nothing else.
    expect(@"the ATM 98 is known by its id", atm ? @(atm->name) : @"nil", @"Angry Miao ATM 98");
    expect(@"its id names its settings",     KeyboardID(atm), @"6212-0210");
    expect(@"another id is not it",          KeyboardFor(0x6212, 0x0211) ? @"found" : @"nil", @"nil");

    // The ring takes the busy sessions in turn, a second (four quarters) each,
    // dark for the last quarter so two of one colour still read as two.
    NSArray *turns = @[@{@"id": @"w", @"effective": @"waiting", @"held": @100},
                       @{@"id": @"r", @"effective": @"running", @"held": @100},
                       @{@"id": @"i", @"effective": @"idle",    @"held": @100}];
    NSString *(^ring)(NSArray *, NSString *, NSUInteger, NSUInteger) =
        ^(NSArray *ss, NSString *picked, NSUInteger from, NSUInteger to) {
            NSMutableArray *a = [NSMutableArray array];
            for (NSUInteger q = from; q <= to; q++) [a addObject:RingNow(ss, picked, q)];
            return [a componentsJoinedByString:@" "];
        };
    expect(@"each busy one a second, in turn", ring(turns, nil, 0, 8),
           @"waiting waiting waiting dark running running running dark waiting");
    expect(@"one alone stays lit", ring(@[turns[1]], nil, 0, 4), @"running running running running running");
    expect(@"nothing busy is white", ring(@[turns[2]], nil, 0, 1), @"idle idle");
    NSArray *fresh = @[turns[0], @{@"id": @"d", @"effective": @"done", @"held": @1}];
    NSDictionary *job = @{@"agent":@"codex", @"title":@"Report", @"id":@"j", @"codexTurn":@"t",
                          @"state":@"running", @"effective":@"running", @"held":@20};
    NSDictionary *otherJob = @{@"agent":@"codex", @"title":@"Report", @"id":@"k"};
    expect(@"Chinese approval badge", ApprovalMatch(@[@"Report", @"需要批准"], @[job]), @"j");
    expect(@"English combined badge", ApprovalMatch(@[@"Report, Needs approval"], @[job]), @"j");
    expect(@"duplicate title is ambiguous", ApprovalMatch(@[@"Report", @"Needs approval"], @[job,otherJob]) ?: @"none", @"none");
    expect(@"auto reviewer stays green", ApprovalMatch(@[@"Report", @"Reviewing"], @[job]) ?: @"none", @"none");
    expect(@"browser approval pair", ApprovalButtons([NSSet setWithArray:@[@"Allow for this chat", @"Allow all relevant sites"]]) ? @"yes":@"no", @"yes");
    expect(@"single deny is insufficient", ApprovalButtons([NSSet setWithObject:@"Deny"]) ? @"yes":@"no", @"no");
    NSArray *prompt = WithApprovals(@[fresh[1],job], @{@"j":@"t"});
    expect(@"approval outranks new finish", ring(prompt,nil,0,4), @"waiting waiting waiting waiting waiting");
    expect(@"approval keeps session id", RingSession(prompt,nil,3)[@"id"], @"j");
    expect(@"answer restores green", RingNow(WithApprovals(@[job],@{}),nil,0), @"running");
    expect(@"old approval cannot leak", RingNow(WithApprovals(@[job],@{@"j":@"previous"}),nil,0), @"running");
    NSMutableDictionary *endedJob = [job mutableCopy];
    endedJob[@"state"] = endedJob[@"effective"] = @"done";
    expect(@"finish beats stale UI scan", RingNow(WithApprovals(@[endedJob],@{@"j":@"t"}),nil,0), @"done");
    expect(@"a fresh finish flashes white", ring(fresh, nil, 0, 3), @"idle dark idle dark");
    NSArray *older = @[turns[0], @{@"id": @"d", @"effective": @"done", @"held": @4}];
    expect(@"three seconds on it takes its turn", ring(older, nil, 4, 6), @"done done done");
    expect(@"a picked one holds the ring", ring(turns, @"r", 0, 3), @"running running running running");
    expect(@"Enter means what the ring shows", RingSession(turns, nil, 5)[@"id"], @"r");
    expect(@"and the flash while it flashes",  RingSession(fresh, nil, 9)[@"id"], @"d");

    printf("\n%s\n", failures ? [[NSString stringWithFormat:@"%d FAILED", failures] UTF8String]
                              : "all passed");
    return failures ? 1 : 0;
}}
