// The light ring around the knob of an Angry Miao ATM 98, borrowed as one more
// light: the most urgent session's colour, where your hands already are.

#import <Foundation/Foundation.h>

@interface Ring : NSObject
@property (nonatomic, readonly) BOOL connected;  // is there a ring to light?
@property (nonatomic) BOOL enabled;              // persisted; off until asked for
@property (nonatomic) BOOL knobEnabled;          // persisted; the knob picks lights, not volume
/// One click of the knob: +1 clockwise, -1 the other way.
@property (nonatomic, copy) void (^onTurn)(NSInteger step);
/// A state name, RingDark for the off half of a blink, or nil to give the ring
/// back the lighting it had before.
- (void)show:(NSString *)state;
/// The lights under the keys: blue while the number pad is a control surface,
/// your own otherwise. Independent of `enabled`.
- (void)showPadMode:(BOOL)on;
/// Give everything back and wait until the keyboard has been told. For quitting.
- (void)handBack;
@end

extern NSString *const RingDark;

/// The reports that light the ring for a state, and the ones that put back what
/// was there: {brightness, effect, speed, hue, saturation}. Exposed for the test.
extern NSArray<NSData *> *RingReports(NSString *state);
extern NSArray<NSData *> *RingRestoreReports(NSArray<NSNumber *> *saved);
/// The same for the lights under the keys, whose brightness stays yours.
extern NSArray<NSData *> *BacklightReports(NSArray<NSNumber *> *saved);
extern NSArray<NSData *> *BacklightRestoreReports(NSArray<NSNumber *> *saved);
/// What to put back later, given what the keyboard says now and what we last put
/// back. The keyboard rounds brightness down each time it is set, so trusting
/// the reading would dim it a little on every round trip.
extern NSArray<NSNumber *> *SettleSaved(NSArray<NSNumber *> *now, NSArray<NSNumber *> *gave);
/// The reports that swap volume for our keys, or back, given what the knob sends
/// now: two keycodes a layer, anticlockwise first. Anything else is left alone.
extern NSArray<NSData *> *KnobReports(NSArray<NSNumber *> *keys, BOOL ours);
