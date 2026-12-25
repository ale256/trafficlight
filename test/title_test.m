// Exercises the menu bar title logic without a window server.
// Built by test/run.sh, which compiles trafficlight.m with main() renamed away.

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
extern void ScrollDetent(BOOL clockwise, void (^emit)(CGKeyCode, BOOL));
#import "../src/deck.h"
#import "../src/hive.h"
#import "../src/hud.h"
#import "../src/ring.h"
#import "../src/approval.h"
#import "../src/pad.h"
#import "../src/keyboards.h"

extern NSArray *WithApprovals(NSArray *, NSDictionary *);
extern BOOL ConfirmDismiss(NSDictionary *, NSDictionary *, NSTimeInterval);
extern NSString *BarTitle(NSArray<NSDictionary *> *sessions, BOOL flashOn);
extern NSString *NextPick(NSArray<NSDictionary *> *sessions, NSString *picked, NSInteger step);
extern NSString *NextKey(NSArray<NSDictionary *> *sessions, NSString *picked, NSInteger step);
extern NSString *PickLabel(NSArray<NSDictionary *> *sessions, NSString *picked);
extern NSString *RingNow(NSArray<NSDictionary *> *sessions, NSString *picked, NSUInteger quarter);
extern NSDictionary *RingSession(NSArray<NSDictionary *> *sessions, NSString *picked, NSUInteger quarter);
extern NSString *RingState(NSArray<NSDictionary *> *sessions, BOOL flashOn);
extern NSDictionary *NextAsking(NSArray<NSDictionary *> *sessions, NSMutableOrderedSet<NSString *> *seen);
extern NSDictionary *DeckSession(NSArray<NSDictionary *> *sessions, NSString *picked);
extern NSArray<NSString *> *DeckKeyStates(NSArray<NSDictionary *> *sessions, NSString *picked);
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
    expect(@"an idle one has no place among them", PickLabel(three, @"d"), @"  four");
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

    // The Codex Micro protocol. One light a session, so nothing takes turns.
    NSArray *desk = @[@{@"id": @"w", @"effective": @"waiting", @"held": @100, @"slot": @5},
                      @{@"id": @"d", @"effective": @"done",    @"held": @2,   @"slot": @1},
                      @{@"id": @"o", @"effective": @"done",    @"held": @100, @"slot": @2},
                      @{@"id": @"r", @"effective": @"running", @"held": @100, @"slot": @4},
                      @{@"id": @"n", @"effective": @"running", @"held": @100, @"slot": @7},
                      @{@"id": @"i", @"effective": @"idle",    @"held": @100, @"slot": @6}];
    expect(@"each key shows its own session", [DeckKeyStates(desk, nil) componentsJoinedByString:@" "],
           @"fresh done dark running waiting idle running dark dark");
    expect(@"the picked one turns white", DeckKeyStates(desk, @"r")[3], DeckPicked);
    expect(@"no sessions, no lights", [DeckKeyStates(@[], nil) componentsJoinedByString:@" "],
           @"dark dark dark dark dark dark dark dark dark");
    expect(@"Enter opens the most urgent", DeckSession(desk, nil)[@"id"], @"w");
    expect(@"a fresh finish comes before work", DeckSession(@[desk[1], desk[3]], nil)[@"id"], @"d");
    expect(@"an old one after it", DeckSession(@[desk[2], desk[3]], nil)[@"id"], @"r");
    expect(@"but before nothing", DeckSession(@[desk[2], desk[5]], nil)[@"id"], @"o");
    expect(@"or the one you picked", DeckSession(desk, @"n")[@"id"], @"n");
    expect(@"a vanished pick is no pick", DeckSession(desk, @"gone")[@"id"], @"w");
    expect(@"idle ones are not it", DeckSession(@[desk[5]], nil) ? @"some" : @"none", @"none");

    // The knob goes over the keys as they lie, 1 d, 2 o, 4 r, 5 w, 6 i, 7 n.
    NSString *(^over)(NSString *, NSInteger, int) = ^(NSString *from, NSInteger step, int times) {
        NSMutableArray *ids = [NSMutableArray array];
        while (times--) [ids addObject:from = NextKey(desk, from, step) ?: @"-"];
        return [ids componentsJoinedByString:@" "];
    };
    expect(@"the first click shows where it is", over(nil, 1, 1), @"w");
    expect(@"then key by key and round again", over(@"w", 1, 4), @"i n d o");
    expect(@"and back", over(@"d", -1, 2), @"n i");
    expect(@"all idle is no reason to stand still", NextKey(@[desk[5]], nil, 1), @"i");
    expect(@"no session, no pick", NextKey(@[], nil, 1) ?: @"-", @"-");

    // One key round everyone who wants you.
    NSMutableOrderedSet *seen = [NSMutableOrderedSet orderedSet];
    NSString *(^next)(NSArray *, int) = ^(NSArray *all, int times) {
        NSMutableArray *ids = [NSMutableArray array];
        while (times--) [ids addObject:NextAsking(all, seen)[@"id"] ?: @"-"];
        return [ids componentsJoinedByString:@" "];
    };
    expect(@"the urgent first, then round again", next(desk, 5), @"w d o w d");
    expect(@"one that asks again comes first",
           next([@[@{@"id": @"o", @"effective": @"waiting"}] arrayByAddingObjectsFromArray:desk], 1), @"o");
    [seen removeAllObjects];
    expect(@"work and idling ask for nothing", next(@[desk[3], desk[5]], 2), @"- -");
    expect(@"a single one opens every time", next(@[desk[0]], 3), @"w w w");
    [seen removeAllObjects];
    [seen addObject:@"gone done"];
    expect(@"one long gone is in nobody's way", next(@[desk[0], desk[1]], 4), @"w d w d");

    expect(@"which app is whose", [NSString stringWithFormat:@"%@ %@ %@", AgentOfApp(@"com.openai.codex"),
           AgentOfApp(@"com.anthropic.claudefordesktop"), AgentOfApp(@"com.apple.finder") ?: @"-"], @"codex claude -");
    expect(@"no app, no agent", AgentOfApp(nil) ?: @"-", @"-");
    expect(@"an app goes by its name", [AppName(@"com.apple.finder") hasPrefix:@"com."] ? @"id" : @"name", @"name");
    expect(@"one that is gone by its id", AppName(@"no.such.app"), @"no.such.app");

    NSDictionary *whole = DeckWholeMessage(@"waiting");
    expect(@"waiting is a red big light", [whole[@"params"][@"ambient"][@"c"] stringValue], @"16711680");
    NSArray *keys = DeckKeysMessage(@[@"running"], 1, 0, 1)[@"params"];
    expect(@"all six keys are always set", [@(keys.count) stringValue], @"6");
    expect(@"in order, and no more than asked",
           [NSString stringWithFormat:@"%@:%@ %@:%@", keys[0][@"id"], keys[0][@"c"], keys[5][@"id"], keys[5][@"b"]],
           @"0:65280 5:0");
    NSArray *dim = DeckKeysMessage(@[@"waiting", @"waiting"], 0.5, 2, 0.5)[@"params"];
    expect(@"a pressed key gets darker still, and does not breathe",
           [NSString stringWithFormat:@"%06x/%@ %06x/%@", [dim[0][@"c"] intValue], dim[0][@"e"],
            [dim[1][@"c"] intValue], dim[1][@"e"]], @"800000/4 400000/1");
    expect(@"by its colour alone", [NSString stringWithFormat:@"%@ %@", dim[0][@"b"], dim[1][@"b"]], @"1 1");
    NSArray *idle = DeckKeysMessage(@[@"idle", DeckPicked], 1, 0, 1)[@"params"];
    expect(@"so idle is not as white as the picked one",
           [NSString stringWithFormat:@"%06x %06x", [idle[0][@"c"] intValue], [idle[1][@"c"] intValue]], @"333333 ffffff");

    // Out in a quarter of a second, in again in another, and dark under the finger.
    NSString *(^rest_)(double) = ^(double up) {
        NSMutableArray *a = [NSMutableArray array];
        for (int i = 0; i < 7; i++) [a addObject:[NSString stringWithFormat:@"%g", DeckRest(i * 0.125, up)]];
        return [a componentsJoinedByString:@" "];
    };
    expect(@"a tap goes dark and comes back", rest_(0.05), @"1 0.5 0 0.5 1 1 1");
    expect(@"a longer one comes back when let go", rest_(0.5), @"1 0.5 0 0 0 0.5 1");
    expect(@"and one never let go does too", [@(DeckRest(2.25, 60)) stringValue], @"1");

    // Byte for byte as Hive sends it, and as the keyboard was seen to show it.
    NSString *(^hex)(NSData *) = ^(NSData *d) {
        NSMutableString *h = [NSMutableString string];
        for (NSUInteger i = 0; i < d.length; i++) [h appendFormat:@"%02x", ((const uint8_t *)d.bytes)[i]];
        return h;
    };
    NSData *(^bytes)(NSString *) = ^(NSString *h) {
        NSMutableData *d = [NSMutableData data];
        for (NSUInteger i = 0; i + 1 < h.length; i += 2) {
            uint8_t b = (uint8_t)strtoul([h substringWithRange:NSMakeRange(i, 2)].UTF8String, NULL, 16);
            [d appendBytes:&b length:1];
        }
        return d;
    };
    expect(@"the header and its checksum", [hex(HiveReport(0x06B0, bytes(@"0100"))) substringToIndex:20], @"06b0020000003e2e0100");
    expect(@"a question carries nothing", [hex(HiveReport(0x06B1, nil)) substringToIndex:20], @"06b100000000ffff0000");
    NSArray *(^settings)(BOOL, NSArray *) = ^(BOOL flash, NSArray *lit) {
        NSMutableArray *a = [NSMutableArray array];
        for (NSArray *one in HiveSettings(nil, flash, lit, (HiveLight){ 100, 100, 20 }))
            [a addObject:[NSString stringWithFormat:@"%04x:%@", [one[0] intValue],
                          one[1] == NSNull.null ? @"-" : hex(one[1])]];
        return a;
    };
    NSArray *dark = @[DeckDark, DeckDark, DeckDark];
    NSArray *calm = settings(NO, dark), *flash = settings(YES, dark);
    expect(@"it copies no key", calm[0], @"06b0:0000");
    expect(@"blue to violet", calm[1], @"1182:000b323200000000" "0303" "ff503000ff30a000ff806000" "0000");
    expect(@"all of it", calm[2], @"1187:000364000044000300000000000000000000");
    expect(@"and nothing over it", [@[calm[3], calm[4]] componentsJoinedByString:@" "],
           @"1182:- 1187:100064010044000300000000000000000000");
    expect(@"until something finishes", flash[3], @"1182:10015a3200000000" "0202" "ffffff00ff50300000000000" "0000");
    expect(@"which is over it", flash[4], @"1187:100364010044000300000000000000000000");
    expect(@"with the rest as it was", [[flash subarrayWithRange:NSMakeRange(0, 3)] isEqual:
           [calm subarrayWithRange:NSMakeRange(0, 3)]] ? @"yes" : @"no", @"yes");
    NSMutableArray *wholes = [NSMutableArray array];   // the effect and its first colour, B G R
    for (NSString *state in @[@"waiting", @"error", @"running", DeckFresh, @"done", @"idle", @"stale", DeckDark]) {
        NSString *p = hex(HiveSettings(state, NO, dark, (HiveLight){ 100, 100, 20 })[1][1]);
        [wholes addObject:[NSString stringWithFormat:@"%@/%@", [p substringWithRange:NSMakeRange(2, 2)],
                           [p substringWithRange:NSMakeRange(20, 6)]]];
    }
    expect(@"the big light tells how it all stands", [wholes componentsJoinedByString:@" "],
           @"02/0000ff 02/ff0090 0b/00ff00 0b/00b0ff 0b/00b0ff 0b/ff5030 0b/ff5030 0b/ff5030");
    expect(@"and flashes over that too", [HiveSettings(@"running", YES, dark, (HiveLight){ 100, 100, 20 })[3] isEqual:
           HiveSettings(nil, YES, dark, (HiveLight){ 100, 100, 20 })[3]] ? @"yes" : @"no", @"yes");
    expect(@"dark keys are left alone", calm[5], @"06a7:-");
    expect(@"7, 8 and 9 share a colour", settings(NO, @[@"running", @"running", @"running"])[5],
           @"06a7:010100ff006400000000000000000000008003000000000000");
    expect(@"so the urgent one gets it", settings(NO, @[@"running", @"waiting", @"idle"])[5],
           @"06a7:0101ff00006400000000000000000000000001000000000000");

    // One brightness for all of it: backlight at 78 and big light at 10 when we came.
    NSString *(^turned)(int, int, int) = ^(int level, int set, int is) {
        HiveLight l = HiveTurn((HiveLight){ level, 78, 10 }, set, is);
        return [NSString stringWithFormat:@"%d %d %d", l.level, HiveBig(l, NO), HiveBig(l, YES)];
    };
    expect(@"it can be turned down from its lowest", turned(78, 11, 11), @"78 11 10");
    expect(@"one click down", turned(78, 11, 10), @"68 11 9");
    expect(@"one click up", turned(78, 11, 20), @"88 11 11");
    expect(@"three at once", turned(48, 11, 38), @"78 11 10");
    expect(@"past full only the big light goes on", turned(98, 13, 22), @"108 20 20");
    expect(@"all the way up", turned(198, 98, 100), @"200 100 100");
    expect(@"down to nothing", turned(8, 11, 2), @"0 0 0");
    expect(@"and back from there", turned(0, 0, 10), @"10 11 1");
    NSArray *half = HiveSettings(nil, NO, @[@"running", DeckDark, DeckDark], (HiveLight){ 39, 78, 22 });
    expect(@"below the lowest there is, the colours get darker", [hex(half[1][1]) substringWithRange:NSMakeRange(20, 8)], @"ff503000");
    NSArray *less = HiveSettings(nil, NO, dark, (HiveLight){ 39, 78, 11 });
    expect(@"by as much as is missing", [hex(less[1][1]) substringWithRange:NSMakeRange(20, 8)], @"80281800");
    NSArray *again = HiveSettings(nil, NO, dark, (HiveLight){ 20, 20, 3 });
    expect(@"also when we come back to it that dark", [hex(again[1][1]) substringWithRange:NSMakeRange(20, 8)], @"46160d00");
    NSMutableArray *ahead = [NSMutableArray array];
    for (NSNumber *level in @[@0, @10, @30, @60, @100, @150])
        [ahead addObject:[NSString stringWithFormat:@"%.0f", 100 * HiveKeys((HiveLight){ level.intValue, 78, 10 })]];
    expect(@"the keys stay ahead of the backlight", [ahead componentsJoinedByString:@" "], @"0 33 100 100 100 100");
    NSArray *night = HiveSettings(nil, NO, @[@"running", DeckDark, DeckDark], (HiveLight){ 15, 78, 22 });
    expect(@"on the keys only when it is dark all over", hex(night[5][1]), @"010100ff003200000000000000000000008000000000000000");
    expect(@"and under all the others", [hex(half[6][1]) substringWithRange:NSMakeRange(8, 2)], @"27");
    NSArray *most = HiveSettings(nil, NO, @[@"running", DeckDark, DeckDark], (HiveLight){ 150, 78, 10 });
    expect(@"no more than full for the keys and the backlight",
           [[hex(most[5][1]) substringWithRange:NSMakeRange(10, 2)] stringByAppendingString:
            [hex(most[6][1]) substringWithRange:NSMakeRange(8, 2)]], @"6464");
    expect(@"the old backlight is not for now", half[7][1] == NSNull.null ? @"yes" : @"no", @"yes");

    // What it says about itself, turned into what sets it back.
    NSString *(^putBack)(NSUInteger, NSString *) = ^(NSUInteger i, NSString *a) { return hex(HivePutBack(i, bytes(a))) ?: @"-"; };
    expect(@"a colour back", putBack(3, @"0110008080000000000006ffffff00000000000000ff000011"),
           @"10008080000000000006ffffff00000000000000ff000000");
    expect(@"an extent back", putBack(4, @"021000640100440003000000000000000000"), @"100064010044000300000000000000000000");
    expect(@"the keys back", putBack(5, @"0001ffffff3200000000000000000000000000000000000000"),
           @"0001ffffff3200000000000000000000000000000000000000");
    expect(@"a backlight back", hex(HiveBacklight(4, bytes(@"2040ff4e2f0201"))), @"042040ff4e2f01");
    expect(@"but not from an error", HiveBacklight(0, bytes(@"070004ee")) ? @"yes" : @"no", @"no");
    expect(@"another layer's answer is refused", putBack(3, @"022000640200440003000000000000000000").length ? @"yes" : @"no", @"no");
    expect(@"and so is an error", putBack(1, @"090004ee").length ? @"yes" : @"no", @"no");
    uint8_t answer[64] = { 0x06, 0x31, 2, 0, 0, 0, 0x0F, 0x1D, 0, 0 };
    expect(@"an answer is read", hex(HiveAnswer(0x06B1, [NSData dataWithBytes:answer length:64])), @"0000");
    expect(@"not one to something else", HiveAnswer(0x06A6, [NSData dataWithBytes:answer length:64]) ? @"yes" : @"no", @"no");
    answer[9] = 1;
    expect(@"nor a damaged one", HiveAnswer(0x06B1, [NSData dataWithBytes:answer length:64]) ? @"yes" : @"no", @"no");

    // A press of the left-hand knob, told from a turn: recorded on the keyboard.
    NSData *spun = bytes(@"08250a0000001bc803000200011500003232"), *pushed = HiveReport(0x0825, bytes(@"0300020001164d003232"));
    expect(@"a turn is not a press", HivePressed(spun, 0x15) ? @"yes" : @"no", @"no");
    expect(@"a press brings another effect", HivePressed(pushed, 0x15) ? @"yes" : @"no", @"yes");
    expect(@"a turn before the effect is set again is none", HivePressed(pushed, 0x16) ? @"yes" : @"no", @"no");
    expect(@"an answer is not one either", HivePressed(HiveReport(0x0631, bytes(@"0000")), 0x15) ? @"yes" : @"no", @"no");
    NSString *(^heart)(int, double, int) = ^(int look, double t, int level) {
        NSData *p = HiveHeart(look, t, (HiveLight){ level, 78, 10 });
        int keys = 0;
        for (NSUInteger i = 12; i < p.length; i++) keys += __builtin_popcount(((const uint8_t *)p.bytes)[i]);
        return p ? [NSString stringWithFormat:@"%@ %d", [hex(p) substringToIndex:12], keys] : @"-";
    };
    // As they were chosen on the keyboard, but for the number that was lit next to them.
    expect(@"the heart breathes", hex(HiveHeart(1, 0, (HiveLight){ 40, 78, 10 })), @"0103ff0000640a00000000000000" "6003801f003e0078000200");
    expect(@"or changes gradually", hex(HiveHeart(2, 0, (HiveLight){ 40, 78, 10 })), @"0102ff0000643200000000000000" "6003801f003e0078000200");
    expect(@"or has a halo", hex(HiveHeart(3, 0, (HiveLight){ 40, 78, 10 })), @"0107ff0000643200000000000000" "6003801f003e0078000200");
    expect(@"by itself, so nothing more is sent", heart(kHeartLooks, 3600, 40), heart(kHeartLooks, 0, 40));
    expect(@"and is no light in the dark", heart(1, 0, 0), @"0103ff000000 20");
    expect(@"on its way out it starts from there", heart(0, 0, 40), @"0101ff000064 20");
    expect(@"it is still red then", [heart(0, 0.65, 40) substringToIndex:12], @"0101ff00004b");
    expect(@"and off the keyboard at the end", heart(0, 1.2999, 40), @"0101ff000032 0");
    expect(@"and is gone", heart(0, 1.31, 40), @"-");
    NSMutableArray *first = [NSMutableArray array];
    for (NSString *state in @[@"running", @"waiting", @"error", DeckPicked, DeckFresh, @"done", @"idle", @"stale", DeckDark])
        [first addObject:HiveKeysFirst(@[DeckDark, state, @"idle"]) ? @"1" : @"0"];
    expect(@"it makes way for what matters", [first componentsJoinedByString:@""], @"111100000");

    // Cut up, sent, and put together again.
    NSArray<NSData *> *parts = DeckReports(DeckKeysMessage(@[@"running", @"waiting"], 1, 0, 1), 7);
    NSMutableData *rest = [NSMutableData data], *joined = [NSMutableData data];
    BOOL framed = parts.count > 1;
    for (NSData *part in parts) {
        const uint8_t *b = part.bytes;
        framed = framed && part.length == 64 && b[0] == 6 && b[1] == 2 && b[2] <= 61 &&
                 (part == parts.lastObject || b[2] == 61);
        [joined appendBytes:b + 3 length:b[2]];
    }
    expect(@"64-byte reports, all but one full", framed ? @"yes" : @"no", @"yes");
    NSDictionary *back = [NSJSONSerialization JSONObjectWithData:joined options:0 error:NULL];
    expect(@"they carry the whole message", [back[@"id"] stringValue], @"7");
    NSData *(^report)(uint8_t, NSString *) = ^(uint8_t channel, NSString *text) {
        NSMutableData *d = [NSMutableData dataWithLength:64];
        uint8_t head[3] = { 6, channel, (uint8_t)text.length };
        [d replaceBytesInRange:NSMakeRange(0, 3) withBytes:head];
        [d replaceBytesInRange:NSMakeRange(3, text.length) withBytes:text.UTF8String];
        return d;
    };
    expect(@"half a message waits", [@(DeckRead(rest, report(2, @"{\"method\":\"v.oai.hid\",\"par")).count) stringValue], @"0");
    expect(@"its debug channel is not ours", [@(DeckRead(rest, report(1, @"boot\n")).count) stringValue], @"0");
    NSArray *got = DeckRead(rest, report(2, @"ams\":{\"k\":\"AG02\",\"act\":1}}\r\n{\"id\""));
    expect(@"the other half completes it", DeckKey(got.firstObject), @"3");
    expect(@"and the next one has begun", [@(DeckRead(rest, report(2, @":7}\n")).count) stringValue], @"1");
    expect(@"noise does not stop it", [@(DeckRead(rest, report(2, @"?!\n{\"id\":8}\n")).count) stringValue], @"1");
    uint8_t lies[4] = { 6, 2, 61, '{' };
    expect(@"a length past the end is refused",
           [@(DeckRead(rest, [NSData dataWithBytes:lies length:4]).count) stringValue], @"0");

    NSString *(^press)(NSString *, int) = ^(NSString *k, int act) {
        return DeckKey(@{@"method": @"v.oai.hid", @"params": @{@"k": k, @"act": @(act)}}) ?: @"-";
    };
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *k in @[@"AG00", @"AG05", @"ACT06", @"ACT07", @"ACT08", @"ACT09", @"ACT10", @"ACT11", @"ACT12", @"ENC_CLK"])
        [names addObject:press(k, 1)];
    expect(@"keys mean what they do on the pad", [names componentsJoinedByString:@" "], @"1 6 . * - + 0 - enter enter");
    // As a MADE90 sent it.
    got = DeckRead(rest, report(2, @"{\"m\":\"v.oai.hid\",\"p\":{\"act\":1,\"ag\":3,\"k\":\"AG03\"}}\n"));
    expect(@"the short names are understood", DeckKey(got.firstObject) ?: @"-", @"4");
    expect(@"letting go means nothing", press(@"AG00", 0), @"-");
    // As recorded: turned clockwise, a MADE90 says ENC_CC, with act 2.
    expect(@"the knob is named the wrong way round", [press(@"ENC_CC", 2) stringByAppendingString:press(@"ENC_CW", 2)], @"cwccw");
    DeckKnob dial = { 0, 0 };
    NSMutableArray *steps = [NSMutableArray array];
    // The same recording: a flick, five slow clicks, and one back right after the last.
    double clicks[] = { 59.47, 59.52, 59.57, 59.62, 59.68, 59.73, 59.76, 60.25, 61.05, 61.74, 62.39, 62.96, -63.0 };
    for (NSUInteger i = 0; i < sizeof clicks / sizeof *clicks; i++)
        [steps addObject:DeckClick(&dial, clicks[i] < 0 ? -1 : 1, fabs(clicks[i])) ? @"1" : @"0"];
    expect(@"a flick is a few steps, a slow click always one", [steps componentsJoinedByString:@""], @"1001001111111");
    expect(@"an answer is not a key", DeckKey(@{@"id": @3, @"result": @{@"ok": @1}}) ?: @"-", @"-");
    __block BOOL out = NO;
    NSString *(^stick)(double, double) = ^(double a, double d) {
        return DeckStick(@{@"method": @"v.oai.rad", @"params": @{@"a": @(a), @"d": @(d)}}, &out) ?: @"-";
    };
    NSArray *moves = @[stick(0, .2), stick(0, 1), stick(.02, .9), stick(0, 0), stick(.25, 1), stick(0, 0),
                       stick(.5, 1), stick(0, 0), stick(.75, 1), stick(0, 0), stick(.98, 1)];
    expect(@"one push of the stick, one key", [moves componentsJoinedByString:@" "], @"- 9 - - 8 - 7 - / - 9");
    const Keyboard *made = KeyboardFor(0x303A, 0x8360);
    expect(@"the MADE90 has agent keys", made && made->agentKeys && !made->ringChannel ? @"yes" : @"no", @"yes");

    printf("\n%s\n", failures ? [[NSString stringWithFormat:@"%d FAILED", failures] UTF8String]
                              : "all passed");
    return failures ? 1 : 0;
}}
