/// A device screen's picture for the canvas: RGBA rows (opaque), sampled
/// from the stream's BGRX picture and turned as the panel shows it.
public struct DeviceScreenPicture: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var rgba: [UInt8]

    public init(width: Int, height: Int, rgba: [UInt8]) {
        (self.width, self.height, self.rgba) = (width, height, rgba)
    }

    /// Samples a BGRX picture (`width` × `height`, `rowBytes` a row) into
    /// `outWidth` × `outHeight` RGBA, turned `rotation` degrees clockwise,
    /// each output pixel the mean of a 2 × 2 block where the source is at
    /// least twice as large (else the nearest pixel).
    public static func sample(bgrx base: UnsafeRawPointer, rowBytes: Int, width: Int, height: Int, rotation: Int,
                              width outW: Int, height outH: Int) -> DeviceScreenPicture {
        let r = ((rotation % 360) + 360) % 360
        let turned = r == 90 || r == 270
        // The source size as shown.
        let shownW = turned ? height : width, shownH = turned ? width : height
        var out = [UInt8](repeating: 255, count: outW * outH * 4)
        let src = base.assumingMemoryBound(to: UInt8.self)
        let sx = Double(shownW) / Double(outW), sy = Double(shownH) / Double(outH)
        let box = sx >= 2 && sy >= 2
        // Shown (u, v) → source (x, y).
        @inline(__always) func source(_ u: Int, _ v: Int) -> (Int, Int) {
            switch r {
            case 90: (v, height - 1 - u)
            case 180: (width - 1 - u, height - 1 - v)
            case 270: (width - 1 - v, u)
            default: (u, v)
            }
        }
        out.withUnsafeMutableBufferPointer { o in
            var i = 0
            for oy in 0..<outH {
                let v0 = min(shownH - 1, Int((Double(oy) + 0.5) * sy - (box ? 0.5 : 0)))
                let v1 = min(shownH - 1, v0 + 1)
                for ox in 0..<outW {
                    let u0 = min(shownW - 1, Int((Double(ox) + 0.5) * sx - (box ? 0.5 : 0)))
                    if box {
                        let u1 = min(shownW - 1, u0 + 1)
                        var b = 0, g = 0, rr = 0
                        for (u, v) in [(u0, v0), (u1, v0), (u0, v1), (u1, v1)] {
                            let (x, y) = source(u, v)
                            let p = y * rowBytes + x * 4
                            b += Int(src[p]); g += Int(src[p + 1]); rr += Int(src[p + 2])
                        }
                        o[i] = UInt8(rr >> 2); o[i + 1] = UInt8(g >> 2); o[i + 2] = UInt8(b >> 2)
                    } else {
                        let (x, y) = source(u0, v0)
                        let p = y * rowBytes + x * 4
                        o[i] = src[p + 2]; o[i + 1] = src[p + 1]; o[i + 2] = src[p]
                    }
                    i += 4
                }
            }
        }
        return DeviceScreenPicture(width: outW, height: outH, rgba: out)
    }
}
