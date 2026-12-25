import AppKit
import YcodeCodeSigner
import YcodeIDECore
import YcodeSigning
import YcodeXcodebuild

/// The Distribute App and Validate App sheet over the Organizer
/// (`specs/ide/distribution.md` §4): a page header, the page, and Cancel /
/// Back / Next at the bottom. It draws the core's `DistributionFlow`, which
/// the Linux IDE's sheet draws too, and runs `DistributionRunner`.
@MainActor
public final class DistributeAppSheetController: NSViewController {
    public private(set) var flow: DistributionFlow
    public var runner: DistributionRunner
    /// Where exports go (the save panel's folder; tests set it).
    public var exportParent: URL?
    /// Called when the sheet ends, with the outcome (nil: cancelled).
    public var onFinish: (DistributionOutcome?) -> Void = { _ in }
    /// The review page's items (or the error that stops the run).
    public private(set) var review: Result<[DistributionReviewItem], ExportError>?

    public static let size = NSSize(width: 720, height: 500)

    let header = NSTextField(labelWithString: "")
    let content = NSView()
    public let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    public let backButton = NSButton(title: "Back", target: nil, action: nil)
    public let nextButton = NSButton(title: "Next", target: nil, action: nil)
    let blockerLabel = NSTextField(labelWithString: "")
    /// The method rows (methods page) for tests.
    public private(set) var methodRows: [DistributionMethodRowView] = []
    let progress = NSProgressIndicator()
    let progressLabel = NSTextField(labelWithString: "")

    public init(flow: DistributionFlow, runner: DistributionRunner) {
        self.flow = flow
        self.runner = runner
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: Self.size))
        header.font = .systemFont(ofSize: 17, weight: .semibold)
        let line = NSBox()
        line.boxType = .separator
        let bottomLine = NSBox()
        bottomLine.boxType = .separator
        for (b, sel) in [(cancelButton, #selector(cancelClicked)), (backButton, #selector(backClicked)), (nextButton, #selector(nextClicked))] {
            b.bezelStyle = .rounded
            b.target = self
            b.action = sel
            b.controlSize = .regular
        }
        cancelButton.keyEquivalent = "\u{1b}"
        nextButton.keyEquivalent = "\r"
        blockerLabel.textColor = .secondaryLabelColor
        blockerLabel.font = .systemFont(ofSize: 11)
        blockerLabel.lineBreakMode = .byTruncatingTail
        for v in [header, line, content, bottomLine, cancelButton, backButton, nextButton, blockerLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 20), header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            header.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -24),
            line.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14), line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 12), content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            content.bottomAnchor.constraint(equalTo: bottomLine.topAnchor, constant: -12),
            bottomLine.leadingAnchor.constraint(equalTo: root.leadingAnchor), bottomLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomLine.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -52),
            cancelButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), cancelButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            nextButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20), nextButton.bottomAnchor.constraint(equalTo: cancelButton.bottomAnchor),
            nextButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
            backButton.trailingAnchor.constraint(equalTo: nextButton.leadingAnchor, constant: -10), backButton.bottomAnchor.constraint(equalTo: cancelButton.bottomAnchor),
            backButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
            blockerLabel.leadingAnchor.constraint(equalTo: cancelButton.trailingAnchor, constant: 14),
            blockerLabel.trailingAnchor.constraint(lessThanOrEqualTo: backButton.leadingAnchor, constant: -14),
            blockerLabel.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),
        ])
        view = root
        render()
    }

    // MARK: Actions

    @objc func cancelClicked() {
        if flow.page == .result { finish(flow.outcome) } else { finish(nil) }
    }

    @objc func backClicked() {
        flow.back()
        render()
    }

    @objc func nextClicked() { advance() }

    /// Next (or Distribute/Upload/Export/Validate/Done).
    public func advance() {
        _ = view
        if flow.page == .result { finish(flow.outcome); return }
        let before = flow.page
        flow.next()
        if flow.page == .review { review = runner.review(flow) }
        if before == .review && flow.page == .progress { start() }
        render()
    }

    /// Chooses a method row.
    public func choose(_ preset: DistributionFlow.Preset) {
        _ = view
        flow.choose(preset)
        render()
    }

    /// Changes the flow (option pages' controls; tests).
    public func update(_ change: (inout DistributionFlow) -> Void) {
        change(&flow)
        render()
    }

    func finish(_ outcome: DistributionOutcome?) {
        if let w = view.window, let parent = w.sheetParent { parent.endSheet(w) }
        onFinish(outcome)
    }

    /// The run: an export into the chosen folder, an upload or a validation.
    func start() {
        let parent = exportParent ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let flow = self.flow, runner = self.runner
        let report: @Sendable (String, Double) -> Void = { [weak self] line, fraction in
            DispatchQueue.main.async { self?.note(line, fraction) }
        }
        if view.window?.isVisible == true {
            Task { [weak self] in
                let outcome = await Task.detached { await runner.run(flow, parent: parent, progress: report) }.value
                self?.done(outcome)
            }
        } else {
            // Off screen (tests): run to the end now.
            let outcome = (try? AppStoreConnectDistribution.blocking { await runner.run(flow, parent: parent, progress: report) }) ?? .failed(["The run stopped."])
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            done(outcome)
        }
    }

    func note(_ line: String, _ fraction: Double) {
        guard flow.page == .progress else { return }
        flow.progressLines.append(line)
        flow.progressFraction = max(flow.progressFraction, fraction)
        progressLabel.stringValue = line
        progress.doubleValue = flow.progressFraction * 100
    }

    func done(_ outcome: DistributionOutcome) {
        flow.finish(outcome)
        render()
    }

    // MARK: Pages

    /// Draws the current page and the buttons.
    public func render() {
        guard isViewLoaded else { return }
        header.stringValue = flow.title
        content.subviews.forEach { $0.removeFromSuperview() }
        methodRows = []
        let page: NSView
        switch flow.page {
        case .methods: page = methodsPage()
        case .customMethod: page = radioPage(flow.customMethods.map { ($0.method, $0.title, "") }, selected: flow.customMethod) { [weak self] m in
            self?.update { $0.customMethod = m }
        }
        case .destination: page = radioPage([("upload", "Upload", "Upload your app to App Store Connect."),
                                              ("export", "Export", "Sign and export without uploading.")], selected: flow.destination) { [weak self] d in
            self?.update { $0.destination = d }
        }
        case .options: page = optionsPage()
        case .resign: page = resignPage()
        case .review: page = reviewPage()
        case .progress: page = progressPage()
        case .result: page = resultPage()
        }
        page.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: content.topAnchor), page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor), page.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
        ])
        nextButton.title = flow.nextTitle
        var blocker = flow.blocker
        if flow.page == .review, case .failure(let e)? = review { blocker = e.message }
        nextButton.isEnabled = blocker == nil
        blockerLabel.stringValue = flow.page == .progress ? "" : (blocker ?? "")
        backButton.isHidden = flow.page == .methods || (flow.mode == .validate && flow.page == .resign) || flow.page == .result
        backButton.isEnabled = flow.canGoBack
        cancelButton.isHidden = flow.page == .result
        cancelButton.isEnabled = flow.page != .progress
        view.layoutSubtreeIfNeeded()
    }

    func methodsPage() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        for row in flow.rows {
            let v = DistributionMethodRowView(row: row, selected: row.preset == flow.preset) { [weak self] in self?.choose(row.preset) }
            methodRows.append(v)
            stack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalToConstant: Self.size.width - 48).isActive = true
        }
        return stack
    }

    func radioPage(_ items: [(id: String, title: String, detail: String)], selected: String, choose: @escaping (String) -> Void) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        for item in items {
            let b = DistributeButton(radioButtonWithTitle: item.title) { choose(item.id) }
            b.state = item.id == selected ? .on : .off
            b.font = .systemFont(ofSize: 13, weight: .medium)
            stack.addArrangedSubview(b)
            if !item.detail.isEmpty {
                let d = NSTextField(labelWithString: item.detail)
                d.textColor = .secondaryLabelColor
                d.font = .systemFont(ofSize: 11)
                stack.addArrangedSubview(d)
                stack.setCustomSpacing(14, after: d)
            }
        }
        return stack
    }

    func check(_ title: String, _ on: Bool, enabled: Bool = true, _ set: @escaping (inout DistributionFlow, Bool) -> Void) -> NSButton {
        let b = DistributeButton(checkboxWithTitle: title) {}
        b.state = on ? .on : .off
        b.isEnabled = enabled
        b.onClick = { [weak self, weak b] in
            let v = b?.state == .on
            self?.update { set(&$0, v) }
        }
        return b
    }

    func optionsPage() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        if flow.isAppStore {
            stack.addArrangedSubview(check("Upload your app's symbols to receive symbolicated reports from Apple", flow.uploadSymbols) { $0.uploadSymbols = $1 })
            stack.addArrangedSubview(check("Manage Version and Build Number", flow.manageVersionAndBuildNumber) { $0.manageVersionAndBuildNumber = $1 })
            stack.addArrangedSubview(check("Strip Swift symbols", flow.stripSwiftSymbols) { $0.stripSwiftSymbols = $1 })
            stack.addArrangedSubview(check("TestFlight internal testing only", flow.testFlightInternalOnly, enabled: false) { $0.testFlightInternalOnly = $1 })
            let note = NSTextField(wrappingLabelWithString: "App Store Connect's public API cannot mark a build internal-only; mark it in App Store Connect after the upload.")
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            note.preferredMaxLayoutWidth = Self.size.width - 80
            stack.addArrangedSubview(note)
        } else {
            let label = NSTextField(labelWithString: "App Thinning:")
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            let titles = ["None", "All compatible device variants"] + ArchiveExporter.thinningModels
            popup.addItems(withTitles: titles)
            let values = [DistributionValues.thinningNone, DistributionValues.thinningAllVariants] + ArchiveExporter.thinningModels
            popup.selectItem(at: values.firstIndex(of: flow.thinning) ?? 0)
            let target = DistributePopUpTarget { [weak self] i in self?.update { $0.thinning = values[i] } }
            popup.target = target
            popup.action = #selector(DistributePopUpTarget.changed(_:))
            objc_setAssociatedObject(popup, &DistributePopUpTarget.key, target, .OBJC_ASSOCIATION_RETAIN)
            let row = NSStackView(views: [label, popup])
            stack.addArrangedSubview(row)
            stack.addArrangedSubview(check("Include manifest for over-the-air installation", flow.includeManifest) { $0.includeManifest = $1 })
            if flow.includeManifest {
                for (title, key) in [("App URL:", \DistributionFlow.manifestAppURL), ("Display Image URL:", \DistributionFlow.manifestDisplayImageURL),
                                     ("Full Size Image URL:", \DistributionFlow.manifestFullSizeImageURL)] {
                    let l = NSTextField(labelWithString: title)
                    l.alignment = .right
                    l.widthAnchor.constraint(equalToConstant: 130).isActive = true
                    let f = DistributeTextField(string: flow[keyPath: key]) { [weak self] text in self?.flow[keyPath: key] = text; self?.refreshButtons() }
                    f.placeholderString = "https://"
                    f.widthAnchor.constraint(equalToConstant: 420).isActive = true
                    stack.addArrangedSubview(NSStackView(views: [l, f]))
                }
            }
            stack.addArrangedSubview(check("Strip Swift symbols", flow.stripSwiftSymbols) { $0.stripSwiftSymbols = $1 })
        }
        return stack
    }

    func refreshButtons() {
        nextButton.isEnabled = flow.canGoNext
        blockerLabel.stringValue = flow.blocker ?? ""
    }

    func resignPage() -> NSView {
        let stack = radioPage([("automatic", "Automatically manage signing", "XIDE picks an installed certificate and profile for each item."),
                               ("manual", "Manually manage signing", "Choose the certificate and the profiles.")],
                              selected: flow.automaticSigning ? "automatic" : "manual") { [weak self] s in
            self?.update { $0.automaticSigning = s == "automatic"; if s == "automatic" { $0.manualCertificate = nil } }
        }
        if !flow.automaticSigning {
            let env = runner.signing.environment()
            let kind = flow.method == "debugging" ? "Apple Development" : "Apple Distribution"
            let ids = env.identities.filter { $0.identity.kind == kind || $0.identity.kind.hasPrefix(kind.components(separatedBy: " ").last ?? kind) }
            let label = NSTextField(labelWithString: "Distribution certificate:")
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.addItem(withTitle: ids.isEmpty ? "No \(kind) certificates" : "Choose a certificate")
            popup.addItems(withTitles: ids.map(\.identity.name))
            if let h = flow.manualCertificate, let i = ids.firstIndex(where: { $0.identity.hash == h }) { popup.selectItem(at: i + 1) }
            let target = DistributePopUpTarget { [weak self] i in self?.update { $0.manualCertificate = i > 0 ? ids[i - 1].identity.hash : nil } }
            popup.target = target
            popup.action = #selector(DistributePopUpTarget.changed(_:))
            objc_setAssociatedObject(popup, &DistributePopUpTarget.key, target, .OBJC_ASSOCIATION_RETAIN)
            stack.addArrangedSubview(NSStackView(views: [label, popup]))
            let note = NSTextField(labelWithString: "Profiles: the newest installed profile of the method's type that contains the certificate.")
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            stack.addArrangedSubview(note)
        }
        return stack
    }

    func reviewPage() -> NSView {
        let text = NSMutableAttributedString()
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
        switch review {
        case .success(let items)?:
            for item in items {
                text.append(NSAttributedString(string: "\(item.name)\n", attributes: bold))
                for (l, v) in [("Bundle Identifier", item.bundleIdentifier), ("Version", item.version), ("Certificate", item.certificate),
                               ("Team", item.team), ("Profile", item.profile)] {
                    text.append(NSAttributedString(string: "  \(l):  ", attributes: dim))
                    text.append(NSAttributedString(string: "\(v)\n", attributes: plain))
                }
                if !item.entitlements.isEmpty {
                    text.append(NSAttributedString(string: "  Entitlements:\n", attributes: dim))
                    for (k, v) in item.entitlements { text.append(NSAttributedString(string: "    \(k): \(v)\n", attributes: plain)) }
                }
                text.append(NSAttributedString(string: "\n", attributes: plain))
            }
            var opts = ["Method: \(flow.method)", "Destination: \(flow.uploads ? "Upload" : "Export")"]
            if flow.isAppStore { opts.append("Symbols: \(flow.uploadSymbols ? "Upload" : "Don't upload")") } else {
                opts.append("Thinning: \(flow.thinning)")
                if flow.includeManifest { opts.append("Manifest: \(flow.manifestAppURL)") }
            }
            text.append(NSAttributedString(string: opts.joined(separator: "   ·   "), attributes: dim))
        case .failure(let e)?:
            text.append(NSAttributedString(string: "\(e.message)\n", attributes: bold))
            if let r = e.recovery { text.append(NSAttributedString(string: r, attributes: dim)) }
        case nil:
            break
        }
        let tv = NSTextView()
        tv.textStorage?.setAttributedString(text)
        tv.isEditable = false
        tv.drawsBackground = false
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        tv.autoresizingMask = [.width]
        tv.frame = NSRect(x: 0, y: 0, width: Self.size.width - 50, height: 300)
        scroll.heightAnchor.constraint(equalToConstant: 330).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: Self.size.width - 48).isActive = true
        return scroll
    }

    func progressPage() -> NSView {
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 100
        progress.doubleValue = flow.progressFraction * 100
        progress.widthAnchor.constraint(equalToConstant: Self.size.width - 48).isActive = true
        progressLabel.stringValue = flow.progressLines.last ?? (flow.uploads ? "Preparing…" : "Packaging…")
        let stack = NSStackView(views: [progressLabel, progress])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 120, left: 0, bottom: 0, right: 0)
        return stack
    }

    func resultPage() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 70, left: 0, bottom: 0, right: 0)
        let failed: Bool
        if case .failed = flow.outcome { failed = true } else { failed = false }
        let icon = NSImageView(image: NSImage(systemSymbolName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 44, weight: .regular)
        icon.contentTintColor = failed ? .systemOrange : .systemGreen
        stack.addArrangedSubview(icon)
        let message = NSTextField(wrappingLabelWithString: flow.outcome?.message ?? "")
        message.alignment = .center
        message.preferredMaxLayoutWidth = Self.size.width - 120
        stack.addArrangedSubview(message)
        switch flow.outcome {
        case .failed(let errors)?:
            for e in errors.dropFirst() {
                let l = NSTextField(wrappingLabelWithString: "• " + e)
                l.font = .systemFont(ofSize: 11)
                l.preferredMaxLayoutWidth = Self.size.width - 120
                stack.addArrangedSubview(l)
            }
        case .exported(let url)?:
            let show = DistributeButton(title: OrganizerState.showInFilesTitle) { [weak self] in
                if self?.view.window?.isVisible == true { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            show.bezelStyle = .rounded
            stack.addArrangedSubview(show)
        case .validated(let warnings)?:
            for w in warnings {
                let l = NSTextField(wrappingLabelWithString: "• " + w)
                l.font = .systemFont(ofSize: 11)
                l.textColor = .secondaryLabelColor
                l.preferredMaxLayoutWidth = Self.size.width - 120
                stack.addArrangedSubview(l)
            }
        default:
            break
        }
        stack.widthAnchor.constraint(equalToConstant: Self.size.width - 48).isActive = true
        return stack
    }
}

/// A method row: icon, title and description; selected rows are tinted.
@MainActor
public final class DistributionMethodRowView: NSView {
    public let row: DistributionFlow.MethodRow
    public let isSelected: Bool
    let onClick: () -> Void

    init(row: DistributionFlow.MethodRow, selected: Bool, onClick: @escaping () -> Void) {
        self.row = row
        self.isSelected = selected
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        let icon = NSImageView(image: NSImage(systemSymbolName: row.symbol, accessibilityDescription: row.title) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 22, weight: .regular)
        icon.contentTintColor = selected ? .white : .controlAccentColor
        let title = NSTextField(labelWithString: row.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: row.detail)
        detail.font = .systemFont(ofSize: 11)
        detail.preferredMaxLayoutWidth = DistributeAppSheetController.size.width - 130
        if selected {
            title.textColor = .white
            detail.textColor = NSColor.white.withAlphaComponent(0.85)
        } else {
            detail.textColor = .secondaryLabelColor
        }
        for v in [icon, title, detail] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 54),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 34),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 14), title.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor), detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func updateLayer() {
        layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.cgColor : NSColor.clear.cgColor
    }

    public override var wantsUpdateLayer: Bool { true }
    public override func mouseDown(with event: NSEvent) { onClick() }
}

/// A button whose action is a closure.
final class DistributeButton: NSButton {
    var onClick: () -> Void = {}
    convenience init(title: String, _ action: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        onClick = action
        target = self
        self.action = #selector(fire)
    }
    convenience init(radioButtonWithTitle title: String, _ action: @escaping () -> Void) {
        self.init(title: title, action)
        setButtonType(.radio)
    }
    convenience init(checkboxWithTitle title: String, _ action: @escaping () -> Void) {
        self.init(title: title, action)
        setButtonType(.switch)
    }
    @objc func fire() { onClick() }
}

/// A text field that reports each change.
final class DistributeTextField: NSTextField, NSTextFieldDelegate {
    var onChange: (String) -> Void = { _ in }
    convenience init(string: String, _ change: @escaping (String) -> Void) {
        self.init(frame: .zero)
        stringValue = string
        onChange = change
        delegate = self
    }
    func controlTextDidChange(_ n: Notification) { onChange(stringValue) }
}

/// A pop-up button's target that calls back with the chosen index.
final class DistributePopUpTarget: NSObject {
    nonisolated(unsafe) static var key = 0
    let changed: (Int) -> Void
    init(_ changed: @escaping (Int) -> Void) { self.changed = changed }
    @objc func changed(_ p: NSPopUpButton) { changed(p.indexOfSelectedItem) }
}
