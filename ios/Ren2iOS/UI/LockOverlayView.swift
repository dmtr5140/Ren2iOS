import SwiftUI

/// Neutral opaque shield shown in App Switcher when app resigns active.
struct PrivacyShieldView: View {
    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.07, blue: 0.10)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 44, weight: .medium))
                    .foregroundColor(Color.white.opacity(0.65))
                Text("Ren2iOS")
                    .font(.headline)
                    .foregroundColor(Color.white.opacity(0.65))
            }
        }
    }
}

/// Lock gate displayed before catalog decryption.
struct LockOverlayView: View {
    @ObservedObject var lockManager: AppLockManager
    @ObservedObject private var l10n = LocalizationManager.shared

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.07, blue: 0.10)
                .ignoresSafeArea()

            VStack(spacing: 22) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 48, weight: .semibold))
                    .foregroundColor(Color(red: 0.50, green: 0.55, blue: 0.98))

                VStack(spacing: 6) {
                    Text("Ren2iOS")
                        .font(.title2.bold())
                        .foregroundColor(.white)
                    Text(l10n.t("Каталог зашифрован. Подтвердите доступ.", "Catalog is encrypted. Authenticate to continue."))
                        .font(.subheadline)
                        .foregroundColor(Color.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                }

                if let err = lockManager.authError {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.orange)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }

                Button(action: {
                    lockManager.authenticate()
                }) {
                    HStack(spacing: 8) {
                        Image(systemName: "faceid")
                        Text(
                            lockManager.isAuthenticating
                                ? l10n.t("Проверка...", "Verifying...")
                                : l10n.t("Разблокировать", "Unlock")
                        )
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .foregroundColor(.white)
                    .ren2iosGlassCapsule(
                        fallbackColor: Color(red: 0.38, green: 0.42, blue: 0.95),
                        tint: Color(red: 0.38, green: 0.42, blue: 0.95),
                        interactive: true
                    )
                }
                .disabled(lockManager.isAuthenticating)
            }
            .padding()
        }
        .onAppear {
            if !lockManager.isUnlocked {
                lockManager.authenticate()
            }
        }
    }
}
