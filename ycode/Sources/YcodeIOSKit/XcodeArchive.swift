// Reads the .xip that Apple's site gives for Xcode: a XAR archive whose
// "Content" is a pbzx stream (XZ chunks) of a cpio archive in the old
// character format (POSIX.1-1997, cpio "odc"). Read as a stream: only one
// chunk is in memory. What the archive says is not trusted.

import Foundation
import YcodeAssetCatalog
import YcodeXcodebuild

public struct IOSKitError: LocalizedError, CustomStringConvertible, Equatable {
    public var description: String
    public var errorDescription: String? { description }
    public init(_ d: String) { description = d }
}

final class XcodeArchive {
    struct Entry: Equatable {
        var path: String
        var mode: Int
        var size: Int
        var isFolder: Bool { mode & 0o170000 == 0o040000 }
        var isFile: Bool { mode & 0o170000 == 0o100000 }
        var isLink: Bool { mode & 0o170000 == 0o120000 }
    }

    private let file: FileHandle
    private let source: PBZXSource
    private let position: Position
    private var left = 0
    /// Files with several names (hard links): only the first name has the content, the later ones have filler. Kept until the last name.
    private var linked: [ArraySlice<UInt8>: (body: [UInt8], names: Int)] = [:]
    private var linkedSize = 0
    /// The body of the entry `next` gave last, when it is one of those.
    private var known: [UInt8]?
    let length: Int

    private final class Position { var read = 0 }

    /// The part of the archive read so far, 0 to 1.
    var progress: Double { length == 0 ? 1 : Double(position.read) / Double(length) }

    init(_ url: URL) throws {
        let f = try FileHandle(forReadingFrom: url)
        file = f
        let (offset, length) = try Self.content(f)
        self.length = length
        try f.seek(toOffset: UInt64(offset))
        let p = Position()
        position = p
        source = PBZXSource { n in
            let k = min(n, length - p.read)
            guard k > 0, let d = try f.read(upToCount: k) else { return [] }
            p.read += d.count
            return [UInt8](d)
        }
    }

    deinit { try? file.close() }

    /// Where the XAR archive keeps the file named "Content".
    static func content(_ f: FileHandle) throws -> (offset: Int, length: Int) {
        let notXip = IOSKitError("This file is not an Xcode .xip. Download Xcode again from Apple's site.")
        guard let head = try f.read(upToCount: 28).map({ [UInt8]($0) }), head.count == 28, Array(head[0..<4]) == Array("xar!".utf8) else { throw notXip }
        func number(_ at: Int, _ n: Int) -> UInt64 { head[at..<at + n].reduce(0) { $0 << 8 | UInt64($1) } }
        let header = Int(number(4, 2)), packed = number(8, 8)
        guard header >= 28, packed > 0, packed < 64 << 20 else { throw notXip }
        try f.seek(toOffset: UInt64(header))
        guard let toc = try f.read(upToCount: Int(packed)), toc.count == Int(packed) else { throw notXip }
        let xml = String(decoding: try Zlib.decompress([UInt8](toc)), as: UTF8.self)
        for part in xml.components(separatedBy: "<file ").dropFirst() where part.contains("<name>Content</name>") {
            guard let data = part.firstMatch(of: /(?s)<data>(.*?)<\/data>/)?.1,
                  let offset = data.firstMatch(of: /<offset>(\d+)<\/offset>/).flatMap({ Int($0.1) }),
                  let length = data.firstMatch(of: /<length>(\d+)<\/length>/).flatMap({ Int($0.1) }) else { break }
            let (start, over) = offset.addingReportingOverflow(header + Int(packed))
            guard !over, length > 0 else { break }
            return (start, length)
        }
        throw notXip
    }

    private func exactly(_ n: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(n)
        while out.count < n {
            let more = try source.read(n - out.count)
            guard !more.isEmpty else { throw IOSKitError("The .xip ends too early. Download it again.") }
            out += more
        }
        return out
    }

    /// The next entry, after what is left of the last one; nil at the end.
    func next() throws -> Entry? {
        while left > 0 {
            let skipped = try source.read(min(left, 1 << 20)).count
            guard skipped > 0 else { throw IOSKitError("The .xip ends too early. Download it again.") }
            left -= skipped
        }
        let damaged = IOSKitError("The .xip is damaged. Download it again.")
        let h = try exactly(76)
        guard Array(h[0..<6]) == Array("070707".utf8) else { throw damaged }
        func octal(_ at: Int, _ n: Int) throws -> Int {
            guard let v = Int(String(decoding: h[at..<at + n], as: UTF8.self), radix: 8), v >= 0 else { throw damaged }
            return v
        }
        let mode = try octal(18, 6), nameSize = try octal(59, 6), size = try octal(65, 11)
        guard nameSize > 0, nameSize < 8192 else { throw damaged }
        let name = String(decoding: try exactly(nameSize).dropLast(), as: UTF8.self)
        if name == "TRAILER!!!" { return nil }
        left = size
        known = nil
        let entry = Entry(path: name, mode: mode, size: size), names = try octal(36, 6)
        if entry.isFile, names > 1 {
            let file = h[6..<18] // device and inode number
            if let first = linked[file] {
                guard first.body.count == size else { throw damaged }
                known = first.body
                linked[file] = first.names > 1 ? (first.body, first.names - 1) : nil
                if first.names == 1 { linkedSize -= size }
            } else {
                guard linkedSize + size < 1 << 29 else { throw damaged }
                let whole = try body()
                linked[file] = (whole, names - 1)
                linkedSize += size
                known = whole
            }
        }
        return entry
    }

    /// The bytes of the entry `next` gave last.
    func body() throws -> [UInt8] {
        if let known { return known }
        guard left < 1 << 29 else { throw IOSKitError("The .xip is damaged. Download it again.") }
        let b = try exactly(left)
        left = 0
        return b
    }
}
