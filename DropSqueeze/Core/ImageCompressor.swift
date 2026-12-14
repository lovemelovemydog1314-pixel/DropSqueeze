import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct CompressedImage {
    let data: Data
    let typeIdentifier: String
    let fileExtension: String
    let originalByteCount: Int
    var savedByteCount: Int { max(0, originalByteCount - data.count) }
}

enum ImageCompressionError: LocalizedError {
    case unsupportedFormat
    case unreadableImage
    case animatedImage
    case animatedConversionUnsupported
    case encodingFailed
    case webPUnavailable
    case invalidTargetSize
    case targetSizeUnreachable

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return BackgroundLocalization.tr("暂不支持这种图片格式")
        case .unreadableImage: return BackgroundLocalization.tr("无法读取图片")
        case .animatedImage: return BackgroundLocalization.tr("暂不支持这种动图格式；为避免丢帧已跳过")
        case .animatedConversionUnsupported: return BackgroundLocalization.tr("暂不支持动图格式转换；为避免丢帧已跳过")
        case .encodingFailed: return BackgroundLocalization.tr("图片编码失败")
        case .webPUnavailable: return BackgroundLocalization.tr("此 macOS 版本暂不支持 WebP 编码")
        case .invalidTargetSize: return BackgroundLocalization.tr("图片体积上限需要设置为 0.1–5000 MB")
        case .targetSizeUnreachable: return BackgroundLocalization.tr("图片无法达到目标体积；已保留原件，请提高上限或选择更适合分享的格式与尺寸")
        }
    }
}

enum ImageCompressor {
    private static let supportedTypes: Set<String> = [
        UTType.png.identifier,
        UTType.jpeg.identifier,
        UTType.heic.identifier,
        UTType.tiff.identifier,
        UTType.webP.identifier,
        UTType.gif.identifier
    ]

    static var webPEncodingAvailable: Bool {
        encodingAvailable(for: UTType.webP.identifier)
    }

    static func encodingAvailable(for typeIdentifier: String) -> Bool {
        encodingAvailable(for: typeIdentifier, backend: ImageCodecBackends.active)
    }

    static func encodingAvailable(for typeIdentifier: String, backend: ImageCodecBackend) -> Bool {
        if typeIdentifier == UTType.webP.identifier && backend.supportsWebPEncoding {
            return true
        }
        return (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains(typeIdentifier) == true
    }

    static func compress(
        data: Data,
        typeIdentifier: String,
        options: ImageCompressionOptions = .standard,
        backend: ImageCodecBackend = ImageCodecBackends.active
    ) throws -> CompressedImage? {
        guard supportedTypes.contains(typeIdentifier) else { throw ImageCompressionError.unsupportedFormat }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ImageCompressionError.unreadableImage
        }
        let detectedType = (CGImageSourceGetType(source) as String?) ?? typeIdentifier
        guard supportedTypes.contains(detectedType) else { throw ImageCompressionError.unsupportedFormat }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0 else { throw ImageCompressionError.unreadableImage }
        if frameCount > 1 {
            guard detectedType == UTType.gif.identifier else { throw ImageCompressionError.animatedImage }
            let requestedType = options.outputTypeIdentifier ?? (options.outputWebP ? UTType.webP.identifier : detectedType)
            guard requestedType == detectedType else { throw ImageCompressionError.animatedConversionUnsupported }
        }
        if let maximumOutputSizeMB = options.maximumOutputSizeMB {
            guard let maximumBytes = ImageOutputSizeLimit.bytes(for: maximumOutputSizeMB) else {
                throw ImageCompressionError.invalidTargetSize
            }
            return try compressToMaximumSize(
                data: data,
                typeIdentifier: detectedType,
                source: source,
                options: options,
                maximumBytes: maximumBytes,
                backend: backend
            )
        }
        if frameCount > 1 {
            guard detectedType == UTType.gif.identifier else { throw ImageCompressionError.animatedImage }
            return try compressAnimatedGIF(source: source, originalData: data, options: options)
        }

        let sourceProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]

        if options.autoSelectSmallestFormat && options.outputTypeIdentifier == nil && !options.outputWebP {
            return try compressAutoSmallest(
                data: data,
                detectedType: detectedType,
                source: source,
                sourceProperties: sourceProperties,
                options: options,
                backend: backend
            )
        }

        guard !options.outputWebP || encodingAvailable(for: UTType.webP.identifier, backend: backend) else {
            throw ImageCompressionError.webPUnavailable
        }

        let requestedTargetType = options.outputTypeIdentifier
            ?? (options.outputWebP ? UTType.webP.identifier : detectedType)
        // JPEG has no alpha channel. Preserve transparency by writing PNG instead of silently flattening it.
        let targetType = requestedTargetType == UTType.jpeg.identifier
            && containsTransparentPixels(source: source, properties: sourceProperties)
            ? UTType.png.identifier
            : requestedTargetType

        return try compressSingleFormat(
            data: data,
            detectedType: detectedType,
            source: source,
            sourceProperties: sourceProperties,
            targetType: targetType,
            options: options,
            backend: backend
        )
    }

    private static func compressAutoSmallest(
        data: Data,
        detectedType: String,
        source: CGImageSource,
        sourceProperties: [CFString: Any],
        options: ImageCompressionOptions,
        backend: ImageCodecBackend
    ) throws -> CompressedImage? {
        let hasAlpha = containsTransparentPixels(source: source, properties: sourceProperties)
        var candidateTypes: [String] = [detectedType]
        if !hasAlpha && !candidateTypes.contains(UTType.jpeg.identifier) {
            candidateTypes.append(UTType.jpeg.identifier)
        }
        if options.allowWebPInAutoSmallest,
           encodingAvailable(for: UTType.webP.identifier, backend: backend),
           !candidateTypes.contains(UTType.webP.identifier) {
            candidateTypes.append(UTType.webP.identifier)
        }

        let singleOptions = options.adjusting(autoSelectSmallestFormat: false)
        var best: CompressedImage?
        for targetType in candidateTypes {
            let candidate = try? compressSingleFormat(
                data: data,
                detectedType: detectedType,
                source: source,
                sourceProperties: sourceProperties,
                targetType: targetType,
                options: singleOptions,
                backend: backend,
                requireStrictlySmaller: true
            )
            if let candidate {
                if let currentBest = best {
                    if candidate.data.count < currentBest.data.count {
                        best = candidate
                    }
                } else {
                    best = candidate
                }
            }
        }
        return best
    }

    private static func compressSingleFormat(
        data: Data,
        detectedType: String,
        source: CGImageSource,
        sourceProperties: [CFString: Any],
        targetType: String,
        options: ImageCompressionOptions,
        backend: ImageCodecBackend,
        requireStrictlySmaller: Bool = false
    ) throws -> CompressedImage? {
        guard encodingAvailable(for: targetType, backend: backend) else {
            throw targetType == UTType.webP.identifier
                ? ImageCompressionError.webPUnavailable
                : ImageCompressionError.encodingFailed
        }

        let didRequestFormatConversion = !requireStrictlySmaller && (targetType != detectedType)
        let resizeOutcome = try thumbnail(source: source, index: 0, properties: sourceProperties, options: options)
        let resizedImage = resizeOutcome?.image
        let didResizeRetinaTo1x = resizeOutcome?.didResizeRetinaTo1x ?? false

        let dpiPair = effectiveDPI(from: sourceProperties, didResizeRetinaTo1x: didResizeRetinaTo1x)
        let clampedQuality = min(0.96, max(0.4, options.jpegQuality))

        let resultData: Data?
        switch targetType {
        case UTType.png.identifier:
            resultData = try compressPNGData(
                originalData: data,
                detectedType: detectedType,
                source: source,
                sourceProperties: sourceProperties,
                resizedImage: resizedImage,
                dpiX: dpiPair.x,
                dpiY: dpiPair.y,
                options: options,
                backend: backend
            )
        case UTType.jpeg.identifier where backend.supportsMozJPEG:
            resultData = try compressMozJPEGWithFallback(
                source: source,
                sourceProperties: sourceProperties,
                resizedImage: resizedImage,
                didResizeRetinaTo1x: didResizeRetinaTo1x,
                quality: clampedQuality,
                stripMetadata: options.stripMetadata,
                backend: backend
            )
        case UTType.webP.identifier where backend.supportsWebPEncoding:
            resultData = try compressWebPData(
                source: source,
                sourceProperties: sourceProperties,
                resizedImage: resizedImage,
                didResizeRetinaTo1x: didResizeRetinaTo1x,
                quality: clampedQuality,
                stripMetadata: options.stripMetadata,
                backend: backend
            )
        default:
            resultData = try encodeWithImageIO(
                source: source,
                sourceProperties: sourceProperties,
                targetType: targetType,
                resizedImage: resizedImage,
                didResizeRetinaTo1x: didResizeRetinaTo1x,
                quality: clampedQuality,
                stripMetadata: options.stripMetadata
            )
        }

        guard let result = resultData else {
            throw ImageCompressionError.encodingFailed
        }
        guard result.count < data.count || didRequestFormatConversion else { return nil }
        guard let outputType = UTType(targetType), let fileExtension = outputType.preferredFilenameExtension else {
            throw ImageCompressionError.encodingFailed
        }
        return CompressedImage(
            data: result,
            typeIdentifier: targetType,
            fileExtension: fileExtension,
            originalByteCount: data.count
        )
    }

    // MARK: - PNG Pipeline (Smart Lossy + Lossless)

    private static func compressPNGData(
        originalData: Data,
        detectedType: String,
        source: CGImageSource,
        sourceProperties: [CFString: Any],
        resizedImage: CGImage?,
        dpiX: Int?,
        dpiY: Int?,
        options: ImageCompressionOptions,
        backend: ImageCodecBackend
    ) throws -> Data? {
        let cgImage = try orientedCGImage(source: source, properties: sourceProperties, resizedImage: resizedImage)
        let decoded = PNGQuantizer.decodeUnpremultipliedRGBA8(cgImage: cgImage)
        let sourcePNGIfUnchanged = (resizedImage == nil && detectedType == UTType.png.identifier) ? originalData : nil

        var candidates = [Data]()

        if let lossless = backend.optimizeLosslessPNG(
            pngData: sourcePNGIfUnchanged,
            rgba: decoded?.rgba,
            width: decoded?.width ?? cgImage.width,
            height: decoded?.height ?? cgImage.height,
            dpiX: dpiX,
            dpiY: dpiY,
            stripMetadata: options.stripMetadata
        ) {
            candidates.append(lossless)
        }

        if candidates.isEmpty,
           let imageIOFallback = try? encodeWithImageIO(
               source: source,
               sourceProperties: sourceProperties,
               targetType: UTType.png.identifier,
               resizedImage: resizedImage,
               didResizeRetinaTo1x: options.resizeRetinaTo1x && dpiX == 72,
               quality: options.jpegQuality,
               stripMetadata: options.stripMetadata
           ) {
            if let reoptimized = backend.optimizeLosslessPNG(
                pngData: imageIOFallback,
                rgba: decoded?.rgba,
                width: decoded?.width ?? cgImage.width,
                height: decoded?.height ?? cgImage.height,
                dpiX: dpiX,
                dpiY: dpiY,
                stripMetadata: options.stripMetadata
            ) {
                candidates.append(reoptimized)
            } else {
                candidates.append(imageIOFallback)
            }
        }

        if options.pngOptimizationMode == .smartLossy, let decoded {
            let maxColors = maxColorsForQuality(options.jpegQuality)
            if let quantized = backend.quantizePNG(
                rgba: decoded.rgba,
                width: decoded.width,
                height: decoded.height,
                quality: options.jpegQuality,
                maxColors: maxColors,
                dpiX: dpiX,
                dpiY: dpiY,
                stripMetadata: options.stripMetadata
            ) {
                candidates.append(quantized)
            }
        }

        return candidates.min(by: { $0.count < $1.count })
    }

    private static func maxColorsForQuality(_ quality: Double) -> Int {
        switch quality {
        case 0.82...: return 256
        case 0.70..<0.82: return 192
        case 0.58..<0.70: return 128
        case 0.48..<0.58: return 96
        default: return 64
        }
    }

    // MARK: - MozJPEG Pipeline

    private static func compressMozJPEGWithFallback(
        source: CGImageSource,
        sourceProperties: [CFString: Any],
        resizedImage: CGImage?,
        didResizeRetinaTo1x: Bool,
        quality: Double,
        stripMetadata: Bool,
        backend: ImageCodecBackend
    ) throws -> Data? {
        var candidates = [Data]()

        if let cgImage = try? orientedCGImage(source: source, properties: sourceProperties, resizedImage: resizedImage),
           let decoded = decodeRGB8OverWhite(cgImage: cgImage, stripMetadata: stripMetadata) {
            if var mozData = backend.encodeJPEG(
                rgb: decoded.rgb,
                width: cgImage.width,
                height: cgImage.height,
                quality: quality,
                iccProfile: decoded.iccProfile
            ) {
                if !stripMetadata,
                   let withMetadata = attachMetadata(from: source, toJPEGData: mozData) {
                    mozData = withMetadata
                }
                candidates.append(mozData)
            }
        }

        if let imageIOData = try? encodeWithImageIO(
            source: source,
            sourceProperties: sourceProperties,
            targetType: UTType.jpeg.identifier,
            resizedImage: resizedImage,
            didResizeRetinaTo1x: didResizeRetinaTo1x,
            quality: quality,
            stripMetadata: stripMetadata
        ) {
            candidates.append(imageIOData)
        }

        return candidates.min(by: { $0.count < $1.count })
    }

    private static func attachMetadata(from originalSource: CGImageSource, toJPEGData jpegData: Data) -> Data? {
        guard let metadata = CGImageSourceCopyMetadataAtIndex(originalSource, 0, nil),
              let jpegSource = CGImageSourceCreateWithData(jpegData as CFData, nil) else {
            return nil
        }
        let mutableMetadata = CGImageMetadataCreateMutableCopy(metadata)
        if let mutableMetadata {
            CGImageMetadataSetValueWithPath(mutableMetadata, nil, "tiff:Orientation" as CFString, "1" as CFString)
        }
        let finalMetadata: CGImageMetadata = mutableMetadata ?? metadata

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let copyOptions: [CFString: Any] = [
            kCGImageDestinationMetadata: finalMetadata,
            kCGImageDestinationMergeMetadata: true
        ]
        var error: Unmanaged<CFError>?
        let ok = CGImageDestinationCopyImageSource(destination, jpegSource, copyOptions as CFDictionary, &error)
        error?.release()
        guard ok else { return nil }
        return Data(referencing: output)
    }

    private static func decodeRGB8OverWhite(cgImage: CGImage, stripMetadata: Bool) -> (rgb: [UInt8], iccProfile: Data?)? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0, width <= PNGQuantizer.maxInspectablePixels / height else { return nil }

        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 255, count: bytesPerRow * height)
        let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        )

        var chosenSpace: CGColorSpace = srgbSpace
        let drew = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress else { return false }
            let context: CGContext?
            if let sourceSpace = cgImage.colorSpace,
               sourceSpace.model == .rgb,
               sourceSpace.numberOfComponents == 3,
               !sourceSpace.isWideGamutRGB || sourceSpace.name == CGColorSpace.displayP3,
               let sourceCtx = CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: sourceSpace,
                bitmapInfo: bitmapInfo.rawValue
               ) {
                chosenSpace = sourceSpace
                context = sourceCtx
            } else {
                chosenSpace = srgbSpace
                context = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: srgbSpace,
                    bitmapInfo: bitmapInfo.rawValue
                )
            }
            guard let context else { return false }
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }

        let pixelCount = width * height
        var rgb = [UInt8](repeating: 0, count: pixelCount * 3)
        rgba.withUnsafeBufferPointer { src in
            rgb.withUnsafeMutableBufferPointer { dst in
                for i in 0..<pixelCount {
                    let s = i * 4
                    let d = i * 3
                    dst[d] = src[s]
                    dst[d + 1] = src[s + 1]
                    dst[d + 2] = src[s + 2]
                }
            }
        }
        let iccProfile: Data?
        if stripMetadata, chosenSpace.name == CGColorSpace.sRGB {
            iccProfile = nil
        } else {
            iccProfile = chosenSpace.copyICCData() as Data?
        }
        return (rgb, iccProfile)
    }

    // MARK: - WebP Pipeline

    private static func compressWebPData(
        source: CGImageSource,
        sourceProperties: [CFString: Any],
        resizedImage: CGImage?,
        didResizeRetinaTo1x: Bool,
        quality: Double,
        stripMetadata: Bool,
        backend: ImageCodecBackend
    ) throws -> Data? {
        var candidates = [Data]()

        if let cgImage = try? orientedCGImage(source: source, properties: sourceProperties, resizedImage: resizedImage),
           let decoded = PNGQuantizer.decodeUnpremultipliedRGBA8(cgImage: cgImage),
           let webpData = backend.encodeWebP(
               rgba: decoded.rgba,
               width: decoded.width,
               height: decoded.height,
               quality: quality,
               lossless: false
           ) {
            candidates.append(webpData)
        }

        if (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains(UTType.webP.identifier) == true,
           let imageIOWebP = try? encodeWithImageIO(
               source: source,
               sourceProperties: sourceProperties,
               targetType: UTType.webP.identifier,
               resizedImage: resizedImage,
               didResizeRetinaTo1x: didResizeRetinaTo1x,
               quality: quality,
               stripMetadata: stripMetadata
           ) {
            candidates.append(imageIOWebP)
        }

        return candidates.min(by: { $0.count < $1.count })
    }

    // MARK: - ImageIO Fallback / Standard Pipeline

    private static func encodeWithImageIO(
        source: CGImageSource,
        sourceProperties: [CFString: Any],
        targetType: String,
        resizedImage: CGImage?,
        didResizeRetinaTo1x: Bool,
        quality: Double,
        stripMetadata: Bool
    ) throws -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            targetType as CFString,
            1,
            nil
        ) else {
            throw ImageCompressionError.encodingFailed
        }

        var destinationOptions: [CFString: Any] = [:]
        if targetType == UTType.jpeg.identifier || targetType == UTType.heic.identifier || targetType == UTType.webP.identifier {
            destinationOptions[kCGImageDestinationLossyCompressionQuality] = quality
        }

        if let resizedImage {
            var properties = stripMetadata ? safeImageProperties(from: sourceProperties) : sourceProperties
            for (key, value) in destinationOptions { properties[key] = value }
            properties[kCGImagePropertyPixelWidth] = resizedImage.width
            properties[kCGImagePropertyPixelHeight] = resizedImage.height
            properties[kCGImagePropertyOrientation] = 1
            if didResizeRetinaTo1x {
                properties[kCGImagePropertyDPIWidth] = 72
                properties[kCGImagePropertyDPIHeight] = 72
            }
            CGImageDestinationAddImage(destination, resizedImage, properties as CFDictionary)
        } else if stripMetadata {
            let image = try orientedCGImage(source: source, properties: sourceProperties, resizedImage: nil)
            var properties = safeImageProperties(from: sourceProperties)
            for (key, value) in destinationOptions { properties[key] = value }
            properties[kCGImagePropertyPixelWidth] = image.width
            properties[kCGImagePropertyPixelHeight] = image.height
            properties[kCGImagePropertyOrientation] = 1
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        } else {
            CGImageDestinationAddImageFromSource(destination, source, 0, destinationOptions as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw ImageCompressionError.encodingFailed }
        return Data(referencing: output)
    }

    // MARK: - Target Size Search

    private static func compressToMaximumSize(
        data: Data,
        typeIdentifier: String,
        source: CGImageSource,
        options: ImageCompressionOptions,
        maximumBytes: Int64,
        backend: ImageCodecBackend
    ) throws -> CompressedImage? {
        let unrestricted = options.adjusting(clearMaximumSizeLimit: true)
        if Int64(data.count) <= maximumBytes {
            let candidate = try compress(data: data, typeIdentifier: typeIdentifier, options: unrestricted, backend: backend)
            guard let candidate else { return nil }
            if Int64(candidate.data.count) <= maximumBytes { return candidate }
        }

        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
            throw ImageCompressionError.unreadableImage
        }
        let sourceMaximumDimension = max(width.intValue, height.intValue)
        guard sourceMaximumDimension > 0 else { throw ImageCompressionError.unreadableImage }
        var dimension = min(sourceMaximumDimension, options.maxPixelDimension ?? sourceMaximumDimension)
        let minimumDimension = min(64, dimension)
        let requestedType = options.outputTypeIdentifier
            ?? (options.outputWebP ? UTType.webP.identifier : typeIdentifier)
        let resolvedType = requestedType == UTType.jpeg.identifier
            && containsTransparentPixels(source: source, properties: properties)
            ? UTType.png.identifier
            : requestedType
        let supportsQualitySearch = [UTType.jpeg.identifier, UTType.heic.identifier, UTType.webP.identifier]
            .contains(resolvedType)
            || (resolvedType == UTType.png.identifier && options.pngOptimizationMode == .smartLossy)
            || options.autoSelectSmallestFormat
        let highestQuality = min(0.96, max(0.4, options.jpegQuality))
        let lowestQuality = 0.4
        let maximumDimensionAttempts = 12
        var attempts = 0

        while attempts < maximumDimensionAttempts {
            attempts += 1
            let dimensionOptions = unrestricted.adjusting(maxPixelDimension: dimension)
            let highQualityCandidate = try compress(
                data: data,
                typeIdentifier: typeIdentifier,
                options: dimensionOptions.adjusting(jpegQuality: highestQuality),
                backend: backend
            )
            if let highQualityCandidate, Int64(highQualityCandidate.data.count) <= maximumBytes {
                return highQualityCandidate
            }

            var smallestObservedSize = highQualityCandidate?.data.count ?? data.count
            if supportsQualitySearch, highestQuality > lowestQuality {
                let lowQualityCandidate = try compress(
                    data: data,
                    typeIdentifier: typeIdentifier,
                    options: dimensionOptions.adjusting(jpegQuality: lowestQuality),
                    backend: backend
                )
                smallestObservedSize = min(smallestObservedSize, lowQualityCandidate?.data.count ?? data.count)
                if let lowQualityCandidate, Int64(lowQualityCandidate.data.count) <= maximumBytes {
                    var bestCandidate = lowQualityCandidate
                    var lowerQuality = lowestQuality
                    var upperQuality = highestQuality
                    for _ in 0..<6 {
                        let midpoint = (lowerQuality + upperQuality) / 2
                        let candidate = try compress(
                            data: data,
                            typeIdentifier: typeIdentifier,
                            options: dimensionOptions.adjusting(jpegQuality: midpoint),
                            backend: backend
                        )
                        if let candidate, Int64(candidate.data.count) <= maximumBytes {
                            bestCandidate = candidate
                            lowerQuality = midpoint
                        } else {
                            upperQuality = midpoint
                        }
                    }
                    return bestCandidate
                }
            }

            guard dimension > minimumDimension else { break }
            let sizeRatio = sqrt(Double(maximumBytes) / Double(max(1, smallestObservedSize)))
            let scale = min(0.85, max(0.2, sizeRatio * 0.9))
            let proposedDimension = Int((Double(dimension) * scale).rounded(.down))
            dimension = max(minimumDimension, min(dimension - 1, proposedDimension))
        }

        throw ImageCompressionError.targetSizeUnreachable
    }

    // MARK: - Helpers

    private struct ThumbnailResult {
        let image: CGImage
        let didResizeRetinaTo1x: Bool
    }

    private static func thumbnail(
        source: CGImageSource,
        index: Int,
        properties: [CFString: Any],
        options: ImageCompressionOptions
    ) throws -> ThumbnailResult? {
        guard let pixelWidth = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let pixelHeight = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
        let sourceMaxDimension = max(pixelWidth.intValue, pixelHeight.intValue)
        guard sourceMaxDimension > 0 else { return nil }
        var targetDimension = min(sourceMaxDimension, options.maxPixelDimension ?? sourceMaxDimension)
        var didResizeRetina = false
        if options.resizeRetinaTo1x {
            let dpiWidth = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
            let dpiHeight = (properties[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? 72
            let dpi = max(dpiWidth, dpiHeight)
            if dpi >= 120 {
                let scale = max(0.5, min(1.0, 72.0 / dpi))
                let retinaTarget = max(1, Int(Double(sourceMaxDimension) * scale))
                if retinaTarget < targetDimension {
                    targetDimension = retinaTarget
                    didResizeRetina = true
                }
            }
        }
        guard targetDimension < sourceMaxDimension else { return nil }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetDimension
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions as CFDictionary) else {
            throw ImageCompressionError.unreadableImage
        }
        return ThumbnailResult(image: image, didResizeRetinaTo1x: didResizeRetina)
    }

    private static func orientedCGImage(
        source: CGImageSource,
        properties: [CFString: Any],
        resizedImage: CGImage?
    ) throws -> CGImage {
        if let resizedImage { return resizedImage }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if orientation != 1,
           let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
           let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
            let maxDim = max(width.intValue, height.intValue)
            let transformOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, maxDim)
            ]
            if let transformed = CGImageSourceCreateThumbnailAtIndex(source, 0, transformOptions as CFDictionary) {
                return transformed
            }
        }
        guard let image = CGImageSourceCreateImageAtIndex(
            source,
            0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        ) else {
            throw ImageCompressionError.unreadableImage
        }
        return image
    }

    private static func effectiveDPI(from properties: [CFString: Any], didResizeRetinaTo1x: Bool) -> (x: Int?, y: Int?) {
        if didResizeRetinaTo1x { return (72, 72) }
        let dpiW = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
        let dpiH = (properties[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue
        let x = dpiW.flatMap { ($0.isFinite && $0 >= 1 && $0 <= 100_000) ? Int($0.rounded()) : nil }
        let y = dpiH.flatMap { ($0.isFinite && $0 >= 1 && $0 <= 100_000) ? Int($0.rounded()) : nil }
        return (x, y)
    }

    private static func safeImageProperties(from source: [CFString: Any]) -> [CFString: Any] {
        var safe: [CFString: Any] = [:]
        for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight, kCGImagePropertyOrientation,
                    kCGImagePropertyProfileName, kCGImagePropertyColorModel] {
            if let value = source[key] { safe[key] = value }
        }
        return safe
    }

    private static func containsTransparentPixels(source: CGImageSource, properties: [CFString: Any]) -> Bool {
        guard (properties[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue == true else { return false }
        guard let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return true }
        // Decoding huge images just to inspect alpha can consume hundreds of megabytes.
        // Preserve alpha conservatively above this bound.
        let maximumPixels = 12_000_000
        guard width <= maximumPixels / height else { return true }
        guard let image = CGImageSourceCreateImageAtIndex(
            source,
            0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        ) else { return true }

        let bytesPerRow = width * 4
        guard let pixels = calloc(height, bytesPerRow) else { return true }
        guard let context = CGContext(
                data: pixels,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.union(
                    CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
                ).rawValue
              ) else {
            free(pixels)
            return true
        }
        defer { free(pixels) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let alphaOffset = 3
        for row in 0..<height {
            let rowStart = pixels.advanced(by: row * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for column in 0..<width where rowStart[column * 4 + alphaOffset] < 255 {
                return true
            }
        }
        return false
    }

    private static func compressAnimatedGIF(
        source: CGImageSource,
        originalData: Data,
        options: ImageCompressionOptions
    ) throws -> CompressedImage? {
        let frameCount = CGImageSourceGetCount(source)
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.gif.identifier as CFString,
            frameCount,
            nil
        ) else { throw ImageCompressionError.encodingFailed }

        let sourceProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        let sourceGIFProperties = sourceProperties[kCGImagePropertyGIFDictionary] as? [CFString: Any] ?? [:]
        var animationProperties: [CFString: Any] = options.stripMetadata ? [:] : sourceGIFProperties
        if let loopCount = sourceGIFProperties[kCGImagePropertyGIFLoopCount] {
            animationProperties[kCGImagePropertyGIFLoopCount] = loopCount
        }
        CGImageDestinationSetProperties(
            destination,
            [kCGImagePropertyGIFDictionary: animationProperties] as CFDictionary
        )

        for index in 0..<frameCount {
            let frameProperties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            let sourceFrameGIFProperties = frameProperties[kCGImagePropertyGIFDictionary] as? [CFString: Any] ?? [:]
            var outputProperties = options.stripMetadata ? safeImageProperties(from: frameProperties) : frameProperties
            outputProperties[kCGImagePropertyGIFDictionary] = sourceFrameGIFProperties

            if let resizedOutcome = try thumbnail(source: source, index: index, properties: frameProperties, options: options) {
                let resizedImage = resizedOutcome.image
                outputProperties[kCGImagePropertyPixelWidth] = resizedImage.width
                outputProperties[kCGImagePropertyPixelHeight] = resizedImage.height
                outputProperties[kCGImagePropertyOrientation] = 1
                CGImageDestinationAddImage(destination, resizedImage, outputProperties as CFDictionary)
            } else if options.stripMetadata {
                guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else {
                    throw ImageCompressionError.unreadableImage
                }
                CGImageDestinationAddImage(destination, image, outputProperties as CFDictionary)
            } else {
                CGImageDestinationAddImageFromSource(destination, source, index, outputProperties as CFDictionary)
            }
        }

        guard CGImageDestinationFinalize(destination) else { throw ImageCompressionError.encodingFailed }
        let result = Data(referencing: output)
        guard result.count < originalData.count else { return nil }
        return CompressedImage(
            data: result,
            typeIdentifier: UTType.gif.identifier,
            fileExtension: "gif",
            originalByteCount: originalData.count
        )
    }

    static func typeIdentifier(forFileExtension fileExtension: String) -> String? {
        guard let type = UTType(filenameExtension: fileExtension.lowercased()),
              supportedTypes.contains(type.identifier) else { return nil }
        return type.identifier
    }

    static func detectedTypeIdentifier(at url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) as String?,
              supportedTypes.contains(type) else { return nil }
        return type
    }

    static func writeCompressedFile(
        _ compressed: CompressedImage,
        beside inputURL: URL,
        in outputDirectory: URL? = nil
    ) throws -> URL {
        let directory = outputDirectory ?? inputURL.deletingLastPathComponent()
        let stem = inputURL.deletingPathExtension().lastPathComponent
        let ext = compressed.fileExtension
        let temporaryURL = directory.appendingPathComponent(".dropsqueeze-\(UUID().uuidString).tmp")
        try compressed.data.write(to: temporaryURL, options: [.atomic])
        defer { try? FileManager.default.removeItem(at: temporaryURL) }

        return try SidecarOutput.publish(temporaryURL, stem: stem, tag: "-compressed", extension: ext)
    }

    static func compressFile(
        at inputURL: URL,
        options: ImageCompressionOptions = .standard,
        backend: ImageCodecBackend = ImageCodecBackends.active
    ) throws -> CompressedImage? {
        guard let typeIdentifier = detectedTypeIdentifier(at: inputURL)
                ?? typeIdentifier(forFileExtension: inputURL.pathExtension) else {
            throw ImageCompressionError.unsupportedFormat
        }
        let input = try Data(contentsOf: inputURL, options: [.mappedIfSafe])
        return try compress(data: input, typeIdentifier: typeIdentifier, options: options, backend: backend)
    }
}

private extension ImageCompressionOptions {
    func adjusting(
        maxPixelDimension: Int? = nil,
        jpegQuality: Double? = nil,
        clearMaximumSizeLimit: Bool = false,
        autoSelectSmallestFormat: Bool? = nil
    ) -> ImageCompressionOptions {
        ImageCompressionOptions(
            resizeRetinaTo1x: resizeRetinaTo1x,
            outputWebP: outputWebP,
            outputTypeIdentifier: outputTypeIdentifier,
            maxPixelDimension: maxPixelDimension ?? self.maxPixelDimension,
            jpegQuality: jpegQuality ?? self.jpegQuality,
            stripMetadata: stripMetadata,
            maximumOutputSizeMB: clearMaximumSizeLimit ? nil : maximumOutputSizeMB,
            pngOptimizationMode: pngOptimizationMode,
            autoSelectSmallestFormat: autoSelectSmallestFormat ?? self.autoSelectSmallestFormat,
            allowWebPInAutoSmallest: allowWebPInAutoSmallest
        )
    }
}
