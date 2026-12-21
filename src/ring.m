// The keyboard runs QMK and answers VIA's protocol on a raw HID interface: 32
// bytes out, 32 bytes back, no driver. The ring is QMK's "rgblight", VIA channel
// 2; the lights under the keys are its "rgb_matrix", channel 3, one colour for
// the whole board. Nothing here sends VIA's save command, so the keyboard's own lighting
// stays as it was and a replug always gets it back.
//
// The knob is different. VIA has no way to borrow a key: a new assignment goes
// straight into the keyboard's memory and survives a replug. So we note that we
// took it, and put volume back when switched off, on quit, or — after a crash —
// the next time we run.
//
// So is the carousel's animation, the one exception on the lighting side: the
// keyboard keeps per-key colours in its own memory. It is written once, when the
// carousel is first used, and only ever played after that.

// Which keyboard this is, and what it has, comes from src/keyboards.m.

#import "ring.h"
#import "keyboards.h"
#import <Carbon/Carbon.h>
#import <IOKit/hid/IOHIDLib.h>

NSString *const RingDark = @"dark";
NSString *const RingIdle = @"idle";

static NSString *const kEnabledKey = @"ringEnabled";
static NSString *const kKnobKey    = @"ringKnob";
static NSString *const kCarouselKey = @"padCarousel";
static NSString *const kAnimation   = @"digits-white-on-cyan-60bpm";

enum { kUsagePage = 0xFF60, kUsage = 0x61 };   // VIA's raw HID interface, on every keyboard
enum { kSet = 0x07, kGet = 0x08, kReportSize = 32 };
enum { kRingBrightness = 1, kRingEffect = 2, kRingSpeed = 3, kRingColor = 4 };
enum { kOff = 0, kSolid = 1 };
// Out of 255. The ring sits right under your eyes; full brightness is glare.
enum { kLevel = 45 };
// The knob. F18 and F19 exist on no keyboard you are likely to own, and macOS
// hands them to whoever registers them without asking for any permission.
enum { kGetKnob = 0x14, kSetKnob = 0x15 };
enum { kVolumeUp = 0xA9, kVolumeDown = 0xAA, kF18 = 0x6D, kF19 = 0x6E };
enum { kKnobSignature = 'TLkb' };

static NSData *Report(uint8_t cmd, uint8_t channel, uint8_t field, uint8_t a, uint8_t b) {
    uint8_t r[kReportSize] = { cmd, channel, field, a, b };
    return [NSData dataWithBytes:r length:sizeof r];
}

// QMK hues: the circle is 0-255. Always fully saturated — a pastel on an LED
// behind acrylic is just white.
static NSNumber *Hue(NSString *state) {
    return @{ @"waiting": @0, @"done": @36, @"running": @85, @"error": @200, RingIdle: @0 }[state];
}
// Nothing to report is white rather than dark: a ring that is off looks like a
// ring that is not working.
static uint8_t Saturation(NSString *state) { return [state isEqualToString:RingIdle] ? 0 : 255; }
// Cyan: no light uses it, and it looks far brighter than blue at the same level.
enum { kPadHue = 128, kOldPadHue = 170 };   // the blue an earlier version used

// A question, tagged. The keyboard answers everyone who has it open at once, so a
// configurator's questions come back to us too, and an answer from just before we
// wrote would pass for what you had. It echoes the bytes it has no use for, which
// is enough to know our own latest question from everything else.
enum { kTagAt = kReportSize - 2, kTag = 0xA7 };
static NSData *Ask(uint8_t cmd, uint8_t a, uint8_t b, uint8_t c, uint8_t round) {
    uint8_t r[kReportSize] = { cmd, a, b, c };
    r[kTagAt] = kTag;
    r[kTagAt + 1] = round;
    return [NSData dataWithBytes:r length:sizeof r];
}

static NSArray<NSData *> *Solid(uint8_t channel, uint8_t hue) {
    return @[Report(kSet, channel, kRingEffect, kSolid, 0),
             Report(kSet, channel, kRingColor, hue, 255)];
}

static NSArray<NSData *> *SolidState(uint8_t channel, NSString *state) {
    return @[Report(kSet, channel, kRingEffect, kSolid, 0),
             Report(kSet, channel, kRingColor, Hue(state).unsignedCharValue, Saturation(state))];
}

// After a replug the keys once kept showing the stored animation while reading
// back as solid, and setting solid again changed nothing. Passing through off
// first makes sure the keyboard sees a change.
static NSArray<NSData *> *KeysSolid(uint8_t channel) {
    return [@[Report(kSet, channel, kRingEffect, kOff, 0)]
            arrayByAddingObjectsFromArray:Solid(channel, kPadHue)];
}

#pragma mark - the carousel's animation

// A resting heart: one digit a second, 60 a minute.
const NSTimeInterval kCarouselBeat = 1.0;
enum { kFrameMs = 250, kFramesPerDigit = 4, kLightsPerPacket = 8, kMaxLights = 256 };

// Every other key stays cyan, so the mode still shows; the digit whose turn it is
// is white for three frames and dark for the fourth.
// The packets follow the maker's own command for the ATM 98; a keyboard that
// stores per-key colours some other way needs its own version of this.
NSArray<NSData *> *CarouselAnimation(const Keyboard *k) {
    NSMutableArray *out = [NSMutableArray array];
    const NSUInteger lights = MIN(KeyboardLights(k), kMaxLights), frames = 9 * kFramesPerDigit,
                     packets = (lights + kLightsPerPacket - 1) / kLightsPerPacket;
    for (NSUInteger f = 0; f < frames; f++) {
        uint8_t rgb[kMaxLights][3];
        for (NSUInteger i = 0; i < lights; i++) { rgb[i][0] = 0; rgb[i][1] = 255; rgb[i][2] = 255; }
        uint8_t lit = f % kFramesPerDigit == kFramesPerDigit - 1 ? 0 : 255;
        NSUInteger at = KeyboardLight(k, f / kFramesPerDigit + 1);
        rgb[at][0] = rgb[at][1] = rgb[at][2] = lit;
        for (NSUInteger p = 0; p < packets; p++) {
            NSUInteger first = p * kLightsPerPacket, count = MIN(kLightsPerPacket, lights - first);
            uint8_t r[kReportSize] = { 0xF0, 0x01, f,
                (f == frames - 1 && p == packets - 1) ? 0xFF : p,   // the last one says "done"
                255, kFrameMs, count * 3 };
            memcpy(r + 7, rgb[first], count * 3);
            unsigned sum = 0;
            for (int i = 0; i < kReportSize - 1; i++) sum += r[i];
            r[kReportSize - 1] = sum & 0xFF;
            [out addObject:[NSData dataWithBytes:r length:sizeof r]];
        }
    }
    return out;
}

// Colour goes back while the light is still solid: QMK ignores a new hue in some
// rainbow effects, so restoring the effect first would leave our hue behind.
static NSArray<NSData *> *Unsolid(uint8_t channel, NSArray<NSNumber *> *s) {
    return @[Report(kSet, channel, kRingEffect, kSolid, 0),
             Report(kSet, channel, kRingColor, s[3].unsignedCharValue, s[4].unsignedCharValue),
             Report(kSet, channel, kRingEffect, s[1].unsignedCharValue, 0),
             Report(kSet, channel, kRingSpeed, s[2].unsignedCharValue, 0)];
}

static NSData *Brightness(uint8_t channel, uint8_t level) {
    return Report(kSet, channel, kRingBrightness, level, 0);
}

NSArray<NSData *> *RingReports(uint8_t channel, NSString *state) {
    NSNumber *hue = Hue(state);
    if (!hue) return @[Brightness(channel, 0)];
    return [SolidState(channel, state) arrayByAddingObject:Brightness(channel, kLevel)];
}

NSArray<NSData *> *RingRestoreReports(uint8_t channel, NSArray<NSNumber *> *s) {
    return [Unsolid(channel, s) arrayByAddingObject:Brightness(channel, s[0].unsignedCharValue)];
}

// You chose how bright the keys are, so that stays — unless they are off, when
// there would be nothing to see.
NSArray<NSData *> *BacklightReports(uint8_t channel, NSArray<NSNumber *> *s) {
    NSArray *solid = KeysSolid(channel);
    return s[0].intValue ? solid : [solid arrayByAddingObject:Brightness(channel, kLevel)];
}

// Through solid on the way, which also starts the animation from its first frame.
static NSArray<NSData *> *CarouselReports(uint8_t channel, uint8_t effect, NSArray<NSNumber *> *s) {
    return [BacklightReports(channel, s) arrayByAddingObject:Report(kSet, channel, kRingEffect, effect, 0)];
}

NSArray<NSData *> *BacklightRestoreReports(uint8_t channel, NSArray<NSNumber *> *s) {
    NSArray *back = Unsolid(channel, s);
    return s[0].intValue ? back : [back arrayByAddingObject:Brightness(channel, 0)];
}

NSArray<NSNumber *> *SettleSaved(NSArray<NSNumber *> *now, NSArray<NSNumber *> *gave) {
    if (gave.count != now.count) return now;
    for (NSUInteger i = 1; i < now.count; i++) if (![now[i] isEqual:gave[i]]) return now;
    int lost = gave[0].intValue - now[0].intValue;
    return (lost >= 0 && lost <= 3) ? gave : now;
}

NSArray<NSData *> *KnobReports(NSArray<NSNumber *> *keys, BOOL ours) {
    NSDictionary *swap = ours ? @{ @(kVolumeDown): @(kF18), @(kVolumeUp): @(kF19) }
                              : @{ @(kF18): @(kVolumeDown), @(kF19): @(kVolumeUp) };
    NSMutableArray *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSNumber *to = swap[keys[i]];
        if (!to) continue;
        uint8_t r[kReportSize] = { kSetKnob, i / 2, 0, i % 2, 0, to.unsignedCharValue };
        [out addObject:[NSData dataWithBytes:r length:sizeof r]];
    }
    return out;
}

/// One of the keyboard's two sets of lights, and what we owe it.
@interface Zone : NSObject
@property (nonatomic) BOOL isRing;              // else the lights under the keys
@property (nonatomic) uint8_t channel;          // from the keyboard; 0 while there is none
@property (nonatomic) uint8_t customEffect;
@property (nonatomic, copy) NSString *name;     // what it is saved as, before the keyboard's id
@property (nonatomic, copy) NSString *key;      // defaults key; present while we hold it
@property (nonatomic, copy) NSString *wanted;   // nil: should be as you had it
@property (nonatomic, copy) NSString *shown;
@property (nonatomic, copy) NSArray<NSNumber *> *saved;
@property (nonatomic) uint8_t round;            // which question we are waiting on
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *replies;
@end

@implementation Zone

- (instancetype)initRing:(BOOL)ring name:(NSString *)name {
    if (!(self = [super init])) return nil;
    _isRing = ring;
    _name = name;
    _replies = [NSMutableDictionary dictionary];
    return self;
}

// Saved per keyboard, so one plugged in after another is never handed the
// other's settings.
- (void)useKeyboard:(const Keyboard *)k {
    [self forget];
    self.channel = k ? (self.isRing ? k->ringChannel : k->keysChannel) : 0;
    self.customEffect = k ? k->customEffect : 0;
    self.key = k ? [NSString stringWithFormat:@"%@.%@", self.name, KeyboardID(k)] : nil;
}

- (NSString *)gaveKey { return [self.key stringByAppendingString:@"Gave"]; }

- (void)forget {
    self.saved = nil;
    self.shown = nil;
    [self.replies removeAllObjects];
}

- (NSArray<NSData *> *)reports {
    if (self.isRing) return RingReports(self.channel, self.wanted);
    return [self.wanted isEqualToString:@"carousel"]
        ? CarouselReports(self.channel, self.customEffect, self.saved)
        : BacklightReports(self.channel, self.saved);
}

- (NSArray<NSData *> *)restoreReports {
    return self.isRing ? RingRestoreReports(self.channel, self.saved)
                       : BacklightRestoreReports(self.channel, self.saved);
}

// Does it look like we left it? Only after a crash or a kill -9.
- (BOOL)isOurs:(NSArray<NSNumber *> *)s {
    if (self.isRing && s[1].intValue == kSolid && s[3].intValue == 0 && s[4].intValue == 0) return YES;   // white
    if (s[4].intValue != 255) return NO;
    if (!self.isRing)
        return (s[1].intValue == kSolid || (self.customEffect && s[1].intValue == self.customEffect)) &&
               (s[3].intValue == kPadHue || s[3].intValue == kOldPadHue);
    if (s[1].intValue != kSolid) return NO;
    for (NSString *state in @[@"waiting", @"done", @"running", @"error"])
        if ([Hue(state) isEqual:s[3]]) return YES;
    return NO;
}

@end

@implementation Ring {
    IOHIDManagerRef _manager;
    IOHIDDeviceRef _device;
    const Keyboard *_keyboard;   // what _device is
    uint8_t _input[64];
    dispatch_queue_t _writes;   // a slow keyboard must not stall the menu bar
    Zone *_ring, *_backlight;
    NSMutableDictionary<NSNumber *, NSNumber *> *_keys;   // what the knob sends, as read
    EventHotKeyRef _hotkeys[2];
    uint8_t _knobRound;
    BOOL _quitting;
    BOOL _padMode, _storing;
    dispatch_semaphore_t _stored;   // one per packet the keyboard takes
}

static void Arrived(void *ctx, IOReturn r, void *sender, IOHIDDeviceRef device) {
    [(__bridge Ring *)ctx attach:device];
}

static void Left(void *ctx, IOReturn r, void *sender, IOHIDDeviceRef device) {
    [(__bridge Ring *)ctx detach:device];
}

static void Input(void *ctx, IOReturn r, void *sender, IOHIDReportType type,
                  uint32_t reportID, uint8_t *bytes, CFIndex length) {
    if (r == kIOReturnSuccess && length >= kReportSize) [(__bridge Ring *)ctx reply:bytes];
}

static OSStatus Turned(EventHandlerCallRef next, EventRef event, void *ctx) {
    EventHotKeyID which;
    // The number pad has hot keys of its own, and every handler hears them all.
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL,
                          sizeof which, NULL, &which) != noErr ||
        which.signature != kKnobSignature) return eventNotHandledErr;
    Ring *ring = (__bridge Ring *)ctx;
    if (ring.onTurn) ring.onTurn(which.id ? 1 : -1);
    return noErr;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _writes = dispatch_queue_create("trafficlight.ring", DISPATCH_QUEUE_SERIAL);
    _ring = [[Zone alloc] initRing:YES name:@"ringSaved"];
    _backlight = [[Zone alloc] initRing:NO name:@"backlightSaved"];
    _keys = [NSMutableDictionary dictionary];
    EventTypeSpec pressed = { kEventClassKeyboard, kEventHotKeyPressed };
    InstallApplicationEventHandler(Turned, 1, &pressed, (__bridge void *)self, NULL);
    _manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    NSMutableArray *known = [NSMutableArray array];
    for (const Keyboard *k = kKeyboards; k->name; k++)
        [known addObject:@{ @kIOHIDVendorIDKey: @(k->vendor), @kIOHIDProductIDKey: @(k->product),
                            @kIOHIDPrimaryUsagePageKey: @(kUsagePage), @kIOHIDPrimaryUsageKey: @(kUsage) }];
    IOHIDManagerSetDeviceMatchingMultiple(_manager, (__bridge CFArrayRef)known);
    IOHIDManagerRegisterDeviceMatchingCallback(_manager, Arrived, (__bridge void *)self);
    IOHIDManagerRegisterDeviceRemovalCallback(_manager, Left, (__bridge void *)self);
    IOHIDManagerScheduleWithRunLoop(_manager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    return self;
}

- (void)dealloc {
    [self detach:_device];
    IOHIDManagerUnscheduleFromRunLoop(_manager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    CFRelease(_manager);
}

- (BOOL)connected { return _device != NULL; }
- (NSString *)keyboardName { return _keyboard ? @(_keyboard->name) : nil; }
- (BOOL)hasRing { return _keyboard && _keyboard->ringChannel; }
- (BOOL)hasKnob { return _keyboard && _keyboard->knobLayers; }
- (BOOL)hasCarousel { return _keyboard && _keyboard->keysChannel && _keyboard->customEffect; }
- (NSString *)takenKey { return [@"ringKnobTaken." stringByAppendingString:KeyboardID(_keyboard)]; }
- (NSString *)storedKey { return [@"padAnimation." stringByAppendingString:KeyboardID(_keyboard)]; }

- (BOOL)enabled { return [NSUserDefaults.standardUserDefaults boolForKey:kEnabledKey]; }

- (void)setEnabled:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:kEnabledKey];
    if (!on) [self show:nil];
}

- (BOOL)knobEnabled { return [NSUserDefaults.standardUserDefaults boolForKey:kKnobKey]; }

- (void)setKnobEnabled:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:kKnobKey];
    [self syncKnob];
}

- (BOOL)carouselEnabled { return [NSUserDefaults.standardUserDefaults boolForKey:kCarouselKey]; }

- (void)setCarouselEnabled:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:kCarouselKey];
    [self showPadMode:_padMode];
}

- (BOOL)carouselPlaying {
    return _device && [_backlight.shown isEqualToString:@"carousel"];
}

- (void)attach:(IOHIDDeviceRef)device {
    NSNumber *vendor = (__bridge NSNumber *)IOHIDDeviceGetProperty(device, CFSTR(kIOHIDVendorIDKey));
    NSNumber *product = (__bridge NSNumber *)IOHIDDeviceGetProperty(device, CFSTR(kIOHIDProductIDKey));
    const Keyboard *k = KeyboardFor(vendor.unsignedShortValue, product.unsignedShortValue);
    if (_device || !k || IOHIDDeviceOpen(device, kIOHIDOptionsTypeNone) != kIOReturnSuccess) return;
    _device = (IOHIDDeviceRef)CFRetain(device);
    _keyboard = k;
    [_ring useKeyboard:k];
    [_backlight useKeyboard:k];
    IOHIDDeviceRegisterInputReportCallback(device, _input, sizeof _input, Input,
                                           (__bridge void *)self);
    IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    [self sync];
}

// A keyboard that went away forgot what we showed it, so a returning one is read
// afresh.
- (void)detach:(IOHIDDeviceRef)device {
    if (!_device || device != _device) return;
    IOHIDDeviceRegisterInputReportCallback(_device, _input, sizeof _input, NULL, NULL);
    IOHIDDeviceUnscheduleFromRunLoop(_device, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    CFRelease(_device);
    _device = NULL;
    _keyboard = NULL;
    [_ring useKeyboard:NULL];
    [_backlight useKeyboard:NULL];
    [_keys removeAllObjects];
    [self listen:NO];
}

- (void)send:(NSArray<NSData *> *)reports zone:(Zone *)zone {
    // Forget what we think is showing, and the next tick says it again.
    [self send:reports failed:^{ zone.shown = nil; }];
}

- (void)send:(NSArray<NSData *> *)reports failed:(dispatch_block_t)failed {
    IOHIDDeviceRef device = (IOHIDDeviceRef)CFRetain(_device);
    dispatch_async(_writes, ^{
        BOOL ok = YES;
        for (NSData *r in reports)
            ok = ok && IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, r.bytes,
                                            (CFIndex)r.length) == kIOReturnSuccess;
        CFRelease(device);
        if (!ok) dispatch_async(dispatch_get_main_queue(), failed);
    });
}

- (void)show:(NSString *)state {
    _ring.wanted = self.enabled ? state : nil;
    [self sync];
    [self syncKnob];
}

- (void)showPadMode:(BOOL)on {
    _padMode = on;
    BOOL carousel = on && self.enabled && self.carouselEnabled && self.hasCarousel;
    BOOL stored = carousel &&
        [[NSUserDefaults.standardUserDefaults stringForKey:self.storedKey] isEqualToString:kAnimation];
    // Only once what you had is known: the keyboard switches to the stored
    // animation by itself as soon as one arrives, and that is not yours.
    if (carousel && !stored && _backlight.saved) [self store];
    _backlight.wanted = !on ? nil : (carousel && stored) ? @"carousel" : @"pad";
    [self sync];
}

- (void)restartCarousel {
    if (!self.carouselPlaying || !_backlight.saved) return;
    [self send:CarouselReports(_backlight.channel, _backlight.customEffect, _backlight.saved) zone:_backlight];
}

// Each packet waits for the keyboard to take it before the next goes: this is
// written to its memory, and the maker's own page does the same. Plain cyan
// shows meanwhile, and anything else queued for the keyboard waits its turn.
- (void)store {
    if (_storing || !_device || _quitting) return;
    _storing = YES;
    _stored = dispatch_semaphore_create(0);
    NSArray<NSData *> *animation = CarouselAnimation(_keyboard);
    NSString *storedKey = self.storedKey;
    dispatch_semaphore_t taken = _stored;
    IOHIDDeviceRef device = (IOHIDDeviceRef)CFRetain(_device);
    dispatch_async(_writes, ^{
        BOOL ok = YES;
        for (NSData *r in animation) {
            ok = !self->_quitting &&
                 IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, r.bytes,
                                      (CFIndex)r.length) == kIOReturnSuccess &&
                 dispatch_semaphore_wait(taken, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) == 0;
            if (!ok) break;
        }
        CFRelease(device);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_storing = NO;
            self->_stored = nil;
            if (ok) [NSUserDefaults.standardUserDefaults setObject:kAnimation forKey:storedKey];
            // The keyboard is playing the new animation on its own by now; whatever
            // we last said has to be said again.
            self->_backlight.shown = nil;
            [self showPadMode:self->_padMode];
        });
    });
}

- (void)listen:(BOOL)on {
    const UInt32 codes[2] = { kVK_F18, kVK_F19 };
    for (UInt32 i = 0; i < 2; i++) {
        if (on && !_hotkeys[i]) {
            EventHotKeyID which = { kKnobSignature, i };
            RegisterEventHotKey(codes[i], 0, which, GetApplicationEventTarget(), 0, &_hotkeys[i]);
        } else if (!on && _hotkeys[i]) {
            UnregisterEventHotKey(_hotkeys[i]);
            _hotkeys[i] = NULL;
        }
    }
}

- (void)syncKnob {
    if (!_device) return;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSUInteger layers = _keyboard->knobLayers;
    if (!layers) return;
    BOOL want = self.enabled && self.knobEnabled && !_quitting;
    BOOL taken = [d boolForKey:self.takenKey], known = _keys.count == layers * 2;
    [self listen:want];
    if (!want && !taken) return;
    if (want && taken && known) return;
    if (!known) {
        NSMutableArray *ask = [NSMutableArray array];
        [_keys removeAllObjects];
        _knobRound++;
        for (uint8_t i = 0; i < layers * 2; i++)
            [ask addObject:Ask(kGetKnob, i / 2, 0, i % 2, _knobRound)];
        [self send:ask failed:^{}];
        return;
    }
    NSMutableArray *keys = [NSMutableArray array];
    for (NSUInteger i = 0; i < layers * 2; i++) [keys addObject:_keys[@(i)]];
    NSArray<NSData *> *reports = KnobReports(keys, want);
    for (NSData *r in reports) {
        const uint8_t *b = r.bytes;
        _keys[@(b[1] * 2 + b[3])] = @(b[5]);
    }
    // Noted before it is written: if we die in between, the next run looks.
    NSString *takenKey = self.takenKey;
    if (want) [d setBool:YES forKey:takenKey]; else [d removeObjectForKey:takenKey];
    [self send:reports failed:^{
        [self->_keys removeAllObjects];
        [d setBool:YES forKey:takenKey];
    }];
}

- (void)sync {
    if (!_device) return;
    if (_ring.channel) [self sync:_ring];
    if (_backlight.channel) [self sync:_backlight];
}

- (void)sync:(Zone *)z {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (!z.wanted) {
        // Left lit by a run that never got to clean up: read it, then return it.
        if (!z.saved && [d arrayForKey:z.key]) { [self ask:z]; return; }
        if (!z.saved || _storing) return;   // after the animation, or it would undo this
        [self send:z.restoreReports zone:z];
        [d setObject:z.saved forKey:z.gaveKey];
        [d removeObjectForKey:z.key];
        [z forget];
        return;
    }
    // Never write to a light we could not read: there would be no way back.
    if (!z.saved) { [self ask:z]; return; }
    if ([z.wanted isEqualToString:z.shown]) return;
    z.shown = z.wanted;
    [self send:z.reports zone:z];
}

- (void)ask:(Zone *)z {
    uint8_t c = z.channel, round = ++z.round;
    [z.replies removeAllObjects];
    [self send:@[Ask(kGet, c, kRingBrightness, 0, round), Ask(kGet, c, kRingEffect, 0, round),
                 Ask(kGet, c, kRingSpeed, 0, round), Ask(kGet, c, kRingColor, 0, round)] zone:z];
}

- (void)reply:(const uint8_t *)b {
    if (b[0] == 0xF0 && b[1] == 0x01) {   // a packet of the animation was taken
        if (_stored) dispatch_semaphore_signal(_stored);
        return;
    }
    if (b[kTagAt] != kTag) return;
    uint8_t round = b[kTagAt + 1];
    NSUInteger layers = _keyboard ? _keyboard->knobLayers : 0;
    if (b[0] == kGetKnob && b[1] < layers && b[2] == 0 && b[3] < 2) {
        if (round != _knobRound || _keys.count == layers * 2) return;
        // Bytes 4 and 5 are the keycode, high byte first.
        _keys[@(b[1] * 2 + b[3])] = @(b[4] << 8 | b[5]);
        if (_keys.count == layers * 2) [self syncKnob];
        return;
    }
    Zone *z = (_ring.channel && b[1] == _ring.channel) ? _ring
            : (_backlight.channel && b[1] == _backlight.channel) ? _backlight : nil;
    if (b[0] != kGet || !z || z.saved || round != z.round) return;
    z.replies[@(b[2])] = @[@(b[3]), @(b[4])];
    NSArray *bright = z.replies[@(kRingBrightness)], *effect = z.replies[@(kRingEffect)],
            *speed = z.replies[@(kRingSpeed)], *color = z.replies[@(kRingColor)];
    if (!bright || !effect || !speed || !color) return;

    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSArray *now = @[bright[0], effect[0], speed[0], color[0], color[1]];
    NSArray *before = [d arrayForKey:z.key];
    z.saved = (before.count == now.count && [z isOurs:now])
        ? before : SettleSaved(now, [d arrayForKey:z.gaveKey]);
    [d setObject:z.saved forKey:z.key];
    [self sync:z];
}

- (void)handBack {
    _ring.wanted = _backlight.wanted = nil;
    _quitting = YES;
    _storing = NO;   // the upload stops at its next packet, and what follows is queued behind it
    if (_device && _ring.saved) [self sync:_ring];
    if (_device && _backlight.saved) [self sync:_backlight];
    if (_keyboard && _keyboard->knobLayers && _keys.count == _keyboard->knobLayers * 2u) [self syncKnob];
    dispatch_sync(_writes, ^{});
}

@end
