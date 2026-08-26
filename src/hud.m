// TrafficLight HUD — the desktop floating window.
//
// Reads nothing on its own: the Controller hands it the same session array the
// menu bar just rendered, twice a second. A non-activating panel, so it never
// steals focus, follows you across Spaces, and survives full screen. Drag it
// from anywhere; click a row to reveal that session's directory.

#import "hud.h"
#import "strings.h"

static const CGFloat kWidth  = 280;
static const CGFloat kRowH   = 26;
static const CGFloat kHeadH  = 22;
static const CGFloat kGroupH = 18;   // the "which app" line above a block of rows
static const CGFloat kPad    = 8;
static const NSUInteger kMaxRows = 10;
static const NSTimeInterval kBlinkFor = 6;   // matches the menu bar's blink window

static NSString *const kVisibleKey = @"HUDVisible";
static NSString *const kEmptyKey   = @"HUDHideWhenEmpty";
static NSString *const kTopLeftKey = @"HUDTopLeft";   // stored as a string, see NSStringFromPoint

static NSColor *ColorFor(NSString *state) {
    if ([state isEqualToString:@"waiting"]) return NSColor.systemRedColor;
    if ([state isEqualToString:@"error"])   return NSColor.systemPurpleColor;
    if ([state isEqualToString:@"done"])    return NSColor.systemYellowColor;
    if ([state isEqualToString:@"running"]) return NSColor.systemGreenColor;
    if ([state isEqualToString:@"stale"])   return NSColor.systemGrayColor;
    return NSColor.systemGrayColor;
}

// Every bit of text and every hairline on the panel. The HUD material follows
// the system appearance — it is a pale panel in Light Mode — so none of this
// can be a hardcoded white: labelColor flips with the appearance and stays
// legible against either background.
static NSColor *Ink(CGFloat alpha) {
    return [NSColor.labelColor colorWithAlphaComponent:alpha];
}

static BOOL Busy(NSString *state) {
    return [state isEqualToString:@"waiting"] || [state isEqualToString:@"error"] ||
           [state isEqualToString:@"done"]    || [state isEqualToString:@"running"];
}

static NSString *AgentOf(NSDictionary *session) {
    NSString *agent = session[@"agent"];
    return agent.length ? agent : @"?";
}

// One block per app, without losing the urgency order the reader already sorted
// by: a group takes the place of its most urgent session, and inside a group
// nothing moves. So the top block is still the one shouting loudest, and a
// second session of the same app sits with its own kind instead of wherever its
// clock happened to put it.
static NSArray<NSArray<NSDictionary *> *> *GroupByAgent(NSArray<NSDictionary *> *sessions) {
    NSMutableArray<NSString *> *order = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableArray *> *byAgent = [NSMutableDictionary dictionary];
    for (NSDictionary *s in sessions) {
        NSString *agent = AgentOf(s);
        NSMutableArray *block = byAgent[agent];
        if (!block) {
            block = [NSMutableArray array];
            byAgent[agent] = block;
            [order addObject:agent];
        }
        [block addObject:s];
    }
    NSMutableArray *groups = [NSMutableArray array];
    for (NSString *agent in order) [groups addObject:byAgent[agent]];
    return groups;
}

// A lit dot: a soft halo around a solid core, so it reads as glowing rather
// than printed. alpha carries the blink.
static void DrawDot(NSPoint c, NSColor *color, CGFloat alpha) {
    [[color colorWithAlphaComponent:alpha * 0.22] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - 7, c.y - 7, 14, 14)] fill];
    [[color colorWithAlphaComponent:alpha] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - 4, c.y - 4, 8, 8)] fill];
}

static NSDictionary *Attrs(NSFont *font, NSColor *color) {
    NSMutableParagraphStyle *p = [[NSMutableParagraphStyle alloc] init];
    p.lineBreakMode = NSLineBreakByTruncatingTail;
    return @{NSFontAttributeName: font, NSForegroundColorAttributeName: color,
             NSParagraphStyleAttributeName: p};
}

static CGFloat Draw(NSString *s, NSRect box, NSDictionary *attrs) {
    if (!s.length) return 0;
    [s drawInRect:box withAttributes:attrs];
    return [s sizeWithAttributes:attrs].width;
}

#pragma mark - one session

@interface HUDRow : NSView
@property (nonatomic, copy) NSString *state, *title, *agent, *status, *cwd;
@property (nonatomic, copy) NSString *path;          // this session's state file
// The name prompt needs both halves: what you called it, and what it falls
// back to. `title` is whichever one is currently showing.
@property (nonatomic, copy) NSString *project, *name;
@property (nonatomic, weak) NSMenu *sharedMenu;      // the panel-wide items
@property (nonatomic) CGFloat dotAlpha;
@end

@implementation HUDRow {
    NSPoint _down;
    BOOL _hover;
}

- (BOOL)isFlipped { return YES; }

// Redraw only on an actual change — this view is refreshed twice a second.
#define SETTER(Name, name) \
    - (void)set##Name:(NSString *)v { \
        if (v == _##name || [_##name isEqualToString:v]) return; \
        _##name = [v copy]; self.needsDisplay = YES; }
SETTER(State, state)
SETTER(Title, title)
SETTER(Agent, agent)
SETTER(Status, status)
#undef SETTER

// Ink() resolves against whatever appearance is current while drawing, so a
// switch between Light and Dark has to redraw — these views only repaint on a
// content change otherwise.
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}

- (void)setDotAlpha:(CGFloat)a {
    if (fabs(a - _dotAlpha) < 0.01) return;
    _dotAlpha = a; self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = self.bounds;
    if (_hover) {
        [Ink(0.10) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 2, 1)
                                         xRadius:5 yRadius:5] fill];
    }

    CGFloat mid = NSMidY(b);
    DrawDot(NSMakePoint(NSMinX(b) + 14, mid), ColorFor(self.state),
            self.dotAlpha > 0 ? self.dotAlpha : 1);

    // Status hugs the right edge; whatever is left over belongs to the title.
    NSDictionary *statusAttrs = Attrs([NSFont systemFontOfSize:10.5],
                                      Ink(0.55));
    CGFloat statusW = MIN([self.status sizeWithAttributes:statusAttrs].width, 110);
    NSRect statusBox = NSMakeRect(NSMaxX(b) - kPad - statusW, mid - 7, statusW, 14);
    Draw(self.status, statusBox, statusAttrs);

    CGFloat x = NSMinX(b) + 26, avail = NSMinX(statusBox) - 6 - x;
    NSDictionary *titleAttrs = Attrs([NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
                                     Ink(0.92));
    CGFloat titleW = MIN([self.title sizeWithAttributes:titleAttrs].width, avail);
    Draw(self.title, NSMakeRect(x, mid - 8, titleW, 16), titleAttrs);

    // The agent name only shows if the project name left room for it.
    NSDictionary *agentAttrs = Attrs([NSFont systemFontOfSize:9.5],
                                     Ink(0.35));
    CGFloat agentW = [self.agent sizeWithAttributes:agentAttrs].width;
    if (avail - titleW - 6 >= agentW)
        Draw(self.agent, NSMakeRect(x + titleW + 6, mid - 6, agentW, 13), agentAttrs);
}

#pragma mark mouse

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *t in self.trackingAreas) [self removeTrackingArea:t];
    [self addTrackingArea:[[NSTrackingArea alloc]
        initWithRect:self.bounds
             options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways
               owner:self userInfo:nil]];
}

- (void)mouseEntered:(NSEvent *)e { _hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e  { _hover = NO;  self.needsDisplay = YES; }

// A row swallows mouseDown (otherwise the window would drag out from under the
// click), so it has to hand a real drag back to the window itself.
- (void)mouseDown:(NSEvent *)e { _down = e.locationInWindow; }
- (void)mouseDragged:(NSEvent *)e { [self.window performWindowDragWithEvent:e]; }

- (void)mouseUp:(NSEvent *)e {
    NSPoint p = e.locationInWindow;
    if (fabs(p.x - _down.x) > 3 || fabs(p.y - _down.y) > 3) return;  // that was a drag
    [self reveal:nil];
}

// Right-click acts on this row first, then offers the panel-wide items.
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSMenu *m = [[NSMenu alloc] init];
    NSMenuItem *dismiss = [[NSMenuItem alloc] initWithTitle:
        [NSString stringWithFormat:TLStr(@"Dismiss %@"), self.title ?: @"?"]
        action:@selector(dismiss:) keyEquivalent:@""];
    dismiss.target = self;
    [m addItem:dismiss];
    NSMenuItem *rename = [[NSMenuItem alloc] initWithTitle:TLStr(@"Rename…")
                                                    action:@selector(rename:) keyEquivalent:@""];
    rename.target = self;
    [m addItem:rename];
    NSMenuItem *reveal = [[NSMenuItem alloc] initWithTitle:TLStr(@"Reveal in Finder")
                                                    action:@selector(reveal:) keyEquivalent:@""];
    reveal.target = self;
    reveal.enabled = self.cwd.length > 0;
    [m addItem:reveal];
    [m addItem:NSMenuItem.separatorItem];
    // Copies, because an NSMenuItem can only belong to one menu at a time.
    for (NSMenuItem *item in self.sharedMenu.itemArray) [m addItem:[item copy]];
    return m;
}

// The name is kept beside the state file, not in it, so the next hook `tl`
// writes doesn't wipe it.
- (void)rename:(id)sender {
    PromptRename(self.path, self.project, self.name);
}

- (void)reveal:(id)sender {
    if (self.cwd.length)
        [NSWorkspace.sharedWorkspace selectFile:nil inFileViewerRootedAtPath:self.cwd];
}

// Deleting the file just dismisses the light. A session that is still alive
// gets a new one the next time it fires a hook — which is the point: the light
// comes back when there is something new to say.
- (void)dismiss:(id)sender {
    if (self.path.length) [NSFileManager.defaultManager removeItemAtPath:self.path error:NULL];
}

@end

#pragma mark - one app

/// The line above a block of rows: which app they belong to, and how many
/// sessions it has. Like the chrome, it deliberately handles no mouse events,
/// so the panel still drags from anywhere between the rows.
@interface HUDHeader : NSView
@property (nonatomic, copy) NSString *title;
@property (nonatomic) NSUInteger count;
@end

@implementation HUDHeader

- (BOOL)isFlipped { return YES; }

- (void)setTitle:(NSString *)t {
    if (t == _title || [_title isEqualToString:t]) return;
    _title = [t copy]; self.needsDisplay = YES;
}

- (void)setCount:(NSUInteger)c {
    if (c == _count) return;
    _count = c; self.needsDisplay = YES;
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = self.bounds;
    CGFloat mid = NSMidY(b);

    NSDictionary *num = Attrs([NSFont systemFontOfSize:9.5], Ink(0.30));
    NSString *n = [NSString stringWithFormat:@"%lu", (unsigned long)self.count];
    CGFloat nw = [n sizeWithAttributes:num].width;
    Draw(n, NSMakeRect(NSMaxX(b) - 6 - nw, mid - 7, nw, 13), num);

    // Upper case and dimmed, the same voice the panel's own title speaks in —
    // a label for the block below, never something you mistake for a light.
    NSDictionary *attrs = Attrs([NSFont systemFontOfSize:9.5 weight:NSFontWeightSemibold],
                                Ink(0.45));
    CGFloat room = NSWidth(b) - 12 - nw - 20;
    CGFloat w = MIN([self.title sizeWithAttributes:attrs].width, room);
    Draw(self.title, NSMakeRect(NSMinX(b) + 6, mid - 7, w, 13), attrs);

    // A hairline carries the eye from the label to the count, so the block
    // reads as one thing without being boxed in.
    CGFloat x = NSMinX(b) + 6 + w + 8, end = NSMaxX(b) - 6 - nw - 8;
    if (end > x) {
        [Ink(0.08) setFill];
        NSRectFill(NSMakeRect(x, floor(mid), end - x, 1));
    }
}

@end

#pragma mark - the panel's own chrome

/// Background plus header. Deliberately does not handle mouseDown, so
/// movableByWindowBackground drags the panel from any empty spot.
@interface HUDChrome : NSView
@property (nonatomic, copy) NSString *summary;
@property (nonatomic, copy) NSString *placeholder;   // shown when there are no rows
@end

@implementation HUDChrome

- (BOOL)isFlipped { return YES; }

- (void)setSummary:(NSString *)s {
    if ([_summary isEqualToString:s]) return;
    _summary = [s copy]; self.needsDisplay = YES;
}

- (void)setPlaceholder:(NSString *)s {
    if (_placeholder == s || [_placeholder isEqualToString:s]) return;
    _placeholder = [s copy]; self.needsDisplay = YES;
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = self.bounds;
    NSDictionary *dim = Attrs([NSFont systemFontOfSize:10 weight:NSFontWeightSemibold],
                              Ink(0.42));
    Draw(@"TRAFFICLIGHT", NSMakeRect(kPad + 6, kPad + 3, 120, 13), dim);

    NSDictionary *right = Attrs([NSFont systemFontOfSize:10],
                                Ink(0.42));
    CGFloat w = MIN([self.summary sizeWithAttributes:right].width, 130);
    Draw(self.summary, NSMakeRect(NSMaxX(b) - kPad - 6 - w, kPad + 3, w, 13), right);

    [Ink(0.10) setFill];
    NSRectFill(NSMakeRect(kPad, kPad + kHeadH - 4, NSWidth(b) - 2 * kPad, 1));

    // The panel outline lives here rather than on the backdrop's layer: a
    // CALayer colour is resolved once at assignment and would keep the old
    // appearance's white after a switch to Light Mode.
    [Ink(0.12) setStroke];
    NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5)
                                                        xRadius:11.5 yRadius:11.5];
    edge.lineWidth = 1;
    [edge stroke];

    if (self.placeholder.length) {
        NSDictionary *a = Attrs([NSFont systemFontOfSize:11.5],
                                Ink(0.4));
        Draw(self.placeholder, NSMakeRect(kPad + 6, kPad + kHeadH + 8,
                                          NSWidth(b) - 2 * (kPad + 6), 16), a);
    }
}

@end

#pragma mark - controller

@implementation HUD {
    NSPanel   *_panel;
    HUDChrome *_chrome;
    NSMutableArray<HUDRow *> *_rows;
    NSMutableArray<HUDHeader *> *_heads;
    NSMenu    *_menu;
    BOOL       _restoring;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    [NSUserDefaults.standardUserDefaults registerDefaults:@{kVisibleKey: @YES, kEmptyKey: @NO}];
    _rows = [NSMutableArray array];
    _heads = [NSMutableArray array];
    [self build];
    if ([NSUserDefaults.standardUserDefaults boolForKey:kVisibleKey]) [self show];
    return self;
}

- (void)build {
    NSRect frame = NSMakeRect(0, 0, kWidth, kPad * 2 + kHeadH + kRowH);
    _panel = [[NSPanel alloc] initWithContentRect:frame
                                        styleMask:NSWindowStyleMaskBorderless |
                                                  NSWindowStyleMaskNonactivatingPanel
                                          backing:NSBackingStoreBuffered defer:NO];
    _panel.opaque = NO;
    _panel.backgroundColor = NSColor.clearColor;
    _panel.hasShadow = YES;
    _panel.movableByWindowBackground = YES;
    _panel.hidesOnDeactivate = NO;
    _panel.floatingPanel = YES;
    // Set after floatingPanel, which would otherwise reset it. Floating sits
    // above ordinary windows but below the menu bar, which is where a HUD
    // belongs — status level would cover the menu bar if dragged up there.
    _panel.level = NSFloatingWindowLevel;
    _panel.becomesKeyOnlyIfNeeded = YES;
    _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                NSWindowCollectionBehaviorStationary |
                                NSWindowCollectionBehaviorFullScreenAuxiliary |
                                NSWindowCollectionBehaviorIgnoresCycle;

    NSVisualEffectView *fx = [[NSVisualEffectView alloc] initWithFrame:frame];
    fx.material = NSVisualEffectMaterialHUDWindow;
    fx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    fx.state = NSVisualEffectStateActive;
    fx.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    fx.wantsLayer = YES;
    fx.layer.cornerRadius = 12;
    fx.layer.masksToBounds = YES;   // border is stroked by HUDChrome, see above
    _panel.contentView = fx;

    _chrome = [[HUDChrome alloc] initWithFrame:fx.bounds];
    _chrome.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [fx addSubview:_chrome];

    _menu = [[NSMenu alloc] init];
    [_menu addItemWithTitle:TLStr(@"Hide the panel") action:@selector(toggleHUD) keyEquivalent:@""];
    [_menu addItem:NSMenuItem.separatorItem];
    [_menu addItemWithTitle:TLStr(@"Dismiss every light") action:@selector(clearAll) keyEquivalent:@""];
    [_menu addItemWithTitle:TLStr(@"Quit TrafficLight") action:@selector(quit) keyEquivalent:@""];
    _chrome.menu = _menu;

    [self restorePosition];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(panelMoved)
                                               name:NSWindowDidMoveNotification object:_panel];
}

- (void)setMenuTarget:(id)target {
    _menuTarget = target;
    for (NSMenuItem *mi in _menu.itemArray) mi.target = target;
}

#pragma mark position

- (NSPoint)topLeft {
    NSRect f = _panel.frame;
    return NSMakePoint(NSMinX(f), NSMaxY(f));
}

// Height changes as sessions come and go; the top edge is what should stay put.
- (void)setHeight:(CGFloat)h {
    NSRect f = _panel.frame;
    if (fabs(NSHeight(f) - h) < 0.5) return;
    CGFloat top = NSMaxY(f);
    _restoring = YES;   // this move is ours, not the user's — don't save it
    [_panel setFrame:NSMakeRect(NSMinX(f), top - h, kWidth, h) display:YES];
    _restoring = NO;
}

- (void)restorePosition {
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:kTopLeftKey];
    NSPoint p = NSZeroPoint;
    BOOL usable = NO;
    if (saved.length) {
        // A saved spot is only usable if the screen it was on still exists —
        // unplugging a monitor would otherwise strand the panel out of reach.
        p = NSPointFromString(saved);
        for (NSScreen *s in NSScreen.screens)
            if (NSPointInRect(p, NSInsetRect(s.visibleFrame, -20, -20))) usable = YES;
    }
    if (!usable) {   // first run: top right of the screen that has the menu bar
        NSRect vis = (NSScreen.screens.firstObject ?: NSScreen.mainScreen).visibleFrame;
        p = NSMakePoint(NSMaxX(vis) - kWidth - 16, NSMaxY(vis) - 16);
    }
    _restoring = YES;
    [_panel setFrameOrigin:NSMakePoint(p.x, p.y - NSHeight(_panel.frame))];
    _restoring = NO;
}

- (void)panelMoved {
    if (_restoring) return;
    [NSUserDefaults.standardUserDefaults setObject:NSStringFromPoint([self topLeft])
                                            forKey:kTopLeftKey];
}

#pragma mark visibility

- (BOOL)visible { return [NSUserDefaults.standardUserDefaults boolForKey:kVisibleKey]; }

- (void)setVisible:(BOOL)visible {
    [NSUserDefaults.standardUserDefaults setBool:visible forKey:kVisibleKey];
    if (visible) [self show]; else [_panel orderOut:nil];
}

- (BOOL)hideWhenEmpty { return [NSUserDefaults.standardUserDefaults boolForKey:kEmptyKey]; }

- (void)setHideWhenEmpty:(BOOL)v {
    [NSUserDefaults.standardUserDefaults setBool:v forKey:kEmptyKey];
}

- (void)show {
    // orderFrontRegardless, because an accessory app is never the active one.
    [_panel orderFrontRegardless];
}

#pragma mark rendering

- (void)updateWithSessions:(NSArray<NSDictionary *> *)sessions flashOn:(BOOL)flashOn {
    if (!self.visible) return;

    NSUInteger busy = 0;
    for (NSDictionary *s in sessions) if (Busy(s[@"effective"])) busy++;

    if (self.hideWhenEmpty && busy == 0) { [_panel orderOut:nil]; return; }
    if (!_panel.isVisible) [self show];

    // Cluster by app: one block per agent, each under its own label. A single
    // app on the panel needs no label at all — the block would be the whole
    // window — so the headers only appear once there is something to tell apart.
    NSArray<NSArray<NSDictionary *> *> *groups = GroupByAgent(sessions);
    BOOL headed = groups.count > 1;

    // Spend the row budget group by group. A group can be cut short, and a
    // group that gets nothing gets no header either.
    NSMutableArray<NSDictionary *> *shown = [NSMutableArray array];
    NSMutableArray<NSArray *> *blocks = [NSMutableArray array];   // what each header covers
    for (NSArray<NSDictionary *> *g in groups) {
        if (shown.count >= kMaxRows) break;
        NSArray *take = g.count > kMaxRows - shown.count
            ? [g subarrayWithRange:NSMakeRange(0, kMaxRows - shown.count)] : g;
        [blocks addObject:take];
        [shown addObjectsFromArray:take];
    }

    // Grow or shrink the view pools, then refill them. Views redraw only on change.
    while (_rows.count < shown.count) {
        HUDRow *row = [[HUDRow alloc] initWithFrame:NSMakeRect(kPad, 0, kWidth - 2 * kPad, kRowH)];
        row.sharedMenu = _menu;
        [_chrome addSubview:row];
        [_rows addObject:row];
    }
    while (_rows.count > shown.count) {
        [_rows.lastObject removeFromSuperview];
        [_rows removeLastObject];
    }

    NSUInteger wantHeads = headed ? blocks.count : 0;
    while (_heads.count < wantHeads) {
        HUDHeader *h = [[HUDHeader alloc] initWithFrame:NSMakeRect(kPad, 0, kWidth - 2 * kPad, kGroupH)];
        h.menu = _menu;
        [_chrome addSubview:h];
        [_heads addObject:h];
    }
    while (_heads.count > wantHeads) {
        [_heads.lastObject removeFromSuperview];
        [_heads removeLastObject];
    }

    CGFloat y = kPad + kHeadH;
    NSUInteger i = 0;
    for (NSUInteger gi = 0; gi < blocks.count; gi++) {
        NSArray<NSDictionary *> *block = blocks[gi];
        if (headed) {
            HUDHeader *h = _heads[gi];
            h.frame = NSMakeRect(kPad, y, kWidth - 2 * kPad, kGroupH);
            h.title = [AgentOf(block.firstObject) uppercaseString];
            h.count = [groups[gi] count];
            y += kGroupH;
        }
        for (NSDictionary *s in block) {
            HUDRow *row = _rows[i++];
            NSString *state = s[@"effective"];
            row.frame = NSMakeRect(kPad, y, kWidth - 2 * kPad, kRowH);
            y += kRowH;
            row.state  = state;
            row.title   = DisplayName(s);
            row.project = s[@"project"] ?: @"?";
            row.name    = s[@"name"];
            // Under a header the agent name is already said once, above.
            row.agent  = headed ? @"" : (s[@"agent"] ?: @"");
            row.status = [NSString stringWithFormat:@"%@ %@", Label(state),
                                                    HumanAge([s[@"held"] doubleValue])];
            row.cwd    = s[@"cwd"];
            row.path   = s[@"path"];
            // A finish blinks for a few seconds, then holds steady.
            BOOL fresh = [s[@"held"] doubleValue] < kBlinkFor;
            row.dotAlpha = ([state isEqualToString:@"done"] && !flashOn && fresh) ? 0.25
                         : ([state isEqualToString:@"idle"] || [state isEqualToString:@"stale"]) ? 0.45 : 1.0;
            NSString *detail = [s[@"detail"] length] ? [@"\n" stringByAppendingString:s[@"detail"]] : @"";
            row.toolTip = [NSString stringWithFormat:@"%@%@", s[@"cwd"] ?: @"", detail];
        }
    }

    NSUInteger hidden = sessions.count - shown.count;
    _chrome.summary = sessions.count == 0 ? TLStr(@"All idle")
                    : hidden ? [NSString stringWithFormat:TLStr(@"%lu active · %lu more"),
                                (unsigned long)busy, (unsigned long)hidden]
                    : [NSString stringWithFormat:TLStr(@"%lu active / %lu"),
                       (unsigned long)busy, (unsigned long)sessions.count];
    _chrome.placeholder = shown.count ? nil : TLStr(@"No active sessions");

    // An empty panel still keeps one row's worth of height for the placeholder.
    [self setHeight:MAX(y, kPad + kHeadH + kRowH) + kPad];
}

@end
