// Global hot keys on the pad's own key codes. Nothing is written to a keyboard,
// and the hotkeys need no Accessibility permission: in number mode only Num is
// taken, and the moment this process is gone the pad is a number pad again.

#import "pad.h"
#import "approval.h"
#import <Carbon/Carbon.h>

static NSString *const kPadKey = @"padEnabled";
static NSString *const kButtonAppKey = @"buttonApp";
enum { kPadSignature = 'TLpd' };

// Entry 0 is the switch; the rest are only ours while the mode is on, except for the
// last two, which have a switch of their own.
static const struct { UInt32 code; const char *name; } kKeys[] = {
    { kVK_ANSI_KeypadClear, "num" },
    { kVK_ANSI_Keypad0, "0" }, { kVK_ANSI_Keypad1, "1" }, { kVK_ANSI_Keypad2, "2" },
    { kVK_ANSI_Keypad3, "3" }, { kVK_ANSI_Keypad4, "4" }, { kVK_ANSI_Keypad5, "5" },
    { kVK_ANSI_Keypad6, "6" }, { kVK_ANSI_Keypad7, "7" }, { kVK_ANSI_Keypad8, "8" },
    { kVK_ANSI_Keypad9, "9" },
    { kVK_ANSI_KeypadDivide, "/" }, { kVK_ANSI_KeypadMultiply, "*" },
    { kVK_ANSI_KeypadMinus, "-" },  { kVK_ANSI_KeypadPlus, "+" },
    { kVK_ANSI_KeypadEnter, "enter" }, { kVK_ANSI_KeypadDecimal, "." },
    { kVK_F18, "next" }, { kVK_F20, "panel" },
};
enum { kKeyCount = sizeof kKeys / sizeof kKeys[0], kButtons = kKeyCount - 2 };

@implementation Pad {
    EventHotKeyRef _refs[kKeyCount];
    BOOL _decimalDown;
}

static OSStatus Pressed(EventHandlerCallRef next, EventRef event, void *ctx) {
    EventHotKeyID which;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL,
                          sizeof which, NULL, &which) != noErr ||
        which.signature != kPadSignature || which.id >= kKeyCount) return eventNotHandledErr;
    Pad *pad = (__bridge Pad *)ctx;
    BOOL down = GetEventKind(event) == kEventHotKeyPressed;
    // A held key must never count as two taps.
    if (kKeys[which.id].code == kVK_ANSI_KeypadDecimal) {
        if (down && pad->_decimalDown) return noErr;
        pad->_decimalDown = down;
    }
    if (down) [pad press:which.id];
    return noErr;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    EventTypeSpec keys[] = {{ kEventClassKeyboard, kEventHotKeyPressed },
                            { kEventClassKeyboard, kEventHotKeyReleased }};
    InstallApplicationEventHandler(Pressed, 2, keys, (__bridge void *)self, NULL);
    [self take];
    return self;
}

- (BOOL)enabled { return [NSUserDefaults.standardUserDefaults boolForKey:kPadKey]; }

- (void)setEnabled:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:kPadKey];
    if (!on) _active = NO;
    [self take];
    if (self.onModeChange) self.onModeChange();
}

- (void)setButtons:(BOOL)on {
    if (on == _buttons) return;
    _buttons = on;
    [self take];
}

- (NSString *)buttonApp {
    NSString *app = [NSUserDefaults.standardUserDefaults stringForKey:kButtonAppKey];
    return app.length ? app : nil;
}

- (void)setButtonApp:(NSString *)bundle {
    [NSUserDefaults.standardUserDefaults setObject:bundle forKey:kButtonAppKey];
}

- (void)press:(UInt32)i {
    if (i == 0) {
        _active = !_active;
        [self take];
        if (self.onModeChange) self.onModeChange();
    } else if (self.onKey) {
        self.onKey(@(kKeys[i].name));
    }
}

- (void)take {
    if (!_active) _decimalDown = NO;
    for (UInt32 i = 0; i < kKeyCount; i++) {
        BOOL want = i >= kButtons ? _buttons : self.enabled && (i == 0 || _active);
        if (want && !_refs[i]) {
            EventHotKeyID which = { kPadSignature, i };
            RegisterEventHotKey(kKeys[i].code, 0, which, GetApplicationEventTarget(), 0, &_refs[i]);
        } else if (!want && _refs[i]) {
            UnregisterEventHotKey(_refs[i]);
            _refs[i] = NULL;
        }
    }
}

@end

NSDictionary<NSString *, NSNumber *> *AssignSlots(NSDictionary<NSString *, NSNumber *> *old,
                                                  NSArray<NSDictionary *> *sessions) {
    NSMutableDictionary *slots = [NSMutableDictionary dictionary];
    NSMutableIndexSet *open = [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(1, 9)];
    for (NSDictionary *s in sessions) {
        NSNumber *had = old[s[@"id"]];
        if (![had isKindOfClass:NSNumber.class] || ![open containsIndex:had.unsignedIntegerValue]) continue;
        slots[s[@"id"]] = had;
        [open removeIndex:had.unsignedIntegerValue];
    }
    for (NSDictionary *s in sessions) {
        if (!open.count) break;
        if (slots[s[@"id"]]) continue;
        slots[s[@"id"]] = @(open.firstIndex);
        [open removeIndex:open.firstIndex];
    }
    return slots;
}

#pragma mark - opening things

static NSArray<NSString *> *BundleIDs(NSString *agent) {
    return @{ @"claude": @[@"com.anthropic.claudefordesktop"],
              @"codex":  @[@"com.openai.codex", @"com.openai.chat"],   // ChatGPT, new and old
              @"cursor": @[@"com.todesktop.230313mzl4w4u92"] }[agent ?: @""];
}

NSString *AgentOfApp(NSString *bundle) {
    for (NSString *agent in @[@"claude", @"codex", @"cursor"])
        if (bundle && [BundleIDs(agent) containsObject:bundle]) return agent;
    return nil;
}

NSURL *SessionLink(NSDictionary *s, NSString *desktopID) {
    NSString *agent = s[@"agent"], *session = s[@"session"];
    if ([agent isEqualToString:@"claude"] && desktopID.length) {
        NSURLComponents *c = [NSURLComponents componentsWithString:@"claude://code/continue"];
        c.queryItems = @[[NSURLQueryItem queryItemWithName:@"session" value:desktopID]];
        return c.URL;
    }
    if ([agent isEqualToString:@"codex"] && [[NSUUID alloc] initWithUUIDString:session ?: @""])
        return [NSURL URLWithString:[@"codex://threads/" stringByAppendingString:session]];
    return nil;
}

// The desktop app keeps one file per session, and the id its links want is not
// the one hooks report. There are hundreds and they are big, so newest first,
// and only a file that mentions the session is worth parsing.
static NSString *DesktopID(NSString *session) {
    if (!session.length) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *root = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:
                   @"Library/Application Support/Claude/claude-code-sessions"]];
    NSMutableArray<NSURL *> *files = [NSMutableArray array];
    for (NSURL *u in [fm enumeratorAtURL:root includingPropertiesForKeys:@[NSURLContentModificationDateKey]
                                 options:NSDirectoryEnumerationSkipsHiddenFiles errorHandler:nil])
        if ([u.lastPathComponent hasPrefix:@"local_"] && [u.pathExtension isEqualToString:@"json"])
            [files addObject:u];
    NSDate *(^changed)(NSURL *) = ^(NSURL *u) {
        NSDate *d = nil;
        [u getResourceValue:&d forKey:NSURLContentModificationDateKey error:NULL];
        return d ?: NSDate.distantPast;
    };
    [files sortUsingComparator:^(NSURL *a, NSURL *b) { return [changed(b) compare:changed(a)]; }];

    NSData *needle = [session dataUsingEncoding:NSUTF8StringEncoding];
    for (NSURL *u in files) {
        NSData *data = [NSData dataWithContentsOfURL:u];
        if (!data || [data rangeOfData:needle options:0 range:NSMakeRange(0, data.length)].location == NSNotFound)
            continue;
        NSDictionary *d = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![d isKindOfClass:NSDictionary.class] || ![d[@"sessionId"] isKindOfClass:NSString.class]) continue;
        NSArray *prior = d[@"priorCliSessionIds"];
        if ([d[@"cliSessionId"] isEqual:session] ||
            ([prior isKindOfClass:NSArray.class] && [prior containsObject:session])) return d[@"sessionId"];
    }
    return nil;
}

void OpenApp(NSString *agent) { OpenBundle(BundleIDs(agent)); }

void OpenBundle(NSArray<NSString *> *bundles) {
    NSWorkspace *ws = NSWorkspace.sharedWorkspace;
    for (NSString *bundle in bundles) {
        NSURL *app = [ws URLForApplicationWithBundleIdentifier:bundle];
        if (!app) continue;
        [ws openApplicationAtURL:app configuration:NSWorkspaceOpenConfiguration.configuration
               completionHandler:nil];
        return;
    }
    NSBeep();
}

NSString *AppName(NSString *bundle) {
    NSURL *app = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:bundle];
    if (!app) return bundle;
    NSString *name = [NSFileManager.defaultManager displayNameAtPath:app.path];
    return [name hasSuffix:@".app"] ? name.stringByDeletingPathExtension : name;
}

// Electron puts the composer inside the conversation scroll host. Focus the
// host itself so native arrow keys scroll without clicking message contents.
static BOOL FocusTranscript(NSRunningApplication *app) {
    AXUIElementRef ax = AXUIElementCreateApplication(app.processIdentifier);
    AXUIElementSetMessagingTimeout(ax, 0.15);
    id focus = AXRead(ax, kAXFocusedUIElementAttribute);
    id window = AXRead(ax, kAXFocusedWindowAttribute);
    CGPoint origin;
    CGSize size;
    id pos = AXRead((__bridge AXUIElementRef)window, kAXPositionAttribute);
    id dim = AXRead((__bridge AXUIElementRef)window, kAXSizeAttribute);
    BOOL bounds = pos && dim && AXValueGetValue((__bridge AXValueRef)pos,kAXValueCGPointType,&origin)
                  && AXValueGetValue((__bridge AXValueRef)dim,kAXValueCGSizeType,&size);
    BOOL ok = NO;
    // Hit testing only identifies elements. It never moves the pointer or clicks.
    for (int i = 0; i < 4 && !ok; i++) {
        id node = focus;
        if (i) {
            if (!bounds) break;
            AXUIElementRef hit = NULL;
            AXUIElementCopyElementAtPosition(ax, origin.x + size.width * (i == 1 ? .50 : i == 2 ? .36 : .65),
                                             origin.y + size.height * .45, &hit);
            node = CFBridgingRelease(hit);
        }
        for (int depth = 0; node && depth < 26; depth++) {
            AXUIElementRef e = (__bridge AXUIElementRef)node;
            NSString *role = AXRead(e,kAXRoleAttribute);
            if ([role isEqual:@"AXWindow"] || [role isEqual:@"AXWebArea"]) break;
            if (IsTranscript(AXRead(e,CFSTR("AXDOMClassList")), AXRead(e,kAXDescriptionAttribute),role)) {
                if (!app.active) break;
                ok = AXUIElementSetAttributeValue(e,kAXFocusedAttribute,kCFBooleanTrue) == kAXErrorSuccess
                     && [AXRead(e,kAXFocusedAttribute) boolValue];
                if (ok) break;
            }
            node = AXRead(e,kAXParentAttribute);
        }
    }
    CFRelease(ax);
    return ok;
}

static void PreparePaging(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (!Accessibility(YES)) {
        [d setObject:@"permission" forKey:@"pagingFocus"];
        return;
    }
    [d setObject:@"waiting" forKey:@"pagingFocus"];
    NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        for (int i = 0; i < 6; i++) {
            [NSThread sleepForTimeInterval:0.16];
            NSTimeInterval elapsed = NSProcessInfo.processInfo.systemUptime - start;
            if (elapsed > 1.5 || CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState,kCGEventLeftMouseDown) < elapsed ||
                CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState,kCGEventKeyDown) < elapsed) return;
            NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
            if (![BundleIDs(@"codex") containsObject:app.bundleIdentifier ?: @""]) continue;
            if (FocusTranscript(app)) { [d setObject:@"focused" forKey:@"pagingFocus"]; return; }
        }
        [d setObject:@"unavailable" forKey:@"pagingFocus"];
    });
}

// Cursor has no link to one conversation, so its app is as close as we get. A
// Claude session the desktop app does not know lives in some terminal, and there
// is no telling which: a beep beats opening the wrong thing.
void OpenSession(NSDictionary *s, BOOL paging) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL claude = [s[@"agent"] isEqual:@"claude"];
        NSURL *link = SessionLink(s, claude ? DesktopID(s[@"session"]) : nil);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (link) {
                if ([NSWorkspace.sharedWorkspace openURL:link] && paging && [s[@"agent"] isEqual:@"codex"])
                    PreparePaging();
            }
            else if (claude) NSBeep();
            else OpenApp(s[@"agent"]);
        });
    });
}

void NewSession(NSString *agent) {
    NSString *link = @{ @"claude": @"claude://code/new", @"codex": @"codex://new" }[agent ?: @""];
    if (!link) OpenApp(agent);
    else if (![NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:link]]) NSBeep();
}
