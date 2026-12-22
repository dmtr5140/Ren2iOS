import Combine
import Foundation
import LocalAuthentication
import SwiftUI
import UIKit

/// Handles biometric/passcode unlocking via LAContext and shows an opaque privacy shield in App Switcher.
@MainActor
final class AppLockManager: ObservableObject {
    static let shared = AppLockManager()

    @Published private(set) var isUnlocked = false
    @Published private(set) var isAuthenticating = false
    @Published private(set) var authError: String?

    private var shieldWindow: UIWindow?
    private var observersRegistered = false

    private init() {
        registerLifecycleObservers()
    }

    func registerLifecycleObservers() {
        guard !observersRegistered else { return }
        observersRegistered = true

        let nc = NotificationCenter.default
        nc.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showPrivacyShieldIfNeeded()
            }
        }
        nc.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.hidePrivacyShield()
            }
        }
        nc.addObserver(
            forName: UIScene.willDeactivateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showPrivacyShieldIfNeeded()
            }
        }
        nc.addObserver(
            forName: UIScene.didActivateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.hidePrivacyShield()
            }
        }
    }

    func authenticate(reason: String? = nil) {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        authError = nil

        let resolvedReason = reason ?? LocalizationManager.translateSync(
            "Разблокировать библиотеку Ren2iOS",
            "Unlock Ren2iOS Library"
        )
        let context = LAContext()
        context.localizedFallbackTitle = LocalizationManager.translateSync("Код-пароль", "Passcode")

        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            // If the device has no passcode or biometrics configured at all, unlock rather than bricking access.
            if let nsErr = policyError, nsErr.code == LAError.passcodeNotSet.rawValue {
                isAuthenticating = false
                isUnlocked = true
                return
            }
            isAuthenticating = false
            authError = policyError?.localizedDescription ?? LocalizationManager.translateSync(
                "Биометрия и код-пароль недоступны",
                "Biometrics and passcode are unavailable"
            )
            return
        }

        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: resolvedReason) { [weak self] success, error in
            Task { @MainActor in
                guard let self else { return }
                self.isAuthenticating = false
                if success {
                    self.isUnlocked = true
                    self.authError = nil
                } else {
                    self.isUnlocked = false
                    self.authError = error?.localizedDescription ?? LocalizationManager.translateSync(
                        "Аутентификация отменена",
                        "Authentication cancelled"
                    )
                }
            }
        }
    }

    func showPrivacyShieldIfNeeded() {
        // While locked, LockOverlayView is already opaque and catalog is encrypted.
        guard isUnlocked else { return }
        if shieldWindow == nil {
            let window = makeShieldWindow()
            shieldWindow = window
        }
        shieldWindow?.isHidden = false
    }

    func hidePrivacyShield() {
        shieldWindow?.isHidden = true
    }

    private func makeShieldWindow() -> UIWindow {
        let window: UIWindow
        if let scene = AppLockManager.activeWindowScene() {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: UIScreen.main.bounds)
        }
        window.windowLevel = UIWindow.Level.alert + 100
        window.backgroundColor = UIColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 1.0)
        window.rootViewController = UIHostingController(rootView: PrivacyShieldView())
        return window
    }

    static func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let active = scenes.first(where: {
            $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
        }) {
            return active
        }
        return scenes.first
    }
}
