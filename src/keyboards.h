// Every keyboard TrafficLight knows, by its USB id. Plugging one in is the whole
// of choosing it: the id is read from the device and looked up here. What each
// field means, and how to find it for a new keyboard: docs/keyboards/README.md.

#import <Foundation/Foundation.h>

typedef struct {
    const char *name;
    uint16_t vendor, product;     // USB ids; also the name of the file in docs/keyboards
    uint8_t ringChannel;          // VIA lighting channel of the ring, 0 for none
    uint8_t keysChannel;          // the lights under the keys, 0 for none
    uint8_t knobLayers;           // keymap layers whose knob 0 may be swapped, 0 for no knob
    // Colours for single keys, stored in the keyboard and played by one effect.
    uint8_t customEffect;         // the effect that plays them, 0 if the keyboard has none
    uint8_t rows[8];              // lights per row from the top, 0 after the last
    BOOL firstRowRightToLeft;     // the strip runs back and forth from there
    uint8_t digitRow[10], digitPlace[10];   // where 0-9 sit: row, and place from the left
} Keyboard;

/// The keyboard with these USB ids, or NULL.
extern const Keyboard *KeyboardFor(uint16_t vendor, uint16_t product);
/// All of them, ending with one whose name is NULL.
extern const Keyboard kKeyboards[];
/// "6212-0210": how a keyboard is named in saved settings and in docs/keyboards.
extern NSString *KeyboardID(const Keyboard *k);
/// Where a digit's light is in the strip, counting from 0.
extern NSUInteger KeyboardLight(const Keyboard *k, NSUInteger digit);
extern NSUInteger KeyboardLights(const Keyboard *k);
