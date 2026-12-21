#import "keyboards.h"

const Keyboard kKeyboards[] = {
    {   // docs/keyboards/6212-0210.md
        .name = "Angry Miao ATM 98", .vendor = 0x6212, .product = 0x0210,
        .ringChannel = 2, .keysChannel = 3, .knobLayers = 4,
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
