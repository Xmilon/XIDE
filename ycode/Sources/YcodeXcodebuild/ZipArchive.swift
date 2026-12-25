import Foundation
import YcodeSubprocess
#if canImport(Glibc)
import Glibc
#endif

/// ZIP archives (PKWARE's APPNOTE.TXT, the public ZIP format), for `.ipa`
/// packages: an `.ipa` is a ZIP archive whose `Payload/` folder holds the
/// application (`specs/xcodebuild/archive.md`, `specs/ide/distribution.md`).
/// Writes stored or deflated entries with Unix modes (executables and
/// symbolic links survive), reads them back. Deflate comes from the
/// system's zlib, loaded at run time (no link-time dependency, on macOS and
/// Linux); without zlib, entries are stored. No ZIP64: an entry or archive
/// over 4 GiB is refused.
public enum ZipArchive {
    public struct Entry: Equatable, Sendable {
        /// The path inside the archive (`/`-separated; folders end in `/`).
        public var path: String
        /// The Unix mode (type and permission bits), e.g. 0o100755.
        public var mode: UInt32
        public var data: Data
        public var isDirectory: Bool { path.hasSuffix("/") }
        public var isSymbolicLink: Bool { mode & 0o170000 == 0o120000 }
    }

    public enum ZipError: Error, Equatable, CustomStringConvertible {
        case tooLarge(String)
        case notAZipArchive
        case corrupt(String)
        case unsupportedMethod(UInt16)
        case noZlib

        public var description: String {
            switch self {
            case .tooLarge(let p): "\(p) is larger than a ZIP archive without ZIP64 allows (4 GiB)"
            case .notAZipArchive: "the file is not a ZIP archive"
            case .corrupt(let why): "the ZIP archive is damaged (\(why))"
            case .unsupportedMethod(let m): "the ZIP archive uses compression method \(m), which Ycode cannot read"
            case .noZlib: "the system's zlib could not be loaded to inflate the archive"
            }
        }
    }

    // MARK: Writing

    /// Writes the folder `root` as a ZIP archive at `destination`, each item
    /// under `prefix` (e.g. `Payload/` for the folder that holds the app):
    /// folders first, items in name order, so the archive is the same for
    /// the same tree. `level` 0 stores; 1–9 deflate when zlib is available.
    public static func write(directory root: URL, prefix: String = "", to destination: URL, level: Int32 = 6) throws {
        var entries: [Entry] = []
        if !prefix.isEmpty { entries.append(Entry(path: prefix.hasSuffix("/") ? prefix : prefix + "/", mode: 0o040755, data: Data())) }
        try collect(root, relative: prefix.isEmpty ? "" : (prefix.hasSuffix("/") ? prefix : prefix + "/"), into: &entries)
        try write(entries, to: destination, level: level)
    }

    static func collect(_ dir: URL, relative: String, into entries: inout [Entry]) throws {
        let fm = FileManager.default
        for name in try fm.contentsOfDirectory(atPath: dir.path).sorted() {
            let url = dir.appendingPathComponent(name)
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let perms = UInt32((attrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o644) & 0o7777
            switch attrs[.type] as? FileAttributeType {
            case .typeSymbolicLink?:
                let target = try fm.destinationOfSymbolicLink(atPath: url.path)
                entries.append(Entry(path: relative + name, mode: 0o120000 | 0o755, data: Data(target.utf8)))
            case .typeDirectory?:
                entries.append(Entry(path: relative + name + "/", mode: 0o040000 | (perms == 0 ? 0o755 : perms), data: Data()))
                try collect(url, relative: relative + name + "/", into: &entries)
            default:
                entries.append(Entry(path: relative + name, mode: 0o100000 | perms, data: try Data(contentsOf: url)))
            }
        }
    }

    /// Writes entries in the order given.
    public static func write(_ entries: [Entry], to destination: URL, level: Int32 = 6) throws {
        var out = Data()
        var central = Data()
        let (time, date) = dosTimestamp(Date())
        for e in entries {
            let name = Data(e.path.utf8)
            let crc = CRC32.checksum(e.data)
            var method: UInt16 = 0
            var payload = e.data
            if level > 0, !e.isDirectory, !e.isSymbolicLink, !e.data.isEmpty, let deflated = Zlib.deflateRaw(e.data, level: level), deflated.count < e.data.count {
                method = 8
                payload = deflated
            }
            guard e.data.count < 0xFFFF_FFFF, payload.count < 0xFFFF_FFFF, out.count < 0xFFFF_FFFF else { throw ZipError.tooLarge(e.path) }
            let offset = UInt32(out.count)
            out.le32(0x0403_4B50); out.le16(20); out.le16(0x0800); out.le16(method); out.le16(time); out.le16(date)
            out.le32(crc); out.le32(UInt32(payload.count)); out.le32(UInt32(e.data.count)); out.le16(UInt16(name.count)); out.le16(0)
            out.append(name)
            out.append(payload)
            central.le32(0x0201_4B50); central.le16(0x0314); central.le16(20); central.le16(0x0800); central.le16(method)
            central.le16(time); central.le16(date); central.le32(crc); central.le32(UInt32(payload.count)); central.le32(UInt32(e.data.count))
            central.le16(UInt16(name.count)); central.le16(0); central.le16(0); central.le16(0); central.le16(0)
            central.le32(e.mode << 16 | (e.isDirectory ? 0x10 : 0)); central.le32(offset)
            central.append(name)
        }
        guard out.count + central.count < 0xFFFF_FFFF, entries.count < 0xFFFF else { throw ZipError.tooLarge(destination.lastPathComponent) }
        let cdOffset = UInt32(out.count)
        out.append(central)
        out.le32(0x0605_4B50); out.le16(0); out.le16(0); out.le16(UInt16(entries.count)); out.le16(UInt16(entries.count))
        out.le32(UInt32(central.count)); out.le32(cdOffset); out.le16(0)
        try out.write(to: destination)
    }

    static func dosTimestamp(_ d: Date) -> (UInt16, UInt16) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let date = UInt16(max((c.year ?? 1980) - 1980, 0) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, date)
    }

    // MARK: Reading

    /// The entries of a ZIP archive, from its central directory.
    public static func read(_ url: URL) throws -> [Entry] {
        let d = [UInt8](try Data(contentsOf: url))
        guard d.count >= 22 else { throw ZipError.notAZipArchive }
        var eocd = -1
        var i = d.count - 22
        while i >= max(0, d.count - 22 - 0xFFFF) {
            if le32(d, i) == 0x0605_4B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZipArchive }
        let count = Int(le16(d, eocd + 10))
        var p = Int(le32(d, eocd + 16))
        var out: [Entry] = []
        for _ in 0..<count {
            guard p + 46 <= d.count, le32(d, p) == 0x0201_4B50 else { throw ZipError.corrupt("central directory") }
            let madeBy = le16(d, p + 4), method = le16(d, p + 10), crc = le32(d, p + 16)
            let csize = Int(le32(d, p + 20)), usize = Int(le32(d, p + 24))
            let nlen = Int(le16(d, p + 28)), xlen = Int(le16(d, p + 30)), clen = Int(le16(d, p + 32))
            let external = le32(d, p + 38), local = Int(le32(d, p + 42))
            guard p + 46 + nlen <= d.count else { throw ZipError.corrupt("name") }
            let name = String(decoding: d[(p + 46)..<(p + 46 + nlen)], as: UTF8.self)
            p += 46 + nlen + xlen + clen
            guard local + 30 <= d.count, le32(d, local) == 0x0403_4B50 else { throw ZipError.corrupt("local header of \(name)") }
            let start = local + 30 + Int(le16(d, local + 26)) + Int(le16(d, local + 28))
            guard start + csize <= d.count else { throw ZipError.corrupt("data of \(name)") }
            let raw = Data(d[start..<(start + csize)])
            let data: Data
            switch method {
            case 0: data = raw
            case 8:
                guard let inflated = Zlib.inflateRaw(raw, expectedSize: usize) else { throw Zlib.isAvailable ? ZipError.corrupt("deflate data of \(name)") : ZipError.noZlib }
                data = inflated
            default: throw ZipError.unsupportedMethod(method)
            }
            guard data.count == usize, CRC32.checksum(data) == crc else { throw ZipError.corrupt("checksum of \(name)") }
            var mode = madeBy >> 8 == 3 ? external >> 16 : 0
            if mode == 0 { mode = name.hasSuffix("/") ? 0o040755 : 0o100644 }
            out.append(Entry(path: name, mode: mode, data: data))
        }
        return out
    }

    /// Extracts an archive into a folder (modes and symbolic links kept).
    public static func extract(_ url: URL, to dir: URL) throws {
        let fm = FileManager.default
        for e in try read(url) {
            guard e.path.staysBelowItsFolder else { throw ZipError.corrupt("unsafe path \(e.path)") }
            let dest = dir.appendingPathComponent(e.path)
            if e.isDirectory {
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if e.isSymbolicLink {
                try fm.createSymbolicLink(atPath: dest.path, withDestinationPath: String(decoding: e.data, as: UTF8.self))
            } else {
                try e.data.write(to: dest)
                try fm.setAttributes([.posixPermissions: NSNumber(value: e.mode & 0o7777)], ofItemAtPath: dest.path)
            }
        }
    }

    static func le16(_ d: [UInt8], _ o: Int) -> UInt16 { UInt16(d[o]) | UInt16(d[o + 1]) << 8 }
    static func le32(_ d: [UInt8], _ o: Int) -> UInt32 { UInt32(d[o]) | UInt32(d[o + 1]) << 8 | UInt32(d[o + 2]) << 16 | UInt32(d[o + 3]) << 24 }
}

extension Data {
    mutating func le16(_ v: UInt16) { append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8)]) }
    mutating func le32(_ v: UInt32) { append(contentsOf: (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }) }
}

/// CRC-32 (ISO 3309, the polynomial ZIP uses).
public enum CRC32 {
    static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { buf in
            for b in buf { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }
}

/// Raw deflate (RFC 1951) through the system's zlib, loaded with dlopen.
enum Zlib {
    /// zlib's `z_stream` (zlib.h), 64-bit layout.
    struct Stream {
        var nextIn: UnsafeMutablePointer<UInt8>?
        var availIn: UInt32 = 0
        var totalIn: UInt = 0
        var nextOut: UnsafeMutablePointer<UInt8>?
        var availOut: UInt32 = 0
        var totalOut: UInt = 0
        var msg: UnsafePointer<CChar>?
        var state: OpaquePointer?
        var zalloc: OpaquePointer?
        var zfree: OpaquePointer?
        var opaque: UnsafeMutableRawPointer?
        var dataType: Int32 = 0
        var adler: UInt = 0
        var reserved: UInt = 0
    }

    typealias Init2 = @convention(c) (UnsafeMutableRawPointer, Int32, Int32, Int32, Int32, Int32, UnsafePointer<CChar>, Int32) -> Int32
    typealias InflateInit2 = @convention(c) (UnsafeMutableRawPointer, Int32, UnsafePointer<CChar>, Int32) -> Int32
    typealias Step = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    typealias End = @convention(c) (UnsafeMutableRawPointer) -> Int32
    typealias Bound = @convention(c) (UnsafeMutableRawPointer, UInt) -> UInt

    struct Functions: @unchecked Sendable {
        let deflateInit2: Init2, deflate: Step, deflateEnd: End, deflateBound: Bound
        let inflateInit2: InflateInit2, inflate: Step, inflateEnd: End
    }

    #if os(Windows)
    // shortcut: no zlib on Windows, so archives are stored and compressed ones cannot be read; link one when Windows exports apps itself.
    static let functions: Functions? = nil
    #else
    static let functions: Functions? = {
        let names = ["libz.so.1", "libz.so", "/usr/lib/libz.1.dylib", "libz.1.dylib", "libz.dylib"]
        guard let h = names.lazy.compactMap({ dlopen($0, RTLD_NOW | RTLD_LOCAL) }).first else { return nil }
        func sym<T>(_ n: String, _: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: T.self) } }
        guard let di = sym("deflateInit2_", Init2.self), let d = sym("deflate", Step.self), let de = sym("deflateEnd", End.self),
              let db = sym("deflateBound", Bound.self), let ii = sym("inflateInit2_", InflateInit2.self), let i = sym("inflate", Step.self),
              let ie = sym("inflateEnd", End.self) else { return nil }
        return Functions(deflateInit2: di, deflate: d, deflateEnd: de, deflateBound: db, inflateInit2: ii, inflate: i, inflateEnd: ie)
    }()
    #endif

    static var isAvailable: Bool { functions != nil }
    /// zlib checks only that the major version agrees.
    static let version = "1.2.11"
    static let finish: Int32 = 4, streamEnd: Int32 = 1

    /// A stream at a fixed address (zlib keeps a pointer back to it).
    static func withStream<R>(_ body: (UnsafeMutablePointer<Stream>, UnsafeMutableRawPointer) -> R) -> R {
        let p = UnsafeMutablePointer<Stream>.allocate(capacity: 1)
        p.initialize(to: Stream())
        defer { p.deinitialize(count: 1); p.deallocate() }
        return body(p, UnsafeMutableRawPointer(p))
    }

    static func deflateRaw(_ input: Data, level: Int32) -> Data? {
        guard let f = functions, input.count < Int(UInt32.max) else { return nil }
        return withStream { s, raw in
            guard f.deflateInit2(raw, level, 8, -15, 8, 0, version, Int32(MemoryLayout<Stream>.size)) == 0 else { return nil }
            defer { _ = f.deflateEnd(raw) }
            var output = [UInt8](repeating: 0, count: Int(f.deflateBound(raw, UInt(input.count))) + 64)
            var src = [UInt8](input)
            let rc = src.withUnsafeMutableBufferPointer { inp in
                output.withUnsafeMutableBufferPointer { out in
                    s.pointee.nextIn = inp.baseAddress
                    s.pointee.availIn = UInt32(inp.count)
                    s.pointee.nextOut = out.baseAddress
                    s.pointee.availOut = UInt32(out.count)
                    return f.deflate(raw, finish)
                }
            }
            guard rc == streamEnd else { return nil }
            return Data(output[0..<Int(s.pointee.totalOut)])
        }
    }

    static func inflateRaw(_ input: Data, expectedSize: Int) -> Data? {
        guard let f = functions else { return nil }
        return withStream { s, raw in
            guard f.inflateInit2(raw, -15, version, Int32(MemoryLayout<Stream>.size)) == 0 else { return nil }
            defer { _ = f.inflateEnd(raw) }
            var output = [UInt8](repeating: 0, count: max(expectedSize, 1))
            var src = [UInt8](input)
            let rc = src.withUnsafeMutableBufferPointer { inp in
                output.withUnsafeMutableBufferPointer { out in
                    s.pointee.nextIn = inp.baseAddress
                    s.pointee.availIn = UInt32(inp.count)
                    s.pointee.nextOut = out.baseAddress
                    s.pointee.availOut = UInt32(out.count)
                    return f.inflate(raw, finish)
                }
            }
            guard rc == streamEnd else { return nil }
            return Data(output[0..<Int(s.pointee.totalOut)])
        }
    }
}
