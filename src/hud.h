// The desktop floating window: the same lights as the menu bar, parked on top
// of everything else so you can see them without looking up.

#import <AppKit/AppKit.h>

@interface HUD : NSObject
/// Who the right-click menu sends its actions to (the menu bar Controller).
@property (nonatomic, weak) id menuTarget;
@property (nonatomic) BOOL visible;        // persisted across restarts
@property (nonatomic) BOOL hideWhenEmpty;  // persisted; auto-hide when nothing is busy
/// The session the keyboard's ring is showing, by id: its row is filled with its
/// colour, so the panel says which one the ring means. nil for none.
@property (nonatomic, copy) NSString *litID;
- (void)updateWithSessions:(NSArray<NSDictionary *> *)sessions flashOn:(BOOL)flashOn;
@end

/// How a panel too small for every light divides its rows between the blocks.
/// Exposed for the test.
extern NSArray<NSNumber *> *RowQuota(NSArray<NSArray *> *groups, NSUInteger budget);

// Defined in trafficlight.m — shared with the menu.
extern NSString *Label(NSString *state);
extern NSString *HumanAge(NSTimeInterval seconds);
/// Ask for a new name for one light; an empty answer restores the default.
extern void PromptRename(NSString *path, NSString *defaultName, NSString *currentName);
