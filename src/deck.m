// JSON messages, cut into 64-byte reports: the report's id, a channel, a length,
// then up to 61 bytes of text. We ask, it answers with our number and a newline;
// what you press arrives unasked. The protocol is written down at
// https://github.com/eliBenven/freemicro/blob/main/docs/PROTOCOL.md.
//
// The MADE90 says yes to the message for the big light and does nothing. That light is
// reached another way: src/hive.m.
//
// Nothing here is stored. The protocol can also rewrite the keyboard's files
// and restart it into its bootloader; none of that belongs in a traffic light.

#import "deck.h"
#import "hive.h"
#import "keyboards.h"
#import <IOKit/hid/IOHIDLib.h>
#import <os/log.h>

NSString *const DeckDark   = @"dark";
NSString *const DeckFresh  = @"fresh";
NSString *const DeckPicked = @"picked";

static NSString *const kDeckKey = @"deckEnabled", *const kWholeKey = @"deckShowsWhole";

enum { kUsagePage = 0xFF00, kUsage = 1, kHivePage = 0xFF60, kHiveUsage = 0x61 };
enum { kLitKeys = 6 };
enum { kReportID = 6, kChannelRPC = 2, kReportSize = 64, kHeader = 3 };
enum { kTextSize = kReportSize - kHeader, kLongest = 8192 };
enum { kSolid = 1, kBreath = 4, kShallow = 6 };     // effects, as the keyboard numbers them
static const useconds_t     kPause      = 50 * 1000;   // between messages
static const NSTimeInterval kAnswerIn   = 3;           // a healthy one takes a few ms
static const NSTimeInterval kFade       = 0.25;        // out, and as long in again
static const NSTimeInterval kHeldAtMost = 2, kFrame = 0.03;
static const NSTimeInterval kClickGap   = 0.12;        // between two steps of the knob
static const double         kStickOut   = 0.6, kStickBack = 0.45;   // of its full travel

// Traffic light colours. Red moves because it wants you; so does a fresh finish.
DeckLook DeckLookOf(NSString *state, BOOL whole) {
    if ([state isEqual:@"waiting"])  return (DeckLook){ 0xFF0000, kBreath, 1, 0.8 };
    if ([state isEqual:@"error"])    return (DeckLook){ 0x9000FF, kSolid, 1, 0 };
    if ([state isEqual:DeckFresh])   return (DeckLook){ 0xFFB000, kBreath, 1, 0.8 };
    if ([state isEqual:@"done"])     return (DeckLook){ 0xFFB000, kSolid, 1, 0 };
    if ([state isEqual:@"running"])
        return whole ? (DeckLook){ 0x00FF00, kShallow, 1, 0.3 } : (DeckLook){ 0x00FF00, kSolid, 1, 0 };
    if ([state isEqual:DeckPicked])  return (DeckLook){ 0xFFFFFF, kSolid, 1, 0 };
    if ([state isEqual:@"idle"])     return (DeckLook){ 0xFFFFFF, kSolid, 0.2, 0 };
    return (DeckLook){ 0, 0, 0, 0 };
}

// By its colour, because the MADE90 showed no difference between brightnesses.
static int Darker(int color, double level) {
    int out = 0;
    for (int part = 0; part < 24; part += 8) out |= (int)lround((color >> part & 0xFF) * level) << part;
    return out;
}

NSDictionary *DeckKeysMessage(NSArray<NSString *> *states, double level, NSUInteger dipped, double rest) {
    NSMutableArray *keys = [NSMutableArray array];
    for (NSUInteger i = 0; i < kLitKeys; i++) {
        DeckLook l = DeckLookOf(i < states.count ? states[i] : DeckDark, NO);
        BOOL lit = l.level > 0;
        l.level *= level;
        if (i + 1 == dipped) l.level *= rest, l.effect = kSolid;
        // sk and sa would spread one key's colour over the board and the big light.
        [keys addObject:@{ @"id": @(i), @"c": @(Darker(l.color, l.level)), @"b": @(lit ? 1 : 0), @"e": @(l.effect),
                           @"s": @(l.speed), @"sk": @0, @"sa": @0 }];
    }
    return @{ @"method": @"v.oai.thstatus", @"params": keys };
}

double DeckRest(NSTimeInterval since, NSTimeInterval up) {
    up = MIN(MAX(up, kFade), kHeldAtMost);
    return since < kFade ? 1 - since / kFade : since < up ? 0 : MIN((since - up) / kFade, 1);
}

NSDictionary *DeckWholeMessage(NSString *state) {
    DeckLook l = DeckLookOf(state, YES);
    return @{ @"method": @"v.oai.rgbcfg", @"params": @{
        @"ambient": @{ @"e": @(l.effect), @"b": @(l.level), @"s": @(l.speed), @"m": @0, @"c": @(l.color) },
        @"keys":    @{ @"e": @0, @"b": @0, @"s": @0, @"m": @0, @"c": @0 } } };
}

NSArray<NSData *> *DeckReports(NSDictionary *message, NSUInteger number) {
    NSMutableDictionary *m = [message mutableCopy];
    m[@"id"] = @(number);
    NSData *text = [NSJSONSerialization dataWithJSONObject:m options:NSJSONWritingSortedKeys error:NULL];
    NSMutableArray *out = [NSMutableArray array];
    for (NSUInteger at = 0; at < text.length; at += kTextSize) {
        NSUInteger n = MIN((NSUInteger)kTextSize, text.length - at);
        uint8_t r[kReportSize] = { kReportID, kChannelRPC, (uint8_t)n };
        [text getBytes:r + kHeader range:NSMakeRange(at, n)];
        [out addObject:[NSData dataWithBytes:r length:sizeof r]];
    }
    return out;
}

NSArray<NSDictionary *> *DeckRead(NSMutableData *pending, NSData *report) {
    const uint8_t *r = report.bytes;
    if (report.length < kHeader || r[0] != kReportID || r[1] != kChannelRPC ||
        r[2] > report.length - kHeader) return @[];
    [pending appendBytes:r + kHeader length:r[2]];
    NSMutableArray *out = [NSMutableArray array];
    for (;;) {
        const uint8_t *text = pending.bytes, *end = memchr(text, '\n', pending.length);
        if (!end) break;
        NSUInteger n = (NSUInteger)(end - text);
        id m = [NSJSONSerialization JSONObjectWithData:[pending subdataWithRange:NSMakeRange(0, n)]
                                               options:0 error:NULL];
        if ([m isKindOfClass:NSDictionary.class]) [out addObject:m];
        [pending replaceBytesInRange:NSMakeRange(0, n + 1) withBytes:NULL length:0];
    }
    if (pending.length > kLongest) pending.length = 0;   // no newline is ever coming
    return out;
}

// The MADE90 shortens the names in what it sends by itself, though not in answers.
static NSDictionary *Params(NSDictionary *message, NSString *method) {
    NSDictionary *p = message[@"params"] ?: message[@"p"];
    return [message[@"method"] ?: message[@"m"] isEqual:method] && [p isKindOfClass:NSDictionary.class] ? p : nil;
}

// The names are where the MADE90 has these keys on its number pad, so each key
// does what it does when src/pad.m has the pad: 1-6 open the sessions they show,
// and the rest are the digits and signs printed on them.
NSString *DeckKey(NSDictionary *message) {
    NSDictionary *p = Params(message, @"v.oai.hid");
    NSString *k = p[@"k"];
    if (![k isKindOfClass:NSString.class]) return nil;
    // A click of the knob is over at once; press and release mean nothing there. The
    // names are the wrong way round on the MADE90: clockwise sends ENC_CC.
    if ([k isEqual:@"ENC_CC"]) return @"cw";
    if ([k isEqual:@"ENC_CW"]) return @"ccw";
    if (![p[@"act"] isEqual:@1]) return nil;
    return @{ @"AG00": @"1", @"AG01": @"2", @"AG02": @"3", @"AG03": @"4", @"AG04": @"5", @"AG05": @"6",
              @"ACT06": @".", @"ACT07": @"*", @"ACT08": @"-", @"ACT09": @"+",
              // ACT11 is the other half of a wide ACT10 on the Codex Micro, and
              // sent along with it; the MADE90 has it on no key at all.
              @"ACT10": @"0", @"ACT12": @"enter", @"ENC_CLK": @"enter" }[k];
}

BOOL DeckLetGo(NSDictionary *message) {
    NSDictionary *key = Params(message, @"v.oai.hid"), *stick = Params(message, @"v.oai.rad");
    return [key[@"act"] isEqual:@0] || ([stick[@"d"] isKindOfClass:NSNumber.class] && [stick[@"d"] doubleValue] < kStickBack);
}

// The stick reports how far (0-1) and which way (0-1 of a turn, clockwise from the
// right). On the MADE90 it is four keys of the number pad.
NSString *DeckStick(NSDictionary *message, BOOL *held) {
    NSDictionary *p = Params(message, @"v.oai.rad");
    if (![p[@"a"] isKindOfClass:NSNumber.class] || ![p[@"d"] isKindOfClass:NSNumber.class]) return nil;
    double far = [p[@"d"] doubleValue], way = [p[@"a"] doubleValue];
    if (far < kStickBack) *held = NO;
    if (*held || far < kStickOut || !(way >= 0 && way <= 1)) return nil;
    *held = YES;
    return @[@"9", @"8", @"7", @"/"][(NSUInteger)lround(way * 4) % 4];   // right, down, left, up
}

// A flick of the wrist is seven clicks in a third of a second. Taken one by one they
// would run the light round all keys and back to where it was, too fast to see.
BOOL DeckClick(DeckKnob *knob, NSInteger way, NSTimeInterval now) {
    if (way == knob->way && now - knob->at < kClickGap) return NO;
    *knob = (DeckKnob){ way, now };
    return YES;
}

@implementation Deck {
    IOHIDManagerRef _manager;
    Hive *_hive;
    IOHIDDeviceRef _device;
    const Keyboard *_keyboard;
    BOOL _open;
    uint8_t _input[kReportSize];
    NSMutableData *_pending;
    BOOL _stickOut;
    // Writing blocks for as long as the keyboard likes, and one that has hung never
    // lets go. So: one message at a time, off the main thread, on a queue that is
    // abandoned with the connection it belongs to.
    dispatch_queue_t _writes;
    BOOL _writing, _closing;
    NSUInteger _connection, _number;
    NSDate *_unanswered;           // when we asked the first thing it has not answered
    NSDate *_asked;                // and the latest
    NSArray *_keys;                // all nine
    NSDictionary *_keysShown;      // the message
    NSString *_whole, *_wholeShown;
    os_log_t _log;
    BOOL _flash;
    double _level;                 // see onLevel in src/hive.h
    NSUInteger _dipped;            // the key that was pressed, or 0
    NSDate *_dippedAt, *_upAt;
    BOOL _down;                    // some key is
    DeckKnob _knob;
    NSTimer *_fading;
}

static void Arrived(void *ctx, IOReturn r, void *sender, IOHIDDeviceRef device) {
    [(__bridge Deck *)ctx attach:device];
}

static void Left(void *ctx, IOReturn r, void *sender, IOHIDDeviceRef device) {
    [(__bridge Deck *)ctx detach:device];
}

static void Input(void *ctx, IOReturn r, void *sender, IOHIDReportType type,
                  uint32_t reportID, uint8_t *bytes, CFIndex length) {
    if (r == kIOReturnSuccess && length > 0)
        [(__bridge Deck *)ctx heard:[NSData dataWithBytes:bytes length:(NSUInteger)length]];
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _pending = [NSMutableData data];
    _hive = [[Hive alloc] init];
    _level = 1;
    _log = os_log_create("io.github.ale256.trafficlight", "keyboard");
    __weak Deck *weak = self;
    _hive.onLevel = ^(double level) { [weak dimTo:level]; };
    _manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    NSMutableArray *known = [NSMutableArray array];
    for (const Keyboard *k = kKeyboards; k->name; k++) {
        if (!k->agentKeys) continue;
        [known addObject:@{ @kIOHIDVendorIDKey: @(k->vendor), @kIOHIDProductIDKey: @(k->product),
                            @kIOHIDPrimaryUsagePageKey: @(kUsagePage), @kIOHIDPrimaryUsageKey: @(kUsage) }];
        if (!k->plainProduct) continue;
        for (NSArray *id_ in @[@[@(k->vendor), @(k->product)], @[@(k->plainVendor), @(k->plainProduct)]])
            [known addObject:@{ @kIOHIDVendorIDKey: id_[0], @kIOHIDProductIDKey: id_[1],
                                @kIOHIDPrimaryUsagePageKey: @(kHivePage), @kIOHIDPrimaryUsageKey: @(kHiveUsage) }];
    }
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
- (BOOL)live { return _open; }
- (BOOL)silent { return _open && _unanswered && -_unanswered.timeIntervalSinceNow > kAnswerIn; }
- (NSString *)keyboardName { return _keyboard ? @(_keyboard->name) : nil; }

- (BOOL)enabled { return [NSUserDefaults.standardUserDefaults boolForKey:kDeckKey]; }

- (void)setEnabled:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:kDeckKey];
    if (on) [self take]; else [self handBack];
}

- (BOOL)showsWhole {
    NSNumber *set = [NSUserDefaults.standardUserDefaults objectForKey:kWholeKey];
    return !set || set.boolValue;
}

- (void)setShowsWhole:(BOOL)on { [NSUserDefaults.standardUserDefaults setBool:on forKey:kWholeKey]; }

- (void)attach:(IOHIDDeviceRef)device {
    NSNumber *page = (__bridge NSNumber *)IOHIDDeviceGetProperty(device, CFSTR(kIOHIDPrimaryUsagePageKey));
    NSNumber *vendor = (__bridge NSNumber *)IOHIDDeviceGetProperty(device, CFSTR(kIOHIDVendorIDKey));
    NSNumber *product = (__bridge NSNumber *)IOHIDDeviceGetProperty(device, CFSTR(kIOHIDProductIDKey));
    const Keyboard *keyboard = KeyboardFor(vendor.unsignedShortValue, product.unsignedShortValue);
    if (page.intValue == kHivePage) {
        [_hive attach:device];
        // Switched to its standard mode, or off while it was unplugged: it still wears
        // our colours, and would for as long as nobody told it otherwise.
        if (!keyboard || !self.enabled) [_hive handBack];
        return;
    }
    if (_device || !keyboard) return;
    _keyboard = keyboard;
    _device = (IOHIDDeviceRef)CFRetain(device);
    [self take];
}

- (void)detach:(IOHIDDeviceRef)device {
    if (!device) return;
    if (device != _device) { [_hive detach:device]; return; }
    [self letGo];
    _closing = NO;   // a returning keyboard is a new device
    CFRelease(_device);
    _device = NULL;
    _keyboard = NULL;
}

// Seized, so that nobody else paints these lights or hears these keys meanwhile.
// It is an interface of its own: ordinary typing does not pass through it.
- (void)take {
    if (!_device || _open || _closing || !self.enabled) return;
    if (IOHIDDeviceOpen(_device, kIOHIDOptionsTypeSeizeDevice) != kIOReturnSuccess) return;
    _open = YES;
    _connection++;
    _writes = dispatch_queue_create("trafficlight.deck", DISPATCH_QUEUE_SERIAL);
    IOHIDDeviceRegisterInputReportCallback(_device, _input, sizeof _input, Input, (__bridge void *)self);
    IOHIDDeviceScheduleWithRunLoop(_device, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    [self sync];
}

// Closing waits for a write in progress, so it queues up behind one.
- (void)letGo {
    if (!_open) return;
    IOHIDDeviceRef device = (IOHIDDeviceRef)CFRetain(_device);
    NSUInteger connection = ++_connection;
    IOHIDDeviceRegisterInputReportCallback(_device, _input, sizeof _input, NULL, NULL);
    IOHIDDeviceUnscheduleFromRunLoop(_device, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    dispatch_async(_writes, ^{
        IOHIDDeviceClose(device, kIOHIDOptionsTypeSeizeDevice);
        CFRelease(device);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (connection == self->_connection) self->_closing = NO;
        });
    });
    _closing = YES;
    _open = _writing = _stickOut = _down = NO;
    _unanswered = _asked = nil;
    _keysShown = nil;
    _wholeShown = nil;
    _pending.length = 0;
}

- (void)showKeys:(NSArray<NSString *> *)keys whole:(NSString *)state flash:(BOOL)flash {
    [self take];   // another program may have had it until now
    _keys = [keys copy];
    _flash = flash;
    _whole = [state copy];
    if (!_open) return;
    [self showRest];
    // Asked and not answered: it may have missed it, so say it all again.
    if (self.silent && -_asked.timeIntervalSinceNow > kAnswerIn) _keysShown = nil, _wholeShown = nil;
    [self sync];
}

// The keys above six have no brightness of their own, so a pressed one shows the
// backlight meanwhile.
- (void)showRest {
    NSMutableArray *rest = [NSMutableArray array];
    for (NSUInteger i = kLitKeys; i < _keys.count; i++) [rest addObject:i + 1 == _dipped ? DeckDark : _keys[i]];
    [_hive showKeys:rest whole:self.showsWhole ? _whole : nil flash:_flash];
}

- (void)dimTo:(double)level {
    _level = level;
    [self sync];
}

- (double)rest {
    NSTimeInterval since = -_dippedAt.timeIntervalSinceNow;
    return DeckRest(since, _upAt ? [_upAt timeIntervalSinceDate:_dippedAt] : since);
}

// By a timer, because the first and the darkest moment look like no change at all.
- (void)dip:(NSUInteger)key {
    if (!_open || !key || key > _keys.count) return;
    _dippedAt = [NSDate date];
    _upAt = _down ? nil : _dippedAt;
    _dipped = key;
    [self showRest];
    [_fading invalidate];
    __weak Deck *weak = self;
    _fading = [NSTimer timerWithTimeInterval:kFrame repeats:YES block:^(NSTimer *timer) {
        if (weak) [weak fade]; else [timer invalidate];
    }];
    [NSRunLoop.mainRunLoop addTimer:_fading forMode:NSRunLoopCommonModes];
}

- (void)fade {
    if (-_dippedAt.timeIntervalSinceNow > kFade && self.rest >= 1) {
        [_fading invalidate];
        _fading = nil;
        _dipped = 0;
        if (_open) [self showRest];
    }
    [self sync];
}

// Whatever changed while a message was on its way goes out after it, in its
// latest version only.
- (void)sync {
    if (!_open || _writing) return;
    NSDictionary *next = nil;
    NSDictionary *keys = _keys ? DeckKeysMessage(_keys, _level, _dipped, _dipped ? self.rest : 1) : nil;
    if (keys && ![keys isEqual:_keysShown]) {
        next = _keysShown = keys;
    } else if (_whole && ![_whole isEqual:_wholeShown]) {
        _wholeShown = _whole;
        next = DeckWholeMessage(_whole);
    }
    if (next) [self send:next then:^{ [self sync]; }];
}

- (void)send:(NSDictionary *)message then:(dispatch_block_t)then {
    NSArray<NSData *> *reports = DeckReports(message, _number++ % 999);
    IOHIDDeviceRef device = (IOHIDDeviceRef)CFRetain(_device);
    NSUInteger connection = _connection;
    _writing = YES;
    _asked = [NSDate date];
    if (!_unanswered) _unanswered = _asked;
    dispatch_async(_writes, ^{
        BOOL ok = YES;
        for (NSData *r in reports)
            ok = ok && IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, kReportID, r.bytes,
                                            (CFIndex)r.length) == kIOReturnSuccess;
        CFRelease(device);
        usleep(kPause);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (connection != self->_connection) return;   // since unplugged
            self->_writing = NO;
            // Forget what we think is showing, and the next tick says it again.
            if (ok) then(); else self->_keysShown = nil, self->_wholeShown = nil;
        });
    });
}

- (void)heard:(NSData *)report {
    for (NSDictionary *m in DeckRead(_pending, report)) {
        _unanswered = nil;   // it is alive, whatever this is about
        if (DeckLetGo(m)) _down = NO, _upAt = _upAt ?: [NSDate date];
        NSString *key = DeckKey(m) ?: DeckStick(m, &_stickOut);
        // To see what else it says:
        // log show --last 1h --predicate 'subsystem == "io.github.ale256.trafficlight"'
        if (!key && !DeckLetGo(m) && !m[@"result"] && !Params(m, @"v.oai.rad"))
            os_log(_log, "unknown to us: %{public}@", m);
        if (!key) continue;
        _down = ![key hasSuffix:@"cw"];
        if ([key hasSuffix:@"cw"]) {
            NSInteger way = [key isEqual:@"cw"] ? 1 : -1;
            if (DeckClick(&_knob, way, NSProcessInfo.processInfo.systemUptime) && self.onTurn) self.onTurn(way);
        } else if (self.onKey) self.onKey(key);
        if (!_open) return;   // a key may switch us off
    }
}

// The protocol cannot ask what the lights of the keys were before, so dark is what we
// leave, which is also what ChatGPT leaves. Waits a moment for the keyboard, not longer:
// one that has hung must not keep the app from quitting.
- (void)handBack {
    if (!_open) return;
    [_hive handBack];
    IOHIDDeviceRef device = (IOHIDDeviceRef)CFRetain(_device);
    NSMutableArray<NSData *> *reports = [NSMutableArray array];
    [reports addObjectsFromArray:DeckReports(DeckKeysMessage(@[], 1, 0, 1), _number++ % 999)];
    [reports addObjectsFromArray:DeckReports(DeckWholeMessage(DeckDark), _number++ % 999)];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(_writes, ^{
        for (NSData *r in reports)
            if (IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, kReportID, r.bytes,
                                     (CFIndex)r.length) != kIOReturnSuccess) break;
        CFRelease(device);
    });
    dispatch_queue_t writes = _writes;
    [self letGo];
    dispatch_time_t atMost = dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC);
    dispatch_async(writes, ^{ dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, atMost);
}

@end
