// What the agent-key protocol does not reach on a MelGeek MADE90: its big light, the
// lights under 7, 8 and 9, the backlight and how bright all of it is. They are set the
// way MelGeek's configurator, Hive, sets them, over an interface of its own.

#import <Foundation/Foundation.h>
#import <IOKit/hid/IOHIDLib.h>

@interface Hive : NSObject
- (void)attach:(IOHIDDeviceRef)device;
- (void)detach:(IOHIDDeviceRef)device;   // any device; others are ignored
/// A state for each of 7, 8 and 9 and one for the big light, nil if it should show none,
/// and whether that flashes. Cheap to call often, and meant to be: only changes are sent,
/// and a light someone else changed meanwhile is set again.
- (void)showKeys:(NSArray<NSString *> *)keys whole:(NSString *)state flash:(BOOL)flash;
/// Put back the lights there were before, now or, if the keyboard cannot be told, the
/// next time this is called with it plugged in. Waits a moment for the keyboard.
- (void)handBack;
/// The keyboard's own knob for the big light turns all lights while they are ours. This
/// is for those that are not set here: called on the main thread, from 0 to 1.
@property (copy) void (^onLevel)(double level);
@end

/// How bright, in percent: every light now, every light when we came, and the big
/// light when we came. The backlight is the measure; the big light needs far less and
/// keeps its share. From 100 to 200 only the big light goes on, to all it has.
typedef struct { int level, was, big; } HiveLight;
/// What to set the big light to, while it is ours or for when it is not any more.
extern int HiveBig(HiveLight l, BOOL back);
/// How bright the keys that show sessions are, from 0 to 1. They have something to say,
/// so they are at full over a dim backlight already, and only go down with the last of it.
extern double HiveKeys(HiveLight l);
/// The knob was turned: the big light is at `is`, and we had set it to `set`.
extern HiveLight HiveTurn(HiveLight l, int set, int is);

/// A press of that knob goes on to the next look of a heart on the keys, from 1, and after
/// the last to 0, off, which makes it grow outwards and be gone.
enum { kHeartLooks = 3 };
/// The heart so many seconds after that, as the payload that sets one colour over some of the
/// keys; nil when it is gone. Only on its way out does it depend on the time.
extern NSData *HiveHeart(NSInteger look, NSTimeInterval since, HiveLight light);
/// Whether one of these states matters more than the heart, which cannot be on together
/// with them: a session at work, waiting or failed, or the key the other knob is on.
extern BOOL HiveKeysFirst(NSArray<NSString *> *keys);
/// Whether the keyboard says that the knob was pressed. It says the same when the knob is
/// turned, but a press also moves the big light on from the effect it last had.
extern BOOL HivePressed(NSData *report, uint8_t effect);

/// The protocol, without a keyboard. Exposed for the test.
/// Everything we set, in the order to send it, each {command, payload}. The payload is
/// null where it makes no difference: for the flash when there is none, for the keys
/// when all are dark, and for the last one, the backlight there was before.
extern NSArray<NSArray *> *HiveSettings(NSString *whole, BOOL flash, NSArray<NSString *> *keys, HiveLight light);
extern NSData *HiveReport(uint16_t command, NSData *payload);
/// The payload of an answer to `command`; nil if it is not one or is damaged.
extern NSData *HiveAnswer(uint16_t command, NSData *report);
/// What sets it to what `answer` says it is: the i-th of the settings above.
extern NSData *HivePutBack(NSUInteger i, NSData *answer);
/// The same for a backlight effect, whose answers do not say which one they are about.
extern NSData *HiveBacklight(uint8_t effect, NSData *answer);
