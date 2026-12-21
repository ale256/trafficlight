// Global hot keys on the pad's own key codes. Nothing is written to a keyboard,
// and nothing needs the Accessibility permission: in number mode only Num is
// taken, and the moment this process is gone the pad is a number pad again.

#import "pad.h"
#import <Carbon/Carbon.h>

static NSString *const kPadKey = @"padEnabled";
enum { kPadSignature = 'TLpd' };

// Entry 0 is the switch; the rest are only ours while the mode is on.
static const struct { UInt32 code; const char *name; } kKeys[] = {
    { kVK_ANSI_KeypadClear, "num" },
    { kVK_ANSI_Keypad0, "0" }, { kVK_ANSI_Keypad1, "1" }, { kVK_ANSI_Keypad2, "2" },
    { kVK_ANSI_Keypad3, "3" }, { kVK_ANSI_Keypad4, "4" }, { kVK_ANSI_Keypad5, "5" },
    { kVK_ANSI_Keypad6, "6" }, { kVK_ANSI_Keypad7, "7" }, { kVK_ANSI_Keypad8, "8" },
    { kVK_ANSI_Keypad9, "9" },
    { kVK_ANSI_KeypadDivide, "/" }, { kVK_ANSI_KeypadMultiply, "*" },
    { kVK_ANSI_KeypadMinus, "-" },  { kVK_ANSI_KeypadPlus, "+" },
    { kVK_ANSI_KeypadEnter, "enter" }, { kVK_ANSI_KeypadDecimal, "." },
};
enum { kKeyCount = sizeof kKeys / sizeof kKeys[0] };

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
        BOOL want = self.enabled && (i == 0 || _active);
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

void OpenApp(NSString *agent) {
    NSWorkspace *ws = NSWorkspace.sharedWorkspace;
    for (NSString *bundle in BundleIDs(agent)) {
        NSURL *app = [ws URLForApplicationWithBundleIdentifier:bundle];
        if (!app) continue;
        [ws openApplicationAtURL:app configuration:NSWorkspaceOpenConfiguration.configuration
               completionHandler:nil];
        return;
    }
    NSBeep();
}

// Cursor has no link to one conversation, so its app is as close as we get. A
// Claude session the desktop app does not know lives in some terminal, and there
// is no telling which: a beep beats opening the wrong thing.
void OpenSession(NSDictionary *s) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL claude = [s[@"agent"] isEqual:@"claude"];
        NSURL *link = SessionLink(s, claude ? DesktopID(s[@"session"]) : nil);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (link) [NSWorkspace.sharedWorkspace openURL:link];
            else if (claude) NSBeep();
            else OpenApp(s[@"agent"]);
        });
    });
}

void NewClaudeSession(void) {
    if (![NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"claude://code/new"]]) NSBeep();
}
