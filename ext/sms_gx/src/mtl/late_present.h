// 120 fps on a 120 Hz iPhone: a frame is drawn into a picture of ours, and takes one of the layer's three drawables only
// once it is done, for the copy alone. Taken before, a drawable is held while the GPU draws, then until the screen takes
// it, then while it is on the glass: on a foldable's large screen that is longer than three of them last at 120 fps
// (tools/latch_test.c), and every few frames one has none.
// The picture is the one the frame was drawn in, traded for a free one, not a copy of it: a foldable's has 5.7 million pixels.
#pragma once
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <functional>

class LatePresent {
public:
    // told when a frame's copy is done (GPU time) and when it was shown, in CACurrentMediaTime's seconds
    std::function<void(double)> onDone;
    std::function<void(double, double)> onShown;

    // before the first frame, as making the copy's shader takes a moment
    bool prepare(id<MTLDevice> dev) { return m_queue || setUp(dev); }
    // A free picture, to draw the next frame in once end() has this one's; or nil: both still wait for the screen after
    // `patience` seconds
    id<MTLTexture> begin(id<MTLDevice> dev, NSUInteger w, NSUInteger h, double patience) {
        if (!prepare(dev)) return nil;
        if (dispatch_semaphore_wait(m_free, dispatch_time(DISPATCH_TIME_NOW, int64_t(patience * NSEC_PER_SEC)))) return nil;
        m_at ^= 1;
        id<MTLTexture> t = m_picture[m_at];
        if (!t || t.width != w || t.height != h) {
            MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:NO];
            d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            d.storageMode = MTLStorageModePrivate;
            t = m_picture[m_at] = [dev newTextureWithDescriptor:d];
        }
        if (!t) dispatch_semaphore_signal(m_free);
        return t;
    }
    // `drawing`, not committed yet, draws `picture`, whose first row is the bottom one (GL's): shown on `layer` once it is
    // done. It is kept here in the place of the one begin() gave, which is the caller's now
    void end(id<MTLCommandBuffer> drawing, id<MTLTexture> picture, CAMetalLayer* layer) {
        m_picture[m_at] = picture;
        [drawing addCompletedHandler:^(id<MTLCommandBuffer>) {
            dispatch_async(m_queue, ^{ @autoreleasepool { show(picture, layer); } });
        }];
    }
    // Waits until nothing is on its way to the layer (`drawing` of the last end() must be committed)
    void drain() {
        if (!m_queue) return;
        int had = 0;
        for (int i = 0; i < 2; i++) had += !dispatch_semaphore_wait(m_free, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
        dispatch_sync(m_queue, ^{});
        while (had--) dispatch_semaphore_signal(m_free);
        m_picture[0] = m_picture[1] = nil;
    }

private:
    dispatch_queue_t m_queue = nil;
    dispatch_semaphore_t m_free = nil;
    id<MTLCommandQueue> m_commands = nil;
    id<MTLRenderPipelineState> m_copy = nil;
    id<MTLTexture> m_picture[2] = {nil, nil};
    int m_at = 0;
    bool m_failed = false;

    bool setUp(id<MTLDevice> dev) {
        if (m_failed) return false;
        NSString* code = @"#include <metal_stdlib>\n"
                          "using namespace metal;\n"
                          "struct V { float4 at [[position]]; float2 uv; };\n"
                          "vertex V v(uint i [[vertex_id]]) { float2 p(float(i & 1) * 2, float(i >> 1) * 2); return {float4(p.x * 2 - 1, p.y * 2 - 1, 0, 1), p}; }\n"
                          "fragment float4 f(V in [[stage_in]], texture2d<float> t [[texture(0)]]) { constexpr sampler s(filter::linear); return float4(t.sample(s, in.uv).rgb, 1); }\n";
        NSError* error = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:code options:nil error:&error];
        MTLRenderPipelineDescriptor* d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [lib newFunctionWithName:@"v"];
        d.fragmentFunction = [lib newFunctionWithName:@"f"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        if (lib) m_copy = [dev newRenderPipelineStateWithDescriptor:d error:&error];
        m_commands = [dev newCommandQueue];
        if (!m_copy || !m_commands) {
            NSLog(@"late present: %@", error);
            m_failed = true;
            return false;
        }
        m_free = dispatch_semaphore_create(2);
        m_queue = dispatch_queue_create("Orre pictures", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
        return true;
    }
    void show(id<MTLTexture> picture, CAMetalLayer* layer) {
        dispatch_semaphore_t free = m_free;
        if (layer.drawableSize.width != picture.width || layer.drawableSize.height != picture.height)
            layer.drawableSize = CGSizeMake(picture.width, picture.height);
        id<CAMetalDrawable> drawable = [layer nextDrawable];   // (waits for the screen to let one go; nil after a second)
        id<MTLCommandBuffer> cb = drawable ? [m_commands commandBuffer] : nil;
        if (!cb) {
            dispatch_semaphore_signal(free);
            return;
        }
        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = drawable.texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:m_copy];
        [e setFragmentTexture:picture atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
#if !TARGET_OS_SIMULATOR   // (whose Metal does not say when a frame was shown)
        auto shown = onShown;
        [drawable addPresentedHandler:^(id<MTLDrawable> d) { if (shown && d.presentedTime > 0) shown(cb.GPUEndTime, d.presentedTime); }];
#endif
        [cb presentDrawable:drawable];
        auto done = onDone;
        [cb addCompletedHandler:^(id<MTLCommandBuffer> b) {
            if (done && b.GPUEndTime > 0) done(b.GPUEndTime);
            dispatch_semaphore_signal(free);
        }];
        [cb commit];
    }
};
