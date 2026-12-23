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

// Which keyboard this is, and what it has, comes from src/keyboards.m.

#import "ring.h"
#import "keyboards.h"
#import <Carbon/Carbon.h>
#import <IOKit/hid/IOHIDLib.h>

NSString *const RingDark = @"dark";
NSString *const RingIdle = @"idle";

static NSString *const kEnabledKey = @"ringEnabled";
static NSString *const kKnobKey    = @"ringKnob";

enum { kUsagePage = 0xFF60, kUsage = 0x61 };   // VIA's raw HID interface, on every keyboard
enum { kSet = 0x07, kGet = 0x08, kReportSize = 32 };
enum { kRingBrightness = 1, kRingEffect = 2, kRingSpeed = 3, kRingColor = 4 };
enum { kOff = 0, kSolid = 1 };
// Out of 255. The ring sits right under your eyes; full brightness is glare.
enum { kLevel = 45 };
// Use F16 and F17 for the knob so F19 remains available for voice input.
enum { kGetKnob = 0x14, kSetKnob = 0x15 };
enum { kVolumeUp = 0xA9, kVolumeDown = 0xAA, kF16 = 0x6B, kF17 = 0x6C };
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
enum { kOldCarouselEffect = 45 };             // what an earlier version left the ATM 98's keys on
// The number pad's keys breathe, at the pace of someone at rest: about fifteen
// breaths a minute. QMK's breathing peaks twice per turn of its sine, and the
// sine's clock runs at speed / 4 + 1 per 256 ms, so one breath takes
// 32768 / (speed / 4 + 1) ms: 28 gives 4.1 s. (64 was a guess from an older
// QMK, and breathed twice as fast.)
enum { kBreathing = 5, kBreathSpeed = 28 };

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
    return [[@[Report(kSet, channel, kRingEffect, kOff, 0)]
             arrayByAddingObjectsFromArray:Solid(channel, kPadHue)]
            arrayByAddingObjectsFromArray:@[Report(kSet, channel, kRingEffect, kBreathing, 0),
                                            Report(kSet, channel, kRingSpeed, kBreathSpeed, 0)]];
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

// Breathing spends half its time near dark, so the keys breathe at full
// brightness; yours comes back with the rest of your lighting.
NSArray<NSData *> *BacklightReports(uint8_t channel, NSArray<NSNumber *> *s) {
    return [KeysSolid(channel) arrayByAddingObject:Brightness(channel, 255)];
}

NSArray<NSData *> *BacklightRestoreReports(uint8_t channel, NSArray<NSNumber *> *s) {
    return [Unsolid(channel, s) arrayByAddingObject:Brightness(channel, s[0].unsignedCharValue)];
}

NSArray<NSNumber *> *SettleSaved(NSArray<NSNumber *> *now, NSArray<NSNumber *> *gave) {
    if (gave.count != now.count) return now;
    for (NSUInteger i = 1; i < now.count; i++) if (![now[i] isEqual:gave[i]]) return now;
    int lost = gave[0].intValue - now[0].intValue;
    return (lost >= 0 && lost <= 3) ? gave : now;
}

NSArray<NSData *> *KnobReports(NSArray<NSNumber *> *keys, BOOL ours) {
    NSDictionary *swap = ours ? @{ @(kVolumeDown): @(kF16), @(kVolumeUp): @(kF17) }
                              : @{ @(kF16): @(kVolumeDown), @(kF17): @(kVolumeUp) };
    NSMutableArray *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSNumber *to = swap[keys[i]];
        if (!to) continue;
        uint8_t r[kReportSize] = { kSetKnob, i / 2, 0, i % 2, 0, to.unsignedCharValue };
        [out addObject:[NSData dataWithBytes:r length:sizeof r]];
    }
    return out;
}

// Only change the ATM 98 base layers. Fn already has its own page keys.
NSArray<NSData *> *PageReports(NSArray<NSNumber *> *keys, BOOL pages) {
    const uint8_t volume[] = { kVolumeDown, kVolumeUp };
    const uint8_t arrow[] = { 0x52, 0x51 }; // Up, Down: one small step per detent
    NSMutableArray *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < keys.count; i++) {
        if ((i / 2) % 2) continue;
        uint8_t dir = i % 2;
        // Older versions assigned whole-page or function keys to both directions.
        NSUInteger first = i - dir;
        int left = keys[first].intValue;
        int right = first + 1 < keys.count ? keys[first + 1].intValue : -1;
        BOOL oldPages = left == 0x4B && right == 0x4E;
        BOOL oldTasks = (left == 0x6D || left == kF16) && right == left + 1;
        if (!oldPages && !(pages && oldTasks) &&
            keys[i].intValue != (pages ? volume[dir] : arrow[dir])) continue;
        uint8_t r[kReportSize] = { kSetKnob, i / 2, 0, dir, 0, pages ? arrow[dir] : volume[dir] };
        [out addObject:[NSData dataWithBytes:r length:sizeof r]];
    }
    return out;
}

/// One of the keyboard's two sets of lights, and what we owe it.
@interface Zone : NSObject
@property (nonatomic) BOOL isRing;              // else the lights under the keys
@property (nonatomic) uint8_t channel;          // from the keyboard; 0 while there is none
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
    self.key = k ? [NSString stringWithFormat:@"%@.%@", self.name, KeyboardID(k)] : nil;
}

- (NSString *)gaveKey { return [self.key stringByAppendingString:@"Gave"]; }

- (void)forget {
    self.saved = nil;
    self.shown = nil;
    [self.replies removeAllObjects];
}

- (NSArray<NSData *> *)reports {
    return self.isRing ? RingReports(self.channel, self.wanted) : BacklightReports(self.channel, self.saved);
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
        return (s[1].intValue == kBreathing || s[1].intValue == kSolid || s[1].intValue == kOldCarouselEffect) &&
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
    BOOL _canPost;
    NSTimeInterval _checkPostAt;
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

// Finish both key strokes before handling the next detent, even on reversal.
void ScrollDetent(BOOL clockwise, void (^emit)(CGKeyCode, BOOL)) {
    CGKeyCode key = clockwise ? kVK_DownArrow : kVK_UpArrow;
    for (int i = 0; i < 2; ++i) {
        emit(key, YES);
        emit(key, NO);
    }
}

static OSStatus Turned(EventHandlerCallRef next, EventRef event, void *ctx) {
    EventHotKeyID which;
    // The number pad has hot keys of its own, and every handler hears them all.
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL,
                          sizeof which, NULL, &which) != noErr ||
        which.signature != kKnobSignature) return eventNotHandledErr;
    Ring *ring = (__bridge Ring *)ctx;
    if (ring.pageEnabled) {
        ScrollDetent(which.id != 0, ^(CGKeyCode key, BOOL down) {
            CGEventRef stroke = CGEventCreateKeyboardEvent(NULL, key, down);
            if (!stroke) return;
            CGEventSetFlags(stroke, 0);
            CGEventPost(kCGHIDEventTap, stroke);
            CFRelease(stroke);
        });
    } else if (ring.onTurn) ring.onTurn(which.id ? 1 : -1);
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
        if (!k->agentKeys) [known addObject:@{ @kIOHIDVendorIDKey: @(k->vendor), @kIOHIDProductIDKey: @(k->product),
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
- (NSString *)takenKey { return [@"ringKnobTaken." stringByAppendingString:KeyboardID(_keyboard)]; }

- (BOOL)enabled { return [NSUserDefaults.standardUserDefaults boolForKey:kEnabledKey]; }

- (void)setEnabled:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:kEnabledKey];
    if (!on) [self show:nil];
}

- (BOOL)knobEnabled { return [NSUserDefaults.standardUserDefaults boolForKey:kKnobKey]; }

- (BOOL)pageEnabled { return [NSUserDefaults.standardUserDefaults boolForKey:@"ringPages"]; }

- (void)setPageEnabled:(BOOL)on {
    if (on) [NSUserDefaults.standardUserDefaults setBool:NO forKey:kKnobKey];
    [NSUserDefaults.standardUserDefaults setBool:on forKey:@"ringPages"];
    [self syncKnob];
}

- (void)setKnobEnabled:(BOOL)on {
    if (on) [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"ringPages"];
    [NSUserDefaults.standardUserDefaults setBool:on forKey:kKnobKey];
    [self syncKnob];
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
    _backlight.wanted = on ? @"pad" : nil;
    [self sync];
}

- (void)listen:(BOOL)on {
    const UInt32 codes[2] = { kVK_F16, kVK_F17 };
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
    // Legacy true means task switching. Store the current mode for recovery.
    NSInteger taken = [d integerForKey:self.takenKey];
    // 1: switch tasks, 2: direct arrows, 3: two arrows via F16/F17.
    // Keep hardware scrolling available until macOS permits sending keys.
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.pageEnabled && now >= _checkPostAt) {
        _canPost = CGPreflightPostEventAccess();
        _checkPostAt = now + 2;
    }
    NSInteger want = _quitting ? 0 : self.pageEnabled ? (_canPost ? 3 : 2)
                                                    : (self.enabled && self.knobEnabled ? 1 : 0);
    BOOL known = _keys.count == layers * 2;
    [self listen:want == 1 || want == 3];
    if (want == 3 && (!_hotkeys[0] || !_hotkeys[1])) {
        [self listen:NO];
        want = 2;
    }
    if (want == taken && (!want || (known && want != 2))) return;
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
    // Restore the old mode before applying the other one on the next tick.
    NSInteger mode = taken && taken != want ? 0 : want;
    // Also recover a keyboard disconnected while the old build was running.
    if (want == 3 && !taken) {
        NSArray *restore = PageReports(keys, NO);
        if (restore.count) {
            for (NSData *report in restore) {
                const uint8_t *b = report.bytes;
                keys[b[1] * 2 + b[3]] = @(b[5]);
            }
        }
    }
    NSArray<NSData *> *reports = (mode ?: taken) == 2 ? PageReports(keys, mode != 0)
                                                     : KnobReports(keys, mode != 0);
    if (!reports.count && mode == taken) return;
    for (NSData *r in reports) {
        const uint8_t *b = r.bytes;
        _keys[@(b[1] * 2 + b[3])] = @(b[5]);
    }
    // Noted before it is written: if we die in between, the next run looks.
    NSString *takenKey = self.takenKey;
    if (mode) [d setInteger:mode forKey:takenKey]; else [d removeObjectForKey:takenKey];
    [self send:reports failed:^{
        [self->_keys removeAllObjects];
        [d setInteger:(mode ?: taken) forKey:takenKey];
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
    if (_device && _ring.saved) [self sync:_ring];
    if (_device && _backlight.saved) [self sync:_backlight];
    if (_keyboard && _keyboard->knobLayers && _keys.count == _keyboard->knobLayers * 2u) [self syncKnob];
    dispatch_sync(_writes, ^{});
}

@end
