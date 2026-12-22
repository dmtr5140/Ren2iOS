#import "Ren2iOSEntryBridge.h"
#import "Ren2iOS-Swift.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <stdlib.h>

static BOOL gRen2iOSLandscapeLocked = NO;
static __weak UIWindowScene *gRen2iOSPrimaryScene = nil;

typedef void (*WinMakeKeyIMP)(UIWindow *, SEL);
typedef void (*WinSetRootVCIMP)(UIWindow *, SEL, UIViewController *);

static WinMakeKeyIMP gOrigWinMakeKeyIMP = NULL;
static WinSetRootVCIMP gOrigWinSetRootVCIMP = NULL;

static void ren2ios_win_set_root_vc(UIWindow *self, SEL _cmd, UIViewController *vc) {
    if (gRen2iOSPrimaryScene && self.windowScene == nil) {
        self.windowScene = gRen2iOSPrimaryScene;
    }
    if (gOrigWinSetRootVCIMP) {
        gOrigWinSetRootVCIMP(self, _cmd, vc);
    }
}

static void ren2ios_win_make_key_and_visible(UIWindow *self, SEL _cmd) {
    if (gRen2iOSPrimaryScene && self.windowScene == nil) {
        self.windowScene = gRen2iOSPrimaryScene;
    }
    if (gOrigWinMakeKeyIMP) {
        gOrigWinMakeKeyIMP(self, _cmd);
    }
}

static void ren2ios_install_window_scene_hooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = [UIWindow class];
        Method mRoot = class_getInstanceMethod(cls, @selector(setRootViewController:));
        if (mRoot) {
            gOrigWinSetRootVCIMP = (WinSetRootVCIMP)method_setImplementation(
                mRoot, (IMP)ren2ios_win_set_root_vc
            );
        }
        Method mKey = class_getInstanceMethod(cls, @selector(makeKeyAndVisible));
        if (mKey) {
            gOrigWinMakeKeyIMP = (WinMakeKeyIMP)method_setImplementation(
                mKey, (IMP)ren2ios_win_make_key_and_visible
            );
        }
    });
}

static void ren2ios_attach_orphan_windows_to_scene(UIWindowScene *scene) {
    if (!scene) {
        return;
    }
    ren2ios_install_window_scene_hooks();
    for (UIWindow *win in UIApplication.sharedApplication.windows) {
        if (win.windowScene == nil) {
            win.windowScene = scene;
        }
    }
}

@interface Ren2iOSSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation Ren2iOSSceneDelegate

- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)connectionOptions
{
    (void)session;
    if ([scene isKindOfClass:[UIWindowScene class]]) {
        UIWindowScene *ws = (UIWindowScene *)scene;
        gRen2iOSPrimaryScene = ws;
        ren2ios_attach_orphan_windows_to_scene(ws);
    }
    for (UIOpenURLContext *ctx in connectionOptions.URLContexts) {
        if (ctx.URL) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [Ren2iOSLauncher handleExternalFileURL:ctx.URL];
            });
        }
    }
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts {
    (void)scene;
    for (UIOpenURLContext *ctx in URLContexts) {
        if (ctx.URL) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [Ren2iOSLauncher handleExternalFileURL:ctx.URL];
            });
        }
    }
}

- (void)sceneDidBecomeActive:(UIScene *)scene {
    if ([scene isKindOfClass:[UIWindowScene class]]) {
        gRen2iOSPrimaryScene = (UIWindowScene *)scene;
        ren2ios_attach_orphan_windows_to_scene((UIWindowScene *)scene);
    }
    id<UIApplicationDelegate> appDel = UIApplication.sharedApplication.delegate;
    if ([appDel respondsToSelector:@selector(applicationDidBecomeActive:)]) {
        [appDel applicationDidBecomeActive:UIApplication.sharedApplication];
    }
}

- (void)sceneWillResignActive:(UIScene *)scene {
    (void)scene;
    id<UIApplicationDelegate> appDel = UIApplication.sharedApplication.delegate;
    if ([appDel respondsToSelector:@selector(applicationWillResignActive:)]) {
        [appDel applicationWillResignActive:UIApplication.sharedApplication];
    }
}

- (void)sceneWillEnterForeground:(UIScene *)scene {
    (void)scene;
    id<UIApplicationDelegate> appDel = UIApplication.sharedApplication.delegate;
    if ([appDel respondsToSelector:@selector(applicationWillEnterForeground:)]) {
        [appDel applicationWillEnterForeground:UIApplication.sharedApplication];
    }
}

- (void)sceneDidEnterBackground:(UIScene *)scene {
    (void)scene;
    id<UIApplicationDelegate> appDel = UIApplication.sharedApplication.delegate;
    if ([appDel respondsToSelector:@selector(applicationDidEnterBackground:)]) {
        [appDel applicationDidEnterBackground:UIApplication.sharedApplication];
    }
}

@end

typedef UIInterfaceOrientationMask (*AppOrientIMP)(id, SEL, UIApplication *, UIWindow *);
typedef UIInterfaceOrientationMask (*VCOrientIMP)(id, SEL);
typedef BOOL (*AppOpenURLIMP)(id, SEL, UIApplication *, NSURL *, NSDictionary<UIApplicationOpenURLOptionsKey, id> *);

static AppOrientIMP gOrigAppOrientIMP = NULL;
static VCOrientIMP gOrigVCOrientIMP = NULL;
static AppOpenURLIMP gOrigAppOpenURLIMP = NULL;

static BOOL ren2ios_app_open_url(
    id self,
    SEL _cmd,
    UIApplication *application,
    NSURL *url,
    NSDictionary<UIApplicationOpenURLOptionsKey, id> *options
) {
    if (url && !gRen2iOSLandscapeLocked) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [Ren2iOSLauncher handleExternalFileURL:url];
        });
        return YES;
    }
    if (gOrigAppOpenURLIMP) {
        return gOrigAppOpenURLIMP(self, _cmd, application, url, options);
    }
    return NO;
}

void ren2ios_install_open_url_hook(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        id<UIApplicationDelegate> delegate = UIApplication.sharedApplication.delegate;
        if (delegate) {
            Class cls = [delegate class];
            SEL sel = @selector(application:openURL:options:);
            Method m = class_getInstanceMethod(cls, sel);
            if (m) {
                gOrigAppOpenURLIMP = (AppOpenURLIMP)method_setImplementation(
                    m, (IMP)ren2ios_app_open_url
                );
            } else {
                class_addMethod(cls, sel, (IMP)ren2ios_app_open_url, "B@:@@@");
            }
        }

        [[NSNotificationCenter defaultCenter] addObserverForName:UIWindowDidBecomeVisibleNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            if (gRen2iOSPrimaryScene) {
                ren2ios_attach_orphan_windows_to_scene(gRen2iOSPrimaryScene);
            }
        }];
    });
}

static UIInterfaceOrientationMask ren2ios_app_supported_orientations(
    id self, SEL _cmd, UIApplication *application, UIWindow *window
) {
    if (gRen2iOSLandscapeLocked) {
        return UIInterfaceOrientationMaskLandscape;
    }
    if (gOrigAppOrientIMP) {
        return gOrigAppOrientIMP(self, _cmd, application, window);
    }
    return UIInterfaceOrientationMaskAllButUpsideDown;
}

static UIInterfaceOrientationMask ren2ios_vc_supported_orientations(id self, SEL _cmd) {
    if (gRen2iOSLandscapeLocked) {
        return UIInterfaceOrientationMaskLandscape;
    }
    if (gOrigVCOrientIMP) {
        return gOrigVCOrientIMP(self, _cmd);
    }
    return UIInterfaceOrientationMaskAllButUpsideDown;
}

static void ren2ios_apply_landscape_geometry(void) {
    if (!gRen2iOSLandscapeLocked) {
        return;
    }
    if (@available(iOS 16.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) {
                continue;
            }
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *win in ws.windows) {
                [win.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
            }
            UIWindowSceneGeometryPreferencesIOS *prefs =
                [[UIWindowSceneGeometryPreferencesIOS alloc]
                    initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape];
            [ws requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError * _Nonnull error) {
                (void)error;
            }];
        }
    } else {
        NSNumber *value = @(UIInterfaceOrientationLandscapeRight);
        [[UIDevice currentDevice] setValue:value forKey:@"orientation"];
        [UIViewController attemptRotationToDeviceOrientation];
    }
}

static void ren2ios_noop_keyboard_notif(id self, SEL _cmd, NSNotification *note) {
    (void)self;
    (void)_cmd;
    (void)note;
}

static void ren2ios_restore_game_window_layout(void) {
    if (!gRen2iOSLandscapeLocked) {
        return;
    }
    ren2ios_apply_landscape_geometry();
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) {
                continue;
            }
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *win in ws.windows) {
                if (win.windowLevel == UIWindowLevelNormal && !win.isHidden && win.rootViewController) {
                    UIView *v = win.rootViewController.view;
                    if (v && !CGRectEqualToRect(v.frame, win.bounds)) {
                        v.frame = win.bounds;
                    }
                    [v setNeedsLayout];
                    [v layoutIfNeeded];
                }
            }
        }
    });
}

static void ren2ios_install_orientation_hooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        id<UIApplicationDelegate> delegate = UIApplication.sharedApplication.delegate;
        if (delegate) {
            Class cls = [delegate class];
            SEL sel = @selector(application:supportedInterfaceOrientationsForWindow:);
            Method m = class_getInstanceMethod(cls, sel);
            if (m) {
                gOrigAppOrientIMP = (AppOrientIMP)method_setImplementation(
                    m, (IMP)ren2ios_app_supported_orientations
                );
            } else {
                class_addMethod(cls, sel, (IMP)ren2ios_app_supported_orientations, "Q@:@@");
            }
        }

        Class sdlVC = NSClassFromString(@"SDL_uikitviewcontroller");
        if (sdlVC) {
            SEL sel = @selector(supportedInterfaceOrientations);
            Method m = class_getInstanceMethod(sdlVC, sel);
            if (m) {
                gOrigVCOrientIMP = (VCOrientIMP)method_setImplementation(
                    m, (IMP)ren2ios_vc_supported_orientations
                );
            } else {
                class_addMethod(sdlVC, sel, (IMP)ren2ios_vc_supported_orientations, "Q@:");
            }

            // Prevent SDL2 from resizing/shifting its OpenGL/MetalANGLE view to portrait bounds on keyboard open/close.
            Method mShow = class_getInstanceMethod(sdlVC, @selector(keyboardWillShow:));
            if (mShow) {
                method_setImplementation(mShow, (IMP)ren2ios_noop_keyboard_notif);
            }
            Method mHide = class_getInstanceMethod(sdlVC, @selector(keyboardWillHide:));
            if (mHide) {
                method_setImplementation(mHide, (IMP)ren2ios_noop_keyboard_notif);
            }
        }

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:UIWindowDidBecomeVisibleNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
            ren2ios_apply_landscape_geometry();
        }];
        [nc addObserverForName:UIWindowDidBecomeKeyNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
            ren2ios_apply_landscape_geometry();
        }];
        for (NSNotificationName kbdNotif in @[
            UIKeyboardWillShowNotification,
            UIKeyboardDidShowNotification,
            UIKeyboardWillHideNotification,
            UIKeyboardDidHideNotification,
        ]) {
            [nc addObserverForName:kbdNotif
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(__unused NSNotification *note) {
                ren2ios_restore_game_window_layout();
            }];
        }
    });
}

void ren2ios_lock_landscape_for_game(void) {
    gRen2iOSLandscapeLocked = YES;
    ren2ios_install_orientation_hooks();
    ren2ios_apply_landscape_geometry();
}

int ren2ios_entry_main(int argc, char **argv) {
    @autoreleasepool {
        [Ren2iOSLauncher presentLauncherAndWait];
    }

    int rc = launcher_main(argc, argv);
    exit(0);
    return rc;
}
