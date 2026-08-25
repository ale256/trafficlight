// The desktop floating window: the same lights as the menu bar, parked on top
// of everything else so you can see them without looking up.

#import <AppKit/AppKit.h>

@interface HUD : NSObject
/// Who the right-click menu sends its actions to (the menu bar Controller).
@property (nonatomic, weak) id menuTarget;
@property (nonatomic) BOOL visible;        // persisted across restarts
@property (nonatomic) BOOL hideWhenEmpty;  // persisted; auto-hide when nothing is busy
- (void)updateWithSessions:(NSArray<NSDictionary *> *)sessions flashOn:(BOOL)flashOn;
@end

// Defined in trafficlight.m — shared with the menu.
extern NSString *Label(NSString *state);
extern NSString *HumanAge(NSTimeInterval seconds);
/// The name you gave this light, falling back to its directory.
extern NSString *DisplayName(NSDictionary *session);
/// Ask for a new name for one light; an empty answer restores the default.
extern void PromptRename(NSString *path, NSString *defaultName, NSString *currentName);
