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
#import "hud.h"
#import "session.h"
#import "strings.h"

static const NSTimeInterval kBlinkFor    = 6;        // a fresh finish blinks this long, then holds
static const NSTimeInterval kPruneAfter  = 12 * 3600;// delete the file outright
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
    }];
    if (busy.count > fit.count)
        [dots appendFormat:@"+%lu", (unsigned long)(busy.count - fit.count)];
    if (dots.length == 0) [dots appendString:sessions.count ? @"⚪" : @"○"];
    return dots;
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
@property (nonatomic) BOOL flashOn;
@property (nonatomic) BOOL checkingApprovals;
@property (nonatomic) double nextApprovalScan;
@property (nonatomic, copy) NSDictionary *approvals;
@property (nonatomic) BOOL unidentifiedApproval;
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
    if ([NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.openai.codex"].count) Accessibility(YES);
    [self tick];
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
    self.sessions = WithApprovals(LoadSessions(), self.approvals);
    [self checkApprovals];
    NSString *title = BarTitle(self.sessions, self.flashOn);
    self.item.button.title = self.unidentifiedApproval ? [@"🔴 Codex " stringByAppendingString:title] : title;
    [self.hud updateWithSessions:self.sessions flashOn:self.flashOn];
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    self.sessions = WithApprovals(LoadSessions(), self.approvals);
    [menu removeAllItems];

    if (self.sessions.count == 0) {
        [menu addItemWithTitle:TLStr(@"No active sessions") action:NULL keyEquivalent:@""];
    }
    for (NSDictionary *s in self.sessions) {
        NSString *detail = [s[@"detail"] length] ? [@" · " stringByAppendingString:s[@"detail"]] : @"";
        NSString *title = [NSString stringWithFormat:@"%@ %@ — %@ %@  [%@]%@",
                           Glyph(s[@"effective"]), DisplayName(s),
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

@end

int main(int argc, const char *argv[]) { @autoreleasepool {
    [NSFileManager.defaultManager createDirectoryAtPath:StateDir()
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    NSApplication *app = NSApplication.sharedApplication;
    [app setActivationPolicy:NSApplicationActivationPolicyAccessory];  // menu bar only, no Dock icon
    Controller *c = [[Controller alloc] init];
    (void)c;
    [app run];
    return 0;
}}
