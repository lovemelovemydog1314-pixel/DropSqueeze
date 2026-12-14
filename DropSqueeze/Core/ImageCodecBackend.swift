import Foundation
#if canImport(ImageCodecKit)
import ImageCodecKit
#endif

enum ImageCodecBackendKind: Sendable {
    case automatic
    case native
    case pureSwift
}

struct GIFFrameInput: Sendable {
    let rgba: [UInt8]
    let delayCentiseconds: UInt16
}

protocol ImageCodecBackend: Sendable {
    var backendName: String { get }
    var supportsWebPEncoding: Bool { get }
    var supportsMozJPEG: Bool { get }
    var supportsGIFEncoding: Bool { get }

    func quantizePNG(
        rgba: [UInt8],
        width: Int,
        height: Int,
        quality: Double,
        maxColors: Int,
        dpiX: Int?,
        dpiY: Int?,
        stripMetadata: Bool
    ) -> Data?

    func optimizeLosslessPNG(
        pngData: Data?,
        rgba: [UInt8]?,
        width: Int,
        height: Int,
        dpiX: Int?,
        dpiY: Int?,
        stripMetadata: Bool
    ) -> Data?

    func encodeJPEG(
        rgb: [UInt8],
        width: Int,
        height: Int,
        quality: Double,
        iccProfile: Data?
    ) -> Data?

    func encodeWebP(
        rgba: [UInt8],
        width: Int,
        height: Int,
        quality: Double,
        lossless: Bool
    ) -> Data?

    func encodeGIF(
        frames: [GIFFrameInput],
        width: Int,
        height: Int,
        maxColors: Int,
        quality: Int,
        dithering: Float,
        deduplicateStatic: Bool
    ) -> Data?
}

struct PureSwiftImageCodecBackend: ImageCodecBackend {
    let backendName = "PureSwift"
    let supportsWebPEncoding = false
    let supportsMozJPEG = false
    let supportsGIFEncoding = false

    func quantizePNG(
        rgba: [UInt8],
        width: Int,
        height: Int,
        quality: Double,
        maxColors: Int,
        dpiX: Int?,
        dpiY: Int?,
        stripMetadata: Bool
    ) -> Data? {
        PNGQuantizer.quantizeToIndexedPNG(
            rgba: rgba,
            width: width,
            height: height,
            quality: quality,
            maxColors: maxColors,
            dpiX: dpiX,
            dpiY: dpiY,
            stripMetadata: stripMetadata
        )
    }

    func optimizeLosslessPNG(
        pngData: Data?,
        rgba: [UInt8]?,
        width: Int,
        height: Int,
        dpiX: Int?,
        dpiY: Int?,
        stripMetadata: Bool
    ) -> Data? {
        guard let rgba, width > 0, height > 0 else { return pngData }
        let encoded = PNGStreamEncoder.encodeLosslessPNG(
            rgba: rgba,
            width: width,
            height: height,
            dpiX: stripMetadata ? nil : dpiX,
            dpiY: stripMetadata ? nil : dpiY,
            includeSRGB: !stripMetadata
        )
        if let encoded, let pngData {
            return encoded.count < pngData.count ? encoded : pngData
        }
        return encoded ?? pngData
    }

    func encodeJPEG(
        rgb: [UInt8],
        width: Int,
        height: Int,
        quality: Double,
        iccProfile: Data?
    ) -> Data? {
        nil
    }

    func encodeWebP(
        rgba: [UInt8],
        width: Int,
        height: Int,
        quality: Double,
        lossless: Bool
    ) -> Data? {
        nil
    }

    func encodeGIF(
        frames: [GIFFrameInput],
        width: Int,
        height: Int,
        maxColors: Int,
        quality: Int,
        dithering: Float,
        deduplicateStatic: Bool
    ) -> Data? {
        nil
    }
}

#if canImport(ImageCodecKit)
struct NativeImageCodecKitBackend: ImageCodecBackend {
    let backendName = "ImageCodecKit"
    let supportsWebPEncoding = true
    let supportsMozJPEG = true
    let supportsGIFEncoding = true

    static var isAvailable: Bool {
        ic_codec_version() > 0
    }

    func quantizePNG(
        rgba: [UInt8],
        width: Int,
        height: Int,
        quality: Double,
        maxColors: Int,
        dpiX: Int?,
        dpiY: Int?,
        stripMetadata: Bool
    ) -> Data? {
        guard width > 0, height > 0, rgba.count == width * height * 4 else { return nil }
        let maxQ = UInt8(min(100, max(20, Int((quality * 100.0).rounded()))))
        let minQ = UInt8(max(10, Int(maxQ) - 28))
        let colors = UInt16(min(256, max(2, maxColors)))
        var buffer = ICBuffer(data: nil, len: 0)

        let status = rgba.withUnsafeBufferPointer { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return ic_quantize_png(
                base,
                UInt32(width),
                UInt32(height),
                minQ,
                maxQ,
                colors,
                0.85,
                3,
                2,
                stripMetadata ? 1 : 0,
                UInt32(min(100_000, max(0, dpiX ?? 0))),
                UInt32(min(100_000, max(0, dpiY ?? 0))),
                &buffer
            )
        }
        defer { ic_buffer_free(buffer) }

        if status == 1 {
            // QualityTooLow -> caller falls back to lossless optimization.
            return nil
        }
        guard status == 0, let dataPtr = buffer.data, buffer.len > 0 else { return nil }
        return Data(bytes: dataPtr, count: buffer.len)
    }

    func optimizeLosslessPNG(
        pngData: Data?,
        rgba: [UInt8]?,
        width: Int,
        height: Int,
        dpiX: Int?,
        dpiY: Int?,
        stripMetadata: Bool
    ) -> Data? {
        var candidates = [Data]()

        if let pngData, !pngData.isEmpty {
            if let oxipngOriginal = optimizePNGBytes(pngData, stripMetadata: stripMetadata) {
                candidates.append(oxipngOriginal)
            } else {
                candidates.append(pngData)
            }
        }

        if let rgba, width > 0, height > 0,
           let swiftEncoded = PNGStreamEncoder.encodeLosslessPNG(
               rgba: rgba,
               width: width,
               height: height,
               dpiX: stripMetadata ? nil : dpiX,
               dpiY: stripMetadata ? nil : dpiY,
               includeSRGB: !stripMetadata
           ) {
            if let oxipngStream = optimizePNGBytes(swiftEncoded, stripMetadata: stripMetadata) {
                candidates.append(oxipngStream)
            } else {
                candidates.append(swiftEncoded)
            }
        }

        return candidates.min(by: { $0.count < $1.count })
    }

    func encodeJPEG(
        rgb: [UInt8],
        width: Int,
        height: Int,
        quality: Double,
        iccProfile: Data?
    ) -> Data? {
        guard width > 0, height > 0, rgb.count == width * height * 3 else { return nil }
        let q = Float(min(98.0, max(10.0, quality * 100.0)))
        var buffer = ICBuffer(data: nil, len: 0)

        let status = rgb.withUnsafeBufferPointer { rgbPtr -> Int32 in
            guard let rgbBase = rgbPtr.baseAddress else { return -1 }
            if let iccProfile, !iccProfile.isEmpty {
                return iccProfile.withUnsafeBytes { iccBytes in
                    let iccPtr = iccBytes.bindMemory(to: UInt8.self).baseAddress
                    return ic_encode_mozjpeg(
                        rgbBase,
                        UInt32(width),
                        UInt32(height),
                        q,
                        1,
                        iccPtr,
                        iccProfile.count,
                        &buffer
                    )
                }
            } else {
                return ic_encode_mozjpeg(
                    rgbBase,
                    UInt32(width),
                    UInt32(height),
                    q,
                    1,
                    nil,
                    0,
                    &buffer
                )
            }
        }
        defer { ic_buffer_free(buffer) }

        guard status == 0, let dataPtr = buffer.data, buffer.len > 0 else { return nil }
        return Data(bytes: dataPtr, count: buffer.len)
    }

    func encodeWebP(
        rgba: [UInt8],
        width: Int,
        height: Int,
        quality: Double,
        lossless: Bool
    ) -> Data? {
        guard width > 0, height > 0, rgba.count == width * height * 4 else { return nil }
        let q = Float(min(100.0, max(0.0, quality * 100.0)))
        var buffer = ICBuffer(data: nil, len: 0)

        let status = rgba.withUnsafeBufferPointer { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return ic_encode_webp(
                base,
                UInt32(width),
                UInt32(height),
                q,
                lossless ? 1 : 0,
                &buffer
            )
        }
        defer { ic_buffer_free(buffer) }

        guard status == 0, let dataPtr = buffer.data, buffer.len > 0 else { return nil }
        return Data(bytes: dataPtr, count: buffer.len)
    }

    func encodeGIF(
        frames: [GIFFrameInput],
        width: Int,
        height: Int,
        maxColors: Int,
        quality: Int,
        dithering: Float,
        deduplicateStatic: Bool
    ) -> Data? {
        guard !frames.isEmpty,
              width > 0, width <= Int(UInt16.max),
              height > 0, height <= Int(UInt16.max) else {
            return nil
        }
        let expectedBytes = width * height * 4
        let clampedColors = UInt16(min(255, max(2, maxColors)))
        let clampedQuality = UInt8(min(100, max(10, quality)))
        let clampedDithering = min(1.0, max(0.0, dithering))

        guard let encoder = ic_gif_encoder_new(
            UInt16(width),
            UInt16(height),
            clampedColors,
            clampedQuality,
            clampedDithering,
            4,
            deduplicateStatic ? 1 : 0
        ) else {
            return nil
        }
        defer { ic_gif_encoder_free(encoder) }

        for frame in frames {
            guard frame.rgba.count == expectedBytes else { return nil }
            let addStatus = frame.rgba.withUnsafeBufferPointer { ptr -> Int32 in
                guard let base = ptr.baseAddress else { return -1 }
                return ic_gif_encoder_add_frame(
                    encoder,
                    base,
                    frame.rgba.count,
                    max(2, frame.delayCentiseconds)
                )
            }
            guard addStatus == 0 else { return nil }
        }

        var buffer = ICBuffer(data: nil, len: 0)
        let finishStatus = ic_gif_encoder_finish(encoder, &buffer)
        defer { ic_buffer_free(buffer) }
        guard finishStatus == 0, let dataPtr = buffer.data, buffer.len > 0 else {
            return nil
        }
        return Data(bytes: dataPtr, count: buffer.len)
    }

    private func optimizePNGBytes(_ input: Data, stripMetadata: Bool) -> Data? {
        var buffer = ICBuffer(data: nil, len: 0)
        let status = input.withUnsafeBytes { bytes -> Int32 in
            guard let ptr = bytes.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return ic_optimize_png(ptr, input.count, 2, stripMetadata ? 1 : 0, &buffer)
        }
        defer { ic_buffer_free(buffer) }
        guard status == 0, let dataPtr = buffer.data, buffer.len > 0 else { return nil }
        return Data(bytes: dataPtr, count: buffer.len)
    }
}
#endif

enum ImageCodecBackends {
    static let pureSwift: ImageCodecBackend = PureSwiftImageCodecBackend()

    #if canImport(ImageCodecKit)
    static let native: ImageCodecBackend = NativeImageCodecKitBackend()
    #else
    static let native: ImageCodecBackend = pureSwift
    #endif

    static var active: ImageCodecBackend {
        #if canImport(ImageCodecKit)
        return native
        #else
        return pureSwift
        #endif
    }

    static func backend(for kind: ImageCodecBackendKind) -> ImageCodecBackend {
        switch kind {
        case .automatic: return active
        case .native: return native
        case .pureSwift: return pureSwift
        }
    }
}
