// The number pad as a control surface: Num turns it from digits into keys that
// open sessions and apps, and back.

#import <AppKit/AppKit.h>

@interface Pad : NSObject
@property (nonatomic) BOOL enabled;            // persisted; does Num switch modes at all?
@property (nonatomic, readonly) BOOL active;   // are the keys ours right now?
@property (nonatomic, copy) void (^onModeChange)(void);
/// "0"-"9", "/", "*", "-", "+", "." or "enter".
@property (nonatomic, copy) void (^onKey)(NSString *key);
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
extern void NewClaudeSession(void);
