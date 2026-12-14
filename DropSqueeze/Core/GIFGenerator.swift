import AVFoundation
import CoreImage
import Foundation
import UniformTypeIdentifiers

private final class GIFVideoSource: @unchecked Sendable {
    let asset: AVAsset
    let track: AVAssetTrack
    let duration: CMTime
    let nominalFrameRate: Float
    let preferredTransform: CGAffineTransform

    init(
        asset: AVAsset,
        track: AVAssetTrack,
        duration: CMTime,
        nominalFrameRate: Float,
        preferredTransform: CGAffineTransform
    ) {
        self.asset = asset
        self.track = track
        self.duration = duration
        self.nominalFrameRate = nominalFrameRate
        self.preferredTransform = preferredTransform
    }
}

enum GIFGenerationError: LocalizedError {
    case noVideoTrack
    case tooLong
    case readerUnavailable(String)
    case noFrames
    case exportFailed
    case outputNotSmaller
    case invalidOptions
    case cancelled

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return BackgroundLocalization.tr("视频没有可用画面")
        case .tooLong: return BackgroundLocalization.tr("GIF 转换仅支持 15 秒以内的视频片段")
        case .readerUnavailable(let message): return BackgroundLocalization.tr(message)
        case .noFrames: return BackgroundLocalization.tr("无法从视频读取画面")
        case .exportFailed: return BackgroundLocalization.tr("GIF 编码失败")
        case .outputNotSmaller: return BackgroundLocalization.tr("GIF 结果没有更小，已保留原视频")
        case .invalidOptions: return BackgroundLocalization.tr("GIF 帧率须为 1–30 fps，长边须为 128–1280 像素")
        case .cancelled: return BackgroundLocalization.tr("GIF 导出已取消")
        }
    }
}

enum GIFGenerator {
    private static let maximumFramesPerSecond = 30.0
    private static let autoGIFDefaultFPS = 15
    private static let autoGIFDefaultMaxDimension = 960
    private static let maximumDuration = 15.0
    private static let maximumDimension = 1280.0

    static func generateSmallerGIF(
        from inputURL: URL,
        outputDirectory: URL? = nil,
        cancellation: VideoTranscoderCancellation? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        try await generateGIF(
            from: inputURL,
            framesPerSecond: autoGIFDefaultFPS,
            maximumDimension: autoGIFDefaultMaxDimension,
            requiresSmallerOutput: true,
            outputSuffix: "compressed",
            deduplicateStatic: true,
            cancellation: cancellation,
            outputDirectory: outputDirectory,
            onProgress: onProgress
        )
    }

    static func generateGIF(
        from inputURL: URL,
        trimRange: VideoTrimRange? = nil,
        framesPerSecond: Int = 15,
        maximumDimension: Int = 720,
        requiresSmallerOutput: Bool = false,
        outputSuffix: String = "edited",
        deduplicateStatic: Bool = false,
        cancellation: VideoTranscoderCancellation? = nil,
        outputDirectory: URL? = nil,
        backend: ImageCodecBackend = ImageCodecBackends.active,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        guard cancellation?.isCancelled != true, !Task.isCancelled else { throw GIFGenerationError.cancelled }
        guard (1...Int(maximumFramesPerSecond)).contains(framesPerSecond),
              (128...Int(maximumDimensionLimit)).contains(maximumDimension) else {
            throw GIFGenerationError.invalidOptions
        }
        let asset = AVURLAsset(url: inputURL)
        let duration = try await asset.load(.duration)
        let assetDurationSeconds = duration.seconds
        guard assetDurationSeconds.isFinite, assetDurationSeconds > 0 else {
            throw GIFGenerationError.tooLong
        }
        if let trimRange {
            do {
                try trimRange.validate(against: assetDurationSeconds)
            } catch {
                throw GIFGenerationError.tooLong
            }
        }
        let startSeconds = trimRange?.startSeconds ?? 0
        let durationSeconds = trimRange?.durationSeconds ?? assetDurationSeconds
        guard durationSeconds <= maximumDuration else { throw GIFGenerationError.tooLong }
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw GIFGenerationError.noVideoTrack
        }
        let nominalFrameRate = try await track.load(.nominalFrameRate)
        let preferredTransform = try await track.load(.preferredTransform)
        let source = GIFVideoSource(
            asset: asset,
            track: track,
            duration: duration,
            nominalFrameRate: nominalFrameRate,
            preferredTransform: preferredTransform
        )
        return try await Task.detached(priority: .utility) {
            try generateSynchronously(
                from: inputURL,
                outputDirectory: outputDirectory,
                source: source,
                startSeconds: startSeconds,
                durationSeconds: durationSeconds,
                framesPerSecond: framesPerSecond,
                maximumDimension: maximumDimension,
                requiresSmallerOutput: requiresSmallerOutput,
                outputSuffix: outputSuffix,
                deduplicateStatic: deduplicateStatic,
                cancellation: cancellation,
                backend: backend,
                onProgress: onProgress
            )
        }.value
    }

    private static func generateSynchronously(
        from inputURL: URL,
        outputDirectory: URL?,
        source: GIFVideoSource,
        startSeconds: Double,
        durationSeconds: Double,
        framesPerSecond: Int,
        maximumDimension: Int,
        requiresSmallerOutput: Bool,
        outputSuffix: String,
        deduplicateStatic: Bool,
        cancellation: VideoTranscoderCancellation?,
        backend: ImageCodecBackend,
        onProgress: (@Sendable (Double) -> Void)?
    ) throws -> URL {
        let fileManager = FileManager.default
        let directory = outputDirectory ?? inputURL.deletingLastPathComponent()
        let temporaryURL = directory.appendingPathComponent(".dropsqueeze-\(UUID().uuidString).gif")
        defer { try? fileManager.removeItem(at: temporaryURL) }

        let nominalFrameRate = Double(source.nominalFrameRate)
        let frameInterval = max(
            1.0 / Double(framesPerSecond),
            1.0 / (nominalFrameRate.isFinite && nominalFrameRate > 0 ? nominalFrameRate : Double(framesPerSecond))
        )
        let expectedFrameCount = max(1, Int(ceil(durationSeconds / frameInterval)))

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: source.asset)
        } catch {
            throw GIFGenerationError.readerUnavailable(error.localizedDescription)
        }
        let output = AVAssetReaderTrackOutput(
            track: source.track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ]
        )
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw GIFGenerationError.readerUnavailable("无法读取视频画面")
        }
        reader.add(output)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: startSeconds, preferredTimescale: 600),
            duration: CMTime(seconds: durationSeconds, preferredTimescale: 600)
        )
        guard reader.startReading() else {
            throw GIFGenerationError.readerUnavailable(reader.error?.localizedDescription ?? "无法开始读取视频")
        }
        defer { if reader.status == .reading { reader.cancelReading() } }

        let context = CIContext(options: [.useSoftwareRenderer: false])
        var nextFrameTime = 0.0
        var extractedFrames: [(image: CGImage, delay: Double)] = []
        extractedFrames.reserveCapacity(expectedFrameCount)
        var pendingFrame: (image: CGImage, time: Double)?
        let t = source.preferredTransform
        let ciTransform = CGAffineTransform(a: t.a, b: -t.b, c: -t.c, d: t.d, tx: 0, ty: 0)

        while let sampleBuffer = output.copyNextSampleBuffer() {
            if cancellation?.isCancelled == true || Task.isCancelled { throw GIFGenerationError.cancelled }
            let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds - startSeconds
            guard presentationTime.isFinite, presentationTime >= -frameInterval / 2 else { continue }
            if presentationTime > durationSeconds { break }
            let clampedTime = max(0.0, presentationTime)
            guard clampedTime + frameInterval / 2 >= nextFrameTime else { continue }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }

            let cgImage: CGImage? = autoreleasepool {
                let image = CIImage(cvPixelBuffer: pixelBuffer)
                    .transformed(by: ciTransform)
                let extent = image.extent
                let normalized = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                let longestSide = max(normalized.extent.width, normalized.extent.height)
                let scale = min(1.0, Double(maximumDimension) / max(longestSide, 1))
                let resized = scale < 1
                    ? normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    : normalized
                return context.createCGImage(resized, from: resized.extent)
            }
            guard let cgImage else { continue }
            if let previous = pendingFrame {
                extractedFrames.append((previous.image, max(0.02, max(frameInterval, clampedTime - previous.time))))
                onProgress?(min(0.55, Double(extractedFrames.count) / Double(expectedFrameCount) * 0.55))
            }
            pendingFrame = (cgImage, clampedTime)
            nextFrameTime = max(nextFrameTime + frameInterval, clampedTime + frameInterval)
            if extractedFrames.count + 1 >= expectedFrameCount { break }
        }
        if let last = pendingFrame {
            extractedFrames.append((last.image, max(0.02, max(frameInterval, durationSeconds - last.time))))
        }

        if cancellation?.isCancelled == true || Task.isCancelled || reader.status == .cancelled { throw GIFGenerationError.cancelled }
        if reader.status == .failed {
            throw GIFGenerationError.readerUnavailable(reader.error?.localizedDescription ?? "无法读取视频画面")
        }
        guard !extractedFrames.isEmpty else { throw GIFGenerationError.noFrames }
        onProgress?(0.55)

        var wroteNativeGIF = false
        if backend.supportsGIFEncoding {
            let targetWidth = extractedFrames[0].image.width
            let targetHeight = extractedFrames[0].image.height
            var gifInputs: [GIFFrameInput] = []
            gifInputs.reserveCapacity(extractedFrames.count)
            var decodingFailed = false

            for (idx, frame) in extractedFrames.enumerated() {
                if cancellation?.isCancelled == true || Task.isCancelled { throw GIFGenerationError.cancelled }
                guard frame.image.width == targetWidth,
                      frame.image.height == targetHeight,
                      let decoded = PNGQuantizer.decodeUnpremultipliedRGBA8(cgImage: frame.image),
                      decoded.width == targetWidth,
                      decoded.height == targetHeight else {
                    decodingFailed = true
                    break
                }
                let delayCS = UInt16(min(65_535, max(2, Int((frame.delay * 100.0).rounded()))))
                gifInputs.append(GIFFrameInput(rgba: decoded.rgba, delayCentiseconds: delayCS))
                onProgress?(0.55 + Double(idx + 1) / Double(extractedFrames.count) * 0.15)
            }

            if !decodingFailed, !gifInputs.isEmpty {
                // Release CGImages before Rust palette quantization to minimize peak memory.
                let fallbackCopy = extractedFrames
                extractedFrames.removeAll(keepingCapacity: false)
                onProgress?(0.72)
                if let gifData = backend.encodeGIF(
                    frames: gifInputs,
                    width: targetWidth,
                    height: targetHeight,
                    maxColors: 255,
                    quality: 85,
                    dithering: 0.75,
                    deduplicateStatic: deduplicateStatic
                ) {
                    try gifData.write(to: temporaryURL, options: .atomic)
                    wroteNativeGIF = true
                    onProgress?(0.96)
                } else {
                    extractedFrames = fallbackCopy
                }
            }
        }

        if !wroteNativeGIF {
            try writeGIFWithImageIO(
                frames: extractedFrames,
                to: temporaryURL,
                cancellation: cancellation,
                onProgress: onProgress
            )
        }

        let resolvedInputURL = inputURL.resolvingSymlinksInPath()
        let sourceSize = try fileManager.attributesOfItem(atPath: resolvedInputURL.path)[.size] as? NSNumber
        let resultSize = try fileManager.attributesOfItem(atPath: temporaryURL.path)[.size] as? NSNumber
        guard let sourceSize, let resultSize,
              !requiresSmallerOutput || resultSize.int64Value < sourceSize.int64Value else {
            throw GIFGenerationError.outputNotSmaller
        }

        if cancellation?.isCancelled == true || Task.isCancelled { throw GIFGenerationError.cancelled }
        let stem = inputURL.deletingPathExtension().lastPathComponent
        let outputURL = try SidecarOutput.publish(temporaryURL, stem: stem, tag: "-" + outputSuffix, extension: "gif")
        onProgress?(1.0)
        return outputURL
    }

    private static func writeGIFWithImageIO(
        frames: [(image: CGImage, delay: Double)],
        to temporaryURL: URL,
        cancellation: VideoTranscoderCancellation?,
        onProgress: (@Sendable (Double) -> Void)?
    ) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            temporaryURL as CFURL,
            UTType.gif.identifier as CFString,
            frames.count,
            nil
        ) else { throw GIFGenerationError.exportFailed }

        let globalProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(destination, globalProperties as CFDictionary)

        for (index, frame) in frames.enumerated() {
            if cancellation?.isCancelled == true || Task.isCancelled { throw GIFGenerationError.cancelled }
            let clampedDelay = max(0.02, frame.delay)
            let frameProperties: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: clampedDelay,
                    kCGImagePropertyGIFUnclampedDelayTime: clampedDelay
                ]
            ]
            CGImageDestinationAddImage(destination, frame.image, frameProperties as CFDictionary)
            onProgress?(0.55 + Double(index + 1) / Double(frames.count) * 0.40)
        }

        guard CGImageDestinationFinalize(destination) else { throw GIFGenerationError.exportFailed }
    }

    private static let maximumDimensionLimit = 1280.0
}
