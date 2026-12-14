import Accelerate
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

enum PerceptualSamplingOutcome: Sendable, Equatable {
    case selectedQuality(Double)
    case skipAlreadyOptimal
}

enum VideoPerceptualSampler {
    private static let sampleGridWidth = 160
    private static let sampleGridHeight = 90
    private static let samplesPerWindow = 4
    private static let windowDurationSeconds = 1.5
    private static let minimumDurationForSampling = 8.0

    static func shouldSample(
        source: VideoSourceProfile,
        bitrateTarget: VideoBitrateTarget,
        strictFileLengthLimit: Int64?
    ) -> Bool {
        strictFileLengthLimit == nil
            && bitrateTarget == .automatic
            && source.effectiveDurationSeconds >= minimumDurationForSampling
    }

    static func findOptimalQuality(
        asset: AVAsset,
        source: VideoSourceProfile,
        basePlan: VideoEncodingPlan,
        preset: VideoOutputPreset,
        effectiveTimeRange: CMTimeRange,
        requiresSmallerOutput: Bool,
        tempDirectory: URL,
        cancellation: VideoTranscoderCancellation?,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> PerceptualSamplingOutcome {
        guard cancellation?.isCancelled != true, !Task.isCancelled else {
            throw VideoTranscodingError.cancelled
        }

        let (sampleComposition, sampleDuration) = try await buildSampleComposition(
            from: asset,
            effectiveTimeRange: effectiveTimeRange
        )
        guard sampleDuration >= 1.5 else {
            let defaultQ = VideoEncodingPlanner.defaultQuality(
                preset: preset,
                codec: basePlan.codec,
                isScreenRecording: source.isLikelyScreenRecording
            )
            return .selectedQuality(defaultQ)
        }

        let sampleProfile = VideoSourceProfile(
            url: source.url,
            fileSizeBytes: source.fileSizeBytes,
            durationSeconds: sampleDuration,
            effectiveDurationSeconds: sampleDuration,
            naturalSize: source.naturalSize,
            orientedSize: source.orientedSize,
            preferredTransform: source.preferredTransform,
            nominalFrameRate: source.nominalFrameRate,
            sourceVideoBitrate: source.sourceVideoBitrate,
            sourceCodec: source.sourceCodec,
            isHDR: source.isHDR,
            colorPrimaries: source.colorPrimaries,
            transferFunction: source.transferFunction,
            yCbCrMatrix: source.yCbCrMatrix,
            hasAudio: false,
            audioChannelCount: 0,
            sourceAudioBitrate: nil,
            isLikelyScreenRecording: source.isLikelyScreenRecording
        )

        let targetTimestamps = sampleTimestamps(forDuration: sampleDuration, count: 12)
        let referenceFrames = try await extractLumaSamples(
            from: sampleComposition,
            timestamps: targetTimestamps,
            toneMapHDR: basePlan.toneMapHDRToSDR,
            orientedSize: basePlan.orientedOutputSize
        )
        guard !referenceFrames.isEmpty else {
            let defaultQ = VideoEncodingPlanner.defaultQuality(
                preset: preset,
                codec: basePlan.codec,
                isScreenRecording: source.isLikelyScreenRecording
            )
            return .selectedQuality(defaultQ)
        }

        let targetSSIM = targetSSIMThreshold(for: preset)
        let isTrimmed = source.effectiveDurationSeconds < source.durationSeconds * 0.99
        let comparableSourceBytes = isTrimmed
            ? Double(source.fileSizeBytes)
            : Double(source.fileSizeBytes) * (source.effectiveDurationSeconds / max(0.25, source.durationSeconds))
        let estimatedAudioBytes = basePlan.includeAudio
            ? Double(basePlan.audioBitrate) * source.effectiveDurationSeconds / 8.0
            : 0.0

        var low = 0.30
        var high = 0.78
        var probe = VideoEncodingPlanner.defaultQuality(
            preset: preset,
            codec: basePlan.codec,
            isScreenRecording: source.isLikelyScreenRecording
        )
        probe = min(high, max(low, probe))

        var bestPassingQuality: Double?
        var bestPassingEstimatedBytes: Double = .greatestFiniteMagnitude
        var lastProbe = probe
        let maxIterations = 3

        for iteration in 0..<maxIterations {
            guard cancellation?.isCancelled != true, !Task.isCancelled else {
                throw VideoTranscodingError.cancelled
            }
            onProgress?(Double(iteration) / Double(maxIterations) * 0.12)

            let samplePlan = VideoEncodingPlan(
                codec: basePlan.codec,
                codedOutputSize: basePlan.codedOutputSize,
                orientedOutputSize: basePlan.orientedOutputSize,
                rateControl: .constantQuality(probe),
                maxFrameRate: basePlan.maxFrameRate,
                keyFrameIntervalSeconds: basePlan.keyFrameIntervalSeconds,
                allowFrameReordering: basePlan.allowFrameReordering,
                preserveHDR10Bit: basePlan.preserveHDR10Bit,
                toneMapHDRToSDR: basePlan.toneMapHDRToSDR,
                includeAudio: false,
                audioBitrate: 0,
                audioChannels: 0,
                enableStaticFrameDeduplication: basePlan.enableStaticFrameDeduplication
            )

            let sampleURL = tempDirectory.appendingPathComponent(".dropsqueeze-sample-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: sampleURL) }

            let sampleRange = CMTimeRange(start: .zero, duration: CMTime(seconds: sampleDuration, preferredTimescale: 600))
            try await HardwareVideoPipeline.transcode(
                asset: sampleComposition,
                source: sampleProfile,
                plan: samplePlan,
                effectiveTimeRange: sampleRange,
                outputURL: sampleURL,
                optimizeForNetworkUse: false,
                cancellation: cancellation,
                onProgress: nil
            )

            let sampleBytes = (try? FileManager.default.attributesOfItem(atPath: sampleURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard sampleBytes > 0 else { break }

            let encodedAsset = AVURLAsset(url: sampleURL)
            let encodedFrames = try await extractLumaSamples(
                from: encodedAsset,
                timestamps: referenceFrames.map(\.time),
                toneMapHDR: false,
                orientedSize: basePlan.orientedOutputSize
            )
            let ssim = averageSSIM(reference: referenceFrames, candidate: encodedFrames)
            let estimatedFullBytes = Double(sampleBytes) * (source.effectiveDurationSeconds / sampleDuration) + estimatedAudioBytes

            lastProbe = probe
            if ssim >= targetSSIM {
                if bestPassingQuality == nil || probe < bestPassingQuality! {
                    bestPassingQuality = probe
                    bestPassingEstimatedBytes = estimatedFullBytes
                }
                high = probe
            } else {
                low = probe
            }

            if high - low < 0.04 { break }
            probe = (low + high) * 0.5
        }

        onProgress?(0.12)

        if let bestPassingQuality {
            let sourceTotalBps = comparableSourceBytes * 8.0 / max(0.25, source.effectiveDurationSeconds)
            let isBloated = VideoEncodingPlanner.isSourceBitrateBloated(
                sourceTotalBps: sourceTotalBps,
                plan: basePlan,
                source: source
            )
            if !isBloated && requiresSmallerOutput && bestPassingEstimatedBytes >= comparableSourceBytes * 0.96 {
                return .skipAlreadyOptimal
            }
            return .selectedQuality(bestPassingQuality)
        }

        return .selectedQuality(min(0.74, max(lastProbe, low)))
    }

    private static func targetSSIMThreshold(for preset: VideoOutputPreset) -> Double {
        switch preset {
        case .high1080p: return 0.972
        case .standard720p, .share25MB: return 0.952
        case .compact10MB: return 0.930
        }
    }

    private static func buildSampleComposition(
        from asset: AVAsset,
        effectiveTimeRange: CMTimeRange
    ) async throws -> (AVMutableComposition, Double) {
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let sourceTrack = videoTracks.first else {
            throw VideoTranscodingError.cannotCreateExport
        }
        let naturalSize = try await sourceTrack.load(.naturalSize)
        let preferredTransform = try await sourceTrack.load(.preferredTransform)

        let composition = AVMutableComposition()
        guard let destinationTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw VideoTranscodingError.cannotCreateExport
        }
        destinationTrack.preferredTransform = preferredTransform
        let orientedBounds = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let orientedSize = CGSize(width: abs(orientedBounds.width), height: abs(orientedBounds.height))
        composition.naturalSize = (orientedSize.width > 0 && orientedSize.height > 0) ? orientedSize : naturalSize

        let startSeconds = effectiveTimeRange.start.seconds
        let totalDuration = effectiveTimeRange.duration.seconds
        let anchors = [0.15, 0.50, 0.82]
        var cursor = CMTime.zero
        var lastEnd = startSeconds

        for fraction in anchors {
            let center = startSeconds + totalDuration * fraction
            let rawStart = max(lastEnd, center - windowDurationSeconds * 0.5)
            let clampedStart = min(rawStart, max(lastEnd, startSeconds + totalDuration - windowDurationSeconds))
            let available = (startSeconds + totalDuration) - clampedStart
            let segDuration = min(windowDurationSeconds, available)
            guard segDuration >= 0.4 else { continue }

            let segmentRange = CMTimeRange(
                start: CMTime(seconds: clampedStart, preferredTimescale: 600),
                duration: CMTime(seconds: segDuration, preferredTimescale: 600)
            )
            try destinationTrack.insertTimeRange(segmentRange, of: sourceTrack, at: cursor)
            cursor = CMTimeAdd(cursor, segmentRange.duration)
            lastEnd = clampedStart + segDuration
        }

        return (composition, cursor.seconds)
    }

    private static func sampleTimestamps(forDuration duration: Double, count: Int) -> [Double] {
        guard count > 0, duration > 0 else { return [] }
        let step = duration / Double(count + 1)
        return (1...count).map { Double($0) * step }
    }

    private struct LumaSample {
        let time: Double
        let pixels: [Float]
    }

    private static func extractLumaSamples(
        from asset: AVAsset,
        timestamps: [Double],
        toneMapHDR: Bool,
        orientedSize: CGSize
    ) async throws -> [LumaSample] {
        guard !timestamps.isEmpty,
              let track = try await asset.loadTracks(withMediaType: .video).first else {
            return []
        }

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        ]
        let output: AVAssetReaderOutput
        if toneMapHDR {
            let comp = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
            comp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            comp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            comp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            let compOut = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: outputSettings)
            compOut.videoComposition = comp
            output = compOut
        } else {
            output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        }
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var results: [LumaSample] = []
        results.reserveCapacity(timestamps.count)
        var targetIndex = 0
        var lastGrid: [Float]?
        var lastTime: Double = 0

        while targetIndex < timestamps.count {
            let shouldBreak = autoreleasepool { () -> Bool in
                guard let buffer = output.copyNextSampleBuffer() else { return true }
                let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                guard pts.isFinite else { return false }
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(buffer) else { return false }

                let target = timestamps[targetIndex]
                if pts + 0.02 >= target {
                    let grid = downsampleLuma(pixelBuffer: pixelBuffer)
                    while targetIndex < timestamps.count && pts + 0.02 >= timestamps[targetIndex] {
                        results.append(LumaSample(time: timestamps[targetIndex], pixels: grid))
                        targetIndex += 1
                    }
                    lastGrid = grid
                    lastTime = pts
                } else {
                    lastGrid = downsampleLuma(pixelBuffer: pixelBuffer)
                    lastTime = pts
                }
                return false
            }
            if shouldBreak { break }
        }

        if let lastGrid {
            while targetIndex < timestamps.count {
                results.append(LumaSample(time: max(lastTime, timestamps[targetIndex]), pixels: lastGrid))
                targetIndex += 1
            }
        }

        return results
    }

    private static func downsampleLuma(pixelBuffer: CVPixelBuffer) -> [Float] {
        let count = sampleGridWidth * sampleGridHeight
        var grid = [Float](repeating: 0, count: count)

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let planeCount = CVPixelBufferGetPlaneCount(pixelBuffer)
        let width = planeCount > 0 ? CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) : CVPixelBufferGetWidth(pixelBuffer)
        let height = planeCount > 0 ? CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) : CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = planeCount > 0 ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) : CVPixelBufferGetBytesPerRow(pixelBuffer)
        let basePtr = (planeCount > 0
            ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)
            : CVPixelBufferGetBaseAddress(pixelBuffer))?.assumingMemoryBound(to: UInt8.self)

        guard let ptr = basePtr, width > 0, height > 0 else { return grid }

        var idx = 0
        for gy in 0..<sampleGridHeight {
            let y = min(height - 1, (gy * height) / sampleGridHeight)
            let row = y * bytesPerRow
            for gx in 0..<sampleGridWidth {
                let x = min(width - 1, (gx * width) / sampleGridWidth)
                grid[idx] = Float(planeCount > 0 ? ptr[row + x] : ptr[row + x * 4 + 1])
                idx += 1
            }
        }
        return grid
    }

    private static func averageSSIM(reference: [LumaSample], candidate: [LumaSample]) -> Double {
        let pairCount = min(reference.count, candidate.count)
        guard pairCount > 0 else { return 0 }
        var totalSSIM = 0.0
        for i in 0..<pairCount {
            totalSSIM += blockSSIM(reference[i].pixels, candidate[i].pixels)
        }
        return totalSSIM / Double(pairCount)
    }

    private static func blockSSIM(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == sampleGridWidth * sampleGridHeight,
              b.count == a.count else { return 0 }

        let blockSize = 8
        let blocksX = sampleGridWidth / blockSize
        let blocksY = sampleGridHeight / blockSize
        let c1: Double = 6.5025
        let c2: Double = 58.5225
        let n = Double(blockSize * blockSize)

        var sumSSIM = 0.0
        var blockCount = 0

        for by in 0..<blocksY {
            for bx in 0..<blocksX {
                var sumA = 0.0
                var sumB = 0.0
                var sumAA = 0.0
                var sumBB = 0.0
                var sumAB = 0.0

                let startY = by * blockSize
                let startX = bx * blockSize
                for dy in 0..<blockSize {
                    let rowOffset = (startY + dy) * sampleGridWidth + startX
                    for dx in 0..<blockSize {
                        let va = Double(a[rowOffset + dx])
                        let vb = Double(b[rowOffset + dx])
                        sumA += va
                        sumB += vb
                        sumAA += va * va
                        sumBB += vb * vb
                        sumAB += va * vb
                    }
                }

                let muA = sumA / n
                let muB = sumB / n
                let varA = max(0.0, sumAA / n - muA * muA)
                let varB = max(0.0, sumBB / n - muB * muB)
                let covAB = sumAB / n - muA * muB

                let numerator = (2.0 * muA * muB + c1) * (2.0 * covAB + c2)
                let denominator = (muA * muA + muB * muB + c1) * (varA + varB + c2)
                if denominator > 0 {
                    sumSSIM += numerator / denominator
                    blockCount += 1
                }
            }
        }

        return blockCount > 0 ? (sumSSIM / Double(blockCount)) : 0
    }
}
