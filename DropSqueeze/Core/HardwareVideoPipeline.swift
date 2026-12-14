import Accelerate
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

private final class PipelineStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var abortHandlers: [@Sendable () -> Void] = []
    private var cancelled = false
    private var recordedError: Error?

    func registerAbortHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        let alreadyAborted = cancelled || recordedError != nil
        if !alreadyAborted {
            abortHandlers.append(handler)
        }
        lock.unlock()
        if alreadyAborted {
            handler()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let handlers = abortHandlers
        abortHandlers.removeAll()
        lock.unlock()
        for handler in handlers {
            handler()
        }
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func setErrorIfNil(_ error: Error) {
        lock.lock()
        let shouldNotify = recordedError == nil
        if shouldNotify { recordedError = error }
        let handlers = shouldNotify ? abortHandlers : []
        if shouldNotify { abortHandlers.removeAll() }
        lock.unlock()
        for handler in handlers {
            handler()
        }
    }

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return recordedError
    }
}

private final class TrackFinishCoordinator: @unchecked Sendable {
    private var finished = false
    private var activeReader: AVAssetReader?
    private let queue: DispatchQueue
    private let input: AVAssetWriterInput
    private let group: DispatchGroup

    init(queue: DispatchQueue, input: AVAssetWriterInput, group: DispatchGroup) {
        self.queue = queue
        self.input = input
        self.group = group
    }

    var isFinished: Bool { finished }

    func setActiveReader(_ reader: AVAssetReader?) {
        activeReader = reader
    }

    func finishOnQueue() {
        guard !finished else { return }
        finished = true
        if let activeReader, activeReader.status == .reading {
            activeReader.cancelReading()
        }
        activeReader = nil
        input.markAsFinished()
        group.leave()
    }

    func dispatchFinish() {
        queue.async { [self] in
            self.finishOnQueue()
        }
    }
}

private final class PassProgressBox: @unchecked Sendable {
    var passIndex = 0
    var activeReader: AVAssetReader?
    var activeOutput: AVAssetReaderOutput?
    var pendingRanges: [CMTimeRange] = []
    var rangeIndex = 0
}

private final class FrameRateAndStaticFilter {
    private let minInterval: Double?
    private let deduplicateStatic: Bool
    private var lastEmittedPTS: Double?
    private var previousSampleGrid: [UInt8]?
    private var candidateGridBuffer: [UInt8] = []
    private var pendingTailSample: CMSampleBuffer?
    private let gridWidth = 64
    private let gridHeight = 36

    init(maxFrameRate: Double?, deduplicateStatic: Bool) {
        self.minInterval = maxFrameRate.map { 1.0 / $0 }
        self.deduplicateStatic = deduplicateStatic
    }

    func shouldEmit(sampleBuffer: CMSampleBuffer) -> Bool {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard pts.isFinite else { return true }

        guard let lastPTS = lastEmittedPTS else {
            lastEmittedPTS = pts
            pendingTailSample = nil
            if deduplicateStatic, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                sampleLumaGrid(pixelBuffer: pixelBuffer, into: &candidateGridBuffer)
                previousSampleGrid = candidateGridBuffer
            }
            return true
        }

        let delta = pts - lastPTS
        if let minInterval, delta < minInterval * 0.92 {
            return false
        }

        if deduplicateStatic,
           delta < 1.0,
           let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            sampleLumaGrid(pixelBuffer: pixelBuffer, into: &candidateGridBuffer)
            if let prev = previousSampleGrid, prev.count == candidateGridBuffer.count, !prev.isEmpty {
                var sumAbsDiff = 0
                var maxAbsDiff = 0
                for i in 0..<prev.count {
                    let diff = abs(Int(candidateGridBuffer[i]) - Int(prev[i]))
                    sumAbsDiff += diff
                    if diff > maxAbsDiff { maxAbsDiff = diff }
                }
                let meanAbsDiff = Double(sumAbsDiff) / Double(prev.count)
                if meanAbsDiff < 0.35 && maxAbsDiff <= 3 {
                    pendingTailSample = sampleBuffer
                    return false
                }
            }
            previousSampleGrid = candidateGridBuffer
        }

        pendingTailSample = nil
        lastEmittedPTS = pts
        return true
    }

    /// Returns a skipped final static frame (if any) so clip end timestamps stay accurate.
    func takePendingTailSample() -> CMSampleBuffer? {
        defer { pendingTailSample = nil }
        return pendingTailSample
    }

    func resetForNewPass() {
        lastEmittedPTS = nil
        previousSampleGrid = nil
        pendingTailSample = nil
    }

    private func sampleLumaGrid(pixelBuffer: CVPixelBuffer, into grid: inout [UInt8]) {
        let targetCount = gridWidth * gridHeight
        if grid.count != targetCount {
            grid = [UInt8](repeating: 0, count: targetCount)
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let planeCount = CVPixelBufferGetPlaneCount(pixelBuffer)
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let basePtr: UnsafeMutablePointer<UInt8>?
        let is10Bit = CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

        if planeCount > 0 {
            width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            basePtr = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt8.self)
        } else {
            width = CVPixelBufferGetWidth(pixelBuffer)
            height = CVPixelBufferGetHeight(pixelBuffer)
            bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            basePtr = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self)
        }
        guard let ptr = basePtr, width > 0, height > 0 else { return }

        var idx = 0
        for gy in 0..<gridHeight {
            let y = min(height - 1, (gy * height) / gridHeight)
            let rowStart = y * bytesPerRow
            for gx in 0..<gridWidth {
                let x = min(width - 1, (gx * width) / gridWidth)
                if is10Bit {
                    // Little-endian 16-bit P010 value; high byte carries top 8 bits of luma.
                    grid[idx] = ptr[rowStart + x * 2 + 1]
                } else if planeCount > 0 {
                    grid[idx] = ptr[rowStart + x]
                } else {
                    // 32BGRA fallback: approximate luma from G channel.
                    grid[idx] = ptr[rowStart + x * 4 + 1]
                }
                idx += 1
            }
        }
    }
}

enum HardwareVideoPipeline {
    static func transcode(
        asset: AVAsset,
        source: VideoSourceProfile,
        plan: VideoEncodingPlan,
        effectiveTimeRange: CMTimeRange,
        outputURL: URL,
        optimizeForNetworkUse: Bool = true,
        cancellation: VideoTranscoderCancellation?,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws {
        guard cancellation?.isCancelled != true, !Task.isCancelled else {
            throw VideoTranscodingError.cancelled
        }

        let fileManager = FileManager.default
        let outputDirectory = outputURL.deletingLastPathComponent()
        let tempPrefix = outputURL.lastPathComponent + ".sb-"
        let scratchDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("dropsqueeze-avwriter-\(UUID().uuidString)", isDirectory: true)
        try? fileManager.createDirectory(at: scratchDirectory, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: scratchDirectory)
            if let leftovers = try? fileManager.contentsOfDirectory(atPath: outputDirectory.path) {
                for item in leftovers where item.hasPrefix(tempPrefix) {
                    try? fileManager.removeItem(at: outputDirectory.appendingPathComponent(item))
                }
            }
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = optimizeForNetworkUse
        writer.directoryForTemporaryFiles = scratchDirectory

        let targetVideoSize = plan.toneMapHDRToSDR ? plan.orientedOutputSize : plan.codedOutputSize
        var compressionProperties: [String: Any] = [
            AVVideoAllowFrameReorderingKey: plan.allowFrameReordering,
            AVVideoMaxKeyFrameIntervalDurationKey: plan.keyFrameIntervalSeconds
        ]

        switch plan.codec {
        case .h264:
            compressionProperties[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        case .hevc:
            if plan.preserveHDR10Bit {
                compressionProperties[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            } else {
                compressionProperties[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
            }
        }

        if #available(macOS 15.0, *) {
            compressionProperties[kVTCompressionPropertyKey_SpatialAdaptiveQPLevel as String] = kVTQPModulationLevel_Default
        }

        let isMultiPassRequested: Bool
        switch plan.rateControl {
        case .constantQuality(let quality):
            compressionProperties[AVVideoQualityKey] = quality
            isMultiPassRequested = false
        case .targetBitrate(let bitsPerSecond, let multiPass):
            compressionProperties[AVVideoAverageBitRateKey] = bitsPerSecond
            isMultiPassRequested = multiPass
        }

        var videoOutputSettings: [String: Any] = [
            AVVideoCodecKey: plan.codec.avCodecType,
            AVVideoWidthKey: Int(targetVideoSize.width),
            AVVideoHeightKey: Int(targetVideoSize.height),
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: compressionProperties
        ]

        if plan.preserveHDR10Bit,
           let primaries = source.colorPrimaries,
           let transfer = source.transferFunction,
           let matrix = source.yCbCrMatrix {
            videoOutputSettings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: primaries,
                AVVideoTransferFunctionKey: transfer,
                AVVideoYCbCrMatrixKey: matrix
            ]
        } else if plan.toneMapHDRToSDR {
            videoOutputSettings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        }

        guard writer.canApply(outputSettings: videoOutputSettings, forMediaType: .video) else {
            throw VideoTranscodingError.cannotCreateExport
        }

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoOutputSettings)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = plan.toneMapHDRToSDR ? .identity : source.preferredTransform
        videoInput.performsMultiPassEncodingIfSupported = isMultiPassRequested

        guard writer.canAdd(videoInput) else {
            throw VideoTranscodingError.cannotCreateExport
        }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        var resolvedAudioChannels = plan.audioChannels
        var audioTracks: [AVAssetTrack] = []
        if plan.includeAudio && source.hasAudio {
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
            if !audioTracks.isEmpty {
                let candidateAudioSettings: [[String: Any]] = [
                    [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44_100,
                        AVNumberOfChannelsKey: plan.audioChannels,
                        AVEncoderBitRateKey: plan.audioBitrate
                    ],
                    [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44_100,
                        AVNumberOfChannelsKey: 2,
                        AVEncoderBitRateKey: 96_000
                    ],
                    [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44_100,
                        AVNumberOfChannelsKey: 1,
                        AVEncoderBitRateKey: 64_000
                    ]
                ]
                for candidate in candidateAudioSettings where writer.canApply(outputSettings: candidate, forMediaType: .audio) {
                    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: candidate)
                    input.expectsMediaDataInRealTime = false
                    if writer.canAdd(input) {
                        writer.add(input)
                        audioInput = input
                        resolvedAudioChannels = (candidate[AVNumberOfChannelsKey] as? Int) ?? plan.audioChannels
                        break
                    }
                }
                guard audioInput != nil else {
                    throw VideoTranscodingError.cannotCreateExport
                }
            }
        }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let primaryVideoTrack = videoTracks.first else {
            throw VideoTranscodingError.cannotCreateExport
        }

        let hdrToneMapComposition: AVMutableVideoComposition?
        if plan.toneMapHDRToSDR {
            let comp = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
            comp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            comp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            comp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            hdrToneMapComposition = comp
        } else {
            hdrToneMapComposition = nil
        }

        let stateBox = PipelineStateBox()

        let cancelToken = cancellation?.registerCancelHandler {
            stateBox.cancel()
        }
        defer {
            if let cancelToken { cancellation?.unregisterCancelHandler(cancelToken) }
        }

        guard writer.startWriting() else {
            throw VideoTranscodingError.exportFailed(writer.error?.localizedDescription ?? "无法启动视频编码")
        }
        writer.startSession(atSourceTime: effectiveTimeRange.start)

        let videoQueue = DispatchQueue(label: "com.muzi.dropsqueeze.video.pipeline.video", qos: .utility)
        let audioQueue = DispatchQueue(label: "com.muzi.dropsqueeze.video.pipeline.audio", qos: .utility)

        let completionGroup = DispatchGroup()

        if let audioInput, !audioTracks.isEmpty {
            completionGroup.enter()
            let audioCoord = TrackFinishCoordinator(queue: audioQueue, input: audioInput, group: completionGroup)
            let audioOutputSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: resolvedAudioChannels,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            do {
                let audioReader = try AVAssetReader(asset: asset)
                audioReader.timeRange = effectiveTimeRange
                let audioOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: audioOutputSettings)
                audioOutput.alwaysCopiesSampleData = false
                guard audioReader.canAdd(audioOutput) else {
                    throw VideoTranscodingError.cannotCreateExport
                }
                audioReader.add(audioOutput)
                guard audioReader.startReading() else {
                    throw VideoTranscodingError.exportFailed(audioReader.error?.localizedDescription ?? "无法读取音频")
                }
                audioCoord.setActiveReader(audioReader)
                stateBox.registerAbortHandler {
                    audioCoord.dispatchFinish()
                }

                audioInput.requestMediaDataWhenReady(on: audioQueue) {
                    guard !audioCoord.isFinished else { return }
                    if stateBox.isCancelled || cancellation?.isCancelled == true || stateBox.error != nil || writer.status == .failed || writer.status == .cancelled {
                        audioCoord.finishOnQueue()
                        return
                    }
                    while audioInput.isReadyForMoreMediaData {
                        if stateBox.isCancelled || cancellation?.isCancelled == true || stateBox.error != nil || writer.status == .failed || writer.status == .cancelled {
                            audioCoord.finishOnQueue()
                            return
                        }
                        let shouldContinue = autoreleasepool { () -> Bool in
                            if let buffer = audioOutput.copyNextSampleBuffer() {
                                if !audioInput.append(buffer) {
                                    stateBox.setErrorIfNil(VideoTranscodingError.exportFailed(writer.error?.localizedDescription ?? "无法写入音频"))
                                    audioCoord.finishOnQueue()
                                    return false
                                }
                                return true
                            } else {
                                if audioReader.status == .failed, let err = audioReader.error {
                                    stateBox.setErrorIfNil(VideoTranscodingError.exportFailed(err.localizedDescription))
                                }
                                audioCoord.finishOnQueue()
                                return false
                            }
                        }
                        if !shouldContinue { return }
                    }
                }
            } catch {
                stateBox.setErrorIfNil(error)
                audioQueue.async {
                    audioCoord.finishOnQueue()
                }
            }
        }

        completionGroup.enter()
        let videoCoord = TrackFinishCoordinator(queue: videoQueue, input: videoInput, group: completionGroup)
        stateBox.registerAbortHandler {
            videoCoord.dispatchFinish()
        }
        let expectsMultiPass = videoInput.canPerformMultiplePasses
        let pixelFormat = plan.preserveHDR10Bit
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let frameFilter = FrameRateAndStaticFilter(
            maxFrameRate: plan.maxFrameRate,
            deduplicateStatic: plan.enableStaticFrameDeduplication
        )
        let effectiveDuration = max(0.01, effectiveTimeRange.duration.seconds)
        let effectiveStart = effectiveTimeRange.start.seconds

        @Sendable func makeVideoReaderOutput(for range: CMTimeRange) throws -> (AVAssetReader, AVAssetReaderOutput) {
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = range
            let outputSettings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(pixelFormat)
            ]
            let output: AVAssetReaderOutput
            if let hdrToneMapComposition {
                let compOutput = AVAssetReaderVideoCompositionOutput(
                    videoTracks: [primaryVideoTrack],
                    videoSettings: outputSettings
                )
                compOutput.videoComposition = hdrToneMapComposition
                output = compOutput
            } else {
                output = AVAssetReaderTrackOutput(track: primaryVideoTrack, outputSettings: outputSettings)
            }
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                throw VideoTranscodingError.cannotCreateExport
            }
            reader.add(output)
            guard reader.startReading() else {
                throw VideoTranscodingError.exportFailed(reader.error?.localizedDescription ?? "无法读取视频画面")
            }
            return (reader, output)
        }

        if expectsMultiPass {
            let passBox = PassProgressBox()

            videoInput.respondToEachPassDescription(on: videoQueue) {
                guard !videoCoord.isFinished else { return }
                if stateBox.isCancelled || cancellation?.isCancelled == true || stateBox.error != nil || writer.status == .failed || writer.status == .cancelled {
                    videoCoord.finishOnQueue()
                    return
                }

                guard let passDescription = videoInput.currentPassDescription else {
                    videoCoord.finishOnQueue()
                    return
                }

                frameFilter.resetForNewPass()
                passBox.pendingRanges = passDescription.sourceTimeRanges.compactMap { value in
                    let intersected = CMTimeRangeGetIntersection(effectiveTimeRange, otherRange: value.timeRangeValue)
                    guard intersected.isValid, !intersected.isEmpty, intersected.duration.seconds > 0.001 else {
                        return nil
                    }
                    return intersected
                }
                if passBox.pendingRanges.isEmpty {
                    videoInput.markCurrentPassAsFinished()
                    passBox.passIndex += 1
                    return
                }
                passBox.rangeIndex = 0
                passBox.activeReader = nil
                passBox.activeOutput = nil
                videoCoord.setActiveReader(nil)

                let currentPass = passBox.passIndex
                passBox.passIndex += 1

                @Sendable func finishPassOrAdvance() -> Bool {
                    if let reader = passBox.activeReader {
                        videoCoord.setActiveReader(nil)
                        if reader.status == .failed, let err = reader.error {
                            stateBox.setErrorIfNil(VideoTranscodingError.exportFailed(err.localizedDescription))
                            passBox.activeReader = nil
                            passBox.activeOutput = nil
                            videoCoord.finishOnQueue()
                            return false
                        }
                    }
                    passBox.activeReader = nil
                    passBox.activeOutput = nil

                    while passBox.rangeIndex < passBox.pendingRanges.count {
                        let range = passBox.pendingRanges[passBox.rangeIndex]
                        passBox.rangeIndex += 1
                        do {
                            let (reader, output) = try makeVideoReaderOutput(for: range)
                            passBox.activeReader = reader
                            passBox.activeOutput = output
                            videoCoord.setActiveReader(reader)
                            return true
                        } catch {
                            stateBox.setErrorIfNil(error)
                            videoCoord.finishOnQueue()
                            return false
                        }
                    }

                    videoInput.markCurrentPassAsFinished()
                    return false
                }

                videoInput.requestMediaDataWhenReady(on: videoQueue) {
                    guard !videoCoord.isFinished else { return }
                    if stateBox.isCancelled || cancellation?.isCancelled == true || stateBox.error != nil || writer.status == .failed || writer.status == .cancelled {
                        videoCoord.finishOnQueue()
                        return
                    }
                    while videoInput.isReadyForMoreMediaData {
                        if stateBox.isCancelled || cancellation?.isCancelled == true || stateBox.error != nil || writer.status == .failed || writer.status == .cancelled {
                            videoCoord.finishOnQueue()
                            return
                        }

                        if passBox.activeOutput == nil {
                            if !finishPassOrAdvance() { return }
                        }

                        guard let output = passBox.activeOutput else { return }
                        let shouldContinue = autoreleasepool { () -> Bool in
                            if let buffer = output.copyNextSampleBuffer() {
                                if frameFilter.shouldEmit(sampleBuffer: buffer) {
                                    if !videoInput.append(buffer) {
                                        stateBox.setErrorIfNil(VideoTranscodingError.exportFailed(writer.error?.localizedDescription ?? "无法写入视频帧"))
                                        videoCoord.finishOnQueue()
                                        return false
                                    }
                                    let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                                    if pts.isFinite {
                                        let rawProgress = max(0, min(1, (pts - effectiveStart) / effectiveDuration))
                                        let weighted: Double
                                        if currentPass == 0 {
                                            weighted = rawProgress * 0.38
                                        } else {
                                            weighted = 0.38 + rawProgress * 0.58
                                        }
                                        onProgress?(weighted)
                                    }
                                }
                                return true
                            } else {
                                if let tail = frameFilter.takePendingTailSample(),
                                   videoInput.isReadyForMoreMediaData {
                                    if !videoInput.append(tail) {
                                        stateBox.setErrorIfNil(VideoTranscodingError.exportFailed(writer.error?.localizedDescription ?? "无法写入视频帧"))
                                        videoCoord.finishOnQueue()
                                        return false
                                    }
                                }
                                return finishPassOrAdvance()
                            }
                        }
                        if !shouldContinue { return }
                    }
                }
            }
        } else {
            do {
                let (videoReader, videoOutput) = try makeVideoReaderOutput(for: effectiveTimeRange)
                videoCoord.setActiveReader(videoReader)
                videoInput.requestMediaDataWhenReady(on: videoQueue) {
                    guard !videoCoord.isFinished else { return }
                    if stateBox.isCancelled || cancellation?.isCancelled == true || stateBox.error != nil || writer.status == .failed || writer.status == .cancelled {
                        videoCoord.finishOnQueue()
                        return
                    }
                    while videoInput.isReadyForMoreMediaData {
                        if stateBox.isCancelled || cancellation?.isCancelled == true || stateBox.error != nil || writer.status == .failed || writer.status == .cancelled {
                            videoCoord.finishOnQueue()
                            return
                        }
                        let shouldContinue = autoreleasepool { () -> Bool in
                            if let buffer = videoOutput.copyNextSampleBuffer() {
                                if frameFilter.shouldEmit(sampleBuffer: buffer) {
                                    if !videoInput.append(buffer) {
                                        stateBox.setErrorIfNil(VideoTranscodingError.exportFailed(writer.error?.localizedDescription ?? "无法写入视频帧"))
                                        videoCoord.finishOnQueue()
                                        return false
                                    }
                                    let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                                    if pts.isFinite {
                                        let rawProgress = max(0, min(1, (pts - effectiveStart) / effectiveDuration))
                                        onProgress?(rawProgress * 0.96)
                                    }
                                }
                                return true
                            } else {
                                if let tail = frameFilter.takePendingTailSample(),
                                   videoInput.isReadyForMoreMediaData {
                                    if !videoInput.append(tail) {
                                        stateBox.setErrorIfNil(VideoTranscodingError.exportFailed(writer.error?.localizedDescription ?? "无法写入视频帧"))
                                        videoCoord.finishOnQueue()
                                        return false
                                    }
                                }
                                if videoReader.status == .failed, let err = videoReader.error {
                                    stateBox.setErrorIfNil(VideoTranscodingError.exportFailed(err.localizedDescription))
                                }
                                videoCoord.finishOnQueue()
                                return false
                            }
                        }
                        if !shouldContinue { return }
                    }
                }
            } catch {
                stateBox.setErrorIfNil(error)
                videoQueue.async {
                    videoCoord.finishOnQueue()
                }
            }
        }

        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                completionGroup.notify(queue: DispatchQueue.global(qos: .utility)) {
                    continuation.resume()
                }
            }
        } onCancel: {
            stateBox.cancel()
        }

        if stateBox.isCancelled || cancellation?.isCancelled == true || Task.isCancelled {
            writer.cancelWriting()
            throw VideoTranscodingError.cancelled
        }

        if let recordedError = stateBox.error {
            writer.cancelWriting()
            throw recordedError
        }

        guard writer.status == .writing else {
            throw VideoTranscodingError.exportFailed(writer.error?.localizedDescription ?? "视频转码未能完成")
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }

        if stateBox.isCancelled || cancellation?.isCancelled == true || writer.status == .cancelled {
            throw VideoTranscodingError.cancelled
        }
        guard writer.status == .completed else {
            throw VideoTranscodingError.exportFailed(writer.error?.localizedDescription ?? "视频转码未能完成")
        }
    }
}
