import AppKit

/// Top-anchored document view for scroll views.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A light or dark wash over the vibrancy so text stays readable on any wallpaper.
final class AdaptiveTintView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        updateTint()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        updateTint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTint()
    }

    private func updateTint() {
        guard let layer else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer.backgroundColor = (dark ? NSColor.black.withAlphaComponent(0.34) : NSColor.white.withAlphaComponent(0.38)).cgColor
    }
}

/// Rounded, appearance-aware card used for lists and mapping rows.
final class CardView: NSView {
    var emphasized = false { didSet { updateColors() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        updateColors()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        guard let layer else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = NSColor.labelColor.withAlphaComponent(emphasized ? 0.07 : 0.045).cgColor
            layer.borderColor = (emphasized ? NSColor.controlAccentColor.withAlphaComponent(0.7) : NSColor.separatorColor).cgColor
        }
    }
}

@MainActor
enum Style {
    static let contentWidth: CGFloat = 436
    static let windowWidth: CGFloat = 480

    /// The quiet panel used by every Griphook window: transparent title bar,
    /// behind-window vibrancy and a soft tint.
    static func makeWindow(title: String, height: CGFloat) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: height),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        window.backgroundColor = .clear
        window.isOpaque = false
        window.animationBehavior = .none
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        return window
    }

    /// Installs `root` inside the vibrancy background and sizes the window to fit.
    static func install(_ root: NSView, in window: NSWindow, minHeight: CGFloat = 200) {
        let content = NSVisualEffectView()
        content.material = .underWindowBackground
        content.blendingMode = .behindWindow
        content.state = .active
        let tint = AdaptiveTintView(frame: .zero)
        tint.translatesAutoresizingMaskIntoConstraints = false
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(tint)
        content.addSubview(root)
        NSLayoutConstraint.activate([
            tint.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tint.topAnchor.constraint(equalTo: content.topAnchor),
            tint.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            root.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 14),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
        ])
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width: windowWidth, height: max(minHeight, content.fittingSize.height)))
    }

    /// The system Touch ID sheet always sits in the middle of the screen and cannot be
    /// moved, so Griphook windows open just left of it, side by side.
    static func placeBesideTouchIDSheet(_ window: NSWindow) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return window.center() }
        let visible = screen.visibleFrame
        let sheetHalfWidth: CGFloat = 140
        let gap: CGFloat = 24
        let size = window.frame.size
        var x = visible.midX - sheetHalfWidth - gap - size.width
        x = max(visible.minX + 12, x)
        // Line the top up with the sheet, which sits in the upper middle of the screen.
        let top = visible.maxY - visible.height * 0.18
        window.setFrameOrigin(NSPoint(x: x, y: max(visible.minY + 12, top - size.height)))
    }

    static func vstack(spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    static func hstack(spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    static func label(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor = .labelColor, mono: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.cell?.truncatesLastVisibleLine = true
        return field
    }

    static func wrappingLabel(_ text: String, width: CGFloat, size: CGFloat = 12, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size)
        field.textColor = color
        field.isSelectable = true
        field.preferredMaxLayoutWidth = width
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        return field
    }

    static func symbol(_ name: String, size: CGFloat = 13, color: NSColor = .secondaryLabelColor) -> NSImageView {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        view.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        view.contentTintColor = color
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.required, for: .horizontal)
        return view
    }

    /// An icon centered on the first line of a label that may wrap. Symbols differ in
    /// intrinsic height, so they sit in a fixed slot centered on the text's x-height.
    static func iconBesideText(_ icon: NSImageView, _ label: NSTextField, width: CGFloat? = nil, spacing: CGFloat = 7, iconSize: CGFloat = 14) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        icon.imageAlignment = .alignCenter
        icon.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(icon)
        container.addSubview(label)
        let font = label.font ?? .systemFont(ofSize: 12)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: iconSize),
            icon.heightAnchor.constraint(equalToConstant: iconSize),
            icon.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: label.firstBaselineAnchor, constant: -font.xHeight / 2),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: spacing),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            label.topAnchor.constraint(equalTo: container.topAnchor),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        if let width {
            label.widthAnchor.constraint(equalToConstant: width - iconSize - spacing).isActive = true
        }
        return container
    }

    /// A fixed-size slot that centers `icon` on the first line of text set in `firstLineFont`.
    static func iconSlot(_ icon: NSImageView, firstLineFont font: NSFont, topInset: CGFloat = 0) -> NSView {
        let slot = NSView()
        slot.translatesAutoresizingMaskIntoConstraints = false
        icon.imageAlignment = .alignCenter
        slot.addSubview(icon)
        let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            icon.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
            icon.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
            icon.centerYAnchor.constraint(equalTo: slot.topAnchor, constant: topInset + lineHeight / 2),
            slot.heightAnchor.constraint(equalToConstant: topInset + max(lineHeight, 18)),
        ])
        return slot
    }

    static func spacer() -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return view
    }

    static func button(_ title: String, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        return button
    }
}

/// Runs AppKit for one window and returns when `finish` is called.
@MainActor
final class AppShell: NSObject, NSApplicationDelegate {
    private let onLaunch: @MainActor () -> Void
    private let onQuit: @MainActor () -> Void

    init(onLaunch: @escaping @MainActor () -> Void, onQuit: @escaping @MainActor () -> Void) {
        self.onLaunch = onLaunch
        self.onQuit = onQuit
    }

    static func run(onLaunch: @escaping @MainActor () -> Void, onQuit: @escaping @MainActor () -> Void) -> Never {
        let app = NSApplication.shared
        let shell = AppShell(onLaunch: onLaunch, onQuit: onQuit)
        app.setActivationPolicy(.regular)
        app.delegate = shell
        app.run()
        exit(0)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenus()
        onLaunch()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        onQuit()
        return .terminateNow
    }

    private func buildMenus() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Griphook", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        NSApp.mainMenu = mainMenu
    }
}
