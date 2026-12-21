import SwiftUI

@MainActor
final class AppearanceSettings: ObservableObject {
    static let shared = AppearanceSettings()

    @AppStorage("ren2ios.liquidGlassEnabled") var liquidGlassEnabled: Bool = true {
        willSet { objectWillChange.send() }
    }

    var shouldUseLiquidGlass: Bool {
#if !REN2IOS_LEGACY && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return liquidGlassEnabled
        }
#endif
        return false
    }

    private init() {}
}

extension View {
    @ViewBuilder
    func ren2iosGlassCard(cornerRadius: CGFloat, fallbackColor: Color, interactive: Bool = false) -> some View {
        Ren2iOSGlassCardWrapper(
            cornerRadius: cornerRadius,
            fallbackColor: fallbackColor,
            interactive: interactive
        ) {
            self
        }
    }

    @ViewBuilder
    func ren2iosGlassCapsule(fallbackColor: Color, tint: Color? = nil, interactive: Bool = false) -> some View {
        Ren2iOSGlassCapsuleWrapper(
            fallbackColor: fallbackColor,
            tint: tint,
            interactive: interactive
        ) {
            self
        }
    }
}

private struct Ren2iOSGlassCardWrapper<Content: View>: View {
    @ObservedObject private var appearance = AppearanceSettings.shared
    let cornerRadius: CGFloat
    let fallbackColor: Color
    let interactive: Bool
    let content: () -> Content

    var body: some View {
#if !REN2IOS_LEGACY && compiler(>=6.2)
        if #available(iOS 26.0, *), appearance.liquidGlassEnabled {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            if interactive {
                content().glassEffect(.regular.interactive(), in: shape)
            } else {
                content().glassEffect(.regular, in: shape)
            }
        } else {
            content()
                .background(fallbackColor)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
#else
        content()
            .background(fallbackColor)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
#endif
    }
}

private struct Ren2iOSGlassCapsuleWrapper<Content: View>: View {
    @ObservedObject private var appearance = AppearanceSettings.shared
    let fallbackColor: Color
    let tint: Color?
    let interactive: Bool
    let content: () -> Content

    var body: some View {
#if !REN2IOS_LEGACY && compiler(>=6.2)
        if #available(iOS 26.0, *), appearance.liquidGlassEnabled {
            if let tint {
                if interactive {
                    content().glassEffect(.regular.tint(tint).interactive(), in: .capsule)
                } else {
                    content().glassEffect(.regular.tint(tint), in: .capsule)
                }
            } else if interactive {
                content().glassEffect(.regular.interactive(), in: .capsule)
            } else {
                content().glassEffect(.regular, in: .capsule)
            }
        } else {
            content()
                .background(fallbackColor)
                .clipShape(Capsule())
        }
#else
        content()
            .background(fallbackColor)
            .clipShape(Capsule())
#endif
    }
}
