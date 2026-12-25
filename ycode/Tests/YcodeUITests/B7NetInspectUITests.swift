import AppKit
import CYcodeTestOffscreen
import Foundation
import Testing
import YcodeBuild
import YcodeDebug
@testable import YcodeIDECore
import YcodeSimFeatures
import YcodeSubprocess
@testable import YcodeUI

private let worktree = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

/// The macOS Network inspector window (B7-NETINSPECT): the request table,
/// the detail tabs, the Mocks pane, the capture actions, HAR export and the
/// Debug navigator's Network gauge row. A device folder in a temporary
/// directory stands in for a Ycode simulator's (`LocalNetAccess`). Every
/// window stays off the displays (the offscreen guard); pictures go to
/// `YCODE_NETINSPECT_SHOTS` (default `.build-ide/b7-shots/`).
@MainActor
@Suite(.serialized) struct B7NetInspectUITests {
    static let app = "dev.ycode.samples.NetFetch"

    // MARK: Fixtures

    /// A small PNG (a gradient), made here.
    static func png(width: Int = 180, height: Int = 112) throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 35)
        NSColor.white.withAlphaComponent(0.8).setFill()
        NSBezierPath(ovalIn: NSRect(x: width / 2 - 22, y: height / 2 - 22, width: 44, height: 44)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    static func line(_ o: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]), as: UTF8.self)
    }

    static func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }

    /// The capture: the model tests' lines and more (an image, 404, 301, a
    /// failure, a JSON list).
    static func capture() throws -> Data {
        let png = try png()
        let items = #"{"items":[{"done":false,"id":1,"title":"Milk"},{"done":true,"id":2,"title":"Bread"}],"page":1,"total":2}"#
        func start(_ id: String, _ t: Double, _ url: String, _ headers: [String: String] = ["Accept": "*/*"]) -> [String: Any] {
            ["e": "start", "id": id, "kind": "http", "app": app, "pid": 42, "t": t, "method": "GET", "url": url, "reqHeaders": headers]
        }
        let extra: [[String: Any]] = [
            start("42-6", 1004.0, "http://127.0.0.1:47941/avatar.png"),
            ["e": "end", "id": "42-6", "t": 1004.08, "status": 200, "resHeaders": ["Content-Type": "image/png"], "resBody": png.base64EncodedString(),
             "resBodySize": png.count, "mime": "image/png",
             "timing": ["blocked": 1.5, "dns": 2, "connect": 5, "ssl": 12, "send": 0.5, "wait": 40, "receive": 19, "total": 80, "protocol": "h2",
                        "remote": "127.0.0.1:47941", "localPort": 7000]],
            start("42-7", 1005.0, "http://127.0.0.1:47941/missing"),
            ["e": "end", "id": "42-7", "t": 1005.02, "status": 404, "resHeaders": ["Content-Type": "text/plain"], "resBody": b64("Not found"), "resBodySize": 9],
            start("42-8", 1006.0, "http://127.0.0.1:47941/old"),
            ["e": "end", "id": "42-8", "t": 1006.01, "status": 301, "resHeaders": ["Location": "/new"]],
            start("42-9", 1007.0, "https://slow.example.invalid/feed"),
            ["e": "end", "id": "42-9", "t": 1067.0, "error": ["domain": "NSURLErrorDomain", "code": -1001, "message": "The request timed out."]],
            start("42-10", 1008.0, "https://api.example.invalid/v1/items?page=1", ["Accept": "application/json", "User-Agent": "NetFetch/1.0"]),
            ["e": "end", "id": "42-10", "t": 1008.12, "status": 200, "resHeaders": ["Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-cache"],
             "resBody": b64(items), "resBodySize": items.utf8.count, "mime": "application/json",
             "timing": ["dns": 4, "connect": 9, "ssl": 21, "send": 0.6, "wait": 72, "receive": 13.4, "total": 120, "protocol": "h2",
                        "remote": "203.0.113.7:443", "reused": false]],
        ]
        // Times from a minute ago (the model lines start at 1000 s).
        let base = Date().timeIntervalSince1970 - 1060
        let lines = try (Self.modelLines.map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) } + extra).map { o in
            var o = o
            for k in ["t", "start"] { if let v = o[k] as? Double { o[k] = v + base } }
            return try line(o)
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    /// The lines of `NetInspectTests.lines` (YcodeSimFeaturesTests).
    static let modelLines = [
        #"{"e":"start","id":"42-1","kind":"http","app":"dev.ycode.samples.NetFetch","pid":42,"t":1000.0,"method":"GET","url":"http://127.0.0.1:47941/todos.json?x=1","reqHeaders":{"Accept":"*/*"}}"#,
        #"{"e":"open","id":"42-s2","kind":"socket","pid":42,"app":"dev.ycode.samples.NetFetch","remote":"127.0.0.1:47941","localPort":5555,"start":1000.01,"t":1000.01,"sent":0,"received":0}"#,
        #"{"e":"end","id":"42-1","t":1000.25,"status":200,"resHeaders":{"Content-Type":"application/json"},"resBody":"W3siaWQiOjF9XQ==","resBodySize":10,"resBodyTruncated":false,"mime":"application/json","timing":{"dns":-1,"connect":3.5,"ssl":-1,"send":0.4,"wait":200,"receive":1.2,"total":250,"localPort":5555,"remote":"127.0.0.1:47941","protocol":"http/1.1","sent":120,"received":180}}"#,
        #"{"e":"conn","id":"42-s2","kind":"socket","pid":42,"app":"dev.ycode.samples.NetFetch","remote":"127.0.0.1:47941","localPort":5555,"start":1000.01,"t":1001.0,"sent":120,"received":180}"#,
        #"{"e":"open","id":"42-s3","kind":"socket","pid":42,"app":"dev.ycode.samples.NetFetch","remote":"127.0.0.1:47941","localPort":6000,"start":1000.5,"t":1000.5,"sent":0,"received":0}"#,
        #"{"e":"conn","id":"42-s3","kind":"socket","pid":42,"app":"dev.ycode.samples.NetFetch","remote":"127.0.0.1:47941","localPort":6000,"start":1000.5,"t":1000.6,"sent":40,"received":120}"#,
        #"{"e":"start","id":"42-4","kind":"http","app":"dev.ycode.samples.NetFetch","pid":42,"t":1002.0,"method":"POST","url":"http://127.0.0.1:47941/echo","reqHeaders":{"Content-Type":"application/json"},"reqBody":"eyJhIjoxfQ==","reqBodySize":7,"reqBodyTruncated":false}"#,
        #"{"e":"end","id":"42-4","t":1002.3,"status":503,"resHeaders":{"Content-Type":"text/plain"},"resBody":"ZG93bg==","resBodySize":4,"resBodyTruncated":false,"mock":"m1","timing":{"total":300}}"#,
        #"{"e":"start","id":"42-5","kind":"http","app":"other.app","pid":43,"t":1003.0,"method":"GET","url":"https://example.invalid/a","reqHeaders":{}}"#,
    ]

    /// A device folder with the capture; its net directory.
    func device(capture: Data? = nil) throws -> (URL, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-b7net-\(UUID().uuidString)").resolvingSymlinksInPath()
        let net = URL(fileURLWithPath: NetInspectFiles.directory(device: dir.path))
        try FileManager.default.createDirectory(at: net, withIntermediateDirectories: true)
        try (capture ?? Self.capture()).write(to: net.appendingPathComponent(NetInspectFiles.capture))
        return (dir, net)
    }

    func inspector(_ dir: URL, appearance: NSAppearance.Name = .aqua) async throws -> NetInspectorWindowController {
        try #require(YcodeOffscreenIsActive(), "the offscreen guard is not installed")
        _ = NSApplication.shared
        let wc = NetInspectorWindowController()
        wc.window?.appearance = NSAppearance(named: appearance)
        wc.pasteboard = NSPasteboard(name: NSPasteboard.Name("ycode-b7net-\(UUID().uuidString)"))
        wc.show(store: NetDeviceStore(access: LocalNetAccess(device: dir.path)), device: "XIDE Simulator 27.1")
        wc.present()
        await wc.refresh()
        wc.window?.contentView?.layoutSubtreeIfNeeded()
        pump()
        return wc
    }

    func pump(_ s: Double = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    /// Waits (yielding to the main actor) until `ok`.
    func wait(_ what: Comment, _ ok: () -> Bool) async {
        for _ in 0..<200 where !ok() { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(ok(), what)
    }

    func shot(_ wc: NetInspectorWindowController, _ name: String) {
        let dir = ProcessInfo.processInfo.environment["YCODE_NETINSPECT_SHOTS"].map { URL(fileURLWithPath: $0) }
            ?? worktree.appendingPathComponent(".build-ide/b7-shots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dark = wc.window?.appearance?.name == .darkAqua
        let url = dir.appendingPathComponent("macos-netinspect-\(name)-\(dark ? "dark" : "light").png")
        pump(0.3)
        // The window server's picture of the parked window (it draws the
        // toolbar's glass), opaque only while it is taken; without screen
        // recording permission there is no file, and the view draws itself.
        try? FileManager.default.removeItem(at: url)
        if let w = wc.window {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l\(w.windowNumber)", url.path]
            YcodeOffscreenOpaqueDuringCapture(w) {
                let exit = ProcessExit(of: p)
                if (try? p.run()) != nil { exit.wait() }
            }
            if p.terminationStatus == 0, FileManager.default.fileExists(atPath: url.path) { return }
        }
        wc.writeSnapshot(to: url)
    }

    func row(_ wc: NetInspectorWindowController, _ id: String) -> Int? { wc.requests.rows.firstIndex { $0.id == id } }

    func noWindowOnScreen() {
        #expect(YcodeOffscreenWindowsOnDisplays().isEmpty, "a window reached a display")
    }

    // MARK: The table

    @Test func tableRowsColumnsSortingFilterAppMenuAndOtherTraffic() async throws {
        let (dir, _) = try device()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wc = try await inspector(dir)
        defer { wc.close() }
        #expect(wc.window?.title == "Network — XIDE Simulator 27.1")
        #expect(wc.window?.frame.size.width == CGFloat(NetInspectorLayout.windowWidth))
        #expect(wc.isPolling)
        let table = wc.requests.table
        #expect(table.tableColumns.map(\.title) == NetColumn.allCases.map(\.title))
        #expect(table.tableColumns.dropLast().map(\.width) == NetColumn.allCases.dropLast().map { CGFloat($0.width) })
        #expect(table.rowHeight == CGFloat(NetInspectorLayout.rowHeight))
        // Requests only (sockets are Other Traffic), in start order.
        #expect(wc.requests.rows.map(\.id) == ["42-1", "42-4", "42-5", "42-6", "42-7", "42-8", "42-9", "42-10"])
        #expect(table.numberOfRows == 8)
        #expect(wc.requests.cellText(row: 0, column: .path) == "/todos.json?x=1")
        #expect(wc.requests.cellText(row: 1, column: .status) == "503 ◆")
        #expect(wc.requests.cellText(row: 2, column: .status) == "Pending")
        #expect(wc.statusLabel.stringValue.hasPrefix("8 requests, 1 mocked") && wc.statusLabel.stringValue.hasSuffix("Capturing"))
        #expect(wc.requests.emptyState.isHidden)

        // A click on Status sorts by it; a second click flips the order.
        let status = try #require(table.tableColumns.first { $0.identifier.rawValue == "status" })
        wc.requests.tableView(table, didClick: status)
        #expect(wc.core?.sortColumn == .status && wc.core?.ascending == true)
        #expect(wc.requests.rows.first?.status == 0 && wc.requests.rows.last?.status == 503)
        #expect(table.indicatorImage(in: status) != nil)
        wc.requests.tableView(table, didClick: status)
        #expect(wc.core?.ascending == false && wc.requests.rows.first?.status == 503)
        let time = try #require(table.tableColumns.first { $0.identifier.rawValue == "start" })
        wc.requests.tableView(table, didClick: time)
        #expect(table.indicatorImage(in: status) == nil && table.indicatorImage(in: time) != nil)

        // The filter.
        wc.filterField.stringValue = "png"
        wc.filterChanged(wc.filterField)
        #expect(wc.requests.rows.map(\.id) == ["42-6"])
        wc.setFilter("")
        #expect(wc.requests.rows.count == 8)

        // The app pop-up: All Apps and the bundle ids.
        #expect(wc.appButton.itemTitles == [NetInspectorTexts.allApps, Self.app, "other.app"])
        wc.appButton.selectItem(at: 2)
        wc.appChosen(wc.appButton)
        #expect(wc.core?.app == "other.app" && wc.requests.rows.map(\.id) == ["42-5"])
        wc.appButton.selectItem(at: 0)
        wc.appChosen(wc.appButton)
        #expect(wc.requests.rows.count == 8)

        // Other Traffic: the socket no request used (42-s3), not 42-s2.
        #expect(wc.socketsButton.title == NetInspectorTexts.showSockets && wc.socketsButton.toolTip == NetInspectorTexts.showSocketsHelp)
        wc.socketsButton.state = .on
        wc.socketsClicked(wc.socketsButton)
        #expect(wc.requests.rows.contains { $0.id == "42-s3" } && !wc.requests.rows.contains { $0.id == "42-s2" })
        let s3 = try #require(row(wc, "42-s3"))
        #expect(wc.requests.cellText(row: s3, column: .type) == "Socket")
        wc.setShowSockets(false)
        #expect(wc.requests.rows.count == 8)
        noWindowOnScreen()
        wc.close()
        #expect(!wc.isPolling)
    }

    @Test func statusColoursFollowTheClass() async throws {
        let (dir, _) = try device()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wc = try await inspector(dir)
        defer { wc.close() }
        let expected: [(String, NSColor)] = [("42-1", .systemGreen), ("42-8", .systemTeal), ("42-7", .systemOrange), ("42-4", .systemRed),
                                             ("42-9", .systemRed), ("42-5", .secondaryLabelColor)]
        for (id, color) in expected {
            let r = try #require(row(wc, id))
            #expect(wc.requests.cellColor(row: r, column: .status) == color, "\(id)")
        }
        let failed = try #require(row(wc, "42-9"))
        #expect(wc.requests.cellText(row: failed, column: .status) == "Timed Out")   // a known URL error shows its name
        #expect(NetInspectorColors.status(.neutral) == .labelColor)
    }

    // MARK: The detail

    @Test func selectionFillsTheDetailTabs() async throws {
        let (dir, _) = try device()
        defer { try? FileManager.default.removeItem(at: dir) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let wc = try await inspector(dir, appearance: appearance)
            defer { wc.close() }
            let detail = wc.requests.detail
            // Nothing selected.
            #expect(!detail.emptyState.isHidden && detail.emptyState.titleLabel.stringValue == NetInspectorTexts.noSelection)
            #expect((0..<detail.tabControl.segmentCount).map { detail.tabControl.label(forSegment: $0) } == NetInspectorTexts.tabs)

            // A JSON response: Headers, then the pretty JSON.
            let json = try #require(row(wc, "42-10"))
            wc.requests.table.selectRowIndexes([json], byExtendingSelection: false)
            #expect(wc.core?.selectedID == "42-10")
            #expect(detail.headers.sections.map(\.0) == [NetInspectorTexts.general, NetInspectorTexts.requestHeaders, NetInspectorTexts.responseHeaders])
            #expect(detail.headers.sections[0].1.contains { $0 == ("Remote Address", "203.0.113.7:443") })
            #expect(detail.headers.sections[1].1.map(\.0) == ["Accept", "User-Agent"])
            shot(wc, "requests-headers")
            detail.tabControl.selectedSegment = NetInspectorCore.DetailTab.response.rawValue
            detail.tabChosen(detail.tabControl)
            #expect(wc.core?.tab == .response && !detail.showsImage)
            #expect(detail.responseText.string.contains("\"title\" : \"Milk\"") && detail.responseText.string.contains("\n"))
            #expect(detail.responseText.font == .monospacedSystemFont(ofSize: 12, weight: .regular))
            shot(wc, "requests-json")

            // An image response: the preview.
            let image = try #require(row(wc, "42-6"))
            wc.requests.table.selectRowIndexes([image], byExtendingSelection: false)
            #expect(detail.showsImage)
            #expect(detail.imageView.image?.representations.first?.pixelsWide == 180)
            #expect(detail.imageCaption.stringValue.hasPrefix("PNG, 180 × 112 pixels"))
            #expect((detail.imageWidth?.constant ?? 0) <= CGFloat(NetInspectorLayout.imagePreviewMax))
            shot(wc, "requests-image")

            // The request body of the POST.
            let post = try #require(row(wc, "42-4"))
            wc.requests.table.selectRowIndexes([post], byExtendingSelection: false)
            wc.setTab(.request)
            #expect(detail.requestText.string == "{\n  \"a\" : 1\n}")
            // A request without one: No Body.
            wc.select("42-7")
            #expect(!detail.emptyState.isHidden && detail.emptyState.titleLabel.stringValue == NetInspectorTexts.noBody)

            // Timing: one bar per phase, each after the one before.
            wc.select("42-6")
            wc.setTab(.timing)
            pump()
            #expect(detail.timing.rows.map(\.title) == ["Queued", "DNS Lookup", "Connecting", "TLS Handshake", "Sending", "Waiting", "Receiving"])
            let bars = detail.timing.barFrames()
            #expect(bars.count == 7 && zip(bars, bars.dropFirst()).allSatisfy { $0.minX <= $1.minX + 0.5 && $0.minY < $1.minY })
            #expect(bars.allSatisfy { $0.height == CGFloat(NetInspectorLayout.timingBarHeight) })
            #expect(abs(bars[5].width / bars.map(\.width).reduce(0, +) - 0.5) < 0.05)   // Waiting: 40 of 80 ms
            shot(wc, "timing")
            noWindowOnScreen()
        }
    }

    @Test func emptyCaptureShowsNoRequests() async throws {
        let (dir, _) = try device(capture: Data())
        defer { try? FileManager.default.removeItem(at: dir) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let wc = try await inspector(dir, appearance: appearance)
            defer { wc.close() }
            #expect(wc.requests.rows.isEmpty && !wc.requests.emptyState.isHidden)
            #expect(wc.requests.emptyState.titleLabel.stringValue == NetInspectorTexts.noRequests)
            #expect(wc.statusLabel.stringValue == "0 requests, 0 B · Capturing")
            shot(wc, "empty")
        }
    }

    // MARK: Mocks

    @Test func mockThisRequestFillsTheFormAndApplyWritesMocks() async throws {
        let (dir, net) = try device()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mocksURL = net.appendingPathComponent(NetInspectFiles.mocks)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            try? FileManager.default.removeItem(at: mocksURL)
            let wc = try await inspector(dir, appearance: appearance)
            defer { wc.close() }
            // The context menu.
            let r = try #require(row(wc, "42-10"))
            let items = wc.requests.menuItems(forRow: r)
            #expect(items.map(\.title) == [NetInspectorTexts.mockThis, "", NetInspectorTexts.copyURL, NetInspectorTexts.copyCurl])
            wc.requests.copyURL(items[2])
            #expect(wc.pasteboard.string(forType: .string) == "https://api.example.invalid/v1/items?page=1")
            wc.requests.copyCurl(items[3])
            #expect(wc.pasteboard.string(forType: .string)?.hasPrefix("curl -H 'Accept: application/json'") == true)
            // Sockets cannot be mocked.
            wc.setShowSockets(true)
            let socketItems = wc.requests.menuItems(forRow: try #require(row(wc, "42-s3")))
            #expect(socketItems[0].isEnabled == false)
            wc.setShowSockets(false)

            // Mock This Request… → the Mocks pane with the request's answer in the form.
            let mockItem = try #require(wc.requests.menuItems(forRow: r).first)
            wc.requests.mockThis(mockItem)
            #expect(wc.core?.pane == .mocks && wc.paneControl.selectedSegment == 1 && !wc.mocks.isHidden && wc.requests.isHidden)
            let m = wc.mocks
            #expect(m.urlField.stringValue == "https://api.example.invalid/v1/items*")
            #expect(m.methodButton.titleOfSelectedItem == "GET" && m.appField.stringValue == Self.app)
            #expect(m.statusField.stringValue == "200" && m.kindControl.selectedSegment == 0 && !m.showsFailRow)
            #expect(m.bodyText.string.contains("Milk") && m.headersText.string.contains("Content-Type: application/json"))
            #expect(m.listed.count == 1 && m.ruleTable.selectedRow == 0)
            shot(wc, "mocks-editing")
            // A wrong status is refused under the form; nothing is written.
            m.statusField.stringValue = "abc"
            m.readForm()
            await wc.applyDraft()
            #expect(wc.formMessage == "The status is a number from 100 to 599." && m.messageLabel.stringValue == wc.formMessage)
            #expect(!FileManager.default.fileExists(atPath: mocksURL.path))
            // A good one: Apply writes mocks.json.
            m.statusField.stringValue = "418"
            m.delayField.stringValue = "250"
            m.readForm()
            await wc.applyDraft()
            #expect(wc.formMessage == nil && m.messageLabel.isHidden)
            var saved = NetMockSet.decode(try Data(contentsOf: mocksURL))
            #expect(saved.rules.count == 1 && saved.rules[0].status == 418 && saved.rules[0].delay == 250 && saved.rules[0].method == "GET")
            #expect(saved.rules[0].url == "https://api.example.invalid/v1/items*" && saved.rules[0].app == Self.app)
            let id = saved.rules[0].id
            #expect(m.listed.map(\.id) == [id] && wc.core?.draft?.isNew == false)
            #expect(m.ruleTable.numberOfRows == 1)
            #expect((m.ruleTable.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue == saved.rules[0].summary)

            // Fail: the Error pop-up instead of Status, Headers and Body.
            m.kindControl.selectedSegment = 1
            m.formChanged(m.kindControl)
            #expect(m.showsFailRow && m.errorButton.itemTitles == NetMockRule.errorNames.map(\.title))
            m.errorButton.selectItem(at: 2)
            m.formChanged(m.errorButton)
            await wc.applyDraft()
            saved = NetMockSet.decode(try Data(contentsOf: mocksURL))
            #expect(saved.rules[0].fail == "cannotConnectToHost" && saved.rules[0].status == nil)

            // The row's Enabled checkbox.
            let box = try #require(m.enabledBox(row: 0))
            #expect(box.state == .on)
            box.performClick(nil)
            // The file is written first, the window's state after the write returns.
            await wait("the rule is off") {
                (try? NetMockSet.decode(Data(contentsOf: mocksURL)).rules.first?.enabled) == false && wc.core?.draft?.rule.enabled == false
            }
            #expect(wc.core?.draft?.rule.enabled == false && m.enabledBox.state == .off)

            // + adds an empty unsaved rule; − drops it, then removes the saved one.
            m.addRule(nil)
            #expect(m.listed.count == 2 && wc.core?.draft?.isNew == true && m.urlField.stringValue == "")
            await wc.removeSelectedRule()
            #expect(m.listed.count == 1 && wc.core?.draft == nil && !m.formEmpty.isHidden)
            m.ruleTable.selectRowIndexes([0], byExtendingSelection: false)
            #expect(wc.core?.selectedRuleID == id && m.urlField.stringValue == "https://api.example.invalid/v1/items*")
            await wc.removeSelectedRule()
            saved = NetMockSet.decode(try Data(contentsOf: mocksURL))
            #expect(saved.rules.isEmpty && m.listed.isEmpty && !m.listEmpty.isHidden)
            #expect(m.listEmpty.titleLabel.stringValue == NetInspectorTexts.noRules)
            noWindowOnScreen()
        }
    }

    // MARK: Capture actions

    @Test func pauseClearAndHARExport() async throws {
        let (dir, net) = try device()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wc = try await inspector(dir)
        defer { wc.close() }
        let paused = net.appendingPathComponent(NetInspectFiles.paused)
        #expect(wc.pauseButton.toolTip == NetInspectorTexts.pause)
        await wc.togglePause()
        #expect(FileManager.default.fileExists(atPath: paused.path) && wc.core?.paused == true)
        #expect(wc.pauseButton.toolTip == NetInspectorTexts.resume && wc.statusLabel.stringValue.hasSuffix(NetInspectorTexts.paused))
        await wc.togglePause()
        #expect(!FileManager.default.fileExists(atPath: paused.path) && wc.pauseButton.toolTip == NetInspectorTexts.pause)

        // HAR of the shown requests (sockets are not HTTP entries).
        let har = dir.appendingPathComponent("capture.har")
        #expect(wc.exportHAR(to: har))
        let o = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: har)) as? [String: Any])
        let entries = try #require((o["log"] as? [String: Any])?["entries"] as? [[String: Any]])
        #expect(entries.count == 8)

        // Clear empties the capture file and the table.
        wc.select("42-1")
        await wc.clear()
        #expect(try Data(contentsOf: net.appendingPathComponent(NetInspectFiles.capture)).isEmpty)
        #expect(wc.requests.rows.isEmpty && !wc.requests.emptyState.isHidden && wc.core?.selectedID == nil)
        // New lines after a Clear are read from the start.
        let h = try FileHandle(forWritingTo: net.appendingPathComponent(NetInspectFiles.capture))
        try h.seekToEnd()
        try h.write(contentsOf: Data((Self.modelLines[0] + "\n").utf8))
        try h.close()
        await wc.refresh()
        #expect(wc.requests.rows.map(\.id) == ["42-1"])
        noWindowOnScreen()
    }

    // MARK: The Debug navigator's hook

    func package() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ycode-b7net-pkg-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Sources/Demo"), withIntermediateDirectories: true)
        try "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Demo\", targets: [.executableTarget(name: \"Demo\")])\n"
            .write(to: dir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "print(1)\n".write(to: dir.appendingPathComponent("Sources/Demo/main.swift"), atomically: true, encoding: .utf8)
        return dir
    }

    @Test func networkGaugeRowOpensTheInspectorForAYcodeSimulator() async throws {
        try #require(YcodeOffscreenIsActive(), "the offscreen guard is not installed")
        let (dir, _) = try device()
        let pkg = try package()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: pkg)
        }
        let saved = NetInspectorWindowController.storeProvider
        var asked: [Destination] = []
        NetInspectorWindowController.storeProvider = { d in
            asked.append(d)
            return (NetDeviceStore(access: LocalNetAccess(device: dir.path)), d.name)
        }
        defer {
            NetInspectorWindowController.storeProvider = saved
            NetInspectorWindowController.shared?.close()
            NetInspectorWindowController.shared = nil
        }
        _ = NSApplication.shared
        let wc = WorkspaceWindowController(session: WorkspaceSession(model: try WorkspaceModel(url: pkg)), loadDestinations: false,
                                           startLanguageService: false, openFirstFile: false, userStateURL: nil)
        defer { wc.close() }
        wc.window?.setContentSize(NSSize(width: 1400, height: 880))
        wc.showWindow(nil)
        pump()
        let nav = wc.navigator
        var history = GaugeHistory()
        for i in 0..<10 {
            var g = ProcessGauges()
            g.networkBytesPerSecond = Double(i * 1000)
            history.append(g)
        }
        nav.setDebugProcess(DebugProcessInfo(product: "Demo", pid: 42, gauges: history.samples.last!, history: history))
        nav.setDebugState(threads: [DebugThread(id: 1, name: "Thread 1")], stoppedThread: nil, frames: [])
        nav.select(6)
        pump()
        let o = nav.outlineView
        func gaugeRow(_ title: String) -> Int? { (0..<o.numberOfRows).first { (o.item(atRow: $0) as? OutlineItem)?.title == title } }

        // Not a Ycode simulator: the window says what it works with.
        wc.session.destination = nil
        o.selectRowIndexes([try #require(gaugeRow("Network"))], byExtendingSelection: false)
        let placeholder = try #require(NetInspectorWindowController.shared)
        #expect(placeholder.core == nil && placeholder.placeholderView.titleLabel.stringValue == NetInspectorTexts.notYcode && asked.isEmpty)
        o.deselectAll(nil)

        // Another gauge row opens nothing new.
        placeholder.close()
        NetInspectorWindowController.shared = nil
        o.selectRowIndexes([try #require(gaugeRow("CPU"))], byExtendingSelection: false)
        #expect(NetInspectorWindowController.shared == nil)

        // A Ycode simulator: its device.
        let d = RemoteSimulator.destination(runtimeVersion: "27.1")
        wc.session.destination = d
        o.selectRowIndexes([try #require(gaugeRow("Network"))], byExtendingSelection: false)
        let net = try #require(NetInspectorWindowController.shared)
        #expect(asked.count == 1 && asked.first?.isYcodeRemoteSimulator == true)
        #expect(net.window?.title == NetInspectorTexts.title(device: d.name) && net.core?.deviceName == d.name && net.isPolling)
        await wait("the capture is read") { net.requests.rows.count == 8 }
        noWindowOnScreen()
    }
}
