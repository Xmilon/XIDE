import AppKit
import CYcodeTestOffscreen
import Foundation
import Testing
@testable import YcodeIDECore
import YcodeSimControl
import YcodeSimShare
@testable import YcodeUI

private let worktree = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

/// Share… on macOS (docs/beta7/b7-share.md): Device Hub's More Actions and
/// a running row's menu have Share…; the popover makes a link (the mode,
/// the expiry, the network choice go to `ycrun share start`), copies it,
/// lists links (Revoke) and viewers, and stops sharing. ycrun is a fake
/// here; every window stays off the displays; pictures go to
/// `.build-ide/b7-shots/`.
@MainActor
@Suite(.serialized) struct B7ShareUITests {
    /// A ycrun that answers like the share server does.
    final class FakeYcrun: @unchecked Sendable {
        let lock = NSLock()
        var calls: [[String]] = []
        var shared = false
        var revoked: Set<String> = []
        let now = Date()

        func link(_ id: String, _ mode: ShareMode, minutes: Double, viewers: Int, url: Bool) -> ShareLinkInfo {
            ShareLinkInfo(id: id, mode: mode, created: now, expires: now.addingTimeInterval(minutes * 60), state: revoked.contains(id) ? .revoked : .active,
                          viewers: viewers, url: url ? "https://192.0.2.10:47960/#Qm9ndXMtdG9rZW4tZm9yLWEtdGVzdC1vbmx5LTAwMDAwMDAw" : nil)
        }

        var server: ShareServerInfo {
            ShareServerInfo(device: "8C1E2F44-0000-4000-8000-000000000001", deviceName: "iPhone Duo", pid: 4242, bind: "0.0.0.0", port: 47960, scheme: "https",
                            advertisedHost: "192.0.2.10", fingerprint: (0..<32).map { String(format: "%02X", ($0 * 37) & 0xFF) }.joined(separator: ":"),
                            started: now, upstream: "ssh simhost")
        }

        func run(_ args: [String]) -> (Int32, String) {
            lock.withLock {
                calls.append(args)
                switch args[1] {
                case "start":
                    shared = true
                    struct Out: Encodable { var ok = true; var server: ShareServerInfo; var link: ShareLinkInfo }
                    return (0, ShareJSON.line(Out(server: server, link: link("a1b2c3d4e5f6", .control, minutes: 60, viewers: 0, url: true))))
                case "list":
                    struct Out: Encodable { var ok = true; var shares: [ShareListing] }
                    guard shared else { return (0, ShareJSON.line(Out(shares: []))) }
                    let links = [link("a1b2c3d4e5f6", .control, minutes: 60, viewers: 1, url: false), link("0f9e8d7c6b5a", .watch, minutes: 14, viewers: 1, url: false)]
                    let viewers = [ShareViewerInfo(id: 1, link: "a1b2c3d4e5f6", mode: .control, address: "192.0.2.31:50122", client: "Safari on iPhone", connected: now),
                                   ShareViewerInfo(id: 2, link: "0f9e8d7c6b5a", mode: .watch, address: "192.0.2.44:61001", client: "Firefox on Linux", connected: now)]
                    return (0, ShareJSON.line(Out(shares: [ShareListing(server: server, links: links.filter { !revoked.contains($0.id) }, viewers: viewers, stream: "h264")])))
                case "revoke":
                    revoked.insert(args[3])
                    return (0, "{\"ok\":true,\"revoked\":[\"\(args[3])\"]}")
                case "stop":
                    shared = false
                    return (0, "{\"ok\":true,\"stopped\":[]}")
                default: return (2, "")
                }
            }
        }
    }

    func pump(_ s: Double = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    /// Waits for the model's tasks (main-actor jobs run while this suspends).
    func wait(_ cond: () -> Bool) async {
        for _ in 0..<300 where !cond() {
            pump(0.01)
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func shot(_ v: NSView, _ name: String) {
        let dir = worktree.appendingPathComponent(".build-ide/b7-shots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("mac-b7-share-\(name).png"))
    }

    /// The popover's content in an offscreen window (a popover's own window would be on screen).
    func host(_ vc: NSViewController, dark: Bool) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.contentViewController = vc
        w.orderFront(nil)
        return w
    }

    func fit(_ w: NSWindow) {
        guard let v = w.contentView else { return }
        v.layoutSubtreeIfNeeded()
        w.setContentSize(v.fittingSize)
        v.layoutSubtreeIfNeeded()
    }

    @Test(arguments: [true, false]) func sharePopoverMakesAndListsLinks(dark: Bool) async throws {
        try #require(YcodeOffscreenIsActive(), "the offscreen guard is not installed")
        _ = NSApplication.shared
        let fake = FakeYcrun()
        let model = SharePanelModel(runner: { args in fake.run(args) })
        var copied: [String] = []
        model.copyToPasteboard = { copied.append($0) }
        model.show(SharePanelModel.Target(udid: "8C1E2F44-0000-4000-8000-000000000001", name: "iPhone Duo",
                                          upstream: .ssh(destination: "simhost", socket: "/data/display/iphone-duo.sock")))
        let vc = DeviceShareViewController(model: model)
        let w = host(vc, dark: dark)
        defer { w.close() }
        fit(w)
        // Not shared yet: the intro, the settings, Create Link.
        #expect(vc.segments.segmentCount == 2 && vc.segments.label(forSegment: 0) == "View Only" && vc.segments.label(forSegment: 1) == "Full Control")
        #expect(vc.expiry.itemTitles == ["15 minutes", "1 hour", "4 hours", "1 day"])
        #expect(vc.expiry.titleOfSelectedItem == "1 hour")
        #expect(vc.create.title == "Create Link")
        shot(w.contentView!, "new-\(dark ? "dark" : "light")")
        // Full Control, 1 hour, on the network: Create Link runs ycrun share start with them.
        vc.segments.selectedSegment = 1
        vc.modeChanged(vc.segments)
        vc.network.state = .on
        vc.networkChanged(vc.network)
        await model.createLink()
        await wait { vc.copyButton != nil && !model.viewers.isEmpty && !model.busy && vc.create.isEnabled }
        let start = try #require(fake.calls.first { $0[1] == "start" })
        #expect(start.contains("--mode") && start[start.firstIndex(of: "--mode")! + 1] == "control")
        #expect(start[start.firstIndex(of: "--expires")! + 1] == "3600")
        #expect(start.contains("--bind") && start.contains("--ssh") && start.contains("--remote-socket"))
        #expect(copied.count == 1 && copied[0].hasPrefix("https://192.0.2.10:47960/#"))
        #expect(vc.linkField?.stringValue == copied[0])
        #expect(vc.copyButton?.title == "Copied")
        #expect(vc.revokeButtons.count == 2)
        fit(w)
        shot(w.contentView!, "shared-\(dark ? "dark" : "light")")
        // Revoke the View Only link.
        let watchRevoke = try #require(vc.revokeButtons.first { $0.identifier?.rawValue == "0f9e8d7c6b5a" })
        vc.revokeClicked(watchRevoke)
        await wait { vc.revokeButtons.count == 1 }
        #expect(fake.calls.contains { $0[1] == "revoke" && $0[3] == "0f9e8d7c6b5a" })
        #expect(vc.revokeButtons.count == 1)
        // Stop Sharing.
        await model.stopSharing()
        // A refresh of the 3-second timer may have been under way: ask again
        // (the server is gone now) and wait for the rows to go.
        await model.refresh()
        await wait { !model.isShared && vc.revokeButtons.isEmpty }
        #expect(!model.isShared && fake.calls.contains { $0[1] == "stop" })
    }

    /// More Actions and the row's menu have Share… for a Ycode simulator; enabled while it runs.
    @Test func shareMenuItems() throws {
        try #require(YcodeOffscreenIsActive(), "the offscreen guard is not installed")
        let c = DevicesController(devices: [], simulators: [])
        var row = DeviceRow(name: "iPhone Duo", identifier: "host:/data/devices/iphone-duo", platform: "iOS", osVersion: "27.1", state: "Booted",
                            model: "iPhone Duo", isAvailable: true)
        #expect(c.shareMenuItems(for: row).isEmpty, "not a XIDE simulator")
        row.isYcodeRemote = true
        let items = c.shareMenuItems(for: row)
        #expect(items.count == 2 && items[0].isSeparatorItem && items[1].title == "Share…" && items[1].isEnabled)
        row.state = "Shutdown"
        #expect(c.shareMenuItems(for: row, separated: false).map { $0.isEnabled } == [false])
    }

    @Test func wordingAndTimes() {
        let now = Date()
        #expect(SharePanelModel.remaining(now.addingTimeInterval(3600 + 600), now: now) == "Expires in 1 h 10 min")
        #expect(SharePanelModel.remaining(now.addingTimeInterval(840), now: now) == "Expires in 14 min")
        #expect(SharePanelModel.remaining(now.addingTimeInterval(-1), now: now) == "Expired")
        let f = (0..<32).map { String(format: "%02X", $0) }.joined(separator: ":")
        #expect(SharePopoverSpec.fingerprintLines(f).count == 2)
        #expect(SharePopoverSpec.title("iPhone Duo") == "Share “iPhone Duo”")
    }
}
