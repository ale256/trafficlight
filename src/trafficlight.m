// TrafficLight — a strip of dots in the macOS menu bar, one per live agent session.
//
//   🟢 working   🟡 just finished, you're up   🔴 blocked on you   🟣 error   ⚪ idle
//
// Traffic light semantics: green means it is driving itself and you can look
// away, yellow means it stopped and wants you back, red means it cannot move
// until you answer.
//
// State is read from the JSON files that `tl` writes out of agent hooks. This
// process never writes those, only prunes dead ones (the names you give lights
// go in a sidecar of its own), so a wedged agent can't wedge the UI.

#import <AppKit/AppKit.h>
#import "approval.h"
#import "deck.h"
#import "hud.h"
#import "pad.h"
#import "ring.h"
#import "session.h"
#import "strings.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static const NSTimeInterval kBlinkFor    = 6;        // a fresh finish blinks this long, then holds
static const NSTimeInterval kPruneAfter  = 12 * 3600;// delete the file outright
static const NSTimeInterval kRingFlashFor = 3;       // the ring's flash for a fresh finish
static const NSTimeInterval kPickFor     = 5;        // how long a light picked with the knob stays picked
static const NSUInteger     kMaxDots     = 8;        // beyond this, collapse into +N

// An empty name means "back to the directory name".
static void SetAlias(NSString *key, NSString *name) {
    if (!key.length) return;
    NSMutableDictionary *m = [Aliases() mutableCopy];
    if (name.length) m[key] = name; else [m removeObjectForKey:key];
    NSData *out = [NSJSONSerialization dataWithJSONObject:m options:0 error:NULL];
    [out writeToFile:NamesFile() options:NSDataWritingAtomic error:NULL];
}

static NSString *Glyph(NSString *state) {
    if ([state isEqualToString:@"waiting"]) return @"🔴";
    if ([state isEqualToString:@"error"])   return @"🟣";
    if ([state isEqualToString:@"done"])    return @"🟡";
    if ([state isEqualToString:@"running"]) return @"🟢";
    return @"⚪";
}

// Shared with the HUD.
NSString *Label(NSString *state) {
    if ([state isEqualToString:@"waiting"]) return TLStr(@"waiting on you");
    if ([state isEqualToString:@"error"])   return TLStr(@"error");
    if ([state isEqualToString:@"done"])    return TLStr(@"just finished");
    if ([state isEqualToString:@"running"]) return TLStr(@"working");
    if ([state isEqualToString:@"idle"])    return TLStr(@"idle");
    if ([state isEqualToString:@"stale"])   return TLStr(@"lost");
    return state;
}

NSString *HumanAge(NSTimeInterval s) {
    if (s < 60) return [NSString stringWithFormat:@"%ds", (int)s];
    if (s < 3600) return [NSString stringWithFormat:@"%dm", (int)(s / 60)];
    return [NSString stringWithFormat:@"%.1fh", s / 3600];
}

// Every light, minus the ones that have been dead long enough to forget. This
// is the only process that deletes state files, so the prune lives here rather
// than in the shared reader — a wedged agent must not be able to lose a record
// just because something looked at it.
static NSArray<NSDictionary *> *LoadSessions(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *live = [NSMutableArray array];
    for (NSDictionary *s in ReadSessions()) {
        if ([s[@"age"] doubleValue] > kPruneAfter) {
            // The session is gone for good, so its name goes with it. Dismissing
            // a light does not: that one can come back on its next hook, and it
            // should come back under the name you gave it.
            [fm removeItemAtPath:s[@"path"] error:NULL];
            SetAlias(AliasKey(s[@"path"]), nil);
            continue;
        }
        [live addObject:s];
    }
    return live;   // ReadSessions already sorted them by urgency.
}

// Only sessions doing something get a dot. Idle and stale ones would be a
// meaningless row of white dots; they stay listed in the dropdown instead.
static NSArray<NSDictionary *> *BusySessions(NSArray<NSDictionary *> *sessions) {
    NSMutableArray *busy = [NSMutableArray array];
    for (NSDictionary *s in sessions)
        if (s[@"effective"] && Rank(s[@"effective"]) <= Rank(@"running")) [busy addObject:s];
    return busy;
}

// The whole menu bar string, given the sessions and the blink phase. Pure, so
// title_test.m can exercise it without a window server.
NSString *BarTitle(NSArray<NSDictionary *> *sessions, BOOL flashOn) {
    NSArray<NSDictionary *> *busy = BusySessions(sessions);

    // Which of them fit. Urgency order, until the row is full — except that
    // every agent gets its most urgent light in first, so no one agent can push
    // another out of the row entirely. Without that, five Claude sessions
    // restarting every few seconds take the whole row: they keep sorting to the
    // front of "running", and the Cursor conversation that has been going
    // steadily for ten minutes ends up inside the +N. That is exactly backwards
    // — the row is meant to be the shape of what is happening, and one agent's
    // churn is not it.
    NSMutableIndexSet *fit = [NSMutableIndexSet indexSet];
    NSMutableSet *spoken = [NSMutableSet set];
    for (NSUInteger i = 0; i < busy.count && fit.count < kMaxDots; i++) {
        NSString *agent = busy[i][@"agent"] ?: @"";
        if ([spoken containsObject:agent]) continue;
        [spoken addObject:agent];
        [fit addIndex:i];
    }
    for (NSUInteger i = 0; i < busy.count && fit.count < kMaxDots; i++) [fit addIndex:i];

    NSMutableString *dots = [NSMutableString string];
    [fit enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        NSDictionary *s = busy[i];
        NSString *st = s[@"effective"];
        // A fresh finish blinks, so it catches your eye in peripheral vision;
        // after a few seconds it settles into a steady yellow you can ignore
        // until you're ready.
        BOOL blinkOff = [st isEqualToString:@"done"] && !flashOn &&
                        [s[@"held"] doubleValue] < kBlinkFor;
        [dots appendString:blinkOff ? @"⚪" : Glyph(st)];
        if (s[@"slot"]) [dots appendFormat:@"%@ ", s[@"slot"]];   // the key that opens it
    }];
    if (busy.count > fit.count)
        [dots appendFormat:@"+%lu", (unsigned long)(busy.count - fit.count)];
    if (dots.length == 0) [dots appendString:sessions.count ? @"⚪" : @"○"];
    return dots;
}

// What a single light has to say for all of them: the most urgent session, with
// the same blink its dot has. White when nothing is busy.
NSString *RingState(NSArray<NSDictionary *> *sessions, BOOL flashOn) {
    NSDictionary *top = sessions.firstObject;   // sorted by urgency, freshest first
    NSString *st = top[@"effective"];
    if (!st || Rank(st) > Rank(@"running")) return RingIdle;
    BOOL blinkOff = [st isEqualToString:@"done"] && !flashOn &&
                    [top[@"held"] doubleValue] < kBlinkFor;
    return blinkOff ? RingDark : st;
}

// Turning the knob steps through the busy lights, in the order of their dots and
// round again. It starts from the most urgent, because that is the one the ring
// is already showing.
NSString *NextPick(NSArray<NSDictionary *> *sessions, NSString *picked, NSInteger step) {
    NSArray<NSDictionary *> *busy = BusySessions(sessions);
    if (!busy.count) return nil;
    NSUInteger at = picked ? [[busy valueForKey:@"id"] indexOfObject:picked] : 0;
    if (at == NSNotFound) at = 0;
    NSInteger n = (NSInteger)busy.count;
    return busy[(NSUInteger)((((NSInteger)at + step) % n + n) % n)][@"id"];
}

// A colour alone cannot say which of three greens you are on, so the menu bar
// names it. Empty once the light you picked is gone.
NSString *PickLabel(NSArray<NSDictionary *> *sessions, NSString *picked) {
    NSArray<NSDictionary *> *busy = BusySessions(sessions);
    NSUInteger at = picked ? [[busy valueForKey:@"id"] indexOfObject:picked] : NSNotFound;
    NSDictionary *it = at == NSNotFound ? nil : busy[at];
    if (!it) for (NSDictionary *s in sessions) if (picked && [s[@"id"] isEqual:picked]) it = s;
    if (!it) return @"";
    NSString *name = DisplayName(it);
    if (name.length > 20) {
        NSRange keep = [name rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 19)];
        name = [[name substringWithRange:keep] stringByAppendingString:@"…"];
    }
    if (at == NSNotFound) return [@"  " stringByAppendingString:name];   // idle, so not one of them
    return [NSString stringWithFormat:@"  %@ %lu/%lu", name,
            (unsigned long)at + 1, (unsigned long)busy.count];
}

// What the ring shows, four times a second. It takes the busy sessions in turn,
// a second each, in the order of their dots, dark for the last quarter of each so
// two greens in a row read as two. A fresh finish interrupts: the ring flashes
// white for three seconds, then the finish takes its turn in yellow like the rest. A light you turned the knob to
// holds the ring, and with nothing busy it is white.
static BOOL FreshFinish(NSDictionary *s) {
    return [s[@"effective"] isEqualToString:@"done"] && [s[@"held"] doubleValue] < kRingFlashFor;
}

// Which session that is. Enter opens it, so the key always means what you see.
NSDictionary *RingSession(NSArray<NSDictionary *> *sessions, NSString *picked, NSUInteger quarter) {
    for (NSDictionary *s in sessions) if (picked && [s[@"id"] isEqual:picked]) return s;
    NSArray<NSDictionary *> *busy = BusySessions(sessions);
    for (NSDictionary *s in busy)
        if ([s[@"agent"] isEqual:@"codex"] && [s[@"effective"] isEqual:@"waiting"]) return s;
    for (NSDictionary *s in busy) if (FreshFinish(s)) return s;
    return busy.count ? busy[quarter / 4 % busy.count] : nil;
}

NSString *RingNow(NSArray<NSDictionary *> *sessions, NSString *picked, NSUInteger quarter) {
    NSDictionary *s = RingSession(sessions, picked, quarter);
    if (!s) return RingIdle;
    if (picked && [s[@"id"] isEqual:picked]) return RingState(@[s], quarter / 2 % 2 == 0);
    if ([s[@"agent"] isEqual:@"codex"] && [s[@"effective"] isEqual:@"waiting"]) return @"waiting";
    if (FreshFinish(s)) return quarter % 2 ? RingDark : RingIdle;
    if (BusySessions(sessions).count > 1 && quarter % 4 == 3) return RingDark;
    return s[@"effective"];
}

// A keyboard with a light for each session (src/deck.h) needs no taking turns. Enter
// and . mean the one you picked, else the most urgent, except that a finish has its
// say once and then makes way for work still going on.
NSDictionary *DeckSession(NSArray<NSDictionary *> *sessions, NSString *picked) {
    for (NSDictionary *s in sessions) if (picked && [s[@"id"] isEqual:picked]) return s;
    NSArray<NSDictionary *> *busy = BusySessions(sessions);
    for (NSDictionary *s in busy)
        if (![s[@"effective"] isEqual:@"done"] || [s[@"held"] doubleValue] < kBlinkFor) return s;
    return busy.firstObject;
}

// On a keyboard with a light for each session the white one moves from key to key, in
// the order of the keys and past none of them: the idle ones can be opened too. The
// first click only shows where it starts, which is what Enter would open.
NSString *NextKey(NSArray<NSDictionary *> *sessions, NSString *picked, NSInteger step) {
    NSMutableArray<NSDictionary *> *keys = [NSMutableArray array];
    for (NSInteger n = 1; n <= kDeckNumbers; n++)
        for (NSDictionary *s in sessions) if ([s[@"slot"] integerValue] == n) [keys addObject:s];
    if (!keys.count) return nil;
    NSArray *ids = [keys valueForKey:@"id"];
    NSUInteger at = picked ? [ids indexOfObject:picked] : NSNotFound;
    if (at == NSNotFound) {
        NSString *start = DeckSession(sessions, nil)[@"id"];
        return start && [ids containsObject:start] ? start : ids[0];
    }
    NSInteger n = (NSInteger)ids.count;
    return ids[(NSUInteger)((((NSInteger)at + step) % n + n) % n)];
}

static NSString *DeckState(NSDictionary *s) {
    if (!s) return RingIdle;
    return [s[@"effective"] isEqual:@"done"] && [s[@"held"] doubleValue] < kBlinkFor ? DeckFresh : s[@"effective"];
}

// Key n shows the session with number n. The one you picked turns white.
NSArray<NSString *> *DeckKeyStates(NSArray<NSDictionary *> *sessions, NSString *picked) {
    NSMutableArray *keys = [NSMutableArray array];
    for (NSUInteger n = 1; n <= kDeckNumbers; n++) {
        NSString *state = DeckDark;
        for (NSDictionary *s in sessions)
            if ([s[@"slot"] unsignedIntegerValue] == n)
                state = picked && [s[@"id"] isEqual:picked] ? DeckPicked : DeckState(s);
        [keys addObject:state];
    }
    return keys;
}

// One key to go round whoever wants you: blocked, failed or finished, the most urgent
// first, and each once before any comes twice. `seen` remembers whom and in what state,
// so one that asks again is new again.
NSDictionary *NextAsking(NSArray<NSDictionary *> *sessions, NSMutableOrderedSet<NSString *> *seen) {
    NSMutableArray<NSDictionary *> *asking = [NSMutableArray array];
    for (NSDictionary *s in sessions)
        if (s[@"effective"] && Rank(s[@"effective"]) <= Rank(@"done")) [asking addObject:s];
    for (int round = 0; round < 2; round++) {
        for (NSDictionary *s in asking) {
            NSString *key = [NSString stringWithFormat:@"%@ %@", s[@"id"], s[@"effective"]];
            if ([seen containsObject:key]) continue;
            [seen addObject:key];
            return s;
        }
        NSString *last = seen.lastObject;
        [seen removeAllObjects];
        if (last && asking.count > 1) [seen addObject:last];   // not the same one again
    }
    return nil;
}

// Ask for a new name for one light. Called from both right-click menus.
// An empty answer clears the name and the row goes back to its directory.
void PromptRename(NSString *path, NSString *defaultName, NSString *currentName) {
    if (!path.length) return;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = TLStr(@"Name this light");
    alert.informativeText = [NSString stringWithFormat:
        TLStr(@"Leave it empty to go back to: %@"), defaultName ?: @"?"];
    [alert addButtonWithTitle:TLStr(@"OK")];
    [alert addButtonWithTitle:TLStr(@"Cancel")];

    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 220, 24)];
    field.stringValue = currentName ?: @"";
    field.placeholderString = defaultName ?: @"";
    alert.accessoryView = field;
    // Return in the field is the OK button, so the whole thing is one keystroke.
    alert.window.initialFirstResponder = field;
    // An accessory app is never frontmost and the panel never takes focus, so
    // without this the sheet comes up unable to receive a single keystroke.
    [NSApp activateIgnoringOtherApps:YES];

    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    SetAlias(AliasKey(path), [field.stringValue stringByTrimmingCharactersInSet:
                              NSCharacterSet.whitespaceAndNewlineCharacterSet]);
}

// Only confirm the exact light that was shown in the prompt.
BOOL ConfirmDismiss(NSDictionary *pending, NSDictionary *current, NSTimeInterval elapsed) {
    return elapsed >= 0 && elapsed < 3 && [pending[@"id"] isEqual:current[@"id"]] &&
           [(pending[@"codexTurn"] ?: @"") isEqual:(current[@"codexTurn"] ?: @"")];
}

// Only overlay matching live turns. A late UI scan must never turn a finished
// conversation red or carry an old prompt into another turn.
NSArray *WithApprovals(NSArray *sessions, NSDictionary *pending) {
    if (!pending.count) return sessions;
    NSMutableArray *waiting = [NSMutableArray array], *rest = [NSMutableArray array];
    for (NSDictionary *s in sessions) {
        if ([s[@"agent"] isEqual:@"codex"] && [s[@"state"] isEqual:@"running"] &&
            [pending[s[@"id"]] isEqual:s[@"codexTurn"]]) {
            NSMutableDictionary *row = [s mutableCopy];
            row[@"effective"] = @"waiting";
            [waiting addObject:row];
        } else [rest addObject:s];
    }
    return [waiting arrayByAddingObjectsFromArray:rest];
}

@interface Controller : NSObject <NSMenuDelegate>
@property (nonatomic, strong) NSStatusItem *item;
@property (nonatomic, strong) NSArray<NSDictionary *> *sessions;
@property (nonatomic, strong) HUD *hud;
@property (nonatomic, strong) Ring *ring;
@property (nonatomic, strong) Pad *pad;
@property (nonatomic, strong) Deck *deck;
@property (nonatomic) BOOL flashOn;
@property (nonatomic) BOOL checkingApprovals;
@property (nonatomic) double nextApprovalScan;
@property (nonatomic, copy) NSDictionary *approvals;
@property (nonatomic) BOOL unidentifiedApproval;
@property (nonatomic, copy) NSDictionary *pendingDismiss;
@property (nonatomic, strong) NSDate *askedAt;
@property (nonatomic, strong) NSPanel *dismissPanel;
@property (nonatomic, copy) NSString *picked;   // the light the knob is on, by id
@property (nonatomic, strong) NSDate *pickedAt;
@property (nonatomic) BOOL pointing;   // and its key says so; once it is open there is no need
@property (nonatomic, strong) NSTimer *quarters;   // the ring's clock
@property (nonatomic) NSUInteger quarter;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *seen;   // for NextAsking
@property (nonatomic) BOOL dipping;   // the ring is dark for a moment after a turn of the knob
@end

@implementation Controller

- (instancetype)init {
    if (!(self = [super init])) return nil;
    self.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    NSMenu *menu = [[NSMenu alloc] init];
    menu.delegate = self;
    self.item.menu = menu;
    self.item.button.font = [NSFont systemFontOfSize:11];
    self.hud = [[HUD alloc] init];
    self.hud.menuTarget = self;
    self.ring = [[Ring alloc] init];
    __weak Controller *weak = self;
    self.ring.onTurn = ^(NSInteger step) { [weak turn:step]; };
    self.pad = [[Pad alloc] init];
    if ((self.ring.pageEnabled || [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.openai.codex"].count) && !AXIsProcessTrusted()) Accessibility(YES);
    self.pad.onModeChange = ^{ weak.pendingDismiss = nil; [weak tick]; };
    self.pad.onKey = ^(NSString *key) { [weak padKey:key]; };
    self.deck = [[Deck alloc] init];
    self.deck.onKey = ^(NSString *key) { [weak deckKey:key]; };
    self.deck.onTurn = ^(NSInteger step) { [weak deckTurn:step]; };
    self.pad.buttons = self.deck.enabled;
    self.seen = [NSMutableOrderedSet orderedSet];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(cameToFront:)
        name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(willQuit)
                                               name:NSApplicationWillTerminateNotification object:nil];
    [self tick];
    self.quarters = [NSTimer timerWithTimeInterval:0.25 target:self selector:@selector(nextQuarter)
                                          userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:self.quarters forMode:NSRunLoopCommonModes];
    [NSTimer scheduledTimerWithTimeInterval:0.5 target:self
                                   selector:@selector(tick) userInfo:nil repeats:YES];
    return self;
}

// Let tl read Codex and Cursor off the UI thread.
- (void)pollAgents {
    static NSUInteger n = 0;
    if (n++ % 6) return;   // every third second; a traffic light needs no better
    NSString *tl = [NSHomeDirectory() stringByAppendingPathComponent:@".local/bin/tl"];
    if (![NSFileManager.defaultManager isExecutableFileAtPath:tl]) return;
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:tl];
    task.arguments = @[@"poll"];
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    [task launchAndReturnError:NULL];
}

// LoadSessions, plus the number each light answers to while its keys are ours. The
// numbers are kept up in number mode too, so switching back finds them unmoved.
- (NSArray<NSDictionary *> *)numberedSessions {
    NSArray<NSDictionary *> *sessions = LoadSessions();
    sessions = WithApprovals(sessions, self.approvals);
    if (!self.pad.enabled && !self.deck.enabled) return sessions;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSDictionary *old = [d dictionaryForKey:@"padSlots"], *slots = AssignSlots(old, sessions);
    if (![slots isEqual:old]) [d setObject:slots forKey:@"padSlots"];
    // "key" is for the panel, which always says which digit opens a row; "slot"
    // only while the digits do open rows, for the menu bar and the keys themselves.
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *s in sessions) {
        NSMutableDictionary *m = [s mutableCopy];
        m[@"key"] = slots[s[@"id"]];
        if (self.pad.active || self.deck.live) m[@"slot"] = slots[s[@"id"]];
        [out addObject:m];
    }
    return out;
}

- (void)checkApprovals {
    double now = NSProcessInfo.processInfo.systemUptime;
    if (self.checkingApprovals || now < self.nextApprovalScan) return;
    self.nextApprovalScan = now + 1;
    NSMutableArray *live = [NSMutableArray array];
    for (NSDictionary *s in self.sessions)
        if ([s[@"agent"] isEqual:@"codex"] && [s[@"state"] isEqual:@"running"] && s[@"codexTurn"])
            [live addObject:s];
    self.checkingApprovals = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        BOOL trusted = AXIsProcessTrusted();
        NSSet *hits = CodexApprovals(live);
        NSMutableDictionary *pending = [NSMutableDictionary dictionary];
        for (NSDictionary *s in live)
            if ([hits containsObject:s[@"id"]]) pending[s[@"id"]] = s[@"codexTurn"];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.checkingApprovals = NO;
            self.approvals = pending;
            self.unidentifiedApproval = [hits containsObject:@"*"];
            NSString *status = !trusted ? @"permission" : hits.count ? @"waiting" : @"ready";
            NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
            if (![[d stringForKey:@"approvalMonitor"] isEqual:status])
                [d setObject:status forKey:@"approvalMonitor"];
        });
    });
}

- (void)tick {
    [self pollAgents];
    self.flashOn = !self.flashOn;
    self.sessions = [self numberedSessions];
    [self checkApprovals];
    [self.ring showPadMode:self.pad.active];
    if (self.pendingDismiss && !ConfirmDismiss(self.pendingDismiss,
            RingSession(self.sessions, self.picked, self.quarter), -self.askedAt.timeIntervalSinceNow))
        self.pendingDismiss = nil;
    if (-self.pickedAt.timeIntervalSinceNow > kPickFor) self.picked = nil;
    [self.hud updateWithSessions:self.sessions flashOn:self.flashOn];
    [self showLights];
}

- (void)showLights {
    self.item.button.title = [NSString stringWithFormat:@"%@%@%@", self.pad.active ? @"⌨ " : @"",
                              BarTitle(self.sessions, self.flashOn),
                              PickLabel(self.sessions, self.picked)];
    if (self.unidentifiedApproval)
        self.item.button.title = [@"🔴 Codex " stringByAppendingString:self.item.button.title];
    if (self.pendingDismiss) {
        NSString *name = DisplayName(self.pendingDismiss);
        if (name.length > 16) name = [[name substringWithRange:
            [name rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 15)]] stringByAppendingString:@"…"];
        self.item.button.title = [NSString stringWithFormat:TLStr(@"Dismiss %@? Press . again"), name];
    } else if (self.dismissPanel) {
        [self.dismissPanel orderOut:nil];
        self.dismissPanel = nil;
    }
    [self showRing];
}

- (void)nextQuarter {
    self.quarter++;
    [self showRing];
}

// The ring, and the panel's row for whatever it is showing.
- (void)showRing {
    BOOL flash = NO;
    for (NSDictionary *s in self.sessions) flash = flash || FreshFinish(s);
    [self.deck showKeys:DeckKeyStates(self.sessions, self.pointing ? self.picked : nil)
                  whole:self.unidentifiedApproval ? @"waiting" : DeckState(DeckSession(self.sessions, nil))
                  flash:flash];
    if (self.unidentifiedApproval && !self.picked) {
        self.hud.litID = nil;
        [self.ring show:@"waiting"];
        return;
    }
    BOOL ringOn = self.ring.connected && self.ring.hasRing && self.ring.enabled;
    self.hud.litID = ringOn ? RingSession(self.sessions, self.picked, self.quarter)[@"id"]
                   : self.deck.live ? DeckSession(self.sessions, self.picked)[@"id"] : nil;
    if (!self.dipping) [self.ring show:RingNow(self.sessions, self.picked, self.quarter)];
}

// One click of the knob. The ring dips dark first: going from one green light to
// the next would otherwise look like nothing happened.
- (void)turn:(NSInteger)step { [self pick:NextPick(self.sessions, self.picked, step)]; }

- (void)pick:(NSString *)session {
    self.pendingDismiss = nil;
    self.picked = session;
    self.pickedAt = [NSDate date];
    self.pointing = YES;
    [self showLights];
    if (!self.picked) return;
    self.dipping = YES;
    [self.ring show:RingDark];
    [self showRing];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{ self.dipping = NO; [self showLights]; });
}

// Show the question on the display in use, even when the menu bar is hidden.
- (void)askToDismiss:(NSDictionary *)target {
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 376, 116)
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = YES;
    panel.hidesOnDeactivate = NO;
    panel.ignoresMouseEvents = YES;
    panel.level = NSStatusWindowLevel;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
        NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
    NSVisualEffectView *box = [[NSVisualEffectView alloc] initWithFrame:panel.contentView.bounds];
    box.material = NSVisualEffectMaterialHUDWindow;
    box.state = NSVisualEffectStateActive;
    box.wantsLayer = YES;
    box.layer.cornerRadius = 16;
    box.layer.masksToBounds = YES;
    panel.contentView = box;
    NSArray *lines = @[TLStr(@"Dismiss this light?"), DisplayName(target),
                       TLStr(@"Press keypad . again within 3 seconds to confirm")];
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSTextField *label = [NSTextField labelWithString:lines[i]];
        label.frame = NSMakeRect(16, 78 - 30 * i, 344, 22);
        label.alignment = NSTextAlignmentCenter;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.maximumNumberOfLines = 1;
        label.font = [NSFont systemFontOfSize:i == 1 ? 17 : 13
                                      weight:i == 1 ? NSFontWeightSemibold : NSFontWeightMedium];
        [box addSubview:label];
    }
    NSScreen *screen = NSScreen.mainScreen;
    for (NSScreen *s in NSScreen.screens)
        if (NSPointInRect(NSEvent.mouseLocation, s.frame)) { screen = s; break; }
    NSRect area = screen.visibleFrame;
    [panel setFrameOrigin:NSMakePoint(NSMidX(area) - 188, NSMidY(area) - 58)];
    [self.dismissPanel orderOut:nil];
    self.dismissPanel = panel;
    [panel orderFrontRegardless];
    self.pickedAt = self.askedAt = [NSDate date];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self.dismissPanel != panel) return;
        self.pendingDismiss = nil;
        [self showLights];
    });
}

// Enter opens what the ring is showing right now; 0 always opens the most
// urgent one.
- (void)padKey:(NSString *)key {
    // An unassigned approval indicator has no safe dismissal or Enter target.
    if (self.unidentifiedApproval && !self.picked && ([key isEqual:@"."] || [key isEqual:@"enter"])) {
        if ([key isEqual:@"enter"]) OpenApp(@"codex"); else NSBeep();
        return;
    }
    if ([key isEqual:@"."]) {
        NSDictionary *target = RingSession(self.sessions, self.picked, self.quarter);
        if (!target) { self.pendingDismiss = nil; [self showLights]; NSBeep(); return; }
        if (self.dismissPanel.isVisible && ConfirmDismiss(self.pendingDismiss, target, -self.askedAt.timeIntervalSinceNow)) {
            // Re-read before removal in case a new turn arrived between UI ticks.
            NSDictionary *current = RingSession(ReadSessions(), self.picked, self.quarter);
            if (!ConfirmDismiss(self.pendingDismiss, current, -self.askedAt.timeIntervalSinceNow) ||
                ![NSFileManager.defaultManager removeItemAtPath:current[@"path"] error:NULL]) NSBeep();
            self.pendingDismiss = nil;
            self.picked = nil;
            [self tick];
            return;
        }
        self.pendingDismiss = target;
        self.picked = target[@"id"];
        self.pointing = YES;
        [self askToDismiss:target];
        [self showLights];
        return;
    }
    if (self.pendingDismiss) { self.pendingDismiss = nil; [self showLights]; }
    if ([key isEqualToString:@"/"]) { OpenApp(@"claude"); return; }
    if ([key isEqualToString:@"*"]) { OpenApp(@"codex");  return; }
    if ([key isEqualToString:@"-"]) { OpenApp(@"cursor"); return; }
    if ([key isEqualToString:@"+"]) { NewSession([self currentAgent]); return; }
    if ([key isEqualToString:@"panel"]) { [self toggleHUD]; return; }
    if ([key isEqualToString:@"next"] && self.pad.buttonApp) { OpenBundle(@[self.pad.buttonApp]); return; }

    NSDictionary *target = nil;
    if (key.integerValue > 0) {
        for (NSDictionary *s in self.sessions)
            if ([s[@"slot"] integerValue] == key.integerValue) target = s;
    } else if ([key isEqualToString:@"next"]) {
        target = NextAsking(self.sessions, self.seen);
        if (!target && self.unidentifiedApproval) { OpenApp(@"codex"); return; }
    } else {
        target = [key isEqualToString:@"enter"] ? RingSession(self.sessions, self.picked, self.quarter)
                                                : BusySessions(self.sessions).firstObject;
    }
    if (!target) { NSBeep(); return; }
    self.picked = target[@"id"];
    self.pickedAt = [NSDate date];
    self.pointing = NO;
    [self showLights];
    [self.deck dip:[target[@"slot"] unsignedIntegerValue]];
    OpenSession(target, self.ring.pageEnabled && ![key isEqual:@"enter"]);
}

// The app you are looking at, else the last of them you were in.
- (NSString *)currentAgent {
    return AgentOfApp(NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier)
        ?: [NSUserDefaults.standardUserDefaults stringForKey:@"lastAgent"] ?: @"claude";
}

- (void)cameToFront:(NSNotification *)note {
    NSString *agent = AgentOfApp([note.userInfo[NSWorkspaceApplicationKey] bundleIdentifier]);
    if (agent) [NSUserDefaults.standardUserDefaults setObject:agent forKey:@"lastAgent"];
}

// Right after a key opened a session the knob goes on from there. With nowhere else to
// go the white key dims for a moment, so that a click never looks like nothing happened.
- (void)deckTurn:(NSInteger)step {
    NSString *next = NextKey(self.sessions, self.picked, step);
    BOOL stays = self.pointing && next && [next isEqual:self.picked];
    [self pick:next];
    if (stays) [self.deck dip:[DeckSession(self.sessions, next)[@"slot"] unsignedIntegerValue]];
}

// The same keys on a keyboard that has them. Enter and . do not wait for a turn there,
// as they do on a ring that shows one session after another.
- (void)deckKey:(NSString *)key {
    if (!self.picked && !self.unidentifiedApproval && ([key isEqual:@"enter"] || [key isEqual:@"."])) {
        self.picked = DeckSession(self.sessions, nil)[@"id"];
        self.pickedAt = [NSDate date];
    }
    [self padKey:key];
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    self.sessions = [self numberedSessions];
    [menu removeAllItems];

    if (self.sessions.count == 0) {
        [menu addItemWithTitle:TLStr(@"No active sessions") action:NULL keyEquivalent:@""];
    }
    for (NSDictionary *s in self.sessions) {
        NSString *detail = [s[@"detail"] length] ? [@" · " stringByAppendingString:s[@"detail"]] : @"";
        NSString *number = s[@"slot"] ? [NSString stringWithFormat:@"%@ · ", s[@"slot"]] : @"";
        NSString *title = [NSString stringWithFormat:@"%@ %@%@ — %@ %@  [%@]%@",
                           Glyph(s[@"effective"]), number, DisplayName(s),
                           Label(s[@"effective"]), HumanAge([s[@"held"] doubleValue]),
                           s[@"agent"] ?: @"?", detail];
        NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:title
                                                    action:@selector(reveal:) keyEquivalent:@""];
        mi.target = self;
        mi.representedObject = s[@"cwd"];
        mi.toolTip = s[@"cwd"];
        [menu addItem:mi];
    }

    [menu addItem:NSMenuItem.separatorItem];
    NSCountedSet *counts = [[NSCountedSet alloc] init];
    for (NSDictionary *s in self.sessions) [counts addObject:s[@"effective"]];
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *st in @[@"waiting", @"error", @"running", @"done", @"idle", @"stale"]) {
        NSUInteger c = [counts countForObject:st];
        if (c) [parts addObject:[NSString stringWithFormat:@"%@ %lu", Label(st), (unsigned long)c]];
    }
    [menu addItemWithTitle:parts.count ? [parts componentsJoinedByString:@"  "]
                                       : TLStr(@"All idle")
                    action:NULL keyEquivalent:@""];

    if (self.sessions.count) {
        NSMenuItem *one = [[NSMenuItem alloc] initWithTitle:TLStr(@"Dismiss one light") action:NULL keyEquivalent:@""];
        NSMenu *sub = [[NSMenu alloc] init];
        NSMenuItem *ren = [[NSMenuItem alloc] initWithTitle:TLStr(@"Rename one light") action:NULL keyEquivalent:@""];
        NSMenu *rsub = [[NSMenu alloc] init];
        for (NSDictionary *s in self.sessions) {
            NSString *label = [NSString stringWithFormat:@"%@ %@",
                               Glyph(s[@"effective"]), DisplayName(s)];
            NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:label
                action:@selector(clearOne:) keyEquivalent:@""];
            mi.target = self;
            mi.representedObject = s[@"path"];
            [sub addItem:mi];

            NSMenuItem *rmi = [[NSMenuItem alloc] initWithTitle:[label stringByAppendingString:@"…"]
                action:@selector(renameOne:) keyEquivalent:@""];
            rmi.target = self;
            rmi.representedObject = s;
            [rsub addItem:rmi];
        }
        ren.submenu = rsub;
        [menu addItem:ren];
        one.submenu = sub;
        [menu addItem:one];
    }

    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *hud = [[NSMenuItem alloc] initWithTitle:TLStr(@"Desktop panel")
                                                 action:@selector(toggleHUD) keyEquivalent:@""];
    hud.target = self;
    hud.state = self.hud.visible ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:hud];
    NSMenuItem *auto_ = [[NSMenuItem alloc] initWithTitle:TLStr(@"　Auto-hide when idle")
                                                   action:@selector(toggleHUDAutoHide) keyEquivalent:@""];
    auto_.target = self;
    auto_.state = self.hud.hideWhenEmpty ? NSControlStateValueOn : NSControlStateValueOff;
    auto_.enabled = self.hud.visible;
    [menu addItem:auto_];
    NSMenuItem *pad = [[NSMenuItem alloc] initWithTitle:TLStr(@"Number pad opens sessions (Num switches)")
                                                 action:@selector(togglePad) keyEquivalent:@""];
    pad.target = self;
    pad.state = self.pad.enabled ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:pad];
    if (self.ring.connected) {
        NSMenuItem *which = [[NSMenuItem alloc] initWithTitle:
            [NSString stringWithFormat:TLStr(@"Keyboard: %@"), self.ring.keyboardName]
            action:NULL keyEquivalent:@""];
        which.enabled = NO;
        [menu addItem:which];
    }
    if (self.ring.connected && self.ring.hasRing) {
        NSMenuItem *ring = [[NSMenuItem alloc] initWithTitle:TLStr(@"Keyboard light ring")
                                                      action:@selector(toggleRing) keyEquivalent:@""];
        ring.target = self;
        ring.state = self.ring.enabled ? NSControlStateValueOn : NSControlStateValueOff;
        [menu addItem:ring];
        if (self.ring.hasKnob) {
        NSMenuItem *knob = [[NSMenuItem alloc] initWithTitle:TLStr(@"　Knob switches lights")
                                                      action:@selector(toggleKnob) keyEquivalent:@""];
        knob.target = self;
        knob.state = self.ring.knobEnabled ? NSControlStateValueOn : NSControlStateValueOff;
        knob.enabled = self.ring.enabled;
        [menu addItem:knob];
        NSMenuItem *pages = [menu addItemWithTitle:TLStr(@"　Knob scrolls in small steps")
                                            action:@selector(togglePages) keyEquivalent:@""];
        pages.target = self;
        pages.state = self.ring.pageEnabled ? NSControlStateValueOn : NSControlStateValueOff;
        }
    }

    if (self.deck.connected) {
        [menu addItemWithTitle:[NSString stringWithFormat:TLStr(@"Keyboard: %@"), self.deck.keyboardName]
                        action:NULL keyEquivalent:@""].enabled = NO;
        NSMenuItem *deck = [menu addItemWithTitle:TLStr(@"Agent keys show and open sessions")
                                           action:@selector(toggleDeck) keyEquivalent:@""];
        deck.target = self;
        deck.state = self.deck.enabled ? NSControlStateValueOn : NSControlStateValueOff;
        if (self.deck.silent)
            [menu addItemWithTitle:TLStr(@"　Not answering; try replugging it") action:NULL
                     keyEquivalent:@""].enabled = NO;
        else if (self.deck.enabled && !self.deck.live)
            [menu addItemWithTitle:TLStr(@"　Another program is holding it") action:NULL
                     keyEquivalent:@""].enabled = NO;
        if (self.deck.enabled) {
            NSMenuItem *whole = [menu addItemWithTitle:TLStr(@"　Big light shows the overall state")
                                                action:@selector(toggleWhole) keyEquivalent:@""];
            whole.target = self;
            whole.state = self.deck.showsWhole ? NSControlStateValueOn : NSControlStateValueOff;
        }
    }
    // The button works wirelessly too, when the keyboard itself cannot be seen.
    if (self.deck.enabled) [menu addItem:[self buttonItem]];

    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *clear = [[NSMenuItem alloc] initWithTitle:TLStr(@"Dismiss every light")
                                                   action:@selector(clearAll) keyEquivalent:@""];
    clear.target = self;
    [menu addItem:clear];
    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:TLStr(@"Quit TrafficLight")
                                                  action:@selector(quit) keyEquivalent:@"q"];
    quit.target = self;
    [menu addItem:quit];
}

- (NSMenuItem *)buttonItem {
    NSString *app = self.pad.buttonApp, *sessions = TLStr(@"Next session that wants you");
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:
        [NSString stringWithFormat:TLStr(@"Button A opens: %@"), app ? AppName(app) : sessions]
        action:NULL keyEquivalent:@""];
    NSMenu *sub = item.submenu = [[NSMenu alloc] init];
    NSMenuItem *next = [sub addItemWithTitle:sessions action:@selector(buttonOpensSessions) keyEquivalent:@""];
    next.target = self;
    next.state = app ? NSControlStateValueOff : NSControlStateValueOn;
    if (app) [sub addItemWithTitle:AppName(app) action:NULL keyEquivalent:@""].state = NSControlStateValueOn;
    [sub addItem:NSMenuItem.separatorItem];
    [sub addItemWithTitle:TLStr(@"Choose an app…") action:@selector(chooseButtonApp) keyEquivalent:@""].target = self;
    return item;
}

- (void)buttonOpensSessions { self.pad.buttonApp = nil; }

- (void)chooseButtonApp {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.message = TLStr(@"Which app should button A open?");
    panel.directoryURL = [NSURL fileURLWithPath:@"/Applications"];
    panel.allowedContentTypes = @[UTTypeApplicationBundle];
    [NSApp activateIgnoringOtherApps:YES];   // as in PromptRename
    if ([panel runModal] != NSModalResponseOK) return;
    NSString *bundle = [NSBundle bundleWithURL:panel.URL].bundleIdentifier;
    if (bundle) self.pad.buttonApp = bundle; else NSBeep();
}

- (void)reveal:(NSMenuItem *)sender {
    NSString *path = sender.representedObject;
    if (path.length) [NSWorkspace.sharedWorkspace selectFile:nil inFileViewerRootedAtPath:path];
}

- (void)toggleHUD {
    self.hud.visible = !self.hud.visible;
    [self tick];
}

- (void)toggleHUDAutoHide {
    self.hud.hideWhenEmpty = !self.hud.hideWhenEmpty;
    [self tick];
}

- (void)toggleRing {
    self.ring.enabled = !self.ring.enabled;
    [self tick];
}

- (void)togglePad { self.pad.enabled = !self.pad.enabled; }   // onModeChange redraws

- (void)toggleDeck {
    self.deck.enabled = !self.deck.enabled;
    self.pad.buttons = self.deck.enabled;
    [self tick];
}

- (void)toggleWhole {
    self.deck.showsWhole = !self.deck.showsWhole;
    [self tick];
}

- (void)togglePages {
    self.ring.pageEnabled = !self.ring.pageEnabled;
    [self tick];
}

- (void)toggleKnob {
    self.ring.knobEnabled = !self.ring.knobEnabled;
    [self tick];
}

// Dismiss one light. A live session lights up again on its next hook, so this
// clears the ones that have nothing more to say, not the ones still working.
- (void)clearOne:(NSMenuItem *)sender {
    NSString *path = sender.representedObject;
    if (path.length) [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
    [self tick];
}

- (void)renameOne:(NSMenuItem *)sender {
    NSDictionary *s = sender.representedObject;
    PromptRename(s[@"path"], DefaultName(s), s[@"name"]);
    [self tick];
}

- (void)clearAll {
    for (NSDictionary *s in self.sessions)
        [NSFileManager.defaultManager removeItemAtPath:s[@"path"] error:NULL];
    [self tick];
}

- (void)quit { [NSApp terminate:nil]; }

- (void)willQuit { [self.ring handBack]; [self.deck handBack]; }

@end

int main(int argc, const char *argv[]) { @autoreleasepool {
    [NSFileManager.defaultManager createDirectoryAtPath:StateDir()
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    NSApplication *app = NSApplication.sharedApplication;
    [app setActivationPolicy:NSApplicationActivationPolicyAccessory];  // menu bar only, no Dock icon
    Controller *c = [[Controller alloc] init];
    (void)c;
    // launchd and the installer stop us with SIGTERM, which would otherwise skip
    // the clean exit and leave the keyboard wearing our colour.
    signal(SIGTERM, SIG_IGN);
    dispatch_source_t term = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0,
                                                    dispatch_get_main_queue());
    dispatch_source_set_event_handler(term, ^{ [NSApp terminate:nil]; });
    dispatch_resume(term);
    [app run];
    return 0;
}}
