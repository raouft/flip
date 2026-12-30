#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>

typedef struct { uint32_t wid; int32_t pid; uint32_t state; char app[64]; } FlWindow;
typedef struct { uint32_t kind, value; uint64_t at; } FlEvent;
enum { FlNext = 1, FlPrevious, FlModifiers, FlEscape, FlFocused, FlClicked, FlHovered };
enum { FlMinimized = 1, FlHidden = 2 };
// Marks the id of an app that has no windows; the rest is its pid.
#define FlAppOnly 0x80000000u

uint32_t fl_front_window(void);
void fl_refresh_apps(void);
void fl_restore(uint32_t id);
void fl_clicked(uint32_t wid);
void fl_hovered(uint32_t wid);
void fl_panel_prepare(void);
void fl_panel_show(const FlWindow *windows, size_t n, uint64_t selected);
void fl_panel_select(uint64_t selected);
void fl_panel_hide(void);
extern AXError _AXUIElementGetWindow(AXUIElementRef, CGWindowID *);
