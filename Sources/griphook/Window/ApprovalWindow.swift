import AppKit
import GriphookCore

enum AskOutcome {
    case delivered([(name: String, value: String)])
    case cancelled
    case failed(GriphookError)
}

struct ApprovalModel {
    let message: String
    let mappings: [Mapping]
    /// Set for `create` and `update`: the window shows the change instead of mappings.
    var change: VaultChange? = nil
    let autoDeleteLabel: String
    /// Set when Griphook cannot release anything; the window then only explains what to run.
    let blocker: GriphookError?

    var needsTouchID: Bool { change != nil || Releaser.needsTouchID(mappings) }

    /// Whether the agent gets files, so the auto-delete note applies.
    var deliversFiles: Bool {
        switch change {
        case nil, .create: return true
        case .update(let update): return update.password != nil || update.giveOld
        case .delete: return false
        }
    }
}

/// The request window. It shows the agent's reason and exactly what will be released
/// or changed, and asks for Touch ID as soon as it opens.
@MainActor
final class ApprovalWindow: NSObject, NSWindowDelegate {
    private let model: ApprovalModel
    /// Runs off the main thread, so it must not touch the window or anything else on the main actor.
    private let release: @Sendable (@escaping @Sendable (ReleaseStage) -> Void) throws -> [(name: String, value: String)]
    private let finish: (AskOutcome) -> Void
    private var window: NSWindow!
    private var statusIcon = Style.symbol("touchid", size: 12)
    private var statusLabel = Style.label("", size: 12, color: .secondaryLabelColor)
    private var approveButton: NSButton!
    private var cancelButton: NSButton!
    private var finished = false
    private var busy = false
    private var terminalError: GriphookError?
    private var idleTimer: Timer?
    private var eventMonitor: Any?

    static let idleTimeout: TimeInterval = 600

    init(model: ApprovalModel,
         release: @escaping @Sendable (@escaping @Sendable (ReleaseStage) -> Void) throws -> [(name: String, value: String)],
         finish: @escaping (AskOutcome) -> Void) {
        self.model = model
        self.release = release
        self.finish = finish
        super.init()
    }

    func show() {
        let width = Style.contentWidth
        window = Style.makeWindow(title: "Griphook", height: 300)
        window.delegate = self

        let root = Style.vstack(spacing: 10)
        root.addArrangedSubview(header(width: width))
        root.setCustomSpacing(12, after: root.arrangedSubviews.last!)
        root.addArrangedSubview(model.change.map { changeCard($0, width: width) } ?? mappingCard(width: width))
        root.setCustomSpacing(12, after: root.arrangedSubviews.last!)
        root.addArrangedSubview(statusRow(width: width))
        root.setCustomSpacing(14, after: root.arrangedSubviews.last!)
        root.addArrangedSubview(buttonRow(width: width))
        Style.install(root, in: window, minHeight: 220)

        Style.placeBesideTouchIDSheet(window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startIdleTimer()

        if let blocker = model.blocker {
            showTerminal(blocker)
        } else {
            setStatus("Waiting for Touch ID…", symbol: "touchid", color: .secondaryLabelColor)
            // Let the window draw before the system sheet covers it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.approve(nil) }
        }
    }

    // MARK: Layout

    /// The agent's reason is the heading; nothing else repeats it.
    private func header(width: CGFloat) -> NSView {
        let row = Style.hstack(spacing: 9)
        row.alignment = .top
        let message = MessageView.make(text: model.message, width: width - 27, maxHeight: messageMaxHeight())
        let inset = message.scrollView == nil ? 0 : MessageView.wellInset.height
        row.addArrangedSubview(Style.iconSlot(Style.symbol(model.change == nil ? "key.fill" : "square.and.pencil", size: 14),
                                              firstLineFont: MessageView.font, topInset: inset))
        row.addArrangedSubview(message.view)
        message.scrollView?.flashScrollers()
        return row
    }

    private func messageMaxHeight() -> CGFloat {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.height ?? 800
        let rows = model.change == nil ? groupByItem(model.mappings).count : 3
        return max(84, min(220, visible - CGFloat(rows) * 44 - 260))
    }

    /// One line per vault item: "GitHub · mira-okafor" over "Username, password and TOTP".
    private func mappingCard(width: CGFloat) -> NSView {
        let stack = Style.vstack(spacing: 10)
        for group in groupByItem(model.mappings) {
            let row = Style.vstack(spacing: 2)
            var title = group.item.name
            if let username = group.item.username, !username.isEmpty { title += " · \(username)" }
            row.addArrangedSubview(Style.label(title, size: 13, weight: .medium))
            let fields = fieldList(group.fields)
            row.addArrangedSubview(Style.label(fields.prefix(1).uppercased() + fields.dropFirst(), size: 11.5, color: .secondaryLabelColor))
            stack.addArrangedSubview(row)
        }
        if model.mappings.isEmpty {
            stack.addArrangedSubview(Style.label("Nothing can be released.", size: 12, color: .secondaryLabelColor))
        }
        return wrapInCard(stack, width: width)
    }

    /// What the agent wants to write: the action, the item, then where the password comes from.
    private func changeCard(_ change: VaultChange, width: CGFloat) -> NSView {
        let stack = Style.vstack(spacing: 8)
        let action: String
        let symbol: String
        var title: String
        var details: [String] = []
        switch change {
        case .create(let login):
            action = "Save a new login to your vault"
            symbol = "plus.circle.fill"
            title = login.name
            if let username = login.username { details.append("Username: \(username)") }
            if !login.hosts.isEmpty { details.append("Website: \(login.hosts.joined(separator: ", "))") }
            details.append("Password: \(login.password.summary)")
        case .update(let update):
            let passwordOnly = update.changedParts == ["password"]
            action = passwordOnly ? "Change a password in your vault" : "Update a login in your vault"
            symbol = "pencil.circle.fill"
            title = update.item.name
            if let username = update.item.username, !username.isEmpty { title += " · \(username)" }
            if let password = update.password {
                details.append("New password: \(password.summary)")
            }
            if let username = update.username {
                details.append("Username: \(update.item.username ?? "none") → \(username)")
            }
            if update.changesWebsites {
                let before = update.item.hosts.isEmpty ? "none" : update.item.hosts.joined(separator: ", ")
                let after = update.hostsAfter.isEmpty ? "none" : update.hostsAfter.joined(separator: ", ")
                details.append("Autofill websites: \(before) → \(after)")
            }
            if update.password != nil {
                details.append("The current password stays in the item's password history.")
            }
            if update.giveOld { details.append("The agent also gets the current password.") }
        case .delete(let item):
            action = "Delete an item from your vault"
            symbol = "trash.circle.fill"
            title = item.name
            if let username = item.username, !username.isEmpty { title += " · \(username)" }
            let kinds = ["", "Login", "Secure note", "Card", "Identity", "SSH key"]
            details.append("Type: \(kinds.indices.contains(item.type) && item.type > 0 ? kinds[item.type] : "Other")")
            if !item.hosts.isEmpty { details.append("Websites: \(item.hosts.joined(separator: ", "))") }
            if let folder = item.folder, !folder.isEmpty { details.append("Folder: \(folder)") }
            details.append("It moves to Bitwarden's trash, where you can restore it for 30 days.")
        }
        let tint: NSColor
        if case .delete = change { tint = .systemRed } else { tint = .controlAccentColor }
        let actionLabel = Style.label(action, size: 12, weight: .semibold, color: tint)
        stack.addArrangedSubview(Style.iconBesideText(Style.symbol(symbol, size: 12, color: tint), actionLabel, spacing: 6, iconSize: 14))
        let body = Style.vstack(spacing: 3)
        body.addArrangedSubview(Style.label(title, size: 13, weight: .medium))
        for detail in details {
            body.addArrangedSubview(Style.wrappingLabel(detail, width: width - 24, size: 11.5))
        }
        stack.addArrangedSubview(body)
        return wrapInCard(stack, width: width)
    }

    private func wrapInCard(_ stack: NSView, width: CGFloat) -> NSView {
        let card = CardView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            card.widthAnchor.constraint(equalToConstant: width),
        ])
        return card
    }

    private func statusRow(width: CGFloat) -> NSView {
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 0
        statusLabel.isSelectable = true
        statusLabel.preferredMaxLayoutWidth = width - 21
        return Style.iconBesideText(statusIcon, statusLabel, width: width)
    }

    private func buttonRow(width: CGFloat) -> NSView {
        let row = Style.hstack(spacing: 8)
        let timer = Style.symbol("timer", size: 10, color: .tertiaryLabelColor)
        let note = Style.label("Files auto-delete in \(model.autoDeleteLabel)", size: 10.5, color: .tertiaryLabelColor)
        if model.deliversFiles {
            row.addArrangedSubview(Style.iconBesideText(timer, note, spacing: 5, iconSize: 12))
        }
        row.addArrangedSubview(Style.spacer())
        cancelButton = Style.button("Cancel", target: self, action: #selector(cancel(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        row.addArrangedSubview(cancelButton)
        let needsTouchID = model.needsTouchID
        approveButton = Style.button(needsTouchID ? "Approve with Touch ID" : "Give", target: self, action: #selector(approve(_:)))
        approveButton.keyEquivalent = "\r"
        approveButton.isEnabled = false
        row.addArrangedSubview(approveButton)
        row.widthAnchor.constraint(equalToConstant: width).isActive = true
        return row
    }

    // MARK: Actions

    @objc private func approve(_ sender: Any?) {
        guard !busy, !finished, terminalError == nil else { return }
        busy = true
        approveButton.isEnabled = false
        setStatus("Waiting for Touch ID…", symbol: "touchid", color: .secondaryLabelColor)
        let release = self.release
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome: Result<[(name: String, value: String)], Error>
            do {
                let values = try release { stage in
                    DispatchQueue.main.async { self?.show(stage) }
                }
                outcome = .success(values)
            } catch {
                outcome = .failure(error)
            }
            DispatchQueue.main.async { self?.handle(outcome) }
        }
    }

    @objc private func cancel(_ sender: Any?) {
        guard !busy else { return }
        if let terminalError { complete(.failed(terminalError)) } else { complete(.cancelled) }
    }

    private func show(_ stage: ReleaseStage) {
        switch stage {
        case .touchID: setStatus("Waiting for Touch ID…", symbol: "touchid", color: .secondaryLabelColor)
        case .waitingForOtherRequest: setStatus("Waiting for another Griphook request to finish…", symbol: "hourglass", color: .secondaryLabelColor)
        case .fetching: setStatus("Fetching from Bitwarden…", symbol: "arrow.down.circle", color: .secondaryLabelColor)
        case .saving: setStatus(isDelete ? "Moving to Bitwarden's trash…" : "Saving to Bitwarden…", symbol: "arrow.up.circle", color: .secondaryLabelColor)
        }
    }

    private func handle(_ outcome: Result<[(name: String, value: String)], Error>) {
        busy = false
        switch outcome {
        case .success(let values):
            complete(.delivered(values))
        case .failure(let error as GriphookError):
            if case .touchIDCancelled = error {
                let nothing = model.change == nil ? "Nothing was fetched." : "Nothing was changed."
                setStatus("Touch ID was cancelled. \(nothing) Approve to try again.", symbol: "exclamationmark.circle", color: .secondaryLabelColor)
                approveButton.isEnabled = true
                window.makeFirstResponder(approveButton)
            } else {
                showTerminal(error)
            }
        case .failure(let error):
            showTerminal(.io(error.localizedDescription))
        }
    }

    private var isDelete: Bool {
        if case .delete = model.change { return true }
        return false
    }

    private func showTerminal(_ error: GriphookError) {
        terminalError = error
        setStatus(error.description, symbol: "exclamationmark.triangle.fill", color: .systemOrange)
        approveButton.isHidden = true
        cancelButton.title = "Close"
        cancelButton.keyEquivalent = "\r"
    }

    private func setStatus(_ text: String, symbol: String, color: NSColor) {
        statusLabel.stringValue = text
        statusLabel.textColor = color == .secondaryLabelColor ? .secondaryLabelColor : .labelColor
        statusIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        statusIcon.contentTintColor = color
        window?.contentView?.layoutSubtreeIfNeeded()
        if let content = window?.contentView {
            window.setContentSize(NSSize(width: Style.windowWidth, height: max(220, content.fittingSize.height)))
        }
    }

    private func complete(_ outcome: AskOutcome) {
        guard !finished else { return }
        finished = true
        idleTimer?.invalidate()
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        window.orderOut(nil)
        finish(outcome)
    }

    func windowWillClose(_ notification: Notification) {
        if busy {
            // The release is mid-flight; its own cleanup runs, then we exit.
            return
        }
        cancel(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !busy }

    // MARK: Idle timeout

    private func startIdleTimer() {
        resetIdleTimer()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .mouseMoved]) { [weak self] event in
            self?.resetIdleTimer()
            return event
        }
    }

    private func resetIdleTimer() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: Self.idleTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.busy else { return }
                self.cancel(nil)
            }
        }
    }
}
