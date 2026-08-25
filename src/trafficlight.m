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
#import "hud.h"
#import "strings.h"

static const NSTimeInterval kBlinkFor    = 6;        // a fresh finish blinks this long, then holds
static const NSTimeInterval kStaleAfter  = 900;      // "running" but silent this long = dead
static const NSTimeInterval kPruneAfter  = 12 * 3600;// delete the file outright
static const NSUInteger     kMaxDots     = 8;        // beyond this, collapse into +N

static NSString *StateDir(void) {
    // TL_DIR exists so the tests can run against a scratch directory —
    // NSHomeDirectory() ignores $HOME, so there's no other way to redirect it.
    NSString *override = NSProcessInfo.processInfo.environment[@"TL_DIR"];
    if (override.length) return override;
    return [NSHomeDirectory() stringByAppendingPathComponent:@".trafficlight/sessions"];
}

// The name you give a light lives outside its state file: `tl` rewrites that
// file on every hook, so anything stored in it would be gone within the second.
// This sidecar maps state-file basename -> your name for it, and only this
// process ever writes it.
static NSString *AliasFile(void) {
    return [[StateDir() stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:@"names.json"];
}

static NSDictionary *Aliases(void) {
    NSData *d = [NSData dataWithContentsOfFile:AliasFile()];
    id obj = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
    return [obj isKindOfClass:NSDictionary.class] ? obj : @{};
}

static NSString *AliasKey(NSString *path) {
    return [path.lastPathComponent stringByDeletingPathExtension];
}

// An empty name means "back to the directory name".
static void SetAlias(NSString *key, NSString *name) {
    if (!key.length) return;
    NSMutableDictionary *m = [Aliases() mutableCopy];
    if (name.length) m[key] = name; else [m removeObjectForKey:key];
    NSData *out = [NSJSONSerialization dataWithJSONObject:m options:0 error:NULL];
    [out writeToFile:AliasFile() options:NSDataWritingAtomic error:NULL];
}

// What a row calls this session: the name you gave it, else the directory.
// Shared with the HUD.
NSString *DisplayName(NSDictionary *s) {
    NSString *name = s[@"name"];
    return name.length ? name : (s[@"project"] ?: @"?");
}

static NSString *Glyph(NSString *state) {
    if ([state isEqualToString:@"waiting"]) return @"🔴";
    if ([state isEqualToString:@"error"])   return @"🟣";
    if ([state isEqualToString:@"done"])    return @"🟡";
    if ([state isEqualToString:@"running"]) return @"🟢";
    return @"⚪";
}

// Sort order = how badly the state wants your attention.
NSInteger Rank(NSString *state) {
    if ([state isEqualToString:@"waiting"]) return 0;
    if ([state isEqualToString:@"error"])   return 1;
    if ([state isEqualToString:@"done"])    return 2;
    if ([state isEqualToString:@"running"]) return 3;
    if ([state isEqualToString:@"idle"])    return 4;
    return 5;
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

// What the light actually shows, after time-based decay of the recorded state.
// A finish does not decay: yellow stays yellow until you go back to that
// session. Only an actual Notification — a permission prompt, an idle nag —
// turns a light red, because only then is the agent genuinely blocked on you.
NSString *Effective(NSString *raw, NSTimeInterval age) {
    if ([raw isEqualToString:@"running"] && age > kStaleAfter) return @"stale";
    return raw;
}

NSString *HumanAge(NSTimeInterval s) {
    if (s < 60) return [NSString stringWithFormat:@"%ds", (int)s];
    if (s < 3600) return [NSString stringWithFormat:@"%dm", (int)(s / 60)];
    return [NSString stringWithFormat:@"%.1fh", s / 3600];
}

static NSArray<NSDictionary *> *LoadSessions(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = StateDir();
    NSMutableArray *out = [NSMutableArray array];
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSDictionary *names = Aliases();

    for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
        if (![name hasSuffix:@".json"]) continue;
        NSString *path = [dir stringByAppendingPathComponent:name];
        NSData *d = [NSData dataWithContentsOfFile:path];
        if (!d) continue;
        NSDictionary *r = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
        if (![r isKindOfClass:NSDictionary.class]) continue;

        NSTimeInterval age = now - [r[@"updated"] doubleValue];
        if (age > kPruneAfter) {
            // The session is gone for good, so its name goes with it. Dismissing
            // a light does not: that one can come back on its next hook, and it
            // should come back under the name you gave it.
            [fm removeItemAtPath:path error:NULL];
            SetAlias(AliasKey(path), nil);
            continue;
        }

        // age  = silence, drives the stale rule and pruning.
        // held = how long the light has meant what it means, which is what the
        //        row shows. Files written before `since` existed fall back.
        NSTimeInterval since = [r[@"since"] doubleValue];
        NSMutableDictionary *m = [r mutableCopy];
        m[@"path"] = path;
        m[@"age"] = @(age);
        m[@"held"] = @(since > 0 ? now - since : age);
        m[@"effective"] = Effective(r[@"state"] ?: @"idle", age);
        NSString *alias = names[AliasKey(path)];
        if ([alias isKindOfClass:NSString.class] && alias.length) m[@"name"] = alias;
        [out addObject:m];
    }

    return [out sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSInteger ra = Rank(a[@"effective"]), rb = Rank(b[@"effective"]);
        if (ra != rb) return ra < rb ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"held"] doubleValue] < [b[@"held"] doubleValue] ? NSOrderedAscending : NSOrderedDescending;
    }];
}

// The whole menu bar string, given the sessions and the blink phase. Pure, so
// title_test.m can exercise it without a window server.
NSString *BarTitle(NSArray<NSDictionary *> *sessions, BOOL flashOn) {
    // Only sessions doing something get a dot. Idle and stale ones would be a
    // meaningless row of white dots; they stay listed in the dropdown instead.
    NSMutableString *dots = [NSMutableString string];
    NSUInteger shown = 0, active = 0;
    for (NSDictionary *s in sessions) {
        NSString *st = s[@"effective"];
        if (!([st isEqualToString:@"waiting"] || [st isEqualToString:@"error"] ||
              [st isEqualToString:@"done"] || [st isEqualToString:@"running"])) continue;
        active++;
        if (shown >= kMaxDots) continue;
        // A fresh finish blinks, so it catches your eye in peripheral vision;
        // after a few seconds it settles into a steady yellow you can ignore
        // until you're ready.
        BOOL blinkOff = [st isEqualToString:@"done"] && !flashOn &&
                        [s[@"held"] doubleValue] < kBlinkFor;
        [dots appendString:blinkOff ? @"⚪" : Glyph(st)];
        shown++;
    }
    if (active > shown) [dots appendFormat:@"+%lu", (unsigned long)(active - shown)];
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

@interface Controller : NSObject <NSMenuDelegate>
@property (nonatomic, strong) NSStatusItem *item;
@property (nonatomic, strong) NSArray<NSDictionary *> *sessions;
@property (nonatomic, strong) HUD *hud;
@property (nonatomic) BOOL flashOn;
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
    [self tick];
    [NSTimer scheduledTimerWithTimeInterval:0.5 target:self
                                   selector:@selector(tick) userInfo:nil repeats:YES];
    return self;
}

// Cursor's lights don't come from hooks — a Remote-SSH window looks for them on
// the machine its backend runs on, and never finds ours — so something has to
// ask Cursor's state database how those sessions are doing. This process is
// already awake twice a second, so it does the asking. It still doesn't write:
// `tl` does, exactly as it does for a hook, so a database that hangs cannot take
// the menu bar down with it.
- (void)pollCursor {
    static NSUInteger n = 0;
    if (n++ % 6) return;   // every third second; a traffic light needs no better
    NSString *tl = [NSHomeDirectory() stringByAppendingPathComponent:@".local/bin/tl"];
    if (![NSFileManager.defaultManager isExecutableFileAtPath:tl]) return;
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:tl];
    task.arguments = @[@"cursor"];
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    [task launchAndReturnError:NULL];
}

- (void)tick {
    [self pollCursor];
    self.flashOn = !self.flashOn;
    self.sessions = LoadSessions();
    self.item.button.title = BarTitle(self.sessions, self.flashOn);
    [self.hud updateWithSessions:self.sessions flashOn:self.flashOn];
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    self.sessions = LoadSessions();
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
    PromptRename(s[@"path"], s[@"project"], s[@"name"]);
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
