// The number pad as a control surface: Num turns it from digits into keys that
// open sessions and apps, and back.

#import <AppKit/AppKit.h>

@interface Pad : NSObject
@property (nonatomic) BOOL enabled;            // persisted; does Num switch modes at all?
@property (nonatomic, readonly) BOOL active;   // are the keys ours right now?
@property (nonatomic, copy) void (^onModeChange)(void);
/// "0"-"9", "/", "*", "-", "+", "." or "enter"; and "next" or "panel" from `buttons`.
@property (nonatomic, copy) void (^onKey)(NSString *key);
/// Two more keys, whether the pad is active or not: F18 and F20, which is what the
/// buttons beside a MADE90's knobs send once they are set to.
@property (nonatomic) BOOL buttons;
@end

/// Which number each session answers to. A session keeps its number for as long
/// as it has a light; a new one takes the lowest free. Nine keys, so the tenth
/// waits for one to come free. Exposed for the test.
extern NSDictionary<NSString *, NSNumber *> *AssignSlots(NSDictionary<NSString *, NSNumber *> *old,
                                                         NSArray<NSDictionary *> *sessions);
/// The link that puts one session on screen, nil when its app has none. A Claude
/// session is known to the desktop app by an id of its own.
extern NSURL *SessionLink(NSDictionary *session, NSString *desktopID);

extern BOOL ApprovalButtons(NSSet *buttons);
extern NSSet *CodexApprovals(NSArray *sessions);
extern NSString *ApprovalMatch(NSArray *fields, NSArray *sessions);
extern BOOL PagingAccess(BOOL prompt);
extern void OpenSession(NSDictionary *session, BOOL paging);
extern void OpenApp(NSString *agent);
/// "claude", "codex" or "cursor" for the app with this bundle id, else nil.
extern NSString *AgentOfApp(NSString *bundle);
/// A new conversation in that agent's app. Cursor only comes to the front: it has no
/// link for one.
extern void NewSession(NSString *agent);
