// Renders the real panel code to a PNG without showing it, using throwaway windows drawn off the
// screen, and prints timings. Usage: panel OUT.png COUNT dark|light
#import "../mac/flip.h"
#import <QuartzCore/QuartzCore.h>
static uint32_t clicked;
void fl_clicked(uint32_t wid) { clicked = wid; }
void fl_hovered(uint32_t wid) {}
static double ms(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
static void spin(double s) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
@interface Fill : NSView @property int i; @end
@implementation Fill
- (void)drawRect:(NSRect)r { [[NSColor colorWithHue:fmod(self.i * 0.13, 1) saturation:0.5 brightness:0.8 alpha:1] setFill]; NSRectFill(r);
  [[NSString stringWithFormat:@"%d", self.i] drawAtPoint:NSMakePoint(30, 30) withAttributes:@{ NSFontAttributeName: [NSFont boldSystemFontOfSize:120] }]; }
@end
int main(int c, char **v) { @autoreleasepool {
    int n = atoi(v[2]); bool dark = !strcmp(v[3], "dark");
    [NSApplication sharedApplication]; NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
    NSApp.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    static NSWindow *keep[64]; FlWindow w[64] = { 0 }; pid_t pids[64]; int apps = 0;
    for (NSRunningApplication *a in NSWorkspace.sharedWorkspace.runningApplications) if (a.activationPolicy == NSApplicationActivationPolicyRegular && apps < 64) pids[apps++] = a.processIdentifier;
    NSArray *titles = @[ @"Inbox", @"A very long window title that cannot possibly fit in one tile and has to be cut", @"main.blood — flip", @"設定", @"" ];
    NSSize sizes[] = { { 2560, 1049 }, { 1200, 800 }, { 420, 900 }, { 800, 800 }, { 1600, 300 } };
    for (int i = 0; i < n; i++) {
        keep[i] = [[NSWindow alloc] initWithContentRect:(NSRect){ { 9000, 100 }, sizes[i % 5] } styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        Fill *f = [Fill new]; f.i = i; keep[i].contentView = f; keep[i].title = titles[i % 5]; [keep[i] orderBack:nil];
        w[i] = (FlWindow){ (uint32_t)keep[i].windowNumber, pids[i % apps], 0, "App name" };
        if (i == n - 1 && n > 3) w[i].wid = FlAppOnly | (uint32_t)pids[i % apps];
    }
    spin(0.5);
    double t = ms(); fl_panel_prepare(); printf("prepare %.1f ms\n", ms() - t); spin(0.5);
    NSPanel *p = nil; for (NSWindow *x in NSApp.windows) if ([x isKindOfClass:NSPanel.class]) p = (NSPanel *)x;
    p.alphaValue = 0; p.ignoresMouseEvents = YES;
    for (int r = 0; r < 3; r++) { t = ms(); fl_panel_show(w, n, 1); printf("show %.1f ms\n", ms() - t); if (r < 2) { spin(1); fl_panel_hide(); } }
    t = ms(); fl_panel_select(2); printf("move selection %.2f ms\n", ms() - t); spin(1.2);
    NSView *tiles = p.contentView.subviews[0]; NSSize s = p.frame.size;
    CGContextRef g = CGBitmapContextCreate(NULL, s.width * 2, s.height * 2, 8, 0, CGColorSpaceCreateDeviceRGB(), (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetGrayFillColor(g, dark ? 0.16 : 0.92, 1); CGContextFillRect(g, CGRectMake(0, 0, s.width * 2, s.height * 2));
    CGContextScaleCTM(g, 2, 2); [tiles.layer renderInContext:g];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:CGBitmapContextCreateImage(g)];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(v[1]) atomically:YES];
    NSRect scr = NSScreen.mainScreen.frame; printf("panel %.0fx%.0f on %.0fx%.0f\n", s.width, s.height, scr.size.width, scr.size.height);
    CALayer *third = tiles.layer.sublayers[2]; NSPoint at = NSMakePoint(CGRectGetMidX(third.frame), CGRectGetMidY(third.frame));
    [tiles mouseDown:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:at modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:p.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
    printf("click on third tile: %s\n", clicked == w[2].wid ? "ok" : "WRONG");
}}
