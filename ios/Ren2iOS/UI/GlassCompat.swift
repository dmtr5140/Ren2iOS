import SwiftUI

extension View {
    @ViewBuilder
    func ren2iosGlassCard(cornerRadius: CGFloat, fallbackColor: Color, interactive: Bool = false) -> some View {
#if !REN2IOS_LEGACY && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            if interactive {
                self.glassEffect(.regular.interactive(), in: shape)
            } else {
                self.glassEffect(.regular, in: shape)
            }
        } else {
            self
                .background(fallbackColor)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
#else
        self
            .background(fallbackColor)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
#endif
    }

    @ViewBuilder
    func ren2iosGlassCapsule(fallbackColor: Color, tint: Color? = nil, interactive: Bool = false) -> some View {
#if !REN2IOS_LEGACY && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                if interactive {
                    self.glassEffect(.regular.tint(tint).interactive(), in: .capsule)
                } else {
                    self.glassEffect(.regular.tint(tint), in: .capsule)
                }
            } else if interactive {
                self.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                self.glassEffect(.regular, in: .capsule)
            }
        } else {
            self
                .background(fallbackColor)
                .clipShape(Capsule())
        }
#else
        self
            .background(fallbackColor)
            .clipShape(Capsule())
#endif
    }
}
