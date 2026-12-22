#import "Ren2iOSEntryBridge.h"
#import "Ren2iOS-Swift.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <stdlib.h>

static BOOL gRen2iOSLandscapeLocked = NO;
static BOOL gRen2iOSKeyboardSuppressed = NO;
static BOOL gInHostDismiss = NO;
static BOOL gRen2iOSHasTextRect = NO;
static __weak UIWindowScene *gRen2iOSPrimaryScene = nil;

typedef struct {
    int x;
    int y;
    int w;
    int h;
} Ren2iOSSDLRect;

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
typedef void (*VCSimpleIMP)(id, SEL);
typedef void (*VCSetIntIMP)(id, SEL, int);
typedef BOOL (*VCBoolIMP)(id, SEL);
typedef BOOL (*VCTFShouldBeginIMP)(id, SEL, UITextField *);
typedef void (*VCSetRectIMP)(id, SEL, Ren2iOSSDLRect);
typedef void (*VCNotifIMP)(id, SEL, NSNotification *);

static AppOrientIMP gOrigAppOrientIMP = NULL;
static VCOrientIMP gOrigVCOrientIMP = NULL;
static AppOpenURLIMP gOrigAppOpenURLIMP = NULL;
static VCSimpleIMP gOrigShowKeyboardIMP = NULL;
static VCSimpleIMP gOrigHideKeyboardIMP = NULL;
static VCBoolIMP gOrigStartTextInputIMP = NULL;
static VCBoolIMP gOrigStopTextInputIMP = NULL;
static VCBoolIMP gOrigIsKeyboardVisibleIMP = NULL;
static VCSetIntIMP gOrigSetKeyboardHeightIMP = NULL;
static VCSimpleIMP gOrigUpdateKeyboardIMP = NULL;
static VCTFShouldBeginIMP gOrigTFShouldBeginIMP = NULL;
static VCSetRectIMP gOrigSetTextInputRectIMP = NULL;
static VCNotifIMP gOrigKeyboardDidShowIMP = NULL;
static VCNotifIMP gOrigKeyboardDidHideIMP = NULL;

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

static void ren2ios_install_app_delegate_orientation_hook(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = NSClassFromString(@"SDLUIKitDelegate");
        if (!cls) {
            id<UIApplicationDelegate> delegate = UIApplication.sharedApplication.delegate;
            if (delegate) {
                cls = [delegate class];
            }
        }
        if (cls) {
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
    });
}

@interface Ren2iOSEarlyOrientationInstaller : NSObject
@end

@implementation Ren2iOSEarlyOrientationInstaller
+ (void)load {
    // Register supportedInterfaceOrientationsForWindow: before UIApplicationMain caches respondsToSelector:.
    ren2ios_install_app_delegate_orientation_hook();
}
@end

static UIInterfaceOrientationMask ren2ios_vc_supported_orientations(id self, SEL _cmd) {
    if (gRen2iOSLandscapeLocked) {
        return UIInterfaceOrientationMaskLandscape;
    }
    if (gOrigVCOrientIMP) {
        return gOrigVCOrientIMP(self, _cmd);
    }
    return UIInterfaceOrientationMaskAllButUpsideDown;
}

static void ren2ios_apply_landscape_geometry(BOOL forceRequest) {
    if (!gRen2iOSLandscapeLocked) {
        return;
    }
    if (@available(iOS 16.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) {
                continue;
            }
            UIWindowScene *ws = (UIWindowScene *)scene;
            BOOL needsOrientation = forceRequest
                || !UIInterfaceOrientationIsLandscape(ws.interfaceOrientation)
                || (ws.coordinateSpace.bounds.size.width < ws.coordinateSpace.bounds.size.height);
            if (!needsOrientation) {
                continue;
            }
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
    } else if (forceRequest) {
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

static void ren2ios_vc_set_keyboard_height(id self, SEL _cmd, int height) {
    if (gOrigSetKeyboardHeightIMP) {
        gOrigSetKeyboardHeightIMP(self, _cmd, gRen2iOSLandscapeLocked ? 0 : height);
    }
}

static void ren2ios_vc_update_keyboard(id self, SEL _cmd) {
    if (gOrigUpdateKeyboardIMP) {
        gOrigUpdateKeyboardIMP(self, _cmd);
    }
    if (gRen2iOSLandscapeLocked && [self isKindOfClass:[UIViewController class]]) {
        UIViewController *vc = (UIViewController *)self;
        UIView *v = vc.view;
        if (v) {
            if (!CGAffineTransformIsIdentity(v.transform)) {
                v.transform = CGAffineTransformIdentity;
            }
            UIWindow *win = v.window;
            if (win && win.bounds.size.width > win.bounds.size.height && !CGRectEqualToRect(v.frame, win.bounds)) {
                v.frame = win.bounds;
            }
        }
    }
}

static void ren2ios_vc_show_keyboard(id self, SEL _cmd) {
    if (gRen2iOSKeyboardSuppressed) {
        return;
    }
    if (gOrigShowKeyboardIMP) {
        gOrigShowKeyboardIMP(self, _cmd);
    }
}

static void ren2ios_vc_hide_keyboard(id self, SEL _cmd) {
    if (!gInHostDismiss) {
        // Ren'Py ended text input naturally; re-enable system keyboard for the next input box.
        gRen2iOSKeyboardSuppressed = NO;
    }
    if (gOrigHideKeyboardIMP) {
        gOrigHideKeyboardIMP(self, _cmd);
    }
}

static BOOL ren2ios_vc_start_text_input(id self, SEL _cmd) {
    if (gRen2iOSKeyboardSuppressed) {
        return NO;
    }
    if (gOrigStartTextInputIMP) {
        return gOrigStartTextInputIMP(self, _cmd);
    }
    return NO;
}

static BOOL ren2ios_vc_stop_text_input(id self, SEL _cmd) {
    if (!gInHostDismiss) {
        gRen2iOSKeyboardSuppressed = NO;
    }
    if (gOrigStopTextInputIMP) {
        return gOrigStopTextInputIMP(self, _cmd);
    }
    return YES;
}

static void ren2ios_vc_keyboard_did_show(id self, SEL _cmd, NSNotification *note) {
    if (gOrigKeyboardDidShowIMP) {
        gOrigKeyboardDidShowIMP(self, _cmd, note);
    }
}

static void ren2ios_vc_keyboard_did_hide(id self, SEL _cmd, NSNotification *note) {
    if (!gInHostDismiss && !gRen2iOSKeyboardSuppressed && gRen2iOSHasTextRect) {
        // User hid the iOS keyboard natively while an input box is still open; avoid auto-reopening.
        gRen2iOSKeyboardSuppressed = YES;
    }
    if (gOrigKeyboardDidHideIMP) {
        gOrigKeyboardDidHideIMP(self, _cmd, note);
    }
}

static BOOL ren2ios_vc_is_keyboard_visible(id self, SEL _cmd) {
    if (gRen2iOSKeyboardSuppressed) {
        // Report visible while suppressed so Ren'Py does not re-trigger start_text_input every frame.
        return YES;
    }
    if (gOrigIsKeyboardVisibleIMP) {
        return gOrigIsKeyboardVisibleIMP(self, _cmd);
    }
    return NO;
}

static BOOL ren2ios_vc_tf_should_begin(id self, SEL _cmd, UITextField *textField) {
    if (gRen2iOSKeyboardSuppressed) {
        return NO;
    }
    if (gOrigTFShouldBeginIMP) {
        return gOrigTFShouldBeginIMP(self, _cmd, textField);
    }
    return YES;
}

static void ren2ios_vc_set_text_input_rect(id self, SEL _cmd, Ren2iOSSDLRect rect) {
    if (rect.w <= 0 || rect.h <= 0) {
        if (!gInHostDismiss) {
            gRen2iOSKeyboardSuppressed = NO;
        }
        gRen2iOSHasTextRect = NO;
    } else if (!gRen2iOSHasTextRect) {
        gRen2iOSKeyboardSuppressed = NO;
        gRen2iOSHasTextRect = YES;
    }
    if (gOrigSetTextInputRectIMP) {
        gOrigSetTextInputRectIMP(self, _cmd, rect);
    }
}

void ren2ios_set_keyboard_suppressed(int suppressed) {
    gRen2iOSKeyboardSuppressed = (suppressed != 0);
}

void ren2ios_set_host_dismissing(int dismissing) {
    gInHostDismiss = (dismissing != 0);
}

void ren2ios_force_end_editing(void) {
    dispatch_block_t block = ^{
        BOOL prev = gInHostDismiss;
        gInHostDismiss = YES;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *win in ((UIWindowScene *)scene).windows) {
                    [win endEditing:YES];
                }
            }
        }
        for (UIWindow *win in UIApplication.sharedApplication.windows) {
            [win endEditing:YES];
        }
        gInHostDismiss = prev;
    };
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

void ren2ios_ensure_game_window_key(void) {
    dispatch_block_t block = ^{
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) {
                continue;
            }
            for (UIWindow *win in ((UIWindowScene *)scene).windows) {
                if (win.windowLevel == UIWindowLevelNormal && !win.isHidden && win.rootViewController) {
                    if (!win.isKeyWindow) {
                        [win makeKeyWindow];
                    }
                    return;
                }
            }
        }
        for (UIWindow *win in UIApplication.sharedApplication.windows) {
            if (win.windowLevel == UIWindowLevelNormal && !win.isHidden && win.rootViewController) {
                if (!win.isKeyWindow) {
                    [win makeKeyWindow];
                }
                return;
            }
        }
    };
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_sync(dispatch_get_main_queue(), block);
    }
}

static void ren2ios_restore_game_window_layout(void) {
    if (!gRen2iOSLandscapeLocked) {
        return;
    }
    ren2ios_apply_landscape_geometry(NO);
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) {
                continue;
            }
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *win in ws.windows) {
                if (win.windowLevel == UIWindowLevelNormal && !win.isHidden && win.rootViewController) {
                    UIView *v = win.rootViewController.view;
                    if (v) {
                        BOOL changed = NO;
                        if (!CGAffineTransformIsIdentity(v.transform)) {
                            v.transform = CGAffineTransformIdentity;
                            changed = YES;
                        }
                        if (win.bounds.size.width > win.bounds.size.height && !CGRectEqualToRect(v.frame, win.bounds)) {
                            v.frame = win.bounds;
                            changed = YES;
                        }
                        if (changed) {
                            [v setNeedsLayout];
                            [v layoutIfNeeded];
                        }
                    }
                }
            }
        }
    });
}

static void ren2ios_install_orientation_hooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ren2ios_install_app_delegate_orientation_hook();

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

            // Prevent SDL2/SDL3 from resizing/shifting its OpenGL/Metal view on keyboard open/close.
            for (NSString *selName in @[
                @"keyboardWillShow:",
                @"keyboardWillHide:",
            ]) {
                Method mKbd = class_getInstanceMethod(sdlVC, NSSelectorFromString(selName));
                if (mKbd) {
                    method_setImplementation(mKbd, (IMP)ren2ios_noop_keyboard_notif);
                }
            }
            Method mDidShow = class_getInstanceMethod(sdlVC, NSSelectorFromString(@"keyboardDidShow:"));
            if (mDidShow) {
                gOrigKeyboardDidShowIMP = (VCNotifIMP)method_setImplementation(
                    mDidShow, (IMP)ren2ios_vc_keyboard_did_show
                );
            }
            Method mDidHide = class_getInstanceMethod(sdlVC, NSSelectorFromString(@"keyboardDidHide:"));
            if (mDidHide) {
                gOrigKeyboardDidHideIMP = (VCNotifIMP)method_setImplementation(
                    mDidHide, (IMP)ren2ios_vc_keyboard_did_hide
                );
            }

            Method mSetH = class_getInstanceMethod(sdlVC, NSSelectorFromString(@"setKeyboardHeight:"));
            if (mSetH) {
                gOrigSetKeyboardHeightIMP = (VCSetIntIMP)method_setImplementation(
                    mSetH, (IMP)ren2ios_vc_set_keyboard_height
                );
            }
            Method mUpdateKbd = class_getInstanceMethod(sdlVC, NSSelectorFromString(@"updateKeyboard"));
            if (mUpdateKbd) {
                gOrigUpdateKeyboardIMP = (VCSimpleIMP)method_setImplementation(
                    mUpdateKbd, (IMP)ren2ios_vc_update_keyboard
                );
            }
            Method mShowKbd = class_getInstanceMethod(sdlVC, NSSelectorFromString(@"showKeyboard"));
            if (mShowKbd) {
                gOrigShowKeyboardIMP = (VCSimpleIMP)method_setImplementation(
                    mShowKbd, (IMP)ren2ios_vc_show_keyboard
                );
            }
            Method mHideKbd = class_getInstanceMethod(sdlVC, NSSelectorFromString(@"hideKeyboard"));
            if (mHideKbd) {
                gOrigHideKeyboardIMP = (VCSimpleIMP)method_setImplementation(
                    mHideKbd, (IMP)ren2ios_vc_hide_keyboard
                );
            }
            Method mStartTI = class_getInstanceMethod(sdlVC, NSSelectorFromString(@"startTextInput"));
            if (mStartTI) {
                gOrigStartTextInputIMP = (VCBoolIMP)method_setImplementation(
                    mStartTI, (IMP)ren2ios_vc_start_text_input
                );
            }
            Method mStopTI = class_getInstanceMethod(sdlVC, NSSelectorFromString(@"stopTextInput"));
            if (mStopTI) {
                gOrigStopTextInputIMP = (VCBoolIMP)method_setImplementation(
                    mStopTI, (IMP)ren2ios_vc_stop_text_input
                );
            }
            Method mIsVis = class_getInstanceMethod(sdlVC, NSSelectorFromString(@"isKeyboardVisible"));
            if (mIsVis) {
                gOrigIsKeyboardVisibleIMP = (VCBoolIMP)method_setImplementation(
                    mIsVis, (IMP)ren2ios_vc_is_keyboard_visible
                );
            }
            Method mSetRect = class_getInstanceMethod(sdlVC, NSSelectorFromString(@"setTextInputRect:"));
            if (mSetRect) {
                gOrigSetTextInputRectIMP = (VCSetRectIMP)method_setImplementation(
                    mSetRect, (IMP)ren2ios_vc_set_text_input_rect
                );
            }
            SEL tfBeginSel = @selector(textFieldShouldBeginEditing:);
            Method mTFBegin = class_getInstanceMethod(sdlVC, tfBeginSel);
            if (mTFBegin) {
                gOrigTFShouldBeginIMP = (VCTFShouldBeginIMP)method_setImplementation(
                    mTFBegin, (IMP)ren2ios_vc_tf_should_begin
                );
            } else {
                class_addMethod(sdlVC, tfBeginSel, (IMP)ren2ios_vc_tf_should_begin, "B@:@");
            }
        }

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:UIWindowDidBecomeVisibleNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
            ren2ios_apply_landscape_geometry(NO);
        }];
        [nc addObserverForName:UIWindowDidBecomeKeyNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
            ren2ios_apply_landscape_geometry(NO);
        }];
        for (NSNotificationName kbdNotif in @[
            UIKeyboardWillShowNotification,
            UIKeyboardDidShowNotification,
            UIKeyboardWillHideNotification,
            UIKeyboardDidHideNotification,
            UIKeyboardWillChangeFrameNotification,
            UIKeyboardDidChangeFrameNotification,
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
    ren2ios_apply_landscape_geometry(YES);
}

int ren2ios_entry_main(int argc, char **argv) {
    @autoreleasepool {
        [Ren2iOSLauncher presentLauncherAndWait];
    }

    int rc = launcher_main(argc, argv);
    exit(0);
    return rc;
}
