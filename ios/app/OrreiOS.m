/* OrreiOS: the app. It opens Orre Launcher, whose own program runs on Node in this process (ios/launcher) and whose pages
 * show in a web view. Play puts the web view away and calls the game, which is a framework in the app, one for each game.
 *
 * Node's program and this file talk over a pair of sockets, one JSON object a line (ios/launcher/host.js):
 *   it says   {ready:url} {failed:text} {play:game, env:{...}} {back} {over} {close} {awake:bool} {screen:way} {url} {files:path} {copy:text} {done}
 *   the app   {event:"active"} back in the foreground, {event:"paused"} the launcher is over a game that stands still,
 *             {event:"resumed"} the game goes on, {event:"ended", code:n} the game is over
 *
 * A game runs once: its code keeps what it did, and iOS takes a framework out of an app only when the app ends. So MENU in
 * the game only has it wait under the launcher ({back} goes on with it), and after {over} another start needs the app
 * opened again ({close}; ios/launcher/start.js then starts the game by itself).
 *
 * The games need their memory at fixed places inside a 4 GiB window (host/colo.h, COLO_BASE), which can be anywhere free.
 * iOS gives different address space on different phones and versions, and on some a random part of it, so the window is
 * found here, from the start, before Node or the web view could be given the room, and held until the game maps over it
 * (host/ios.c). */
#include <sys/utsname.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <NodeMobile/NodeMobile.h>
#include <TargetConditionals.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stddef.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>

/* host/ios.c */
typedef struct { void (*tap)(void); void (*ended)(int code); void (*phone)(int* battery, int* heat);
                 int (*launcher)(void); void (*over)(void); int (*away)(void); void (*rest)(void); void (*safe)(int* top, int* bottom); } OrreShell;
typedef int (*RunGame)(const OrreShell* shell);

static int line_fd = -1;                     /* the app's end of the line */
static dispatch_source_t line_source;        /* (kept, or it would stop) */
static dispatch_semaphore_t after_play;      /* Node has done what it does after a game */
static NSString *documents, *data_folder;
static NSArray* wanted;                      /* the kinds of file the page asked for */

/* ---------------------------------------------------------------- the games' memory */
/* The places in the window, from its base (host/ios.c, main.c and os.c map them). Those marked needed have to be free;
 * the rest the game does without (with a warning in its log), so a window that has them all is looked for first. */
static const struct { int64_t from; uint64_t size; bool needed; } places[] = {
    {-0x80000000ll, 0x4000000, false}, {-0x40000000ll, 0x4000000, false},   /* mirrors of the console's memory */
    {0, 0x4000000, true}, {0x20000000, 0x10000000, true},                    /* its physical view; the game's own data */
    {0x70000000, 0x10000000, true},                                          /* threads' stacks */
    {0x80000000ll, 0x4000000, true}, {0xC0000000ll, 0x4000000, false},       /* the memory, and its uncached view */
    {0xCC000000ll, 0x100000, true}, {0xE0000000ll, 0x100000, true},          /* hardware registers, the locked cache */
    {0x100000000ll, 0x4000000, false},                                       /* another mirror */
};
enum { PLACES = sizeof places / sizeof *places };

static bool hold(uint64_t at, uint64_t size)
{
    vm_address_t where = (vm_address_t)at;
    /* VM_FLAGS_FIXED without VM_FLAGS_OVERWRITE: refused where anything is */
    return vm_map(mach_task_self(), &where, (vm_size_t)size, 0, VM_FLAGS_FIXED, MEMORY_OBJECT_NULL, 0, FALSE,
                  VM_PROT_NONE, VM_PROT_ALL, VM_INHERIT_NONE) == KERN_SUCCESS;
}

/* Where the app's address space ends. Not the same on every iPhone: before iOS 27 the room was below 64 GiB; iOS 27
 * iPhones measured by others end at 0x7180000000, with the room for big reservations just above 0x7000000000. */
static uint64_t space_top(void)
{
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS &&
        count * sizeof(natural_t) >= offsetof(task_vm_info_data_t, max_address) + sizeof info.max_address && info.max_address > 0x100000000ull)
        return info.max_address;
    return 0x1000000000ull;   /* (64 GiB, the most an older iPhone gives) */
}

/* what the address space looks like from 4 GiB to its end, for the log when no window was found: the free stretches
 * of 16 MiB or more (plain C: this runs before main has an autorelease pool) */
static char space_map[4096];
static void map_address_space(uint64_t top, const char* tried)
{
    size_t n = (size_t)snprintf(space_map, sizeof space_map, "the address space ends at %llx; free from 4 GiB up:\n", (unsigned long long)top);
    vm_address_t at = 0x100000000ull;   /* (mach_vm.h is not for iOS: vm_region_64 is the same on a 64-bit phone) */
    uint64_t free_from = at;
    for (int i = 0; i < 100000 && n < sizeof space_map; i++) {
        vm_size_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t object = MACH_PORT_NULL;
        const bool more = vm_region_64(mach_task_self(), &at, &size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object) == KERN_SUCCESS;
        const uint64_t until = more && at < top ? at : top;   /* (the next region, or the end) */
        if (until > free_from && until - free_from >= 0x1000000ull)
            n += (size_t)snprintf(space_map + n, sizeof space_map - n, "  %llx-%llx\n", (unsigned long long)free_from, (unsigned long long)until);
        if (!more || at >= top) break;
        at += size;
        free_from = at;
    }
    if (n < sizeof space_map) snprintf(space_map + n, sizeof space_map - n, "%s", tried);
}

/* for the launcher's log, once it has one */
static char window_note[224];

/* A test (a folder "no-mirrors" in the app's folder in Files): the two mirrors below the window are held empty and not
 * given to the game, as on an iOS 27 iPhone that has no room below 0x7000000000. The game maps nothing there (host/ios.c
 * view maps only over the app's reservations or where nothing is), so what reaches them stops with a crash report. */
static bool test_no_mirrors_below(void)
{
    const char* home = getenv("HOME");
    char path[1024];
    return home && (size_t)snprintf(path, sizeof path, "%s/Documents/no-mirrors", home) < sizeof path && access(path, F_OK) == 0;
}

/* Find a window and hold its places: ORRE_GAME_BASE and ORRE_GAME_SPANS say what was found (host/ios.c). Every base
 * that is a multiple of 4 GiB and leaves the window inside the address space is tried, from the top down. */
static void hold_places(void)
{
    const uint64_t top = space_top();
    const bool no_mirrors_below = test_no_mirrors_below();
    char tried[1024] = "";
    size_t tried_n = 0;
    for (int pass = 0; pass < 2; pass++) {
        /* from high to low: what Node, the web view and the system take is low */
        for (uint64_t base = (top - 0xE0100000ull) & ~0xFFFFFFFFull; base >= 0x100000000ull; base -= 0x100000000ull) {
            bool held[PLACES] = {false}, ok = true;
            for (int i = 0; i < PLACES && ok; i++) {
                if (pass == 1 && !places[i].needed) continue;
                if (base + places[i].from + places[i].size > top) { ok = false; break; }   /* (past the end: never a needed one, by the first base) */
                held[i] = hold(base + places[i].from, places[i].size);
                if (!held[i]) {
                    ok = false;
                    if (pass == 1 && tried_n < sizeof tried)
                        tried_n += (size_t)snprintf(tried + tried_n, sizeof tried - tried_n, "%llx: %llx is taken\n", base, base + places[i].from);
                }
            }
            if (ok && pass == 1)   /* the window has what it needs: whichever of the rest are free too */
                for (int i = 0; i < PLACES; i++)
                    if (!places[i].needed && base + places[i].from + places[i].size <= top) held[i] = hold(base + places[i].from, places[i].size);
            if (!ok) {
                for (int i = 0; i < PLACES; i++) if (held[i]) vm_deallocate(mach_task_self(), (vm_address_t)(base + places[i].from), (vm_size_t)places[i].size);
                continue;
            }
            char at[32], spans[PLACES * 32] = "";
            size_t n = 0;
            for (int i = 0; i < PLACES; i++)
                if (held[i] && !(no_mirrors_below && places[i].from < 0))   /* (the test's stay held, empty) */
                    n += (size_t)snprintf(spans + n, sizeof spans - n, "%s%llx+%llx", n ? "," : "", base + places[i].from, places[i].size);
            snprintf(at, sizeof at, "%llx", base);
            setenv("ORRE_GAME_BASE", at, 1);
            setenv("ORRE_GAME_SPANS", spans, 1);
            snprintf(window_note, sizeof window_note, "the game's window: %llx (%s); the address space ends at %llx%s",
                     (unsigned long long)base, pass ? "the needed places" : "every place", (unsigned long long)top,
                     no_mirrors_below ? "; TEST (no-mirrors folder): the two mirrors below it are held empty" : "");
            return;
        }
    }
    unsetenv("ORRE_GAME_BASE");
    map_address_space(top, tried);
    setenv("ORRE_GAME_MAP", space_map, 1);
    snprintf(window_note, sizeof window_note, "no window for the game; the address space ends at %llx", (unsigned long long)top);
}

/* ---------------------------------------------------------------- Node */
static void say(NSDictionary* message)
{
    NSMutableData* text = [[NSJSONSerialization dataWithJSONObject:message options:0 error:NULL] mutableCopy];
    [text appendBytes:"\n" length:1];
    const char* at = text.bytes;
    for (size_t left = text.length; left;) {
        const ssize_t n = write(line_fd, at, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return;
        at += n; left -= (size_t)n;
    }
}

static void* run_node(void* script)
{
    pthread_setname_np("node");
    /* Node wants its arguments side by side in one piece of memory */
    const char* const words[] = {"node", "--jitless", (const char*)script};
    char* argv[4] = {0};
    size_t size = 0;
    for (int i = 0; i < 3; i++) size += strlen(words[i]) + 1;
    char* all = malloc(size);
    for (int i = 0; i < 3; i++) { argv[i] = all; strcpy(all, words[i]); all += strlen(words[i]) + 1; }
    const int code = node_start(3, argv);
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:@"OrreNodeEnded" object:@(code)];
    });
    return NULL;
}

/* ---------------------------------------------------------------- the launcher on the screen */
@interface Launcher : UIViewController <WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate, UIDocumentPickerDelegate>
- (void)heard:(NSDictionary*)message;
- (void)comeBack;
- (void)goAway;
@end

static UIWindow* window;
static Launcher* launcher;
static UIImpactFeedbackGenerator *light_tap, *play_tap;
static UISelectionFeedbackGenerator* tick;

static void game_tap(void)   /* host/touch.c: a touch control is pressed */
{
    dispatch_async(dispatch_get_main_queue(), ^{ [light_tap impactOccurredWithIntensity:0.6]; [light_tap prepare]; });
}

static void game_phone(int* battery, int* heat)   /* host/ios.c, for the live stats: what the phone said last; asks again */
{
    static _Atomic int battery_now = -1, heat_now = -1;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIDevice.currentDevice.batteryMonitoringEnabled = YES;
        const float level = UIDevice.currentDevice.batteryLevel;
        battery_now = level < 0 ? -1 : (int)(level * 100 + 0.5f);
        heat_now = (int)NSProcessInfo.processInfo.thermalState;
    });
    *battery = battery_now;
    *heat = heat_now;
}

/* How the screen may be held: as the phone is ("auto"; its rotation lock counts), or one way whatever the phone is ("upright",
 * "sideways"). screen.json in the launcher's folder keeps it (ios/launcher/start.js writes it) */
static NSString* screen_way = @"auto";
static UIInterfaceOrientationMask screen_mask(void)
{
    if ([screen_way isEqual:@"upright"]) return UIInterfaceOrientationMaskPortrait;
    if ([screen_way isEqual:@"sideways"]) return UIInterfaceOrientationMaskLandscape;
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? UIInterfaceOrientationMaskAll : UIInterfaceOrientationMaskAllButUpsideDown;
}
static void read_screen_way(void)
{
    NSData* kept = [NSData dataWithContentsOfFile:[data_folder stringByAppendingPathComponent:@"screen.json"]];
    NSDictionary* said = kept ? [NSJSONSerialization JSONObjectWithData:kept options:0 error:NULL] : nil;
    NSString* way = [said isKindOfClass:NSDictionary.class] ? said[@"screen"] : nil;
    if ([way isKindOfClass:NSString.class]) screen_way = way;
}
/* every window the app has: the launcher's, the game's, a message's (all in the app's one scene) */
static NSArray<UIWindow*>* app_windows(void)
{
    NSMutableArray<UIWindow*>* all = [NSMutableArray new];
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class]) [all addObjectsFromArray:((UIWindowScene*)scene).windows];
    return all;
}
static void turn_screen(NSString* way)
{
    screen_way = [way copy];
    for (UIWindow* each in app_windows()) [each.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowSceneGeometryPreferencesIOS* want = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:screen_mask()];
        [(UIWindowScene*)scene requestGeometryUpdateWithPreferences:want errorHandler:^(NSError* error) { NSLog(@"the screen did not turn: %@", error); }];
    }
}

/* host/touch.c: the room the camera and the home bar need at the top and bottom, in the game's pixels */
static void game_safe(int* top, int* bottom)
{
    static _Atomic int top_now, bottom_now;
    void (^look)(void) = ^{
        UIEdgeInsets room = UIEdgeInsetsZero;
        CGFloat scale = 0;
        for (UIWindow* each in app_windows()) {
            if (each.hidden) continue;
            room.top = MAX(room.top, each.safeAreaInsets.top); room.bottom = MAX(room.bottom, each.safeAreaInsets.bottom);
            scale = MAX(scale, each.screen.nativeScale);
        }
        if (scale <= 0) scale = UIScreen.mainScreen.nativeScale;
        top_now = (int)(room.top * scale + 0.5); bottom_now = (int)(room.bottom * scale + 0.5);
    };
    if (NSThread.isMainThread) look(); else dispatch_async(dispatch_get_main_queue(), look);
    *top = top_now;
    *bottom = bottom_now;
}

static void game_ended(int code)   /* the last thing before the app closes */
{
    say(@{@"event": @"ended", @"code": @(code)});
    dispatch_semaphore_wait(after_play, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
}

/* The launcher over a game, which waits inside these on the main thread (host/ios.c colo_ios_launcher) */
static enum { WAITING, BACK, OVER } answer;
static void turn(void)
{
    @autoreleasepool {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
        CFRunLoopRunInMode((__bridge CFStringRef)UITrackingRunLoopMode, 0, true);   /* (while a finger scrolls) */
    }
}
static bool away;   /* not in front: a call, Control Center, the app switcher, another app */
static int game_away(void) { return away; }
static void game_rest(void) { while (away) turn(); }
static int game_launcher(void)   /* 1: the player ended the game */
{
    answer = WAITING;
    say(@{@"event": @"paused"});
    [launcher comeBack];
    while (answer == WAITING) turn();
    if (answer == OVER) return 1;
    say(@{@"event": @"resumed"});
    [launcher goAway];
    return 0;
}
static void game_over(void)   /* the app is the launcher's from here on */
{
    say(@{@"event": @"ended", @"code": @0});
    if (answer != OVER) [launcher comeBack];
    for (;;) turn();
}

@implementation Launcher {
    WKWebView* web;
    UIActivityIndicatorView* spinner;
    UIImageView* mark;
    UILabel* note;
    NSURL* page;
    BOOL playing;
    __weak UIWindow* game_window;
    BOOL game_awake;
    BOOL stay;   /* a sheet stands on the keyboard: the web view is not to move */
    void (^picked)(id _Nullable, NSString* _Nullable);
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return screen_mask(); }
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }

- (void)viewDidLoad
{
    [super viewDidLoad];
    UIColor* plum = [UIColor colorWithRed:0x2a / 255.0 green:0x0b / 255.0 blue:0x26 / 255.0 alpha:1];
    self.view.backgroundColor = plum;
    [self openWeb:plum];

    NSString* art = [NSBundle.mainBundle pathForResource:@"orre/launcher/src/assets/brand-mark" ofType:@"png"];
    mark = [[UIImageView alloc] initWithImage:art ? [UIImage imageWithContentsOfFile:art] : nil];
    mark.contentMode = UIViewContentModeScaleAspectFit;
    spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.color = [UIColor colorWithRed:1 green:0.78 blue:0.35 alpha:1];
    [spinner startAnimating];
    note = [UILabel new];
    note.textColor = UIColor.whiteColor;
    note.font = [UIFont systemFontOfSize:15];
    note.numberOfLines = 0;
    note.textAlignment = NSTextAlignmentCenter;
    for (UIView* view in @[mark, spinner, note]) [self.view addSubview:view];

    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(nodeEnded:) name:@"OrreNodeEnded" object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboardMoves:) name:UIKeyboardWillChangeFrameNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboardGone) name:UIKeyboardDidHideNotification object:nil];
}

- (void)openWeb:(UIColor*)plum
{
    WKWebViewConfiguration* setup = [WKWebViewConfiguration new];
    setup.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;   /* the Jukebox */
    setup.allowsInlineMediaPlayback = YES;
    [setup.userContentController addScriptMessageHandlerWithReply:self contentWorld:WKContentWorld.pageWorld name:@"orre"];
    web = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:setup];
    web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    web.navigationDelegate = self;
    web.UIDelegate = self;
    web.opaque = NO;
    web.backgroundColor = plum;
    web.allowsLinkPreview = NO;
    web.alpha = 0;
    web.scrollView.delegate = self;
    web.scrollView.bounces = NO;
    web.scrollView.scrollEnabled = NO;   /* its pages scroll their own parts */
    web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    if (@available(iOS 16.4, *)) web.inspectable = YES;
    [self.view insertSubview:web atIndex:0];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    const CGPoint middle = CGPointMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds));
    mark.frame = CGRectMake(middle.x - 44, middle.y - 74, 88, 88);
    spinner.center = CGPointMake(middle.x, middle.y + 44);
    const CGFloat width = MIN(self.view.bounds.size.width - 80, 620);
    note.frame = CGRectMake(middle.x - width / 2, middle.y + 24, width, 140);
}

/* (a web view moves its page up for the keyboard, and with scrolling off would leave it there) */
- (void)keyboardGone { stay = NO; [web.scrollView setContentOffset:CGPointZero animated:YES]; }

/* The page hears how much of it the keyboard covers. With a sheet open (a report) it makes room itself and scrolls there,
 * so the web view must not move the page as well (page.js, orreKeyboard) */
- (void)keyboardMoves:(NSNotification*)moved
{
    if (!web) return;
    const CGRect all = self.view.bounds, keys = [self.view convertRect:[moved.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue] fromView:nil];
    /* (an iPad's small keyboard floats, and covers nothing for good) */
    const CGFloat covered = CGRectGetMaxY(keys) + 1 < CGRectGetMaxY(all) ? 0 : MAX(0, CGRectGetMaxY(all) - CGRectGetMinY(keys));
    if (covered <= 0) stay = NO;
    NSString* tell = [NSString stringWithFormat:@"window.orreKeyboard ? window.orreKeyboard(%.1f, %.1f) : false", covered, all.size.height];
    WKWebView* told = web;
    [web evaluateJavaScript:tell completionHandler:^(id sheet, NSError* error) {
        if (told != self->web || covered <= 0) return;
        self->stay = [sheet isKindOfClass:NSNumber.class] && [sheet boolValue];
        if (self->stay) [told.scrollView setContentOffset:CGPointZero animated:NO];
    }];
}
- (void)scrollViewDidScroll:(UIScrollView*)view
{
    if (stay && !CGPointEqualToPoint(view.contentOffset, CGPointZero)) [view setContentOffset:CGPointZero animated:NO];
}

- (void)trouble:(NSString*)text
{
    if (playing) return;
    [spinner stopAnimating];
    note.text = [text stringByAppendingString:@"\nClose OrreiOS and open it again. If it goes on, launcher-log.txt in its folder in Files says why."];
    [UIView animateWithDuration:0.2 animations:^{ self->web.alpha = 0; self->mark.alpha = self->note.alpha = 1; }];
}
- (void)nodeEnded:(NSNotification*)ended { [self trouble:[NSString stringWithFormat:@"The launcher stopped (%@).", ended.object]]; }

/* --- what Node's program says */
- (void)heard:(NSDictionary*)message
{
    NSString* text;
    if ((text = message[@"failed"])) [self trouble:[@"The launcher could not start: " stringByAppendingString:text]];
    if ((text = message[@"screen"])) turn_screen(text);
    if (playing) { if ((text = message[@"ready"])) page = [NSURL URLWithString:text]; return; }
    if (message[@"awake"]) UIApplication.sharedApplication.idleTimerDisabled = [message[@"awake"] boolValue];
    if (message[@"back"] && answer == WAITING) answer = BACK;
    if (message[@"over"] && answer == WAITING) answer = OVER;
    if (message[@"close"]) {
        /* the way the home gesture leaves, then the end */
        [UIApplication.sharedApplication performSelector:NSSelectorFromString(@"suspend") withObject:nil afterDelay:0];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ _exit(0); });
    }
    if ((text = message[@"ready"])) {
        NSURL* url = [NSURL URLWithString:text];
        if (![url isEqual:page] || web.alpha == 0) { page = url; [web loadRequest:[NSURLRequest requestWithURL:url]]; }
    }
    if ((text = message[@"url"])) [UIApplication.sharedApplication openURL:[NSURL URLWithString:text] options:@{} completionHandler:nil];
    if ((text = message[@"files"])) {
        NSURLComponents* place = [NSURLComponents componentsWithURL:[NSURL fileURLWithPath:text] resolvingAgainstBaseURL:NO];
        place.scheme = @"shareddocuments";
        if (place.URL) [UIApplication.sharedApplication openURL:place.URL options:@{} completionHandler:nil];
    }
    if ((text = message[@"copy"])) UIPasteboard.generalPasteboard.string = text;
    if (message[@"play"]) [self play:message[@"play"] with:message[@"env"]];
}

- (void)play:(NSString*)game with:(NSDictionary*)settings
{
    playing = YES;
    window.userInteractionEnabled = NO;
    for (NSString* name in settings) setenv(name.UTF8String, [settings[name] description].UTF8String, 1);
    self.view.backgroundColor = UIColor.blackColor;
    mark.hidden = YES; note.hidden = YES; spinner.hidden = YES;
    [UIView animateWithDuration:0.25 animations:^{ self->web.alpha = 0; } completion:^(BOOL finished) {
        [self closeWeb];
        [self performSelector:@selector(run:) withObject:game afterDelay:0];
    }];
}

- (void)comeBack
{
    playing = NO;
    for (UIWindow* each in app_windows()) if (each != window && each.isKeyWindow) game_window = each;
    game_awake = UIApplication.sharedApplication.idleTimerDisabled;
    UIApplication.sharedApplication.idleTimerDisabled = NO;
    UIColor* plum = [UIColor colorWithRed:0x2a / 255.0 green:0x0b / 255.0 blue:0x26 / 255.0 alpha:1];
    self.view.backgroundColor = plum;
    mark.hidden = note.hidden = spinner.hidden = NO;
    mark.alpha = 1; note.alpha = 0;
    [spinner startAnimating];
    [self openWeb:plum];
    if (page) [web loadRequest:[NSURLRequest requestWithURL:page]];
    window.windowLevel = UIWindowLevelNormal + 1;   /* over the game's */
    window.userInteractionEnabled = YES;
    window.alpha = 0;
    [window makeKeyAndVisible];
    [UIView animateWithDuration:0.2 animations:^{ window.alpha = 1; }];
}

- (void)goAway
{
    playing = YES;
    window.userInteractionEnabled = NO;
    if (self.presentedViewController) [self dismissViewControllerAnimated:NO completion:nil];
    UIApplication.sharedApplication.idleTimerDisabled = game_awake;
    [UIView animateWithDuration:0.2 animations:^{ window.alpha = 0; } completion:^(BOOL finished) {
        if (!self->playing) return;   /* (back already) */
        window.hidden = YES;
        window.alpha = 1;
        [self closeWeb];
    }];
    [game_window makeKeyWindow];
}

- (void)closeWeb
{
    [web stopLoading];
    [web.configuration.userContentController removeAllScriptMessageHandlers];
    [web removeFromSuperview];
    web = nil;
}

/* the game runs inside this, on the main thread, as SDL runs a game of its own */
- (void)run:(NSString*)game
{
    NSString* name = [game isEqualToString:@"xd"] ? @"GaleOfDarkness" : @"Colosseum";
    NSString* path = [NSString stringWithFormat:@"%@/%@.framework/%@", NSBundle.mainBundle.privateFrameworksPath, name, name];
    void* library = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    RunGame run = library ? (RunGame)dlsym(library, "colo_ios_run") : NULL;
    if (!run) {
        NSLog(@"%s", dlerror());
        playing = NO;
        note.hidden = mark.hidden = NO;
        [self trouble:@"The game could not be opened."];
        say(@{@"event": @"ended", @"code": @1});
        return;
    }
    /* its window goes over this one, which then has nothing left to show */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ window.hidden = YES; });
    /* (the places stay held: the game maps over them, host/ios.c) */
    static const OrreShell shell = {game_tap, game_ended, game_phone, game_launcher, game_over, game_away, game_rest, game_safe};
    exit(run(&shell));   /* (it does not come back: host/ios.c ends the app when the game does) */
}

/* --- what the pages ask of the phone */
- (void)userContentController:(WKUserContentController*)controller didReceiveScriptMessage:(WKScriptMessage*)message replyHandler:(void (^)(id _Nullable, NSString* _Nullable))reply
{
    NSDictionary* asked = [message.body isKindOfClass:NSDictionary.class] ? message.body : @{};
    NSString* feel = asked[@"feel"];
    if (feel) {
        if ([feel isEqual:@"tick"]) { [tick selectionChanged]; [tick prepare]; }
        else if ([feel isEqual:@"play"]) [play_tap impactOccurred];
        else { [light_tap impactOccurred]; [light_tap prepare]; }
        reply(nil, nil);
    } else if (asked[@"paste"]) reply(UIPasteboard.generalPasteboard.string ?: @"", nil);
    else if (asked[@"pick"]) {
        if (picked) { reply(nil, @"Another file is being chosen."); return; }
        picked = [reply copy];
        wanted = asked[@"pick"];
        UIDocumentPickerViewController* picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
        picker.allowsMultipleSelection = [asked[@"many"] boolValue];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    } else reply(nil, @"unknown request");
}

- (void)answerPicked:(id)value error:(NSString*)error
{
    void (^answer)(id, NSString*) = picked;
    picked = nil;
    if (answer) answer(value, error);
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)picker { [self answerPicked:@{@"paths": @[]} error:nil]; }
- (void)documentPicker:(UIDocumentPickerViewController*)picker didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls
{
    /* each is a copy of ours already: it moves into the app's folder, a disc image beside the saves */
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager* files = NSFileManager.defaultManager;
        NSMutableArray* paths = [NSMutableArray array];
        NSString* wrong = nil;
        for (NSURL* url in urls) {
            NSString* name = url.lastPathComponent; NSString* kind = name.pathExtension.lowercaseString;
            if (wanted.count && ![wanted containsObject:kind]) {
                wrong = [NSString stringWithFormat:@"%@ isn't the right kind of file (.%@).", name, [wanted componentsJoinedByString:@", ."]];
                [files removeItemAtURL:url error:NULL];
                continue;
            }
            NSString* folder = [@[@"iso", @"gcm"] containsObject:kind] ? documents : [documents stringByAppendingPathComponent:@"Imported"];
            [files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
            NSString* target = [folder stringByAppendingPathComponent:name];
            for (int n = 2; [files fileExistsAtPath:target]; n++)
                target = [folder stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d.%@", name.stringByDeletingPathExtension, n, name.pathExtension]];
            NSError* error = nil;
            if ([files moveItemAtURL:url toURL:[NSURL fileURLWithPath:target] error:&error]) [paths addObject:target];
            else wrong = error.localizedDescription;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSMutableDictionary* answer = [@{@"paths": paths} mutableCopy];
            if (wrong) answer[@"error"] = wrong;
            [self answerPicked:answer error:nil];
        });
    });
}

/* --- the web view */
- (void)webView:(WKWebView*)view decidePolicyForNavigationAction:(WKNavigationAction*)action decisionHandler:(void (^)(WKNavigationActionPolicy))decide
{
    NSURL* url = action.request.URL;
    const BOOL ours = [url.host isEqual:@"127.0.0.1"] || [@[@"about", @"blob"] containsObject:url.scheme ?: @""];
    decide(ours ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
    if (!ours && [@[@"https", @"http", @"mailto"] containsObject:url.scheme ?: @""]) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}
- (void)webView:(WKWebView*)view decidePolicyForNavigationResponse:(WKNavigationResponse*)answer decisionHandler:(void (^)(WKNavigationResponsePolicy))decide
{
    const NSInteger code = [answer.response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse*)answer.response).statusCode : 200;
    decide(code < 400 ? WKNavigationResponsePolicyAllow : WKNavigationResponsePolicyCancel);
    if (code >= 400) [self trouble:[NSString stringWithFormat:@"The launcher's page did not open (%ld).", (long)code]];
}
- (void)webView:(WKWebView*)view didFinishNavigation:(WKNavigation*)navigation
{
    [UIView animateWithDuration:0.35 delay:0.05 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self->web.alpha = 1; self->mark.alpha = 0; self->note.alpha = 0;
    } completion:^(BOOL finished) { [self->spinner stopAnimating]; }];
}
- (void)tryAgain { if (!playing && page) [web loadRequest:[NSURLRequest requestWithURL:page]]; }
- (void)webView:(WKWebView*)view didFailProvisionalNavigation:(WKNavigation*)navigation withError:(NSError*)error
{
    if (error.code != NSURLErrorCancelled && error.code != 102 /* refused above */) [self performSelector:@selector(tryAgain) withObject:nil afterDelay:0.5];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView*)view { [self tryAgain]; }   /* iOS took its memory back */

- (void)webView:(WKWebView*)view runJavaScriptConfirmPanelWithMessage:(NSString*)message initiatedByFrame:(WKFrameInfo*)frame completionHandler:(void (^)(BOOL))done
{
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:nil message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction* a) { done(NO); }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { done(YES); }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)webView:(WKWebView*)view runJavaScriptAlertPanelWithMessage:(NSString*)message initiatedByFrame:(WKFrameInfo*)frame completionHandler:(void (^)(void))done
{
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:nil message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* a) { done(); }]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end

/* ---------------------------------------------------------------- the app */
static void listen_to_node(void)
{
    dispatch_queue_t queue = dispatch_queue_create("orre.line", DISPATCH_QUEUE_SERIAL);   /* (not the main one: the game has it) */
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)line_fd, 0, queue);
    NSMutableData* rest = [NSMutableData data];
    dispatch_source_set_event_handler(source, ^{
        char part[16384];
        const ssize_t n = read(line_fd, part, sizeof part);
        if (n <= 0) { if (n == 0) dispatch_source_cancel(source); return; }
        [rest appendBytes:part length:(NSUInteger)n];
        for (;;) {
            const char* end = memchr(rest.bytes, '\n', rest.length);
            if (!end) break;
            const NSUInteger length = (NSUInteger)(end - (const char*)rest.bytes);
            id message = [NSJSONSerialization JSONObjectWithData:[rest subdataWithRange:NSMakeRange(0, length)] options:0 error:NULL];
            [rest replaceBytesInRange:NSMakeRange(0, length + 1) withBytes:NULL length:0];
            if (![message isKindOfClass:NSDictionary.class]) continue;
            if (message[@"done"]) dispatch_semaphore_signal(after_play);   /* (the main thread is waiting for it) */
            else dispatch_async(dispatch_get_main_queue(), ^{ [launcher heard:message]; });
        }
    });
    line_source = source;
    dispatch_resume(source);
}

static void start_node(void)
{
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) { [launcher heard:@{@"failed": @(strerror(errno))}]; return; }
    line_fd = pair[0];
    const int on = 1;
    setsockopt(line_fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    listen_to_node();

    NSString* orre = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"orre"];
    NSString* token = [NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""].lowercaseString;
#if TARGET_OS_SIMULATOR
    if (getenv("ORRE_TOKEN")) token = @(getenv("ORRE_TOKEN"));   /* (tools/ios_sim.sh presses Play itself) */
#endif
    /* for the launcher's problem report and its update check: this app's version, the iPhone's model and iOS */
    struct utsname machine;
    NSString* model = uname(&machine) == 0 ? @(machine.machine) : @"";
    NSString* version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
    NSDictionary<NSString*, NSString*>* about = @{
        @"ORRE_APP_VERSION": version, @"ORRE_DEVICE": model, @"ORRE_SYSTEM": UIDevice.currentDevice.systemVersion,
        @"ORRE_LAUNCHER": [orre stringByAppendingPathComponent:@"launcher"], @"ORRE_GAMES": [orre stringByAppendingPathComponent:@"games"],
        @"ORRE_BINARIES": NSBundle.mainBundle.privateFrameworksPath, @"ORRE_FILES": documents, @"ORRE_DATA": data_folder,
        @"ORRE_TOKEN": token, @"ORRE_PORT": @"47815",
        @"ORRE_FD": [NSString stringWithFormat:@"%d", pair[1]],
    };
    for (NSString* name in about) setenv(name.UTF8String, about[name].UTF8String, 1);

    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 8 << 20);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    pthread_t thread;
    static char* script;
    script = strdup([orre stringByAppendingPathComponent:@"phone/start.js"].fileSystemRepresentation);
    if (pthread_create(&thread, &attr, run_node, script)) [launcher heard:@{@"failed": @"no thread for it"}];
}

@interface OrreDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow* window;
@end
@implementation OrreDelegate
- (BOOL)application:(UIApplication*)app didFinishLaunchingWithOptions:(NSDictionary*)options
{
    documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    data_folder = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"launcher"];
    for (NSString* folder in @[documents, data_folder]) [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    /* the HD textures can be fetched again: not for iCloud's backup */
    for (NSString* mods in @[@"game/mods", @"game-xd/mods"])
        [[NSURL fileURLWithPath:[data_folder stringByAppendingPathComponent:mods]] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    const int log = open([documents stringByAppendingPathComponent:@"launcher-log.txt"].fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (log >= 0) { dup2(log, STDOUT_FILENO); dup2(log, STDERR_FILENO); close(log); }
    if (*window_note) fprintf(stderr, "%s\n", window_note);
    signal(SIGPIPE, SIG_IGN);
    after_play = dispatch_semaphore_create(0);
    light_tap = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    play_tap = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    tick = [UISelectionFeedbackGenerator new];

    read_screen_way();
    launcher = [Launcher new];   /* (its window comes with the app's scene: OrreScene) */
    return YES;
}
- (UIInterfaceOrientationMask)application:(UIApplication*)app supportedInterfaceOrientationsForWindow:(UIWindow*)which { return screen_mask(); }
@end

/* The app's one scene (Info.plist's UIApplicationSceneManifest). Built with the iOS 27 SDK, an app that has none does
   not open; and with scenes, iOS no longer tells the app delegate when the app comes and goes: it tells this. */
@interface OrreScene : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow* window;
@end
@implementation OrreScene
static NSArray<UIWindow*>* parked;   /* the windows of a scene iOS let go of, for the next one */
- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)session options:(UISceneConnectionOptions*)options
{
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    UIWindowScene* here = (UIWindowScene*)scene;
    if (window) {   /* (iOS can let a scene in the background go and give the app a new one: its windows move to it) */
        for (UIWindow* each in parked) each.windowScene = here;
        parked = nil;
        self.window = window;
        return;
    }
    self.window = window = [[UIWindow alloc] initWithWindowScene:here];
    window.rootViewController = launcher;
    [window makeKeyAndVisible];
    start_node();
}
- (void)sceneDidDisconnect:(UIScene*)scene
{
    if ([scene isKindOfClass:UIWindowScene.class]) parked = [((UIWindowScene*)scene).windows copy];
}
/* iOS takes away the port the pages come from while the app is in the background */
- (void)sceneWillEnterForeground:(UIScene*)scene { if (line_fd >= 0) say(@{@"event": @"active"}); }
- (void)sceneWillResignActive:(UIScene*)scene { away = true; }
- (void)sceneDidBecomeActive:(UIScene*)scene { away = false; }
@end

int main(int argc, char** argv)
{
    hold_places();
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(OrreDelegate.class)); }
}
