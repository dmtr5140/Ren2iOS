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

    private override init() {
        super.init()
    }

    @objc public class func presentLauncherAndWait() {
        shared.runLauncherLoop()
    }

    private func runLauncherLoop() {
        AppLockManager.shared.registerLifecycleObservers()

        let window: UIWindow
        if let scene = activeWindowScene() {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: UIScreen.main.bounds)
        }
        window.windowLevel = UIWindow.Level.normal + 1
        window.backgroundColor = UIColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 1.0)
        window.rootViewController = UIHostingController(rootView: LibraryView())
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

        try? FileManager.default.createDirectory(at: savesDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)

        setenv("RENPY_HOST_BASEDIR", container.path, 1)
        setenv("RENPY_HOST_GAMEDIR", gameDir.path, 1)
        setenv("RENPY_HOST_SAVEDIR", savesDir.path, 1)
        setenv("RENPY_HOST_SOURCE", game.source.rawValue, 1)

        selectedGame = game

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

    private func activeWindowScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first {
                $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
            }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }
}
