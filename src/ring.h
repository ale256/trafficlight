// A keyboard's own lights, borrowed: the ring around its knob as one more light,
// the most urgent session's colour where your hands already are, and the lights
// under the keys for the number pad. Which keyboards: src/keyboards.m.

#import <Foundation/Foundation.h>
#import "keyboards.h"

@interface Ring : NSObject
@property (nonatomic, readonly) BOOL connected;  // is a keyboard from src/keyboards.m plugged in?
/// Which one, and what it has. Read from the keyboard itself, nothing to set.
@property (nonatomic, readonly) NSString *keyboardName;
@property (nonatomic, readonly) BOOL hasRing, hasKnob, hasCarousel;
@property (nonatomic) BOOL enabled;              // persisted; off until asked for
@property (nonatomic) BOOL knobEnabled;          // persisted; the knob picks lights, not volume
/// Persisted. While the number pad is a control surface, its digits blink one
/// after another, from an animation stored in the keyboard, and the ring shows
/// each one's session as it does. Turning it on writes that animation once.
@property (nonatomic) BOOL carouselEnabled;
/// Is the stored animation playing right now, so the ring should keep time?
@property (nonatomic, readonly) BOOL carouselPlaying;
/// One click of the knob: +1 clockwise, -1 the other way.
@property (nonatomic, copy) void (^onTurn)(NSInteger step);
/// A state name, RingIdle for nothing to report, RingDark for the off half of a
/// blink, or nil to give the ring back the lighting it had before.
- (void)show:(NSString *)state;
/// The lights under the keys: cyan while the number pad is a control surface,
/// your own otherwise. Independent of `enabled`.
- (void)showPadMode:(BOOL)on;
/// Start the animation again from the first digit, so the ring and the keys
/// cannot drift apart. Call it at the top of every round.
- (void)restartCarousel;
/// Give everything back and wait until the keyboard has been told. For quitting.
- (void)handBack;
@end

extern NSString *const RingDark;
extern NSString *const RingIdle;   // white: on, with nothing to say

/// One digit's turn in the carousel: four frames of 250 ms, the last one dark.
extern const NSTimeInterval kCarouselBeat;
/// The packets that store the carousel animation in the keyboard. Exposed for the test.
extern NSArray<NSData *> *CarouselAnimation(const Keyboard *keyboard);

/// The reports that light the ring for a state, and the ones that put back what
/// was there: {brightness, effect, speed, hue, saturation}. Exposed for the test.
extern NSArray<NSData *> *RingReports(uint8_t channel, NSString *state);
extern NSArray<NSData *> *RingRestoreReports(uint8_t channel, NSArray<NSNumber *> *saved);
/// The same for the lights under the keys, whose brightness stays yours.
extern NSArray<NSData *> *BacklightReports(uint8_t channel, NSArray<NSNumber *> *saved);
extern NSArray<NSData *> *BacklightRestoreReports(uint8_t channel, NSArray<NSNumber *> *saved);
/// What to put back later, given what the keyboard says now and what we last put
/// back. The keyboard rounds brightness down each time it is set, so trusting
/// the reading would dim it a little on every round trip.
extern NSArray<NSNumber *> *SettleSaved(NSArray<NSNumber *> *now, NSArray<NSNumber *> *gave);
/// The reports that swap volume for our keys, or back, given what the knob sends
/// now: two keycodes a layer, anticlockwise first. Anything else is left alone.
extern NSArray<NSData *> *KnobReports(NSArray<NSNumber *> *keys, BOOL ours);
