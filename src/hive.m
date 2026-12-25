// 64-byte reports without an id: group, command, length, two zeros, checksum, payload.
// Each is answered within a millisecond. The commands were read off what Hive sends;
// docs/keyboards/303a-8360.md has them.
//
// These are the user's own settings, so they are noted before the first change and
// put back afterwards. The note is in the defaults: it survives a crash.

#import "hive.h"
#import "deck.h"

static NSString *const kBeforeKey = @"deckLightsBefore";   // present while the lights are ours
static NSString *const kHeartKey  = @"deckHeart";          // which look it has, 0 for none

enum { kReportSize = 64, kHeader = 8, kRequest = 0x80 };
enum { kAskBig = 0x1188, kSetBig = 0x1189, kAskEffect = 0x06A2, kKnobSays = 0x0825 };
enum { kSaysEffect = 5 };   // where in that last one the effect is
enum { kClick = 9, kStep = 10, kLowest = 11, kHighest = 91 };   // percent; see HiveBig
enum { kKeysFull = 30 };   // from here on the keys that show sessions are as bright as they get
static const NSTimeInterval kAnswerIn = 0.3, kLookEvery = 3, kFeelEvery = 0.1, kFrame = 0.05;
static const int kGiveUpAfter = 5;

// The backlight while the lights are ours: nothing in it may look like a state, and
// what the keyboard comes with is a rainbow. Effect, R, G, B, speed, variant.
static const uint8_t kOurBacklight[] = { 25, 0x50, 0x40, 0xFF, 0x1F, 0 };

// The big light has effects of its own, each with up to three colours. What wants you
// breathes. The rest only drifts, because one still colour over all of it is no pleasure to
// look at. With nothing to say it goes from blue to violet, like the backlight.
typedef struct { uint8_t effect, speed, intensity, palette; uint32_t colors[3]; } Effect;
static const Effect kCalm  = { 0x0B, 50, 50, 3, { 0x3050FF, 0xA030FF, 0x6080FF } };
static const struct { NSString *state; Effect look; } kWhole[] = {
    { @"waiting", { 0x02, 80, 128, 2, { 0xFF0000 } } },
    { @"error",   { 0x02, 80, 128, 2, { 0x9000FF } } },
    { @"running", { 0x0B, 50, 50,  3, { 0x00FF00, 0x00C890, 0x40FF60 } } },
    { @"done",    { 0x0B, 50, 50,  3, { 0xFFB000, 0xFFE040, 0xFF9000 } } },
};
static const Effect kFlash = { 0x01, 90, 50, 2, { 0xFFFFFF, 0x3050FF, 0 } };
enum { kOver = 0x10 };   // a layer over the base

// In this order, because setting a layer's colour also turns the layer on, and setting
// a backlight effect also selects it.
static const struct { uint16_t ask, set; int layer; } kSettings[] = {
    { 0x06B1, 0x06B0, -1 },     // which agent key the big light copies: none
    { 0x1183, 0x1182, 0x00 }, { 0x1186, 0x1187, 0x00 },   // the base: colour, then extent
    { 0x1183, 0x1182, kOver }, { 0x1186, 0x1187, kOver }, // and the flash over it
    { 0x06A6, 0x06A7, -1 },     // one colour over some of the keys
    { 0x06A3, 0x06A4, -1 },     // the backlight effect we use
    { 0x06A3, 0x06A4, -1 },     // and the one that was in use
};
enum { kCount = sizeof kSettings / sizeof kSettings[0], kBase = 1, kKeys = 5, kOurs = 6, kTheirs = 7 };

#pragma mark - what to show

// The big light's share of it all, in percent.
static double Share(HiveLight l) {
    if (l.level <= l.was) return l.was ? (double)l.big * l.level / l.was : 0;
    double full = l.was ? MIN(100.0 * l.big / l.was, 100) : l.big;
    if (l.level <= 100) return l.big + (full - l.big) * (l.level - l.was) / (100 - l.was);
    return full + (100 - full) * (l.level - 100) / 100;
}

// The keyboard's knob only turns the big light, says nothing about it and stops at both
// ends. So what it is set to stays between them, where a click shows either way, and
// what is too much of it the colours take off again.
int HiveBig(HiveLight l, BOOL back) {
    int share = (int)lround(Share(l));
    if (back) return share;
    return l.level <= 0 ? 0 : l.level >= 200 ? 100 : MIN(MAX(share, kLowest), kHighest);
}

static int Others(HiveLight l) { return MIN(l.level, 100); }

double HiveKeys(HiveLight l) { return MIN(l.level / (double)kKeysFull, 1); }

HiveLight HiveTurn(HiveLight l, int set, int is) {
    int clicks = (int)MAX(1, lround(abs(is - set) / (double)kClick));
    if (is != set) l.level = MIN(MAX(l.level + (is > set ? kStep : -kStep) * clicks, 0), 200);
    return l;
}

static Effect Whole(NSString *state) {
    if ([state isEqual:DeckFresh]) state = @"done";
    for (NSUInteger i = 0; i < sizeof kWhole / sizeof *kWhole; i++)
        if ([state isEqual:kWhole[i].state]) return kWhole[i].look;
    return kCalm;
}

static NSData *LayerColour(uint8_t layer, Effect e, HiveLight light) {
    int big = HiveBig(light, NO);
    double level = big ? MIN(Share(light) / big, 1) : 0;
    uint8_t p[24] = { layer, e.effect, e.speed, e.intensity, [8] = e.palette, [9] = e.palette };
    for (int i = 0; i < 3; i++)
        for (int part = 0; part < 3; part++)   // blue comes first
            p[10 + i * 4 + part] = (uint8_t)lround((e.colors[i] >> part * 8 & 0xFF) * level);
    return [NSData dataWithBytes:p length:sizeof p];
}

// All of the big light, however many columns that is.
static NSData *LayerExtent(uint8_t layer, BOOL on) {
    uint8_t p[18] = { layer, on ? 3 : 0, 100, layer >> 4, 0, 0x44, 0, 3 };
    return [NSData dataWithBytes:p length:sizeof p];
}

// A colour over some keys has a bit for each of them, from this byte on.
enum { kMask = 12, kKeyCount = 97 };

// One colour for all keys in the mask, so the most urgent state gets it.
static id KeysColour(NSArray<NSString *> *keys, HiveLight light) {
    static const uint8_t bits[] = { 47, 48, 49 };   // 7, 8 and 9 on the number pad
    for (NSArray *same in @[@[DeckPicked], @[@"waiting"], @[@"error"], @[DeckFresh, @"done"], @[@"running"], @[@"idle"]]) {
        DeckLook l = DeckLookOf(same.lastObject, NO);
        uint8_t p[25] = { 1, 1, (uint8_t)(l.color >> 16), (uint8_t)(l.color >> 8), (uint8_t)l.color,
                          (uint8_t)lround(l.level * HiveKeys(light) * 100) };
        BOOL any = NO;
        for (NSUInteger i = 0; i < keys.count && i < sizeof bits; i++) {
            if (![same containsObject:keys[i]]) continue;
            p[kMask + bits[i] / 8] |= 1 << bits[i] % 8;
            any = YES;
        }
        if (any) return [NSData dataWithBytes:p length:sizeof p];
    }
    return NSNull.null;
}

NSArray<NSArray *> *HiveSettings(NSString *whole, BOOL flash, NSArray<NSString *> *keys, HiveLight light) {
    NSMutableArray *out = [NSMutableArray array];
    [out addObject:[NSMutableData dataWithLength:2]];
    [out addObject:LayerColour(0, Whole(whole), light)];
    [out addObject:LayerExtent(0, YES)];
    [out addObject:flash ? LayerColour(kOver, kFlash, light) : NSNull.null];
    [out addObject:LayerExtent(kOver, flash)];
    [out addObject:KeysColour(keys, light)];
    const uint8_t *b = kOurBacklight;
    uint8_t backlight[] = { b[0], b[1], b[2], b[3], (uint8_t)Others(light), b[4], b[5] };
    [out addObject:[NSData dataWithBytes:backlight length:sizeof backlight]];
    [out addObject:NSNull.null];
    for (NSUInteger i = 0; i < kCount; i++) out[i] = @[@(kSettings[i].set), out[i]];
    return out;
}

#pragma mark - the heart

// Where the keys are, in widths of one: keys side by side from the one with this number on.
// Without the number pad, which has its own things to say.
static const struct { uint8_t first, keys; double x, y; } kRuns[] = {
    {  0, 1, 0.5, -1.25 }, { 1, 4, 2.5, -1.25 }, { 5, 4, 7, -1.25 }, { 9, 4, 11.5, -1.25 },
    { 13, 13, 0.5, 0 },   { 26, 1, 14, 0 },     { 27, 1, 15.5, 0 },
    { 32, 1, 0.75, 1 },   { 33, 12, 2, 1 },     { 45, 1, 14.25, 1 },  { 46, 1, 15.5, 1 },
    { 50, 1, 0.875, 2 },  { 51, 11, 2.25, 2 },  { 62, 1, 13.875, 2 }, { 63, 1, 15.5, 2 },
    { 68, 1, 1.125, 3 },  { 69, 10, 2.75, 3 },  { 79, 1, 13.125, 3 }, { 80, 2, 14.5, 3 },
    { 85, 1, 0.625, 4 },  { 86, 1, 1.875, 4 },  { 87, 1, 3.125, 4 },  { 88, 1, 6.875, 4 },
    { 89, 2, 10.5, 4 },   { 91, 3, 13.5, 4 },
};

// 8 9 - =, U to ], J to ', M to / and the key left of Fn.
static const uint8_t kHeart[] = { 21, 22, 24, 25, 39, 40, 41, 42, 43, 44, 57, 58, 59, 60, 61, 75, 76, 77, 78, 89 };

// Effects the keyboard plays by itself, each with its speed: Breathing, Gradual and Halo
// Fusion. So a heart that never stops moving takes one message, not twenty a second to a
// keyboard that may keep what it is told. Chosen by eye.
static const struct { uint8_t effect, speed; } kLooks[kHeartLooks] = { { 3, 60 }, { 2, 50 }, { 7, 50 } };

static const NSTimeInterval kGone = 1.3;
// How long it can be seen after a press whatever the keys have to say, or the knob would seem
// dead, and how long they have to be quiet before it is back: longer than a key can be held
// down, which looks like a key with nothing to say.
static const NSTimeInterval kMoment = 3;
static const double kReach = 9.5, kWidth = 1.5;   // how far it goes and how thick its outline is

// How far each key is outside of the heart, which makes the outline keep the shape of one
// on its way. Inside it is less than nothing, so that the heart empties from the middle.
static const double *Away(void) {
    static double away[kKeyCount];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        double x[kKeyCount], y[kKeyCount];
        for (int i = 0; i < kKeyCount; i++) x[i] = INFINITY, y[i] = 0;
        for (size_t r = 0; r < sizeof kRuns / sizeof *kRuns; r++)
            for (int k = 0; k < kRuns[r].keys; k++) x[kRuns[r].first + k] = kRuns[r].x + k, y[kRuns[r].first + k] = kRuns[r].y;
        BOOL in[kKeyCount] = { NO };
        for (size_t h = 0; h < sizeof kHeart; h++) in[kHeart[h]] = YES;
        for (int i = 0; i < kKeyCount; i++) {
            away[i] = INFINITY;
            for (int k = 0; k < kKeyCount; k++)
                if (in[k] != in[i]) away[i] = fmin(away[i], hypot(x[i] - x[k], y[i] - y[k]));
            if (in[i]) away[i] = MAX(1 - away[i], -kWidth);
        }
    });
    return away;
}

// On its way out it stays red until it has run off the keyboard, and rather bright: next to
// the blue of the backlight a dim red looks purple.
NSData *HiveHeart(NSInteger look, NSTimeInterval since, HiveLight light) {
    if (!look && since >= kGone) return nil;
    double out = look ? 0 : MAX(since, 0) / kGone;
    uint8_t p[25] = { 1, 1, 0xFF, 0, 0, (uint8_t)lround(HiveKeys(light) * 100 * (1 - out / 2)) };
    if (look) p[1] = kLooks[look - 1].effect, p[6] = kLooks[look - 1].speed;
    const double *away = Away(), edge = out * kReach;
    for (int i = 0; i < kKeyCount; i++)
        if (away[i] <= edge && away[i] >= edge - kWidth) p[kMask + i / 8] |= 1 << i % 8;
    return [NSData dataWithBytes:p length:sizeof p];
}

BOOL HiveKeysFirst(NSArray<NSString *> *keys) {
    return [keys firstObjectCommonWithArray:@[@"running", @"waiting", @"error", DeckPicked]] != nil;
}

static BOOL Lately(NSDate *when) { return when && -when.timeIntervalSinceNow < kMoment; }

#pragma mark - the protocol

static uint16_t Checksum(const uint8_t *b, NSUInteger n) {   // CRC-16/CCITT-FALSE
    uint16_t crc = 0xFFFF;
    while (n--) {
        crc ^= (uint16_t)(*b++ << 8);
        for (int i = 0; i < 8; i++) crc = (uint16_t)(crc & 0x8000 ? crc << 1 ^ 0x1021 : crc << 1);
    }
    return crc;
}

NSData *HiveReport(uint16_t command, NSData *payload) {
    uint8_t r[kReportSize] = { command >> 8, command & 0xFF, (uint8_t)payload.length };
    [payload getBytes:r + kHeader length:kReportSize - kHeader];
    uint16_t crc = Checksum(r + kHeader, r[2]);
    r[6] = crc & 0xFF;
    r[7] = crc >> 8;
    return [NSData dataWithBytes:r length:sizeof r];
}

NSData *HiveAnswer(uint16_t command, NSData *report) {
    const uint8_t *r = report.bytes;
    if (report.length < kHeader || (r[0] << 8 | r[1]) != (command & ~kRequest) || r[2] > report.length - kHeader ||
        Checksum(r + kHeader, r[2]) != (r[6] | r[7] << 8)) return nil;
    return [report subdataWithRange:NSMakeRange(kHeader, r[2])];
}

BOOL HivePressed(NSData *report, uint8_t effect) {
    NSData *p = HiveAnswer(kKnobSays, report);
    return p.length == 10 && ((const uint8_t *)p.bytes)[kSaysEffect] != effect;
}

// Close to what was read, but not the same: a count or version comes first, and there
// is a byte that reads as something and is always set to zero.
NSData *HivePutBack(NSUInteger i, NSData *answer) {
    NSMutableData *p = [answer mutableCopy];
    const uint8_t *a = answer.bytes;
    uint8_t zero = 0;
    BOOL layer = i < kCount && kSettings[i].layer >= 0;
    if (layer && (answer.length < 2 || a[1] != kSettings[i].layer)) return nil;
    if (layer) [p replaceBytesInRange:NSMakeRange(0, 1) withBytes:NULL length:0];
    switch (i < kCount ? kSettings[i].ask : 0) {
        case 0x06B1: return answer.length == 2 ? p : nil;
        case 0x06A6: return answer.length == 25 ? p : nil;
        case 0x1183:
            if (answer.length != 25) return nil;
            [p replaceBytesInRange:NSMakeRange(23, 1) withBytes:&zero];
            return p;
        case 0x1186:
            if (answer.length != 18) return nil;
            [p replaceBytesInRange:NSMakeRange(9, 0) withBytes:&zero length:1];
            return p;
    }
    return nil;
}

// Before the variant it says how many variants there are.
NSData *HiveBacklight(uint8_t effect, NSData *answer) {
    if (answer.length != 7) return nil;
    const uint8_t *a = answer.bytes;
    uint8_t p[] = { effect, a[0], a[1], a[2], a[3], a[4], a[6] };
    return [NSData dataWithBytes:p length:sizeof p];
}

#pragma mark - the keyboard

// A thread of its own, because a keyboard that hangs keeps whoever writes to it. Here
// one question can simply follow the other. Everything below runs on it, except for
// the methods in the header.
@implementation Hive {
    NSThread *_thread;
    IOHIDDeviceRef _device, _given;
    uint8_t _input[kReportSize];
    uint16_t _asked;
    NSData *_answer;
    NSArray *_want;                // what to show: {flash, keys, whole}
    NSArray<NSData *> *_before;    // what was there
    NSMutableArray *_shown;        // what we have set, null where we do not know
    NSDate *_looked;
    HiveLight _light;
    int _big, _told;               // the big light's brightness as last seen or set; the others' for onLevel
    uint8_t _power[2];             // read and set along with it
    BOOL _felt;
    NSTimer *_feeling, *_leaving;
    NSDate *_pressed, *_spoke;     // when the knob was, and when a key last came before the heart
    int _effect;                   // the big light's, as last set or heard; -1 if we do not know
    NSInteger _heart;              // its look, until the next press
    BOOL _busy, _stop;
    dispatch_block_t _restored;
    int _missed;
    NSArray *_next;                // these two are shared with the main thread
    BOOL _queued;
}

static void Input(void *ctx, IOReturn r, void *sender, IOHIDReportType type,
                  uint32_t reportID, uint8_t *bytes, CFIndex length) {
    if (r == kIOReturnSuccess && length > 0)
        [(__bridge Hive *)ctx heard:[NSData dataWithBytes:bytes length:(NSUInteger)length]];
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _thread = [[NSThread alloc] initWithBlock:^{
        [NSRunLoop.currentRunLoop addPort:[NSPort port] forMode:NSDefaultRunLoopMode];   // so that it waits
        for (;;) @autoreleasepool {
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:NSDate.distantFuture];
        }
    }];
    _thread.name = @"trafficlight.hive";
    _told = _effect = -1;
    _heart = [NSUserDefaults.standardUserDefaults integerForKey:kHeartKey];
    if (_heart < 0 || _heart > kHeartLooks) _heart = 0;
    [_thread start];
    return self;
}

- (void)on:(dispatch_block_t)work {
    [self performSelector:@selector(run:) onThread:_thread withObject:[work copy] waitUntilDone:NO];
}

- (void)run:(dispatch_block_t)work { work(); }

- (void)attach:(IOHIDDeviceRef)device {
    id kept = (__bridge id)device;
    [self on:^{ [self open:(__bridge IOHIDDeviceRef)kept]; }];
}

- (void)detach:(IOHIDDeviceRef)device {
    id kept = (__bridge id)device;
    [self on:^{ if (self->_given == (__bridge IOHIDDeviceRef)kept) [self close]; }];
}

- (void)showKeys:(NSArray<NSString *> *)keys whole:(NSString *)state flash:(BOOL)flash {
    NSArray *want = @[@(flash), [keys copy], state ?: DeckDark];
    @synchronized (self) {   // one at a time, or they pile up behind a keyboard that hangs
        _next = want;
        if (_queued) return;
        _queued = YES;
    }
    [self on:^{
        @synchronized (self) {
            self->_want = self->_next;
            self->_queued = NO;
        }
        self->_stop = NO;
        [self sync];
    }];
}

- (void)handBack {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [self on:^{
        self->_stop = YES;
        self->_restored = ^{ dispatch_semaphore_signal(done); };
        if (!self->_busy) [self restore];   // else whoever is busy does it next
    }];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC));
}

// A reference of our own to the same keyboard: the given one answers to the main
// thread's run loop. Opened shared, because MelGeek's configurator may want it too.
- (void)open:(IOHIDDeviceRef)given {
    if (_device) return;
    IOHIDDeviceRef device = IOHIDDeviceCreate(kCFAllocatorDefault, IOHIDDeviceGetService(given));
    if (!device) return;
    if (IOHIDDeviceOpen(device, kIOHIDOptionsTypeNone) != kIOReturnSuccess) { CFRelease(device); return; }
    _device = device;
    _given = (IOHIDDeviceRef)CFRetain(given);
    _shown = nil;
    _effect = -1;
    _missed = 0;
    _felt = NO;
    IOHIDDeviceRegisterInputReportCallback(device, _input, sizeof _input, Input, (__bridge void *)self);
    IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
}

- (void)close {
    [self stopTimers];
    IOHIDDeviceRegisterInputReportCallback(_device, _input, sizeof _input, NULL, NULL);
    IOHIDDeviceUnscheduleFromRunLoop(_device, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    IOHIDDeviceClose(_device, kIOHIDOptionsTypeNone);
    CFRelease(_device);
    CFRelease(_given);
    _device = _given = NULL;
}

- (void)stopTimers {
    [_feeling invalidate];
    [_leaving invalidate];
    _feeling = _leaving = nil;
}

- (void)heard:(NSData *)report {
    if (_asked && !_answer) _answer = HiveAnswer(_asked, report);
    // Told from what it last had, not from what it should have by now: a turn just before
    // that is set would pass for a press.
    if (!_shown || _effect < 0 || !HivePressed(report, (uint8_t)_effect)) return;
    _effect = ((const uint8_t *)report.bytes)[kHeader + kSaysEffect];
    // Whatever came with that effect goes.
    for (NSUInteger i = kBase; i < kKeys; i++) _shown[i] = NSNull.null;
    _heart = (_heart + 1) % (kHeartLooks + 1);
    [NSUserDefaults.standardUserDefaults setInteger:_heart forKey:kHeartKey];
    _pressed = [NSDate date];
    [_leaving invalidate];
    __weak Hive *weak = self;
    _leaving = _heart ? nil : [NSTimer scheduledTimerWithTimeInterval:kFrame repeats:YES block:^(NSTimer *t) { [weak leave]; }];
    [self sync];
}

- (void)leave {
    if (_busy) return;
    NSData *p = HiveHeart(0, -_pressed.timeIntervalSinceNow, _light);
    if (!p) {
        [_leaving invalidate];
        _leaving = nil;
        [self sync];   // back to what these keys had to say
    } else if (![p isEqual:_shown[kKeys]]) {
        _busy = YES;
        _shown[kKeys] = [self send:kSettings[kKeys].set payload:p] ? p : NSNull.null;
        _busy = NO;
        if (_stop) [self restore];
    }
}

// Nil when there is no answer. Waiting runs whatever else is meant for this thread;
// _busy keeps that from asking something in between.
- (NSData *)send:(uint16_t)command payload:(NSData *)payload {
    if (!_device || _missed >= kGiveUpAfter) return nil;
    NSData *r = HiveReport(command, payload);
    _asked = command;
    _answer = nil;
    if (IOHIDDeviceSetReport(_device, kIOHIDReportTypeOutput, 0, r.bytes, (CFIndex)r.length) == kIOReturnSuccess) {
        NSDate *until = [NSDate dateWithTimeIntervalSinceNow:kAnswerIn];
        while (!_answer && _device && until.timeIntervalSinceNow > 0)
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, until.timeIntervalSinceNow, true);
    }
    _asked = 0;
    _missed = _answer ? 0 : _missed + 1;
    return _answer;
}

- (NSData *)askBacklight:(uint8_t)effect {
    return HiveBacklight(effect, [self send:0x06A3 payload:[NSData dataWithBytes:&effect length:1]]);
}

- (NSData *)askBacklightInUse {
    NSData *a = [self send:kAskEffect payload:nil];   // which one, how many, and a list of them
    return a.length > 6 ? [self askBacklight:*(const uint8_t *)a.bytes] : nil;
}

- (NSData *)ask:(NSUInteger)i {
    if (i == kOurs) return [self askBacklight:kOurBacklight[0]];
    if (i == kTheirs) return [self askBacklightInUse];
    uint8_t layer = (uint8_t)kSettings[i].layer;
    NSData *which = [NSData dataWithBytes:&layer length:kSettings[i].layer < 0 ? 0 : 1];
    return HivePutBack(i, [self send:kSettings[i].ask payload:which]);
}

// All of them or nothing. Reading first also makes sure that this is a keyboard that
// speaks the protocol: nothing is written to one that does not.
- (BOOL)noteBefore {
    if (_before) return YES;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSArray *saved = [d arrayForKey:kBeforeKey];
    if (saved.count != kCount) {
        NSMutableArray *now = [NSMutableArray array];
        for (NSUInteger i = 0; i < kCount; i++) {
            NSData *p = [self ask:i];
            if (!p) return NO;
            [now addObject:p];
        }
        saved = now;
        [d setObject:saved forKey:kBeforeKey];
    }
    _before = saved;
    return YES;
}

// How bright it is, and whether someone has been at the knob.
- (BOOL)feel {
    NSData *a = [self send:kAskBig payload:nil];
    if (a.length != 7) return NO;
    int big = ((const uint8_t *)a.bytes)[4];
    if (_felt && big == _big) return YES;
    NSData *lit = [self askBacklightInUse];
    if (!lit) return NO;
    int level = MIN(((const uint8_t *)lit.bytes)[4], 100);
    // Back after a moment without its cable it is as we left it, and only we know that
    // it is darker than it was. Otherwise the keyboard knows best, also when someone set
    // the backlight by other means.
    if (level != Others(_light) || (!_felt && big != _big)) _light = (HiveLight){ level, level, _felt ? _big : big };
    if (_felt) _light = HiveTurn(_light, _big, big);
    _big = big;
    _felt = YES;
    [a getBytes:_power range:NSMakeRange(2, 2)];
    return YES;
}

// Asked afterwards what it made of it: a keyboard that rounds or refuses would
// otherwise look like a knob that never stops turning.
- (void)setBig:(int)big {
    if (big == _big) return;
    uint8_t p[7] = { 0, _power[0], _power[1], (uint8_t)big };
    [self send:kSetBig payload:[NSData dataWithBytes:p length:sizeof p]];
    NSData *a = [self send:kAskBig payload:nil];
    if (a.length == 7) _big = ((const uint8_t *)a.bytes)[4]; else _felt = NO;
}

- (void)tellLevel {
    if (_told == Others(_light)) return;
    _told = Others(_light);
    double level = HiveKeys(_light);
    dispatch_async(dispatch_get_main_queue(), ^{ if (self.onLevel) self.onLevel(level); });
}

- (void)sync {
    if (_busy || !_device || !_want) return;
    if (!_feeling) {
        __weak Hive *weak = self;
        _feeling = [NSTimer scheduledTimerWithTimeInterval:kFeelEvery repeats:YES block:^(NSTimer *t) { [weak sync]; }];
    }
    _busy = YES;
    if ([self feel] && [self noteBefore]) {
        [self tellLevel];
        [self setBig:HiveBig(_light, NO)];
        NSArray *want = HiveSettings(_want[2], [_want[0] boolValue], _want[1], _light);
        if (!_shown) {
            _shown = [NSMutableArray array];
            for (NSUInteger i = 0; i < kCount; i++) [_shown addObject:NSNull.null];
        }
        [self look];
        if (HiveKeysFirst(_want[1])) _spoke = [NSDate date];
        BOOL heart = _heart && (Lately(_pressed) || !Lately(_spoke));
        for (NSUInteger i = 0; i < kCount && !_stop && _device; i++) {
            if (i == kKeys && _leaving) continue;
            NSData *p = i == kKeys && heart ? HiveHeart(_heart, 0, _light) : want[i][1];
            if ((id)p == NSNull.null) {
                if (i != kKeys) continue;
                p = _before[i];
            }
            if ([_shown[i] isEqual:p]) continue;
            // An answer that says no is an answer: asking again would not change it.
            if (![self send:kSettings[i].set payload:p]) break;   // the next call tries again
            _shown[i] = p;
            if (i == kBase) _effect = ((const uint8_t *)p.bytes)[1];
            if (kSettings[i].set == 0x1182) _shown[i + 1] = NSNull.null;   // now on, whatever it was
        }
    }
    _busy = NO;
    if (_stop) [self restore];
}

// Someone may have changed the big light's effect unheard, to one in the colours of the
// states more often than not.
- (void)look {
    if (_looked && -_looked.timeIntervalSinceNow < kLookEvery) return;
    _looked = [NSDate date];
    NSData *is = [self ask:kBase], *ours = _shown[kBase];
    if (!is || (id)ours == NSNull.null) return;
    const uint8_t *a = is.bytes, *b = ours.bytes;
    if (a[1] != b[1] || memcmp(a + 10, b + 10, 3)) _shown[kBase] = NSNull.null;
}

- (void)restore {
    [self putBack];
    if (_restored) _restored();
    _restored = nil;
}

- (void)putBack {
    [self stopTimers];
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSArray *before = _before ?: [d arrayForKey:kBeforeKey];
    if (before.count != kCount || !_device) return;
    _busy = YES;
    _shown = nil;
    _effect = -1;
    BOOL all = _felt || [self feel];
    for (NSUInteger i = 0; i < kCount && all; i++) {
        NSMutableData *p = [before[i] mutableCopy];
        uint8_t level = (uint8_t)Others(_light);   // the knob was theirs to turn
        if (i == kTheirs) [p replaceBytesInRange:NSMakeRange(4, 1) withBytes:&level];
        all = [self send:kSettings[i].set payload:p] != nil;
    }
    if (all) [self setBig:HiveBig(_light, YES)];
    _felt = NO;
    _busy = NO;
    if (!all) return;   // the note stays for the next time
    _before = nil;
    [d removeObjectForKey:kBeforeKey];
}

@end
