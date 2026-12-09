// A picture that is sent squeezed (see `FMP4.pixelShape`), put right for Apple's players and for snapshots.

import Foundation

public extension FMP4 {
    /// The size a picture of `width` by `height` pixels is meant to be shown at: the same, unless it is sent squeezed.
    static func shownSize(width w: Int, height h: Int) -> (width: Int, height: Int) {
        guard let px = pixelShape(width: w, height: h) else { return (w, h) }
        return px.wide >= px.high ? ((w * px.wide + px.high / 2) / px.high, h) : (w, (h * px.high + px.wide / 2) / px.wide)
    }
}

#if canImport(CoreMedia)
import CoreMedia
import CoreGraphics

public extension FMP4 {
    /// The same picture format, marked with the shape its pixels are meant to be shown at, so the video layer shows a
    /// recorder's half-width picture at its true shape. A camera that states a pixel shape of its own is believed.
    static func shaped(_ fmt: CMVideoFormatDescription) -> CMVideoFormatDescription {
        let d = CMVideoFormatDescriptionGetDimensions(fmt)
        guard let px = pixelShape(width: Int(d.width), height: Int(d.height)) else { return fmt }
        var ext = (CMFormatDescriptionGetExtensions(fmt) as? [CFString: Any]) ?? [:]
        if let own = ext[kCMFormatDescriptionExtension_PixelAspectRatio] as? [CFString: Any],
           let a = (own[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] as? NSNumber)?.intValue,
           let b = (own[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing] as? NSNumber)?.intValue, a != b { return fmt }
        ext[kCMFormatDescriptionExtension_PixelAspectRatio] = [kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: px.wide,
                                                               kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: px.high] as [CFString: Any]
        var out: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: CMFormatDescriptionGetMediaSubType(fmt), width: d.width, height: d.height,
                                       extensions: ext as CFDictionary, formatDescriptionOut: &out)
        return out ?? fmt
    }

    /// A decoded picture drawn at the size it is meant to be shown at; the same picture when it was not sent squeezed.
    static func unsqueezed(_ img: CGImage) -> CGImage {
        let s = shownSize(width: img.width, height: img.height)
        guard s.width != img.width || s.height != img.height,
              let ctx = CGContext(data: nil, width: s.width, height: s.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: s.width, height: s.height))
        return ctx.makeImage() ?? img
    }
}
#endif
