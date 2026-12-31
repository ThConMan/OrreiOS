// late_present.h on a layer of its own, in the simulator ("tools/ios_sim.sh late"): every frame's copy is done, in turn,
// through a change of size, waits (drain) in between and a stop; then red, green, blue and white stay in the corners
// (top left, top right, bottom left, bottom right) for a screenshot. No part of the app.
#import <UIKit/UIKit.h>
#include <TargetConditionals.h>
#include <atomic>
#include <stdio.h>
#include <stdlib.h>
#include "../ext/sms_gx/src/mtl/late_present.h"
@interface MetalView : UIView @end
@implementation MetalView + (Class)layerClass { return CAMetalLayer.class; } @end
static UIWindow* window;
static void draw(id<MTLCommandBuffer> cb, id<MTLTexture> t, id<MTLBuffer> px)
{
    id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
    const NSUInteger w = t.width / 2, h = t.height / 2;
    for (NSUInteger i = 0; i < 4; i++)
        [b copyFromBuffer:px sourceOffset:i * w * h * 4 sourceBytesPerRow:w * 4 sourceBytesPerImage:w * h * 4 sourceSize:MTLSizeMake(w, h, 1) toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(i % 2 * w, (1 - i / 2) * h, 0)];
    [b endEncoding];
}
static void test(CAMetalLayer* layer)
{
    id<MTLDevice> dev = layer.device; id<MTLCommandQueue> q = [dev newCommandQueue];
    static LatePresent late; static std::atomic<int> done{0}; static std::atomic<bool> back{false}; static double last = 0;
    late.onDone = [](double t) { if (t < last) back = true; last = t; done++; };
    late.prepare(dev);
    int asked = 0, none = 0; double most = 0; const double t0 = CACurrentMediaTime();
    static const uint32_t colour[4] = {0xff0000ff, 0xff00ff00, 0xffff0000, 0xffffffff};
    for (int part = 0; part < 6; part++) {
        const NSUInteger w = part % 2 ? 1200 : 900, h = part % 2 ? 2600 : 2000, n = w * h / 4;
        id<MTLBuffer> px = [dev newBufferWithLength:w * h * 4 options:MTLResourceStorageModeShared];
        for (NSUInteger i = 0; i < 4 * n; i++) ((uint32_t*)px.contents)[i] = colour[i / n];
        MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead; d.storageMode = MTLStorageModePrivate;
        id<MTLTexture> mine = [dev newTextureWithDescriptor:d];   // (what the game draws in, traded each frame)
        for (int i = 0; i < 120; i++) @autoreleasepool {
            const double a = CACurrentMediaTime();
            id<MTLTexture> t = late.begin(dev, w, h, 0.05);
            most = MAX(most, CACurrentMediaTime() - a);
            if (!t) { none++; continue; }
            id<MTLCommandBuffer> cb = [q commandBuffer];
            draw(cb, mine, px); late.end(cb, mine, layer); [cb commit]; mine = t; asked++;
        }
        if (part % 2 == 0) { late.drain(); if (done != asked) printf("late: %d of %d done after a drain\n", done.load(), asked); }
    }
    late.drain(); late.drain();
    const double took = CACurrentMediaTime() - t0;
    printf("late: %d frames, %d done, %d with no picture free, %.1f a second, longest wait %.1f ms\n", asked, done.load(), none, asked / took, most * 1000);
    printf(asked == done && !back && asked > 600 ? "late: ok\n" : "late: WRONG%s\n", back ? " (out of turn)" : ""); fflush(stdout);
    sleep(20); exit(0);
}
@interface Late : UIResponder <UIApplicationDelegate> @end
@implementation Late @end
@interface LateScene : UIResponder <UIWindowSceneDelegate> @end
@implementation LateScene
- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)s options:(UISceneConnectionOptions*)o
{
    window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
    UIViewController* c = [UIViewController new]; c.view = [MetalView new]; window.rootViewController = c; [window makeKeyAndVisible];
    CAMetalLayer* layer = (CAMetalLayer*)c.view.layer;
    layer.device = MTLCreateSystemDefaultDevice(); layer.pixelFormat = MTLPixelFormatBGRA8Unorm; layer.framebufferOnly = YES; layer.maximumDrawableCount = 3;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{ test(layer); });
}
@end
int main(int c, char** v) { @autoreleasepool { return UIApplicationMain(c, v, nil, @"Late"); } }
