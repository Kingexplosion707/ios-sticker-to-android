import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// What gets sent to the Android phone for one sticker.
struct PreparedSticker {
    /// Exactly what iOS handed us (an Apple .heics live sticker stays byte-for-byte intact).
    let original: Data
    /// File extension of the original: "heics", "heic", "png", "gif", …
    let originalType: String
    /// Display copy made here with ImageIO (Android can't decode Apple's transparency track):
    /// an animated GIF for live stickers, a PNG for stills. Nil when the original is already PNG/GIF.
    let rendition: Data?
    let preview: UIImage?
    let isAnimated: Bool

    /// Apple originals are sent along with the rendition so Android can forward the real file to iPhones.
    var sendsOriginalSeparately: Bool { rendition != nil && (originalType == "heics" || originalType == "heic") }

    var label: String { (isAnimated ? "LIVE · " : "") + originalType.uppercased() }
}

enum StickerAnalyzer {
    private static let maxSide = 360
    private static let maxFrames = 120

    static func prepare(_ data: Data) -> PreparedSticker {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0
        else {
            return PreparedSticker(original: data, originalType: "bin", rendition: nil, preview: UIImage(data: data), isAnimated: false)
        }
        let uti = (CGImageSourceGetType(source) as String?) ?? ""
        let ext = uti == "public.heics" ? "heics" : (UTType(uti)?.preferredFilenameExtension ?? "img")
        let count = CGImageSourceGetCount(source)

        // Only these formats use multiple images for animation. A multi-image .heic is just several sizes.
        let sequenceTypes: Set<String> = ["public.heics", UTType.gif.identifier, UTType.png.identifier, UTType.webP.identifier]
        if count > 1 && sequenceTypes.contains(uti), let (gif, preview) = makeGIF(source, count: count) {
            let keepOriginalGIF = uti == UTType.gif.identifier
            return PreparedSticker(original: data, originalType: ext,
                                   rendition: keepOriginalGIF ? nil : gif,
                                   preview: preview, isAnimated: true)
        }

        // Still: render a PNG (keeps transparency) from the largest image in the file.
        if uti == UTType.png.identifier {
            return PreparedSticker(original: data, originalType: ext, rendition: nil, preview: UIImage(data: data), isAnimated: false)
        }
        if let cg = largestImage(source), let png = pngData(cg) {
            return PreparedSticker(original: data, originalType: ext, rendition: png, preview: UIImage(cgImage: cg), isAnimated: false)
        }
        return PreparedSticker(original: data, originalType: ext, rendition: nil, preview: UIImage(data: data), isAnimated: false)
    }

    // MARK: - Animated

    private static func makeGIF(_ source: CGImageSource, count: Int) -> (Data, UIImage)? {
        let step = max(1, Int((Double(count) / Double(maxFrames)).rounded(.up)))
        let frameCount = (count + step - 1) / step
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.gif.identifier as CFString, frameCount, nil) else {
            return nil
        }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        var frames: [UIImage] = []
        var total = 0.0
        var index = 0
        while index < count {
            if let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) {
                var delay = 0.0
                for k in index..<min(index + step, count) { delay += frameDelay(source, k) }
                delay = max(delay, 0.02)
                CGImageDestinationAddImage(destination, image, [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: delay,
                        kCGImagePropertyGIFUnclampedDelayTime: delay,
                    ],
                ] as CFDictionary)
                frames.append(UIImage(cgImage: image))
                total += delay
            }
            index += step
        }
        guard frames.count > 1, CGImageDestinationFinalize(destination) else { return nil }
        let preview = UIImage.animatedImage(with: frames, duration: total) ?? frames[0]
        return (out as Data, preview)
    }

    private static func frameDelay(_ source: CGImageSource, _ index: Int) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else { return 0.1 }
        let lookups: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
        ]
        for (dictionaryKey, unclamped, clamped) in lookups {
            if let dict = props[dictionaryKey] as? [CFString: Any] {
                let value = (dict[unclamped] as? NSNumber)?.doubleValue ?? (dict[clamped] as? NSNumber)?.doubleValue ?? 0
                if value > 0 { return value }
            }
        }
        return 0.1
    }

    // MARK: - Still

    private static func largestImage(_ source: CGImageSource) -> CGImage? {
        var best = 0
        var bestWidth = 0
        for i in 0..<CGImageSourceGetCount(source) {
            let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
            let width = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            if width > bestWidth { bestWidth = width; best = i }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 618,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, best, options as CFDictionary)
    }

    private static func pngData(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    /// Human-readable summary of what iOS handed over, for telling live and still stickers apart.
    static func describe(_ data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return "\(data.count / 1024) KB, not an image"
        }
        let uti = (CGImageSourceGetType(source) as String?) ?? "?"
        let count = CGImageSourceGetCount(source)
        var sizes: [String] = []
        for i in 0..<min(count, 8) {
            let p = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
            let w = (p?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let h = (p?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            sizes.append("\(w)x\(h)")
        }
        let file = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any]) ?? [:]
        let first = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        func keys(_ d: [CFString: Any]) -> String { d.keys.map { $0 as String }.sorted().joined(separator: ", ") }
        var nested = ""
        for key in [kCGImagePropertyHEICSDictionary, kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary] {
            if let d = first[key] ?? file[key] { nested += "\n\(key): \(d)" }
        }
        let text = "\(data.count / 1024) KB · \(uti) · \(count) image(s): \(sizes.joined(separator: " "))"
            + "\nfile: \(keys(file))\nimage 1: \(keys(first))" + nested
        return String(text.prefix(900))
    }
}
