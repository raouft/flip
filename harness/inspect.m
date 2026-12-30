// Prints every fact macOS has about one app's windows. Usage: inspect PID
#import <AppKit/AppKit.h>
#import <dlfcn.h>
extern uint32_t CGSMainConnectionID(void);
extern CFArrayRef CGSCopyManagedDisplaySpaces(uint32_t);
extern CFArrayRef CGSCopySpacesForWindows(uint32_t, int, CFArrayRef);
extern CFArrayRef CGSCopyWindowsWithOptionsAndTags(uint32_t, uint32_t, CFArrayRef, uint32_t, uint64_t *, uint64_t *);
extern AXError _AXUIElementGetWindow(AXUIElementRef, CGWindowID *);
extern AXUIElementRef _AXUIElementCreateWithRemoteToken(CFDataRef);
int main(int c, char **v) { @autoreleasepool {
  pid_t pid = atoi(v[1]); uint32_t cid = CGSMainConnectionID();
  NSMutableArray *spaces = [NSMutableArray array];
  for (NSDictionary *d in CFBridgingRelease(CGSCopyManagedDisplaySpaces(cid))) { printf("current %s\n", [d[@"Current Space"][@"id64"] description].UTF8String);
    for (NSDictionary *s in d[@"Spaces"]) { [spaces addObject:s[@"id64"]]; printf("space %s type %s\n", [s[@"id64"] description].UTF8String, [s[@"type"] description].UTF8String); } }
  NSMutableDictionary *ax = [NSMutableDictionary dictionary];
  for (uint64_t i = 0; i < 4000; i++) { uint8_t t[20] = {0}; uint32_t m = 0x636f636f; memcpy(t,&pid,4); memcpy(t+8,&m,4); memcpy(t+12,&i,8);
    AXUIElementRef e = _AXUIElementCreateWithRemoteToken((__bridge CFDataRef)[NSData dataWithBytes:t length:20]); if (!e) continue;
    CGWindowID w = 0; CFTypeRef role = NULL, sub = NULL, min = NULL;
    if (!_AXUIElementGetWindow(e,&w) && w && !AXUIElementCopyAttributeValue(e,kAXRoleAttribute,&role) && CFEqual(role,kAXWindowRole)) {
      AXUIElementCopyAttributeValue(e,kAXSubroleAttribute,&sub); AXUIElementCopyAttributeValue(e,kAXMinimizedAttribute,&min);
      ax[@(w)] = [NSString stringWithFormat:@"AX id=%llu %@ min=%@", i, sub, min]; } }
  void *h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
  CFTypeRef (*q)(uint32_t,CFArrayRef,int)=dlsym(h,"SLSWindowQueryWindows"); CFTypeRef (*r)(CFTypeRef)=dlsym(h,"SLSWindowQueryResultCopyWindows");
  bool (*adv)(CFTypeRef)=dlsym(h,"SLSWindowIteratorAdvance"); uint32_t (*wi)(CFTypeRef)=dlsym(h,"SLSWindowIteratorGetWindowID");
  uint64_t (*tg)(CFTypeRef)=dlsym(h,"SLSWindowIteratorGetTags"), (*at)(CFTypeRef)=dlsym(h,"SLSWindowIteratorGetAttributes"); int (*pp)(CFTypeRef)=dlsym(h,"SLSWindowIteratorGetPID");
  uint32_t (*pa)(CFTypeRef)=dlsym(h,"SLSWindowIteratorGetParentID"); int (*lv)(CFTypeRef)=dlsym(h,"SLSWindowIteratorGetLevel");
  uint64_t a=0,b=0; NSArray *ids = CFBridgingRelease(CGSCopyWindowsWithOptionsAndTags(cid,0,(__bridge CFArrayRef)spaces,0x7,&a,&b));
  CFTypeRef it = r(q(cid,(__bridge CFArrayRef)ids,0));
  while (adv(it)) { if (pp(it)!=pid) continue; uint32_t w = wi(it);
    NSArray *sp = CFBridgingRelease(CGSCopySpacesForWindows(cid,7,(__bridge CFArrayRef)@[@(w)]));
    NSDictionary *info = [CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow,w)) firstObject]; NSDictionary *bd = info[@"kCGWindowBounds"];
    printf("%u parent=%u level=%d attr=%llx tags=%llx spaces=%s alpha=%s %sx%s named=%d | %s\n", w, pa(it), lv(it), at(it), tg(it), [[sp componentsJoinedByString:@","] UTF8String],
      [info[@"kCGWindowAlpha"] description].UTF8String, [bd[@"Width"] description].UTF8String, [bd[@"Height"] description].UTF8String, [info[@"kCGWindowName"] length] > 0, [ax[@(w)] ?: @"no AX" UTF8String]); }
}}
