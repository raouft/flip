// The panel: one tile per window with its icon, title and a picture of it.
#import "flip.h"
#import <QuartzCore/QuartzCore.h>

extern uint32_t CGSMainConnectionID(void);
extern CFArrayRef CGSHWCaptureWindowList(uint32_t, uint32_t *, uint32_t, uint32_t);
enum { IgnoreClip = 1 << 11, OnePixelPerPoint = 1 << 9, FullSize = 1 << 19 };

static const CGFloat Pad = 10, IconSize = 26, TitleHeight = 17, MaxPicture = 150, Radius = 10;

@interface FlTiles : NSView
@property NSArray<CALayer *> *tiles;
@property NSArray<NSNumber *> *ids;
@end

static NSPanel *panel;
static FlTiles *tiles;
static uint64_t showing;
static uint64_t current;     // index of the selected tile
static NSPoint resting;      // where the pointer was when the selection last changed
static NSMutableDictionary<NSNumber *, id> *pictures;  // window id -> CGImage
static NSMutableDictionary<NSNumber *, id> *icons;     // pid -> CGImage

@implementation FlTiles
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (NSUInteger)tileAt:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    for (NSUInteger i = 0; i < self.tiles.count; i++)
        if (CGRectContainsPoint(self.tiles[i].frame, p)) return i;
    return NSNotFound;
}
- (void)clicked:(NSEvent *)e {
    NSUInteger i = [self tileAt:e];
    if (i != NSNotFound) fl_clicked(self.ids[i].unsignedIntValue);
}
// A pointer that merely sits where the panel opens, or gets nudged while tabbing, selects nothing.
- (void)mouseMoved:(NSEvent *)e {
    NSPoint p = NSEvent.mouseLocation;
    if (hypot(p.x - resting.x, p.y - resting.y) < 4) return;
    NSUInteger i = [self tileAt:e];
    if (i != NSNotFound && i != current) fl_hovered(self.ids[i].unsignedIntValue);
}
- (void)mouseDown:(NSEvent *)e { [self clicked:e]; }
- (void)rightMouseDown:(NSEvent *)e { [self clicked:e]; }
@end

static CGImageRef CF_RETURNS_RETAINED copy_scaled(CGImageRef image, CGFloat max_height) {
    CGFloat w = CGImageGetWidth(image), h = CGImageGetHeight(image), scale = MIN(1, max_height / h);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, MAX(1, w * scale), MAX(1, h * scale), 8, 0, space,
                                           (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    CGContextDrawImage(c, CGRectMake(0, 0, MAX(1, w * scale), MAX(1, h * scale)), image);
    CGImageRef out = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return out;
}

// Asking for an app's icon every time leaks inside macOS, so each is drawn once.
static id icon_for(pid_t pid) {
    id known = icons[@(pid)];
    if (known) return known;
    NSImage *image = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].icon;
    if (!image) return nil;
    NSRect r = NSMakeRect(0, 0, 128, 128);
    CGImageRef full = [image CGImageForProposedRect:&r context:nil hints:nil];
    if (!full) return nil;
    return icons[@(pid)] = CFBridgingRelease(copy_scaled(full, 256));
}

void fl_panel_prepare(void) {
    pictures = [NSMutableDictionary dictionary];
    icons = [NSMutableDictionary dictionary];
    panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 400, 200)
                                       styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                         backing:NSBackingStoreBuffered defer:NO];
    panel.level = NSPopUpMenuWindowLevel;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hidesOnDeactivate = NO;
    panel.animationBehavior = NSWindowAnimationBehaviorNone;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary |
                               NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
    NSVisualEffectView *back = [NSVisualEffectView new];
    back.material = NSVisualEffectMaterialHUDWindow;
    back.state = NSVisualEffectStateActive;
    back.wantsLayer = YES;
    back.layer.cornerRadius = 20;
    back.layer.masksToBounds = YES;
    tiles = [FlTiles new];
    tiles.wantsLayer = YES;
    tiles.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [tiles addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                        options:NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                          owner:tiles userInfo:nil]];
    [back addSubview:tiles];
    panel.contentView = back;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications)
            if (app.activationPolicy == NSApplicationActivationPolicyRegular) icon_for(app.processIdentifier);
    });
}

static NSOperationQueue *camera;

static void take_pictures(NSArray<NSNumber *> *ids, NSArray<CALayer *> *views, uint64_t mine, CGFloat pixels) {
    if (!camera) {
        camera = [NSOperationQueue new];
        camera.qualityOfService = NSQualityOfServiceUserInteractive;
        camera.maxConcurrentOperationCount = 2;
    }
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (NSUInteger i = 0; i < ids.count; i++) {
        uint32_t wid = ids[i].unsignedIntValue;
        if (wid & FlAppOnly) continue;
        [camera addOperationWithBlock:^{ @autoreleasepool {
            if (mine != __atomic_load_n(&showing, __ATOMIC_RELAXED)) return;
            uint32_t target = wid;
            uint64_t asked = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            NSArray *shot = CFBridgingRelease(CGSHWCaptureWindowList(CGSMainConnectionID(), &target, 1, IgnoreClip | OnePixelPerPoint | FullSize));
            uint64_t taken = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            if (!shot.count) return;
            id small = CFBridgingRelease(copy_scaled((__bridge CGImageRef)shot[0], pixels));
            if (getenv("FLIP_LOG")) fprintf(stderr, "picture %u: capture %.1f ms, done at %.1f ms\n", wid, (taken - asked) / 1e6, (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!small) return;
                pictures[@(wid)] = small;
                if (mine != showing) return;
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                views[i].contents = small;
                views[i].contentsGravity = kCAGravityResizeAspect;
                [CATransaction commit];
            });
        }}];
    }
}

// Reports of macOS 27.4 freezing all have a window being captured while another comes to the front,
// so captures end before a switch. Waits at most 40 ms for one that has already started.
void fl_panel_stop_pictures(void) {
    showing++;
    if (!camera.operationCount) return;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [camera addBarrierBlock:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, dispatch_time(0, 40 * NSEC_PER_MSEC));
}

// Titles and shapes of windows, including those on other Spaces.
static NSDictionary<NSNumber *, NSDictionary *> *descriptions(const FlWindow *windows, size_t n) {
    CFMutableArrayRef ids = CFArrayCreateMutable(NULL, 0, NULL);
    for (size_t i = 0; i < n; i++)
        if (!(windows[i].wid & FlAppOnly)) CFArrayAppendValue(ids, (void *)(uintptr_t)windows[i].wid);
    NSArray *found = CFBridgingRelease(CGWindowListCreateDescriptionFromArray(ids));
    CFRelease(ids);
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (NSDictionary *d in found) out[d[(id)kCGWindowNumber]] = d;
    return out;
}

void fl_panel_select(uint64_t selected) {
    current = selected;
    resting = NSEvent.mouseLocation;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [tiles.effectiveAppearance performAsCurrentDrawingAppearance:^{
        for (NSUInteger i = 0; i < tiles.tiles.count; i++) {
            CALayer *t = tiles.tiles[i];
            t.backgroundColor = i == selected ? [NSColor.labelColor colorWithAlphaComponent:0.14].CGColor : NULL;
            t.borderColor = NSColor.controlAccentColor.CGColor;
            t.borderWidth = i == selected ? 2.5 : 0;
        }
    }];
    [CATransaction commit];
}

void fl_panel_show(const FlWindow *windows, size_t n, uint64_t selected) { @autoreleasepool {
    if (!n) return;
    showing++;
    NSScreen *screen = NSScreen.screens.firstObject;
    for (NSScreen *s in NSScreen.screens)
        if (NSPointInRect(NSEvent.mouseLocation, s.frame)) screen = s;
    CGFloat max_width = floor(screen.frame.size.width * 0.9), max_height = floor(screen.frame.size.height * 0.9);
    CGFloat scale = screen.backingScaleFactor;
    NSDictionary *info = descriptions(windows, n);

    // Shrinks the tiles until every row fits on the screen.
    CGRect all_frames[256], *frames = all_frames;
    size_t rows[256];
    CGFloat picture = MaxPicture, width = 0, height = 0;
    while (true) {
        CGFloat x = Pad, tile_height = picture + IconSize + Pad * 2.5;
        size_t row = 0;
        width = 0;
        for (size_t i = 0; i < n; i++) {
            CGRect bounds = CGRectZero;
            CFDictionaryRef b = (__bridge CFDictionaryRef)info[@(windows[i].wid)][(id)kCGWindowBounds];
            CGFloat aspect = b && CGRectMakeWithDictionaryRepresentation(b, &bounds) && bounds.size.height > 0 ? bounds.size.width / bounds.size.height : 1;
            CGFloat w = floor(MIN(MAX(picture * aspect, picture), picture * 2)) + Pad * 2;
            if (x + w + Pad > max_width && x > Pad) { row++; x = Pad; }
            frames[i] = CGRectMake(x, Pad + row * tile_height, w, tile_height);
            rows[i] = row;
            x += w;
            width = MAX(width, x + Pad);
        }
        height = (row + 1) * tile_height + Pad * 2;
        if (height <= max_height || picture < 50) break;
        picture = floor(picture * 0.85);
    }
    for (size_t i = 0; i < n;) {  // centres each row
        size_t end = i;
        while (end < n && rows[end] == rows[i]) end++;
        CGFloat shift = floor((width - Pad - CGRectGetMaxX(frames[end - 1])) / 2);
        for (; i < end; i++) frames[i].origin.x += shift;
    }

    NSMutableArray *views = [NSMutableArray array], *shots = [NSMutableArray array], *ids = [NSMutableArray array];
    NSMutableDictionary *kept = [NSMutableDictionary dictionary];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [tiles.effectiveAppearance performAsCurrentDrawingAppearance:^{
        NSFont *font = [NSFont systemFontOfSize:13];
        for (size_t i = 0; i < n; i++) {
            NSNumber *wid = @(windows[i].wid);
            CGRect f = frames[i];
            f.origin.y = height - CGRectGetMaxY(f);
            CALayer *tile = [CALayer layer];
            tile.frame = f;
            tile.cornerRadius = Radius;
            CALayer *shot = [CALayer layer];
            shot.frame = CGRectMake(Pad, Pad, f.size.width - Pad * 2, picture);
            shot.minificationFilter = kCAFilterTrilinear;
            shot.contents = pictures[wid] ?: icon_for(windows[i].pid);
            shot.contentsGravity = kCAGravityResizeAspect;
            if (!pictures[wid]) shot.frame = CGRectInset(shot.frame, 0, picture * 0.2);
            if (pictures[wid]) kept[wid] = pictures[wid];
            CALayer *icon = [CALayer layer];
            icon.frame = CGRectMake(Pad, Pad * 1.5 + picture, IconSize, IconSize);
            icon.contents = icon_for(windows[i].pid);
            icon.contentsGravity = kCAGravityResizeAspect;
            CATextLayer *title = [CATextLayer layer];
            NSString *name = info[wid][(id)kCGWindowName];
            title.string = name.length ? name : [NSString stringWithUTF8String:windows[i].app] ?: @"";
            title.font = (__bridge CFTypeRef)font;
            title.fontSize = font.pointSize;
            title.foregroundColor = NSColor.labelColor.CGColor;
            title.truncationMode = kCATruncationEnd;
            title.contentsScale = scale;
            title.frame = CGRectMake(Pad * 1.6 + IconSize, Pad * 1.5 + picture + (IconSize - TitleHeight) / 2, f.size.width - Pad * 2.6 - IconSize, TitleHeight);
            [tile addSublayer:shot];
            [tile addSublayer:icon];
            [tile addSublayer:title];
            [views addObject:tile];
            [shots addObject:shot];
            [ids addObject:wid];
        }
    }];
    pictures = kept;
    tiles.tiles = views;
    tiles.ids = ids;
    [panel setFrame:NSMakeRect(NSMidX(screen.frame) - width / 2, NSMidY(screen.frame) - height / 2, width, height) display:NO];
    tiles.frame = panel.contentView.bounds;
    tiles.layer.sublayers = views;
    [CATransaction commit];
    fl_panel_select(selected);
    [panel orderFrontRegardless];
    [CATransaction flush];
    if (CGPreflightScreenCaptureAccess()) take_pictures(ids, shots, showing, picture * scale);
}}

void fl_panel_hide(void) {
    showing++;
    [panel orderOut:nil];
    tiles.layer.sublayers = nil;
    tiles.tiles = nil;
    NSMutableSet *running = [NSMutableSet set];
    for (NSRunningApplication *a in NSWorkspace.sharedWorkspace.runningApplications) [running addObject:@(a.processIdentifier)];
    for (NSNumber *pid in icons.allKeys)
        if (![running containsObject:pid]) [icons removeObjectForKey:pid];
}
