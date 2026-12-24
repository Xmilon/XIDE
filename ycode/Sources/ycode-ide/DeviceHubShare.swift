#if os(Linux)
import Foundation
import SwiftUI
import YcodeIDEShell
import YcodeSimControl
import YcodeSimShare

/// Share… in Device Hub (docs/beta7/b7-share.md): the popover that makes a
/// link to a running device's live screen, one to one with the macOS IDE's
/// `DeviceShareViewController` (`SharePopoverSpec`). Ycode-only UI: the HIG's
/// popover in the OS 26 look (the popover's glass, a prominent capsule
/// button, grouped rows).
struct DeviceHubSharePopover: View {
    var sharing: DeviceHubSharing
    typealias S = SharePopoverSpec
    @Environment(\.colorScheme) private var scheme

    private var m: SharePanelModel { sharing.panel }
    private var secondary: Color { scheme == .dark ? Color(white: 0.62) : Color(white: 0.42) }

    var body: some View {
        VStack(alignment: .leading, spacing: CGFloat(S.sectionSpacing)) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: tr(S.title(m.target?.name ?? "Device"))).font(.system(size: 13, weight: .semibold)).shellTarget("share title")
                Text(verbatim: tr(m.isShared ? m.summary : S.intro)).font(.system(size: 11)).foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true).shellTarget("share subtitle")
            }
            if m.target == nil {
                Text(verbatim: tr(S.notRunning)).font(.system(size: 11)).foregroundStyle(secondary)
            } else {
                settings
                if let link = m.lastLink, let url = link.url { linkRow(url) }
                Button { Task { await m.createLink() } } label: {
                    Text(verbatim: tr(S.createTitle)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                .disabled(m.busy).shellTarget("share create")
                if let f = m.failure { Text(verbatim: tr(f)).font(.system(size: 11)).foregroundStyle(.red).shellTarget("share failure") }
                if m.isShared { shared }
            }
        }
        .padding(CGFloat(S.padding))
        .frame(width: CGFloat(S.width), alignment: .leading)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await m.refresh()
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: CGFloat(S.rowSpacing)) {
            HStack(spacing: 8) {
                label(S.accessLabel)
                Picker("", selection: Binding(get: { m.mode }, set: { m.mode = $0 })) {
                    ForEach(ShareMode.allCases, id: \.self) { Text(verbatim: tr($0.title)).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().shellTarget("share mode")
            }
            HStack(spacing: 8) {
                label(S.expiryLabel)
                Picker("", selection: Binding(get: { m.expiry }, set: { m.expiry = $0 })) {
                    ForEach(ShareDuration.choices, id: \.self) { Text(verbatim: tr(SharePanelModel.expiryTitle($0))).tag($0) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize().shellTarget("share expiry")
            }
            VStack(alignment: .leading, spacing: 3) {
                Toggle(tr(S.networkLabel), isOn: Binding(get: { m.onNetwork }, set: { m.onNetwork = $0 })).toggleStyle(.checkbox)
                    .font(.system(size: 11)).shellTarget("share network")
                Text(verbatim: tr(m.onNetwork ? S.networkNote : S.localNote)).font(.system(size: 11)).foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 4)
        }
    }

    private func label(_ s: String) -> some View {
        Text(verbatim: tr(s)).font(.system(size: 11)).frame(width: 86, alignment: .trailing)
    }

    private func linkRow(_ url: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: url).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(scheme == .dark ? Color(white: 1, opacity: 0.08) : Color(white: 0, opacity: 0.05)))
                .shellTarget("share link")
            Button(tr(m.copied ? S.copiedTitle : S.copyTitle)) { m.copy(url) }.shellTarget("share copy")
        }
    }

    private var shared: some View {
        VStack(alignment: .leading, spacing: CGFloat(S.rowSpacing)) {
            Divider()
            header(S.linksHeader)
            ForEach(m.activeLinks, id: \.id) { l in
                HStack(spacing: 6) {
                    Image(systemName: S.modeSymbol(l.mode)).font(.system(size: 11)).foregroundStyle(secondary)
                    Text(verbatim: tr(S.linkLine(l))).font(.system(size: 11)).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(tr(S.revokeTitle)) { Task { await m.revoke(l.id) } }.controlSize(.small).shellTarget("share revoke \(l.id)")
                }
            }
            header(S.viewersHeader)
            if m.viewers.isEmpty { Text(verbatim: tr(S.nobody)).font(.system(size: 11)).foregroundStyle(secondary) }
            ForEach(m.viewers, id: \.id) { v in
                HStack(spacing: 6) {
                    Image(systemName: S.viewerSymbol).font(.system(size: 11)).foregroundStyle(secondary)
                    Text(verbatim: tr(S.viewerLine(v))).font(.system(size: 11)).lineLimit(1)
                }
            }
            if let f = m.fingerprint {
                header(S.fingerprintLabel)
                Text(verbatim: tr(S.fingerprintLines(f).joined(separator: "\n"))).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(secondary)
                    .shellTarget("share fingerprint")
            }
            Button(tr(S.stopTitle), role: .destructive) { Task { await m.stopSharing() } }.shellTarget("share stop")
        }
    }

    private func header(_ s: String) -> some View {
        Text(verbatim: tr(s)).font(.system(size: 11, weight: .semibold)).foregroundStyle(secondary)
    }
}

/// Share… in More Actions (and the row's menu).
struct DeviceHubShareItem: View {
    var model: DeviceHubShellModel
    var device: DeviceHubDevice?

    var body: some View {
        if let d = device {
            Divider()
            Button(tr(SharePopoverSpec.menuTitle)) { DeviceHubSharing.shared.open(d, in: model) }.disabled(!d.isRunning)
        }
    }
}

extension View {
    /// The Share popover, anchored under More Actions' capsule.
    func deviceHubSharePopover() -> some View {
        modifier(DeviceHubSharePopoverModifier(sharing: DeviceHubSharing.shared))
    }
}

struct DeviceHubSharePopoverModifier: ViewModifier {
    var sharing: DeviceHubSharing

    func body(content: Content) -> some View {
        // The popover hangs from a clear background with the anchor's frame,
        // so the anchor's own controls (More Actions' menu) are not inside
        // the popover's node and keep their pop-ups when it updates.
        content.background(DeviceHubShareAnchor(sharing: sharing))
    }

    @MainActor static func installClipboard(_ m: SharePanelModel) {
        m.copyToPasteboard = { OpenViewsClipboard.copy($0) }
    }
}

struct DeviceHubShareAnchor: View {
    var sharing: DeviceHubSharing

    var body: some View {
        // Read here, so the view follows them. A pop-up keeps the size it
        // opened with: when the rows change (a link made, a viewer joins),
        // the popover closes for one update and opens again at its new size.
        let key = sharing.panel.layoutKey
        if sharing.shown && sharing.presentedKey != key {
            DispatchQueue.main.async { sharing.presentedKey = key }
        }
        let s = sharing
        return Color.clear.popover(isPresented: Binding(get: { s.shown && s.presentedKey == s.panel.layoutKey }, set: { if !$0 { s.shown = false } }),
                                   arrowEdge: .bottom) {
            DeviceHubSharePopover(sharing: s)
                .onAppear { DeviceHubSharePopoverModifier.installClipboard(s.panel) }
        }
    }
}
#endif
