#import "keyboards.h"

const Keyboard kKeyboards[] = {
    {   // docs/keyboards/6212-0210.md
        .name = "Angry Miao ATM 98", .vendor = 0x6212, .product = 0x0210,
        .ringChannel = 2, .keysChannel = 3, .knobLayers = 4,
        .customEffect = 45,
        .rows = { 14, 19, 19, 17, 18, 11 }, .firstRowRightToLeft = YES,
        //            0  1   2   3   4   5   6   7   8   9   (0 is not used yet)
        .digitRow   = { 5, 4,  4,  4,  3,  3,  3,  2,  2,  2 },
        .digitPlace = { 8, 14, 15, 16, 14, 15, 16, 15, 16, 17 },
    },
    { .name = NULL },
};

const Keyboard *KeyboardFor(uint16_t vendor, uint16_t product) {
    for (const Keyboard *k = kKeyboards; k->name; k++)
        if (k->vendor == vendor && k->product == product) return k;
    return NULL;
}

NSString *KeyboardID(const Keyboard *k) {
    return [NSString stringWithFormat:@"%04x-%04x", k->vendor, k->product];
}

NSUInteger KeyboardLights(const Keyboard *k) {
    NSUInteger n = 0;
    for (int i = 0; i < 8 && k->rows[i]; i++) n += k->rows[i];
    return n;
}

NSUInteger KeyboardLight(const Keyboard *k, NSUInteger digit) {
    NSUInteger row = k->digitRow[digit], place = k->digitPlace[digit], before = 0;
    for (NSUInteger i = 0; i < row; i++) before += k->rows[i];
    BOOL backwards = (row % 2 == 0) == k->firstRowRightToLeft;
    return before + (backwards ? k->rows[row] - 1 - place : place);
}
