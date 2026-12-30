// Reads or switches on a macOS shortcut. Usage: shortcut ID [on]
#import <CoreGraphics/CoreGraphics.h>
#import <stdio.h>
#import <stdlib.h>
extern bool CGSIsSymbolicHotKeyEnabled(uint32_t);
extern CGError CGSSetSymbolicHotKeyEnabled(uint32_t, bool);
int main(int argc, char **argv) {
    if (argc > 2) CGSSetSymbolicHotKeyEnabled((uint32_t)atoi(argv[1]), true);
    else printf("%d\n", CGSIsSymbolicHotKeyEnabled((uint32_t)atoi(argv[1])));
}
