// A keyboard with keys made for agents: six of them with a light each, one big light,
// command keys, a knob and a stick. It speaks the protocol of OpenAI's
// Codex Micro, which other makers have adopted. Which keyboards: src/keyboards.m.

#import <Foundation/Foundation.h>

enum { kDeckNumbers = 9 };   // keys that open a session; most keyboards light six

@interface Deck : NSObject
@property (nonatomic, readonly) BOOL connected;   // plugged in, by cable
@property (nonatomic, readonly) NSString *keyboardName;
@property (nonatomic, readonly) BOOL live;        // connected, enabled and in our hands
/// It takes what we send but has stopped answering. Only a replug helps.
@property (nonatomic, readonly) BOOL silent;
/// Persisted; off until asked for. While on, the agent keys are ours alone: the
/// ChatGPT app would otherwise paint the same lights and act on the same presses.
@property (nonatomic) BOOL enabled;
/// Persisted; on unless switched off. Whether a big light with effects of its own shows
/// how it all stands, or is only there to be looked at. It flashes either way.
@property (nonatomic) BOOL showsWhole;
/// "1"-"9", "0", "/", "*", "-", "+", "." or "enter": the names src/pad.h uses.
@property (nonatomic, copy) void (^onKey)(NSString *key);
/// One click of the knob: +1 clockwise, -1 the other way.
@property (nonatomic, copy) void (^onTurn)(NSInteger step);
/// A state for each of nine keys and one for all of it, the usual names plus the ones
/// below. The big light shows that one, and where it has effects of its own (src/hive.h)
/// flashes when told to. Cheap to call often; only changes are sent.
- (void)showKeys:(NSArray<NSString *> *)keys whole:(NSString *)state flash:(BOOL)flash;
/// Number key 1-9 fades out and in again, because it was pressed. It stays dark for as
/// long as it is held down: nobody sees a light under their finger.
- (void)dip:(NSUInteger)key;
/// Lights out, and the keyboard back to whoever else wants it. For quitting.
- (void)handBack;
@end

extern NSString *const DeckDark;     // no light
extern NSString *const DeckFresh;    // finished a moment ago
extern NSString *const DeckPicked;   // the one the knob is on, or . is about to dismiss

/// How a state looks: effect as the keyboard numbers it, level and speed from 0 to 1.
/// The big light breathes softly for work under way; keys do not.
typedef struct { int color, effect; double level, speed; } DeckLook;
extern DeckLook DeckLookOf(NSString *state, BOOL whole);

/// The protocol, without a keyboard. Exposed for the test.
/// `level` is the brightness of all of them; `dipped` is a key from 1, or 0 for none,
/// that has only the part `rest` of it left.
extern NSDictionary *DeckKeysMessage(NSArray<NSString *> *states, double level, NSUInteger dipped, double rest);
extern NSDictionary *DeckWholeMessage(NSString *state);
/// What is left of a light `since` seconds after the press, let go `up` after it.
extern double DeckRest(NSTimeInterval since, NSTimeInterval up);
/// A message cut into the 64-byte reports that carry it.
extern NSArray<NSData *> *DeckReports(NSDictionary *message, NSUInteger number);
/// The messages completed by one more report. What is left over waits in `pending`.
extern NSArray<NSDictionary *> *DeckRead(NSMutableData *pending, NSData *report);
/// What a press means: a name for onKey, "cw" or "ccw" for the knob, nil for a
/// release and for anything unknown.
extern NSString *DeckKey(NSDictionary *message);
/// The last click of the knob that counted, and whether one more does: a quick turn
/// sends more of them than can be followed.
typedef struct { NSInteger way; NSTimeInterval at; } DeckKnob;
extern BOOL DeckClick(DeckKnob *knob, NSInteger way, NSTimeInterval now);
/// Whether it says that a key is up again.
extern BOOL DeckLetGo(NSDictionary *message);
/// The same for the stick. `held` remembers that it is out, so one push is one key.
extern NSString *DeckStick(NSDictionary *message, BOOL *held);
