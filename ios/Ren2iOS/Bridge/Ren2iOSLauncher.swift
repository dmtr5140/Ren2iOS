import CoreFoundation
import Foundation
import SwiftUI
import UIKit

@objc(Ren2iOSLauncher)
@MainActor
public final class Ren2iOSLauncher: NSObject {
    @objc public static let shared = Ren2iOSLauncher()

    private var launcherWindow: UIWindow?
    private var selectedGame: GameEntry?

    var currentRootViewController: UIViewController? {
        launcherWindow?.rootViewController
    }

    private override init() {
        super.init()
    }

    @objc public class func presentLauncherAndWait() {
        shared.runLauncherLoop()
    }

    @objc public class func handleExternalFileURL(_ url: URL) {
        PendingImportManager.shared.enqueueIncomingURL(url)
    }

    private func runLauncherLoop() {
        AppLockManager.shared.registerLifecycleObservers()
        ren2ios_install_open_url_hook()
        PendingImportManager.shared.scanDocumentsInbox()

        let window: UIWindow
        if let scene = AppLockManager.activeWindowScene() {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: UIScreen.main.bounds)
        }
        window.windowLevel = UIWindow.Level.normal + 1
        window.backgroundColor = UIColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 1.0)
        window.rootViewController = UIHostingController(rootView: MainHostRootView())
        window.makeKeyAndVisible()
        self.launcherWindow = window

        while selectedGame == nil {
            CFRunLoopRun()
        }
    }

    func launch(game: GameEntry) {
        let container = CatalogStore.shared.containerURL(for: game.id)
        let gameDir = container.appendingPathComponent("game", isDirectory: true)
        let savesDir = container.appendingPathComponent("saves", isDirectory: true)
        let logsDir = container.appendingPathComponent("logs", isDirectory: true)
        let charactersDir = container.appendingPathComponent("characters", isDirectory: true)

        try? FileManager.default.createDirectory(at: savesDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: charactersDir, withIntermediateDirectories: true)

        setenv("RENPY_HOST_BASEDIR", container.path, 1)
        setenv("RENPY_HOST_GAMEDIR", gameDir.path, 1)
        setenv("RENPY_HOST_SAVEDIR", savesDir.path, 1)
        setenv("RENPY_HOST_SOURCE", game.source.rawValue, 1)
        if game.effectiveDesktopLayout {
            setenv("RENPY_VARIANT", "medium tablet touch ios mobile", 1)
        } else {
            unsetenv("RENPY_VARIANT")
        }
        setenv("SDL_IOS_ORIENTATIONS", "LandscapeLeft LandscapeRight", 1)
        setenv("SDL_ORIENTATIONS", "LandscapeLeft LandscapeRight", 1)

        ren2ios_lock_landscape_for_game()

        selectedGame = game

        // Keep launcherWindow visible as an opaque black landscape VC until UIWindowScene
        // actually finishes rotating to landscape, so SDL_CreateWindow starts with landscape bounds.
        if let win = launcherWindow {
            win.rootViewController = LandscapeTransitionViewController()
            win.makeKeyAndVisible()
        }

        let deadline = Date().addingTimeInterval(0.9)
        while Date() < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.02, false)
            if let ws = AppLockManager.activeWindowScene(),
               ws.coordinateSpace.bounds.width > ws.coordinateSpace.bounds.height
            {
                break
            }
            if let win = launcherWindow, win.bounds.width > win.bounds.height {
                break
            }
        }

        launcherWindow?.isHidden = true
        launcherWindow?.rootViewController = nil
        launcherWindow = nil

        if game.effectiveKeyboardEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                KeyboardOverlayController.shared.show()
            }
        }

        CFRunLoopStop(CFRunLoopGetMain())
    }

}

private final class LandscapeTransitionViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        .landscape
    }

    override var prefersStatusBarHidden: Bool {
        true
    }
}
