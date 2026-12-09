import Foundation
import VideoToolbox
import CoreMedia
import ImageIO
import UniformTypeIdentifiers
import CamKit

/// Turns a camera's newest complete picture into a JPEG, for viewing in a web browser away from home.
/// One decoder is kept per camera and a picture is made at most about once a second, however many people are looking.
final class Snapshotter {
    static let shared = Snapshotter()
    private struct Entry { var session: VTDecompressionSession?; var format: CMVideoFormatDescription?; var paramsKey = 0; var jpeg = [Int: (Data, Double)]() }
    private var cams = [UUID: Entry]()
    private let lock = NSLock()

    /// `width` is the widest the picture may be (it is scaled down, never up).
    func jpeg(_ id: UUID, _ p: LivePlayer, width: Int) -> Data? {
        lock.lock(); defer { lock.unlock() }
        var e = cams[id] ?? Entry()
        let now = Date().timeIntervalSince1970
        if let c = e.jpeg[width], now - c.1 < 0.9 { return c.0 }
        guard let k = p.newestKeyframe() else { return e.jpeg[width]?.0 }
        var h = Hasher(); h.combine(k.codec.rawValue); h.combine(k.sets)
        let key = h.finalize()
        if e.session == nil || e.paramsKey != key {
            if let s = e.session { VTDecompressionSessionInvalidate(s) }
            e.session = nil
            guard let fmt = LivePlayer.describe(k.codec, k.sets) else { return nil }
            let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA]
            var s: VTDecompressionSession?
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: fmt, decoderSpecification: nil, imageBufferAttributes: attrs as CFDictionary,
                                               outputCallback: nil, decompressionSessionOut: &s) == noErr, let s else { return nil }
            e.session = s; e.format = fmt; e.paramsKey = key
        }
        guard let s = e.session, let fmt = e.format, let sb = LivePlayer.sample(k.nals, key: true, fmt) else { cams[id] = e; return nil }
        var image: CVPixelBuffer?
        VTDecompressionSessionDecodeFrame(s, sampleBuffer: sb, flags: [], infoFlagsOut: nil) { status, _, buf, _, _ in if status == noErr { image = buf } }
        VTDecompressionSessionWaitForAsynchronousFrames(s)
        guard let pb = image else { cams[id] = e; return e.jpeg[width]?.0 }
        var cg: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &cg)
        guard var img = cg.map({ FMP4.unsqueezed($0) }) else { cams[id] = e; return nil }
        if img.width > width {
            let w = width, hgt = max(1, img.height * width / img.width)
            if let ctx = CGContext(data: nil, width: w, height: hgt, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                ctx.interpolationQuality = .medium
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: hgt))
                if let scaled = ctx.makeImage() { img = scaled }
            }
        }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { cams[id] = e; return nil }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        CGImageDestinationFinalize(dst)
        e.jpeg[width] = (out as Data, now)
        cams[id] = e
        return out as Data
    }
}
