import SwiftUI
import UIKit

private enum SDLKeyDef {
    static let scancodeMask: Int32 = 1 << 30
    static let kmodLShift: Int32 = 0x0001
    static let kmodLCtrl: Int32 = 0x0040

    static func asciiKey(_ ch: Character) -> Int32 {
        Int32(ch.asciiValue ?? 0)
    }

    static func scancodeKey(_ scancode: Int32) -> Int32 {
        scancodeMask | scancode
    }
}

private struct OverlayKeyItem: Identifiable {
    let id = UUID()
    let label: String
    let scancode: Int32
    let keycode: Int32
    let modifiers: Int32
    let isToggle: Bool

    init(_ label: String, scancode: Int32, keycode: Int32, modifiers: Int32 = 0, isToggle: Bool = false) {
        self.label = label
        self.scancode = scancode
        self.keycode = keycode
        self.modifiers = modifiers
        self.isToggle = isToggle
    }
}

/// Transparent pass-through window that only intercepts hits on interactive overlay views.
private final class PassThroughOverlayWindow: UIWindow {
    weak var buttonView: UIView?
    weak var panelView: UIView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let panel = panelView, !panel.isHidden {
            let local = convert(point, to: panel)
            if panel.bounds.contains(local), let hit = panel.hitTest(local, with: event) {
                return hit
            }
        }
        if let btn = buttonView, !btn.isHidden {
            let local = convert(point, to: btn)
            if btn.bounds.contains(local), let hit = btn.hitTest(local, with: event) {
                return hit
            }
        }
        return nil
    }
}

@MainActor
final class KeyboardOverlayController: NSObject {
    static let shared = KeyboardOverlayController()

    private var window: PassThroughOverlayWindow?
    private var rootVC: OverlayContainerViewController?

    private override init() {
        super.init()
    }

    func show() {
        guard window == nil else {
            window?.isHidden = false
            return
        }
        let win: PassThroughOverlayWindow
        if let scene = activeWindowScene() {
            win = PassThroughOverlayWindow(windowScene: scene)
        } else {
            win = PassThroughOverlayWindow(frame: UIScreen.main.bounds)
        }
        win.windowLevel = UIWindow.Level.normal + 50
        win.backgroundColor = .clear
        win.isOpaque = false

        let vc = OverlayContainerViewController()
        win.rootViewController = vc
        win.isHidden = false

        // Trigger view load and bind hitTest targets
        _ = vc.view
        win.buttonView = vc.floatingButton
        win.panelView = vc.panelHost.view

        self.rootVC = vc
        self.window = win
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

private final class OverlayContainerViewController: UIViewController {
    let floatingButton = UIButton(type: .system)
    let panelHost = UIHostingController(rootView: AnyView(EmptyView()))
    private var isPanelOpen = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        setupFloatingButton()
        setupPanel()
    }

    private func setupFloatingButton() {
        floatingButton.frame = CGRect(x: 20, y: 60, width: 46, height: 46)
        floatingButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        floatingButton.tintColor = UIColor.white.withAlphaComponent(0.9)
        floatingButton.layer.cornerRadius = 23
        floatingButton.layer.borderWidth = 1
        floatingButton.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        floatingButton.setImage(UIImage(systemName: "keyboard"), for: .normal)
        floatingButton.addTarget(self, action: #selector(togglePanel), for: .touchUpInside)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        floatingButton.addGestureRecognizer(pan)
        view.addSubview(floatingButton)
    }

    private func setupPanel() {
        let panelViewModel = KeyboardPanelView { [weak self] in
            self?.togglePanel()
        }
        panelHost.rootView = AnyView(panelViewModel)
        addChild(panelHost)
        panelHost.view.backgroundColor = .clear
        panelHost.view.isHidden = true
        panelHost.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panelHost.view)
        NSLayoutConstraint.activate([
            panelHost.view.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            panelHost.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
            panelHost.view.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            panelHost.view.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            panelHost.view.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
        ])
        panelHost.didMove(toParent: self)
    }

    @objc private func togglePanel() {
        isPanelOpen.toggle()
        panelHost.view.isHidden = !isPanelOpen
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let delta = gesture.translation(in: view)
        gesture.setTranslation(.zero, in: view)
        let bounds = view.bounds
        let halfW = floatingButton.bounds.width / 2
        let halfH = floatingButton.bounds.height / 2
        let nx = min(max(floatingButton.center.x + delta.x, halfW + 8), bounds.width - halfW - 8)
        let ny = min(max(floatingButton.center.y + delta.y, halfH + 8), bounds.height - halfH - 8)
        floatingButton.center = CGPoint(x: nx, y: ny)
    }
}

private struct KeyboardPanelView: View {
    let onClose: () -> Void

    @State private var selectedTab = 0
    @State private var ctrlActive = false

    private let renpyKeys: [OverlayKeyItem] = [
        OverlayKeyItem("Esc", scancode: 41, keycode: 27),
        OverlayKeyItem("Space", scancode: 44, keycode: 32),
        OverlayKeyItem("Enter", scancode: 40, keycode: 13),
        OverlayKeyItem("Tab", scancode: 43, keycode: 9),
        OverlayKeyItem("Ctrl", scancode: 224, keycode: SDLKeyDef.scancodeKey(224), modifiers: SDLKeyDef.kmodLCtrl, isToggle: true),
        OverlayKeyItem("H", scancode: 11, keycode: SDLKeyDef.asciiKey("h")),
        OverlayKeyItem("S", scancode: 22, keycode: SDLKeyDef.asciiKey("s")),
        OverlayKeyItem("PgUp", scancode: 75, keycode: SDLKeyDef.scancodeKey(75)),
        OverlayKeyItem("PgDn", scancode: 78, keycode: SDLKeyDef.scancodeKey(78)),
        OverlayKeyItem("Shift+O", scancode: 18, keycode: SDLKeyDef.asciiKey("o"), modifiers: SDLKeyDef.kmodLShift),
        OverlayKeyItem("Shift+D", scancode: 7, keycode: SDLKeyDef.asciiKey("d"), modifiers: SDLKeyDef.kmodLShift),
        OverlayKeyItem("Shift+R", scancode: 21, keycode: SDLKeyDef.asciiKey("r"), modifiers: SDLKeyDef.kmodLShift),
    ]

    private let wasdKeys: [OverlayKeyItem] = [
        OverlayKeyItem("W", scancode: 26, keycode: SDLKeyDef.asciiKey("w")),
        OverlayKeyItem("A", scancode: 4, keycode: SDLKeyDef.asciiKey("a")),
        OverlayKeyItem("S", scancode: 22, keycode: SDLKeyDef.asciiKey("s")),
        OverlayKeyItem("D", scancode: 7, keycode: SDLKeyDef.asciiKey("d")),
        OverlayKeyItem("↑", scancode: 82, keycode: SDLKeyDef.scancodeKey(82)),
        OverlayKeyItem("↓", scancode: 81, keycode: SDLKeyDef.scancodeKey(81)),
        OverlayKeyItem("←", scancode: 80, keycode: SDLKeyDef.scancodeKey(80)),
        OverlayKeyItem("→", scancode: 79, keycode: SDLKeyDef.scancodeKey(79)),
        OverlayKeyItem("Q", scancode: 20, keycode: SDLKeyDef.asciiKey("q")),
        OverlayKeyItem("E", scancode: 8, keycode: SDLKeyDef.asciiKey("e")),
        OverlayKeyItem("R", scancode: 21, keycode: SDLKeyDef.asciiKey("r")),
        OverlayKeyItem("F", scancode: 9, keycode: SDLKeyDef.asciiKey("f")),
        OverlayKeyItem("I", scancode: 12, keycode: SDLKeyDef.asciiKey("i")),
        OverlayKeyItem("M", scancode: 16, keycode: SDLKeyDef.asciiKey("m")),
        OverlayKeyItem("C", scancode: 6, keycode: SDLKeyDef.asciiKey("c")),
        OverlayKeyItem("Z", scancode: 29, keycode: SDLKeyDef.asciiKey("z")),
        OverlayKeyItem("X", scancode: 27, keycode: SDLKeyDef.asciiKey("x")),
        OverlayKeyItem("1", scancode: 30, keycode: SDLKeyDef.asciiKey("1")),
        OverlayKeyItem("2", scancode: 31, keycode: SDLKeyDef.asciiKey("2")),
        OverlayKeyItem("3", scancode: 32, keycode: SDLKeyDef.asciiKey("3")),
        OverlayKeyItem("4", scancode: 33, keycode: SDLKeyDef.asciiKey("4")),
        OverlayKeyItem("5", scancode: 34, keycode: SDLKeyDef.asciiKey("5")),
    ]

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Picker("", selection: $selectedTab) {
                    Text("Ren'Py").tag(0)
                    Text("WASD / Буквы").tag(1)
                }
                .pickerStyle(.segmented)

                Button {
                    ren2ios_sdl_show_system_keyboard()
                } label: {
                    Text("⌨️")
                        .font(.subheadline)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(Color.white.opacity(0.75))
                        .font(.title3)
                }
            }

            let items = selectedTab == 0 ? renpyKeys : wasdKeys
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: selectedTab == 0 ? 4 : 6),
                spacing: 6
            ) {
                ForEach(items) { item in
                    Button {
                        handleKeyTap(item)
                    } label: {
                        Text(item.label)
                            .font(.caption.bold())
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(
                                (item.isToggle && ctrlActive)
                                    ? Color.orange.opacity(0.85)
                                    : Color.white.opacity(0.16)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
        .padding(12)
        .background(Color.black.opacity(0.76))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
    }

    private func handleKeyTap(_ item: OverlayKeyItem) {
        if item.isToggle {
            ctrlActive.toggle()
            ren2ios_sdl_send_key(item.scancode, item.keycode, item.modifiers, ctrlActive ? 1 : 0)
            return
        }
        let needsShift = (item.modifiers & SDLKeyDef.kmodLShift) != 0
        if needsShift {
            ren2ios_sdl_send_key(225, SDLKeyDef.scancodeKey(225), SDLKeyDef.kmodLShift, 1)
        }
        ren2ios_sdl_send_key(item.scancode, item.keycode, item.modifiers, 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            ren2ios_sdl_send_key(item.scancode, item.keycode, item.modifiers, 0)
            if needsShift {
                ren2ios_sdl_send_key(225, SDLKeyDef.scancodeKey(225), 0, 0)
            }
        }
    }
}
