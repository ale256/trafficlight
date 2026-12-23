// Global hot keys on the pad's own key codes. Nothing is written to a keyboard,
// and the hotkeys need no Accessibility permission: in number mode only Num is
// taken, and the moment this process is gone the pad is a number pad again.

#import "pad.h"
#import <Carbon/Carbon.h>

static NSString *const kPadKey = @"padEnabled";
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

// Electron puts the composer inside the conversation scroll host. Focus the
// host itself so native arrow keys scroll without clicking message contents.
static id AXRead(AXUIElementRef e, CFStringRef key) {
    CFTypeRef value = NULL;
    if (e) AXUIElementCopyAttributeValue(e, key, &value);
    return CFBridgingRelease(value);
}

BOOL IsTranscript(NSArray *classes, NSString *label, NSString *role) {
    if ([classes isKindOfClass:NSArray.class] && [classes containsObject:@"thread-scroll-container"]) return YES;
    return ( [role isEqual:@"AXGroup"] || [role isEqual:@"AXScrollArea"] ) &&
        [@[@"Conversation", @"对话", @"会话", @"交谈", @"對話", @"聊天"] containsObject:label ?: @""];
}

// Desktop MCP prompts (including browser permissions) do not appear as a
// separate turn in SQLite. Read the status badge, never press an AX control.
static BOOL ApprovalLabel(NSString *text) {
    static NSArray *labels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        labels = @[@"Needs approval", @"Awaiting approval", @"Waiting for approval",
                   @"Approval required", @"Needs input", @"Waiting for input", @"Needs your input",
                   @"需要批准", @"等待批准", @"待批准", @"等待审批", @"需要审批", @"待审批",
                   @"需要授权", @"等待授权", @"需要确认", @"等待确认", @"等待你的批准",
                   @"需要你的批准", @"需要你的输入", @"需要输入", @"等待输入", @"等待核准", @"需要核准"];
    });
    return [labels containsObject:text ?: @""];
}

// A row may expose the title and badge as one accessible name or as siblings.
// Never guess between duplicate titles or assign a window-wide badge to all rows.
NSString *ApprovalMatch(NSArray<NSString *> *fields, NSArray<NSDictionary *> *sessions) {
    BOOL badge = NO;
    NSMutableSet *hits = [NSMutableSet set];
    for (NSString *field in fields) {
        if (ApprovalLabel(field)) badge = YES;
        for (NSDictionary *s in sessions) {
            NSString *name = s[@"title"];
            if (!name.length) continue;
            if ([field isEqual:name]) [hits addObject:s[@"id"]];
            else if ([field hasPrefix:name] || [field hasSuffix:name]) {
                NSString *rest = [field hasPrefix:name] ? [field substringFromIndex:name.length] :
                    [field substringToIndex:field.length - name.length];
                if (ApprovalLabel([rest stringByTrimmingCharactersInSet:
                    [NSCharacterSet characterSetWithCharactersInString:@" ,，·:：—-\n"]])) {
                    badge = YES;
                    [hits addObject:s[@"id"]];
                }
            }
        }
    }
    return badge && hits.count == 1 ? hits.anyObject : nil;
}

BOOL ApprovalButtons(NSSet *buttons) {
    NSArray *allow = @[@"Allow once", @"Allow this conversation", @"Allow for this chat",
                       @"允许一次", @"仅允许一次", @"允许本次对话", @"允许此对话", @"仅本次允许",
                       @"在此聊天中允许", @"为本次聊天允许", @"允许此次对话", @"本次允许"];
    NSArray *other = @[@"Deny", @"Always allow", @"Allow all relevant sites", @"Decline",
                       @"拒绝", @"不允许", @"始终允许", @"总是允许", @"允许所有相关网站"];
    return [buttons intersectsSet:[NSSet setWithArray:allow]] &&
           [buttons intersectsSet:[NSSet setWithArray:other]];
}

static void ScanRow(AXUIElementRef node, NSArray *sessions, NSMutableSet *found,
                    NSMutableArray *fields, NSMutableSet *buttons, int depth, int *budget, double deadline) {
    if (depth > 32 || --*budget < 0 || NSProcessInfo.processInfo.systemUptime > deadline) return;
    NSArray *attrs = @[@"AXRole", @"AXTitle", @"AXDescription", @"AXHelp", @"AXDOMClassList",
                       @"AXChildren", @"AXURL", @"AXRoleDescription"];
    CFArrayRef result = NULL;
    if (AXUIElementCopyMultipleAttributeValues(node, (__bridge CFArrayRef)attrs, 0, &result)
        != kAXErrorSuccess || !result) return;
    NSArray *v = CFBridgingRelease(result);
    if (v.count != attrs.count) return;
    NSString *role = v[0];
    if ([role isEqual:@"AXTextArea"] || [role isEqual:@"AXTextField"] ||
        [role isEqual:@"AXSecureTextField"] || IsTranscript(v[4],v[2],role)) return;
    if ([role isEqual:@"AXButton"]) {
        for (id label in @[v[1],v[2]]) if ([label isKindOfClass:NSString.class]) [buttons addObject:label];
    }
    NSUInteger start = fields.count;
    for (id value in @[v[1],v[2],v[3],v[7]]) {
        if ([value isKindOfClass:NSString.class] && [value length] && [value length] < 300)
            [fields addObject:value];
    }
    if ([role isEqual:@"AXStaticText"] && fields.count == start) {
        id text = AXRead(node,kAXValueAttribute);
        if ([text isKindOfClass:NSString.class] && [text length] < 300) [fields addObject:text];
    }
    if ([v[6] isKindOfClass:NSURL.class]) {
        NSURL *url = v[6];
        for (NSDictionary *s in sessions)
            if ([url.lastPathComponent isEqual:s[@"session"]] && [s[@"title"] length])
                [fields addObject:s[@"title"]];
    }
    NSArray *children = [v[5] isKindOfClass:NSArray.class] ? v[5] : @[];
    for (id child in children) {
        if (*budget <= 0 || NSProcessInfo.processInfo.systemUptime > deadline) break;
        ScanRow((__bridge AXUIElementRef)child,sessions,found,fields,buttons,depth+1,budget,deadline);
    }
    NSUInteger count = fields.count - start;
    if (!count || count > 12 || [role isEqual:@"AXWindow"] || [role isEqual:@"AXWebArea"]) return;
    NSString *hit = ApprovalMatch([fields subarrayWithRange:NSMakeRange(start,count)],sessions);
    if (hit) [found addObject:hit];
}

NSSet *CodexApprovals(NSArray *sessions) {
    NSMutableSet *found = [NSMutableSet set];
    if (!sessions.count || !AXIsProcessTrusted()) return found;
    for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.openai.codex"]) {
        AXUIElementRef ax = AXUIElementCreateApplication(app.processIdentifier);
        AXUIElementSetMessagingTimeout(ax, 0.15);
        NSArray *windows = AXRead(ax,kAXWindowsAttribute);
        for (id window in windows) {
            int budget = 750;
            NSMutableSet *buttons = [NSMutableSet set];
            AXUIElementRef win = (__bridge AXUIElementRef)window;
            // A permission card can also be embedded in the chat itself.
            // Ask only for buttons there, without walking the message history.
            NSDictionary *criteria = @{@"AXSearchKey":@"AXButtonSearchKey",
                @"AXDirection":@"AXDirectionPrevious", @"AXResultsLimit":@32};
            CFTypeRef matches = NULL;
            AXUIElementCopyParameterizedAttributeValue(win, CFSTR("AXUIElementsForSearchPredicate"),
                                                       (__bridge CFTypeRef)criteria, &matches);
            id list = CFBridgingRelease(matches);
            if ([list isKindOfClass:NSArray.class]) {
                for (id button in list) {
                    AXUIElementRef b = (__bridge AXUIElementRef)button;
                    if (![AXRead(b,kAXRoleAttribute) isEqual:@"AXButton"]) continue;
                    NSString *name = AXRead(b,kAXTitleAttribute) ?: AXRead(b,kAXDescriptionAttribute);
                    if (name.length) [buttons addObject:name];
                }
            }
            ScanRow(win,sessions,found,[NSMutableArray array],buttons,0,&budget,
                    NSProcessInfo.processInfo.systemUptime + 0.5);
            if (ApprovalButtons(buttons)) {
                NSString *title = AXRead(win,kAXTitleAttribute);
                NSString *match = ApprovalMatch(@[title ?: @"", @"Needs approval"], sessions);
                if (match) [found addObject:match];
                else if (!found.count) [found addObject:@"*"];
            }
        }
        CFRelease(ax);
    }
    return found;
}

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

BOOL PagingAccess(BOOL prompt) {
    if (AXIsProcessTrusted()) return YES;
    if (prompt) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@YES});
        });
    }
    return NO;
}

static void PreparePaging(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (!PagingAccess(YES)) {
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
