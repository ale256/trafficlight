// Exercises the menu bar title logic without a window server.
// Built by test/run.sh, which compiles trafficlight.m with main() renamed away.

#import <AppKit/AppKit.h>

extern NSString *BarTitle(NSArray<NSDictionary *> *sessions, BOOL flashOn);
extern NSString *Effective(NSString *raw, NSTimeInterval age);
extern NSInteger Rank(NSString *state);
extern NSString *DisplayName(NSDictionary *session);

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

    printf("\n%s\n", failures ? [[NSString stringWithFormat:@"%d FAILED", failures] UTF8String]
                              : "all passed");
    return failures ? 1 : 0;
}}
