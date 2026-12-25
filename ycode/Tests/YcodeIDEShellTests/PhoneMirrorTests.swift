import Foundation
import Testing
import YcodeRemoteViewer
import YcodeSubprocess
@testable import YcodeIDEShell

struct PhoneMirrorTests {
    @Test func avcCGivesParameterSets() {
        let d: [UInt8] = [1, 0x64, 0, 0x33, 0xFF, 0xE1, 0, 2, 0x67, 9, 1, 0, 1, 0x68]
        #expect(PhoneVideo.parameterSets(avcC: d) == [0, 0, 0, 1, 0x67, 9, 0, 0, 0, 1, 0x68])
        for n in 0..<d.count { #expect(PhoneVideo.parameterSets(avcC: Array(d[..<n])) == nil) }
    }

    @Test func framesGetStartCodesAndDamagedOnesAreDropped() {
        #expect(PhoneVideo.annexB(avcc: [0, 0, 0, 1, 0x65, 0, 0, 0, 2, 0x41, 7]) == [0, 0, 0, 1, 0x65, 0, 0, 0, 1, 0x41, 7] + PhoneVideo.delimiter)
        #expect(PhoneVideo.annexB(avcc: [0, 0, 0, 9, 1]) == nil)
        #expect(PhoneVideo.annexB(avcc: [0, 0]) == nil)
        #expect(PhoneVideo.annexB(avcc: []) == nil)
    }

    @MainActor @Test func touchesStartOnTheScreenAndStayOnIt() {
        let s = ViewerRect(x: 10, y: 20, width: 100, height: 200)
        let p = PhoneMirrorModel.position(x: 60, y: 120, in: s, clamped: false)
        #expect(p?.x == 0.5 && p?.y == 0.5)
        #expect(PhoneMirrorModel.position(x: 5, y: 120, in: s, clamped: false) == nil)
        let out = PhoneMirrorModel.position(x: 500, y: -5, in: s, clamped: true)
        #expect(out?.x == 1 && out?.y == 0)
    }

    #if !os(Windows)   // the stand-ins are shell scripts, which Windows cannot start by name
    /// A server that sends one picture to each viewer, and a decoder that ends after it the first two times.
    @MainActor @Test func aDecoderThatEndsIsStartedAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("phone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tool = folder.appendingPathComponent("xide-phone")
        try Data("""
        #!/bin/sh
        echo run >> "\(folder.path)/runs"
        head -c $(($4 * $5 * 4)) /dev/zero
        [ $(wc -l < "\(folder.path)/runs") -gt 2 ] && cat > /dev/null
        """.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        let server = Process(), said = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        server.arguments = ["python3", "-I", "-c", """
        import base64, hashlib, socket, threading, time
        s = socket.create_server(("127.0.0.1", 0)); print(s.getsockname()[1], flush=True)
        def client(c):
            head = b""
            while b"\\r\\n\\r\\n" not in head: head += c.recv(4096)
            if b"GET / " in head:
                body = b'{"device":"Test","model":"T","width":100,"height":200}'
                c.sendall(b"HTTP/1.1 200 OK\\r\\nContent-Length: %d\\r\\nConnection: close\\r\\n\\r\\n" % len(body) + body); c.close(); return
            key = next(l.split(b":")[1].strip() for l in head.split(b"\\r\\n") if l.lower().startswith(b"sec-websocket-key"))
            accept = base64.b64encode(hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
            c.sendall(b"HTTP/1.1 101 Switching Protocols\\r\\nUpgrade: websocket\\r\\nConnection: Upgrade\\r\\nSec-WebSocket-Accept: " + accept + b"\\r\\n\\r\\n")
            if b"/screen" in head: c.sendall(b"\\x82\\x0e\\x04" + bytes(8) + b"\\0\\0\\0\\x01\\x65")
            time.sleep(60)
        while True: threading.Thread(target=client, args=(s.accept()[0],), daemon=True).start()
        """]
        server.standardOutput = said
        try server.runWithSignalsUnblocked()   // or `terminate` leaves it running, and `swift test` waits for its output
        defer { server.terminate() }
        let port = String(decoding: said.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

        let model = PhoneMirrorModel(environment: ["PATH": "\(folder.path):/usr/bin:/bin", "XIDE_PHONE_URL": "http://127.0.0.1:\(port)"])
        model.show()
        defer { model.hide() }
        for _ in 0..<200 where model.frames < 3 { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(model.frames == 3)
        #expect(model.state == .live)
        #expect(model.picture != nil)
    }
    #endif

    @Test func setupGoesInOrder() {
        var f = PhoneSetup.Facts()
        #expect(PhoneSetup(facts: f).current == .system)
        f.hasSystem = true; f.hasSwift = true; f.hasXtool = true; f.hasSDK = true; f.hasXLauncher = true
        #expect(PhoneSetup(facts: f).current == .account)
        f.isSignedIn = true
        #expect(PhoneSetup(facts: f).current == .iphone)
        f.phone = .ready(udid: "U")
        #expect(PhoneSetup(facts: f).current == nil)
    }
}
