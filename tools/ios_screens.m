// What the simulator says about a phone with two screens: which is the main one, which one the app is on, and whether
// each one's display link keeps its own time ("tools/ios_sim.sh screens"). No part of the app.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
static NSString* screen(UIScreen* s) { return s ? [NSString stringWithFormat:@"%p %@ native %@ scale %.2f, %ld Hz", (void*)s, NSStringFromCGRect(s.bounds), NSStringFromCGRect(s.nativeBounds), s.nativeScale, (long)s.maximumFramesPerSecond] : @"none"; }
@interface Beat : NSObject { @public NSString* name; int n; double first, last; } @end
@implementation Beat
- (void)tick:(CADisplayLink*)l { if (!n++) first = l.timestamp; last = l.timestamp; }
@end
@interface Probe : UIResponder <UIApplicationDelegate> @property (nonatomic, strong) UIWindow* window; @end
@implementation Probe
- (UISceneConfiguration*)application:(UIApplication*)a configurationForConnectingSceneSession:(UISceneSession*)s options:(UISceneConnectionOptions*)o
{ UISceneConfiguration* c = [[UISceneConfiguration alloc] initWithName:nil sessionRole:s.role]; c.delegateClass = NSClassFromString(@"ProbeScene"); return c; }
@end
static NSMutableArray* beats;
static UIWindow* window;
static void beat(NSString* name, UIScreen* s)
{
    Beat* b = [Beat new]; b->name = name;
    CADisplayLink* l = s ? [s displayLinkWithTarget:b selector:@selector(tick:)] : [CADisplayLink displayLinkWithTarget:b selector:@selector(tick:)];
    l.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
    [l addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes]; [beats addObject:b];
}
static void tell(NSString* when)
{
    UIWindowScene* scene = window.windowScene;
    printf("%s\n  main:   %s\n  scene:  %s\n  window: %s\n  same: %d, window %s\n", when.UTF8String, screen(UIScreen.mainScreen).UTF8String, screen(scene.screen).UTF8String, screen(window.screen).UTF8String, UIScreen.mainScreen == scene.screen, NSStringFromCGRect(window.bounds).UTF8String);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIScreen* s in UIScreen.screens) printf("  listed: %s\n", screen(s).UTF8String);
#pragma clang diagnostic pop
    for (Beat* b in beats) printf("  beat %s: %d in %.2f s, last %.6f\n", b->name.UTF8String, b->n, b->last - b->first, b->last);
    fflush(stdout);
}
@interface ProbeScene : UIResponder <UIWindowSceneDelegate> @end
@implementation ProbeScene
- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)s options:(UISceneConnectionOptions*)o
{
    window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
    window.rootViewController = [UIViewController new]; window.backgroundColor = UIColor.systemTealColor; [window makeKeyAndVisible];
    beats = [NSMutableArray new];
    beat(@"by itself", nil); beat(@"main screen's", UIScreen.mainScreen); beat(@"scene's screen's", ((UIWindowScene*)scene).screen);
    for (Class c in @[UIScreen.class, UIWindowScene.class, UIWindow.class, UIView.class, UITraitCollection.class, CADisplayLink.class, CAMetalLayer.class]) {
        unsigned n; Method* m = class_copyMethodList(c, &n);
        for (unsigned i = 0; i < n; i++) { NSString* x = NSStringFromSelector(method_getName(m[i])); if (![x hasPrefix:@"_"] && [x rangeOfString:@"displayLink|posture|[^s]fold|hinge" options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].length) printf("  %s %s\n", class_getName(c), x.UTF8String); }
        free(m);
    }
    for (int i = 1; i <= 12; i++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, i * 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ tell([NSString stringWithFormat:@"after %d s", i * 2]); if (i == 12) exit(0); });
}
@end
int main(int c, char** v) { @autoreleasepool { return UIApplicationMain(c, v, nil, @"Probe"); } }
