// Which Codex conversations wait for an approval. No hook says so, but the app shows it.

#import <AppKit/AppKit.h>

/// The ids of those of `sessions` that do, or "*" for one that fits none of them.
/// Slow; not for the main thread. Empty without the permission below.
extern NSSet *CodexApprovals(NSArray *sessions);
/// Whether macOS lets us read other apps' windows. Asks for it once if told to.
extern BOOL Accessibility(BOOL prompt);

/// Exposed for the test, and for src/pad.m where there is one.
extern BOOL ApprovalButtons(NSSet *buttons);
extern NSString *ApprovalMatch(NSArray *fields, NSArray *sessions);
extern BOOL IsTranscript(NSArray *classes, NSString *label, NSString *role);
extern id AXRead(AXUIElementRef e, CFStringRef key);
