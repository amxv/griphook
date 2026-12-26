import AppKit
import GriphookCore

/// Asks for the master password once during `griphook setup`, then proves the
/// Touch ID round trip. Shown only to a human who started setup in a terminal.
@MainActor
final class SetupWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    enum Outcome {
        case done
        case cancelled
    }

    private let email: String
    /// Runs off the main thread with the typed password. Throws to show an inline error.
    private let submit: @Sendable (Data, @escaping @Sendable (String) -> Void) throws -> Void
    private let finish: (Outcome) -> Void
    private var window: NSWindow!
    private let passwordField = NSSecureTextField()
    private var continueButton: NSButton!
    private let statusLabel = Style.label("", size: 12, color: .secondaryLabelColor)
    private var busy = false
    private var finished = false

    init(email: String, submit: @escaping @Sendable (Data, @escaping @Sendable (String) -> Void) throws -> Void, finish: @escaping (Outcome) -> Void) {
        self.email = email
        self.submit = submit
        self.finish = finish
        super.init()
    }

    func show() {
        let width = Style.contentWidth
        window = Style.makeWindow(title: "Griphook setup", height: 240)
        window.delegate = self

        let root = Style.vstack(spacing: 10)
        root.addArrangedSubview(Style.iconBesideText(
            Style.symbol("lock.shield.fill", size: 14),
            Style.label("Finish Griphook setup", size: 13.5, weight: .semibold),
            spacing: 8, iconSize: 18))
        root.addArrangedSubview(Style.wrappingLabel(
            "Enter the Bitwarden master password for \(email). Griphook checks it, then seals it to this Mac's Secure Enclave. Every later release needs your fingerprint.",
            width: width, size: 12.5, color: .labelColor))
        root.addArrangedSubview(Style.wrappingLabel(
            "Griphook asks for this password only during a setup you started in a terminal.",
            width: width, size: 11, color: .tertiaryLabelColor))

        passwordField.placeholderString = "Master password"
        passwordField.font = .systemFont(ofSize: 13)
        passwordField.delegate = self
        passwordField.translatesAutoresizingMaskIntoConstraints = false
        passwordField.widthAnchor.constraint(equalToConstant: width).isActive = true
        root.addArrangedSubview(passwordField)

        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 0
        statusLabel.preferredMaxLayoutWidth = width
        statusLabel.widthAnchor.constraint(equalToConstant: width).isActive = true
        root.addArrangedSubview(statusLabel)

        let buttons = Style.hstack(spacing: 8)
        buttons.addArrangedSubview(Style.spacer())
        let cancelButton = Style.button("Cancel", target: self, action: #selector(cancel(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        buttons.addArrangedSubview(cancelButton)
        continueButton = Style.button("Continue", target: self, action: #selector(go(_:)))
        continueButton.keyEquivalent = "\r"
        continueButton.isEnabled = false
        buttons.addArrangedSubview(continueButton)
        buttons.widthAnchor.constraint(equalToConstant: width).isActive = true
        root.setCustomSpacing(14, after: statusLabel)
        root.addArrangedSubview(buttons)

        Style.install(root, in: window, minHeight: 220)
        Style.placeBesideTouchIDSheet(window)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(passwordField)
    }

    func controlTextDidChange(_ obj: Notification) {
        continueButton.isEnabled = !busy && !passwordField.stringValue.isEmpty
    }

    @objc private func go(_ sender: Any?) {
        guard !busy, !passwordField.stringValue.isEmpty else { return }
        busy = true
        continueButton.isEnabled = false
        passwordField.isEnabled = false
        setStatus("Checking with Bitwarden…", error: false)
        DispatchQueue.global(qos: .userInitiated).async { [weak self, submit, typed = passwordField.stringValue] in
            var password = Data(typed.utf8)
            var failure: Error?
            do {
                try submit(password) { text in
                    DispatchQueue.main.async { self?.setStatus(text, error: false) }
                }
            } catch {
                failure = error
            }
            password.resetBytes(in: 0..<password.count)
            DispatchQueue.main.async { self?.done(failure) }
        }
    }

    private func done(_ failure: Error?) {
        busy = false
        guard let failure else {
            passwordField.stringValue = ""
            complete(.done)
            return
        }
        setStatus((failure as? GriphookError)?.description ?? failure.localizedDescription, error: true)
        passwordField.isEnabled = true
        continueButton.isEnabled = !passwordField.stringValue.isEmpty
        window.makeFirstResponder(passwordField)
    }

    @objc private func cancel(_ sender: Any?) {
        guard !busy else { return }
        complete(.cancelled)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !busy }

    func windowWillClose(_ notification: Notification) {
        cancel(nil)
    }

    private func complete(_ outcome: Outcome) {
        guard !finished else { return }
        finished = true
        passwordField.stringValue = ""
        window.orderOut(nil)
        finish(outcome)
    }

    private func setStatus(_ text: String, error: Bool) {
        statusLabel.stringValue = text
        statusLabel.textColor = error ? .systemRed : .secondaryLabelColor
        window.contentView?.layoutSubtreeIfNeeded()
        if let content = window.contentView {
            window.setContentSize(NSSize(width: Style.windowWidth, height: max(220, content.fittingSize.height)))
        }
    }
}
