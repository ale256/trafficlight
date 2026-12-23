// Which Codex conversations wait for an approval, read off the app's own window with
// macOS Accessibility. It only looks: nothing is pressed and no text is kept.

#import "approval.h"

BOOL Accessibility(BOOL prompt) {
    if (AXIsProcessTrusted()) return YES;
    if (prompt) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@YES});
        });
    }
    return NO;
}

id AXRead(AXUIElementRef e, CFStringRef key) {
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
