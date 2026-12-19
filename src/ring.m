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

// What is known about this keyboard, by its id: docs/keyboards/6212-0210.md

#import "ring.h"
#import <Carbon/Carbon.h>
#import <IOKit/hid/IOHIDLib.h>

NSString *const RingDark = @"dark";

static NSString *const kEnabledKey = @"ringEnabled";
static NSString *const kKnobKey    = @"ringKnob";
static NSString *const kTakenKey   = @"ringKnobTaken";  // the keyboard has our keys in it

enum { kVendor = 0x6212, kProduct = 0x0210, kUsagePage = 0xFF60, kUsage = 0x61 };
enum { kSet = 0x07, kGet = 0x08, kRingChannel = 2, kKeysChannel = 3, kReportSize = 32 };
enum { kRingBrightness = 1, kRingEffect = 2, kRingSpeed = 3, kRingColor = 4 };
enum { kSolid = 1 };
// Out of 255. The ring sits right under your eyes; full brightness is glare.
enum { kLevel = 45 };
// The knob. F18 and F19 exist on no keyboard you are likely to own, and macOS
// hands them to whoever registers them without asking for any permission.
enum { kGetKnob = 0x14, kSetKnob = 0x15, kLayers = 4 };
enum { kVolumeUp = 0xA9, kVolumeDown = 0xAA, kF18 = 0x6D, kF19 = 0x6E };
enum { kKnobSignature = 'TLkb' };

static NSData *Report(uint8_t cmd, uint8_t channel, uint8_t field, uint8_t a, uint8_t b) {
    uint8_t r[kReportSize] = { cmd, channel, field, a, b };
    return [NSData dataWithBytes:r length:sizeof r];
}

// QMK hues: the circle is 0-255. Always fully saturated — a pastel on an LED
// behind acrylic is just white.
static NSNumber *Hue(NSString *state) {
    return @{ @"waiting": @0, @"done": @36, @"running": @85, @"error": @200 }[state];
}
enum { kPadHue = 170 };   // blue: the one colour no light uses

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

NSArray<NSData *> *RingReports(NSString *state) {
    NSNumber *hue = Hue(state);
    if (!hue) return @[Brightness(kRingChannel, 0)];
    return [Solid(kRingChannel, hue.unsignedCharValue)
            arrayByAddingObject:Brightness(kRingChannel, kLevel)];
}

NSArray<NSData *> *RingRestoreReports(NSArray<NSNumber *> *s) {
    return [Unsolid(kRingChannel, s)
            arrayByAddingObject:Brightness(kRingChannel, s[0].unsignedCharValue)];
}

// You chose how bright the keys are, so that stays — unless they are off, when
// there would be nothing to see.
NSArray<NSData *> *BacklightReports(NSArray<NSNumber *> *s) {
    NSArray *solid = Solid(kKeysChannel, kPadHue);
    return s[0].intValue ? solid : [solid arrayByAddingObject:Brightness(kKeysChannel, kLevel)];
}

NSArray<NSData *> *BacklightRestoreReports(NSArray<NSNumber *> *s) {
    NSArray *back = Unsolid(kKeysChannel, s);
    return s[0].intValue ? back : [back arrayByAddingObject:Brightness(kKeysChannel, 0)];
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
@property (nonatomic) uint8_t channel;
@property (nonatomic, copy) NSString *key;      // defaults key; present while we hold it
@property (nonatomic, copy) NSString *wanted;   // nil: should be as you had it
@property (nonatomic, copy) NSString *shown;
@property (nonatomic, copy) NSArray<NSNumber *> *saved;
@property (nonatomic) uint8_t round;            // which question we are waiting on
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *replies;
@end

@implementation Zone

- (instancetype)initWithChannel:(uint8_t)channel key:(NSString *)key {
    if (!(self = [super init])) return nil;
    _channel = channel;
    _key = key;
    _replies = [NSMutableDictionary dictionary];
    return self;
}

- (NSString *)gaveKey { return [self.key stringByAppendingString:@"Gave"]; }

- (void)forget {
    self.saved = nil;
    self.shown = nil;
    [self.replies removeAllObjects];
}

- (NSArray<NSData *> *)reports {
    return self.channel == kRingChannel ? RingReports(self.wanted) : BacklightReports(self.saved);
}

- (NSArray<NSData *> *)restoreReports {
    return self.channel == kRingChannel ? RingRestoreReports(self.saved)
                                        : BacklightRestoreReports(self.saved);
}

// Does it look like we left it? Only after a crash or a kill -9.
- (BOOL)isOurs:(NSArray<NSNumber *> *)s {
    if (s[1].intValue != kSolid || s[4].intValue != 255) return NO;
    if (self.channel == kKeysChannel) return s[3].intValue == kPadHue;
    for (NSString *state in @[@"waiting", @"done", @"running", @"error"])
        if ([Hue(state) isEqual:s[3]]) return YES;
    return NO;
}

@end

@implementation Ring {
    IOHIDManagerRef _manager;
    IOHIDDeviceRef _device;
    uint8_t _input[64];
    dispatch_queue_t _writes;   // a slow keyboard must not stall the menu bar
    Zone *_ring, *_backlight;
    NSMutableDictionary<NSNumber *, NSNumber *> *_keys;   // what the knob sends, as read
    EventHotKeyRef _hotkeys[2];
    uint8_t _knobRound;
    BOOL _quitting;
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
    _ring = [[Zone alloc] initWithChannel:kRingChannel key:@"ringSaved"];
    _backlight = [[Zone alloc] initWithChannel:kKeysChannel key:@"backlightSaved"];
    _keys = [NSMutableDictionary dictionary];
    EventTypeSpec pressed = { kEventClassKeyboard, kEventHotKeyPressed };
    InstallApplicationEventHandler(Turned, 1, &pressed, (__bridge void *)self, NULL);
    _manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    IOHIDManagerSetDeviceMatching(_manager, (__bridge CFDictionaryRef)@{
        @kIOHIDVendorIDKey: @(kVendor), @kIOHIDProductIDKey: @(kProduct),
        @kIOHIDPrimaryUsagePageKey: @(kUsagePage), @kIOHIDPrimaryUsageKey: @(kUsage) });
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

- (void)attach:(IOHIDDeviceRef)device {
    if (_device || IOHIDDeviceOpen(device, kIOHIDOptionsTypeNone) != kIOReturnSuccess) return;
    _device = (IOHIDDeviceRef)CFRetain(device);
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
    [_ring forget];
    [_backlight forget];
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
    _backlight.wanted = on ? @"pad" : nil;
    [self sync];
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
    BOOL want = self.enabled && self.knobEnabled && !_quitting;
    BOOL taken = [d boolForKey:kTakenKey], known = _keys.count == kLayers * 2;
    [self listen:want];
    if (!want && !taken) return;
    if (want && taken && known) return;
    if (!known) {
        NSMutableArray *ask = [NSMutableArray array];
        [_keys removeAllObjects];
        _knobRound++;
        for (uint8_t i = 0; i < kLayers * 2; i++)
            [ask addObject:Ask(kGetKnob, i / 2, 0, i % 2, _knobRound)];
        [self send:ask failed:^{}];
        return;
    }
    NSMutableArray *keys = [NSMutableArray array];
    for (int i = 0; i < kLayers * 2; i++) [keys addObject:_keys[@(i)]];
    NSArray<NSData *> *reports = KnobReports(keys, want);
    for (NSData *r in reports) {
        const uint8_t *b = r.bytes;
        _keys[@(b[1] * 2 + b[3])] = @(b[5]);
    }
    // Noted before it is written: if we die in between, the next run looks.
    if (want) [d setBool:YES forKey:kTakenKey]; else [d removeObjectForKey:kTakenKey];
    [self send:reports failed:^{
        [self->_keys removeAllObjects];
        [d setBool:YES forKey:kTakenKey];
    }];
}

- (void)sync {
    if (!_device) return;
    [self sync:_ring];
    [self sync:_backlight];
}

- (void)sync:(Zone *)z {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (!z.wanted) {
        // Left lit by a run that never got to clean up: read it, then return it.
        if (!z.saved && [d arrayForKey:z.key]) { [self ask:z]; return; }
        if (!z.saved) return;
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
    if (b[kTagAt] != kTag) return;
    uint8_t round = b[kTagAt + 1];
    if (b[0] == kGetKnob && b[1] < kLayers && b[2] == 0 && b[3] < 2) {
        if (round != _knobRound || _keys.count == kLayers * 2) return;
        // Bytes 4 and 5 are the keycode, high byte first.
        _keys[@(b[1] * 2 + b[3])] = @(b[4] << 8 | b[5]);
        if (_keys.count == kLayers * 2) [self syncKnob];
        return;
    }
    Zone *z = b[1] == kRingChannel ? _ring : b[1] == kKeysChannel ? _backlight : nil;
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
    if (_device && _ring.saved) [self sync:_ring];
    if (_device && _backlight.saved) [self sync:_backlight];
    if (_keys.count == kLayers * 2) [self syncKnob];
    dispatch_sync(_writes, ^{});
}

@end
