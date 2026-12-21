#!/usr/bin/env python3
"""Make SDL 2.32's UIKit code work in an app that uses scenes: python3 tools/sdl_scenes.py SDL_SOURCE

Built with the iOS 27 SDK, an app has to use UIKit's scene life cycle or it does not open (Apple: "apps built with
the latest SDK must adopt the scene-based life cycle or they fail to launch"). OrreiOS does (ios/app/OrreiOS.m), but
SDL 2 was written before scenes and never got them (SDL 3 did):
- it makes its windows with initWithFrame:, which in an app with scenes belong to no scene and are never shown: the
  game's window and the window of a message box now go in the app's window scene;
- it asks UIApplication.statusBarOrientation which way the screen is turned: now the window scene's
  interfaceOrientation;
- it learns of a turn from UIApplicationDidChangeStatusBarOrientationNotification, an iOS 12 notification: now also
  each time its view is laid out (the call only acts on a change).
Each change has to match SDL's source exactly once, or nothing is written. Run twice, it changes nothing more."""
import os, sys

MARK = '/* OrreiOS (tools/sdl_scenes.py) */'

def edits(src):
    video_h = [
        ('void UIKit_ForceUpdateHomeIndicator(void);\n',
         'void UIKit_ForceUpdateHomeIndicator(void);\n\n'
         '#if defined(__OBJC__) && !TARGET_OS_TV\n'
         + MARK + '\n'
         '/* the app\'s window scene: the one in front, or any (nil only before the app has one) */\n'
         'UIWindowScene *UIKit_GetWindowScene(void);\n'
         '/* which way the app\'s screen is turned */\n'
         'UIInterfaceOrientation UIKit_GetInterfaceOrientation(void);\n'
         '#endif\n'),
    ]
    video_m = [
        ('    orient = [UIApplication sharedApplication].statusBarOrientation;\n',
         '    orient = UIKit_GetInterfaceOrientation();   ' + MARK + '\n'),
        ('SDL_bool UIKit_IsSystemVersionAtLeast(double version)\n',
         '#if !TARGET_OS_TV\n'
         + MARK + '\n'
         'UIWindowScene *UIKit_GetWindowScene(void)\n'
         '{\n'
         '    UIWindowScene *any = nil;\n'
         '    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {\n'
         '        if (![scene isKindOfClass:[UIWindowScene class]]) {\n'
         '            continue;\n'
         '        }\n'
         '        if (scene.activationState == UISceneActivationStateForegroundActive) {\n'
         '            return (UIWindowScene *)scene;\n'
         '        }\n'
         '        if (any == nil) {\n'
         '            any = (UIWindowScene *)scene;\n'
         '        }\n'
         '    }\n'
         '    return any;\n'
         '}\n\n'
         'UIInterfaceOrientation UIKit_GetInterfaceOrientation(void)\n'
         '{\n'
         '    UIWindowScene *scene = UIKit_GetWindowScene();\n'
         '    return scene != nil ? scene.interfaceOrientation : [UIApplication sharedApplication].statusBarOrientation;\n'
         '}\n'
         '#endif\n\n'
         'SDL_bool UIKit_IsSystemVersionAtLeast(double version)\n'),
    ]
    modes_m = [
        ('        return UIInterfaceOrientationIsLandscape([UIApplication sharedApplication].statusBarOrientation);\n',
         '        return UIInterfaceOrientationIsLandscape(UIKit_GetInterfaceOrientation());   ' + MARK + '\n'),
        ('    BOOL isLandscape = UIInterfaceOrientationIsLandscape([UIApplication sharedApplication].statusBarOrientation);\n',
         '    BOOL isLandscape = UIInterfaceOrientationIsLandscape(UIKit_GetInterfaceOrientation());   ' + MARK + '\n'),
        ('        switch ([UIApplication sharedApplication].statusBarOrientation) {\n',
         '        switch (UIKit_GetInterfaceOrientation()) {   ' + MARK + '\n'),
    ]
    window_m = [
        ('        uiwindow = [[SDL_uikitwindow alloc] initWithFrame:data.uiscreen.bounds];\n',
         '#if !TARGET_OS_TV\n'
         '        ' + MARK + '\n'
         '        UIWindowScene *scene = data.uiscreen == [UIScreen mainScreen] ? UIKit_GetWindowScene() : nil;\n'
         '        uiwindow = scene != nil ? [[SDL_uikitwindow alloc] initWithWindowScene:scene] : [[SDL_uikitwindow alloc] initWithFrame:data.uiscreen.bounds];\n'
         '#else\n'
         '        uiwindow = [[SDL_uikitwindow alloc] initWithFrame:data.uiscreen.bounds];\n'
         '#endif\n'),
    ]
    messagebox_m = [
        ('        alertwindow = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];\n',
         '#if !TARGET_OS_TV\n'
         '        ' + MARK + '\n'
         '        UIWindowScene *scene = UIKit_GetWindowScene();\n'
         '        alertwindow = scene != nil ? [[UIWindow alloc] initWithWindowScene:scene] : [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];\n'
         '#else\n'
         '        alertwindow = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];\n'
         '#endif\n'),
    ]
    viewcontroller_m = [
        ('#include "SDL_uikitopengles.h"\n',
         '#include "SDL_uikitopengles.h"\n#include "SDL_system.h"   ' + MARK + '\n'),
        ('    const CGSize size = self.view.bounds.size;\n'
         '    int w = (int) size.width;\n'
         '    int h = (int) size.height;\n'
         '\n'
         '    SDL_SendWindowEvent(window, SDL_WINDOWEVENT_RESIZED, w, h);\n',
         '    const CGSize size = self.view.bounds.size;\n'
         '    int w = (int) size.width;\n'
         '    int h = (int) size.height;\n'
         '\n'
         '#if !TARGET_OS_TV\n'
         '    ' + MARK + '\n'
         '    SDL_OnApplicationDidChangeStatusBarOrientation();\n'
         '#endif\n'
         '    SDL_SendWindowEvent(window, SDL_WINDOWEVENT_RESIZED, w, h);\n'),
    ]
    u = os.path.join(src, 'src', 'video', 'uikit')
    return {os.path.join(u, 'SDL_uikitvideo.h'): video_h, os.path.join(u, 'SDL_uikitvideo.m'): video_m,
            os.path.join(u, 'SDL_uikitmodes.m'): modes_m, os.path.join(u, 'SDL_uikitwindow.m'): window_m,
            os.path.join(u, 'SDL_uikitmessagebox.m'): messagebox_m, os.path.join(u, 'SDL_uikitviewcontroller.m'): viewcontroller_m}

def main():
    if len(sys.argv) != 2: sys.exit(__doc__.splitlines()[0])
    plan = edits(sys.argv[1])
    texts = {path: open(path, encoding='utf-8').read() for path in plan}
    if all(MARK in text for text in texts.values()):
        print('SDL already uses scenes'); return
    if any(MARK in text for text in texts.values()): sys.exit('SDL is partly changed already: start from a clean copy')
    for path, changes in plan.items():
        text = texts[path]
        for old, new in changes:
            if text.count(old) != 1: sys.exit('%s: expected once, found %d times:\n%s' % (path, text.count(old), old))
            text = text.replace(old, new)
        texts[path] = text
    left = [p for p in plan if p.endswith(('modes.m', 'video.m')) and 'statusBarOrientation' in texts[p].replace(
        ': [UIApplication sharedApplication].statusBarOrientation;', '')]
    if left: sys.exit('statusBarOrientation still asked in ' + ', '.join(left))
    for path, text in texts.items():
        open(path, 'w', encoding='utf-8', newline='\n').write(text)
    print('SDL uses scenes: %d changes in %d files' % (sum(len(c) for c in plan.values()), len(plan)))

if __name__ == '__main__':
    main()
