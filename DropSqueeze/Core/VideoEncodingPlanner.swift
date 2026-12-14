import AVFoundation
import Foundation

enum ResolvedVideoCodec: Sendable, Equatable {
    case h264
    case hevc

    var avCodecType: AVVideoCodecType {
        switch self {
        case .h264: return .h264
        case .hevc: return .hevc
        }
    }
}

enum VideoRateControl: Sendable, Equatable {
    case constantQuality(Double)
    case targetBitrate(bitsPerSecond: Int, multiPass: Bool)
}

struct VideoEncodingPlan: Sendable {
    let codec: ResolvedVideoCodec
    let codedOutputSize: CGSize
    let orientedOutputSize: CGSize
    let rateControl: VideoRateControl
    let maxFrameRate: Double?
    let keyFrameIntervalSeconds: Double
    let allowFrameReordering: Bool
    let preserveHDR10Bit: Bool
    let toneMapHDRToSDR: Bool
    let includeAudio: Bool
    let audioBitrate: Int
    let audioChannels: Int
    let enableStaticFrameDeduplication: Bool
}

enum VideoEncodingPlanner {
    static func plan(
        source: VideoSourceProfile,
        preset: VideoOutputPreset,
        codecPreference: VideoCodecPreference,
        bitrateTarget: VideoBitrateTarget,
        maximumFrameRate: VideoFrameRate,
        includesAudio: Bool,
        strictFileLengthLimit: Int64?,
        requiresSmallerOutput: Bool,
        qualityOverride: Double? = nil,
        enableStaticFrameDeduplication: Bool = false
    ) -> VideoEncodingPlan {
        let codec = resolveCodec(source: source, preference: codecPreference)
        let effectiveIncludeAudio = includesAudio && source.hasAudio

        let rateControl: VideoRateControl
        let audioBitrate: Int
        let audioChannels: Int
        let maxLongSide: CGFloat
        let maxShortSide: CGFloat

        if let strictFileLengthLimit, strictFileLengthLimit > 0 {
            let duration = max(0.25, source.effectiveDurationSeconds)
            // Reserve 7% headroom for MP4 container atoms and VBR overshoot.
            let totalBps = Double(strictFileLengthLimit) * 0.93 * 8.0 / duration
            if effectiveIncludeAudio {
                let targetAudio = selectAudioParameters(
                    totalBps: totalBps,
                    source: source,
                    isTightBudget: true
                )
                audioBitrate = targetAudio.bitrate
                audioChannels = targetAudio.channels
            } else {
                audioBitrate = 0
                audioChannels = 0
            }
            var rawVideoBps = min(200_000_000.0, max(120_000.0, totalBps - Double(audioBitrate)))
            if bitrateTarget != .automatic {
                rawVideoBps = min(rawVideoBps, Double(bitrateTarget.rawValue * 1_000))
            }
            if requiresSmallerOutput, let sourceVideoBps = source.sourceVideoBitrate, sourceVideoBps > 150_000 {
                rawVideoBps = min(rawVideoBps, max(120_000.0, sourceVideoBps * 0.90))
            }
            let videoBps = clampedInt(rawVideoBps.rounded(.down), min: 120_000, max: 200_000_000)
            rateControl = .targetBitrate(bitsPerSecond: videoBps, multiPass: true)

            let adaptiveCaps = adaptiveDimensionCap(forVideoBitrate: videoBps, codec: codec)
            let presetCaps = presetDimensionCap(for: preset, hasStrictLimit: true)
            maxLongSide = min(adaptiveCaps.longSide, presetCaps.longSide)
            maxShortSide = min(adaptiveCaps.shortSide, presetCaps.shortSide)
        } else {
            let presetCaps = presetDimensionCap(for: preset, hasStrictLimit: false)
            maxLongSide = presetCaps.longSide
            maxShortSide = presetCaps.shortSide

            if effectiveIncludeAudio {
                let standardAudioBps: Int
                if source.isLikelyScreenRecording || bitrateTarget == .economy {
                    standardAudioBps = 64_000
                } else if bitrateTarget == .highQuality {
                    standardAudioBps = 128_000
                } else {
                    standardAudioBps = 96_000
                }
                let cappedSourceAudio = source.sourceAudioBitrate.map { clampedInt($0.rounded(), min: 32_000, max: 512_000) }
                audioBitrate = cappedSourceAudio.map { min(standardAudioBps, $0) } ?? standardAudioBps
                audioChannels = (source.audioChannelCount == 1 || audioBitrate < 64_000 || (audioBitrate <= 64_000 && source.isLikelyScreenRecording))
                    ? 1
                    : min(2, max(1, source.audioChannelCount))
            } else {
                audioBitrate = 0
                audioChannels = 0
            }

            if bitrateTarget != .automatic {
                var targetBps = bitrateTarget.rawValue * 1_000
                if requiresSmallerOutput, let sourceVideoBps = source.sourceVideoBitrate, sourceVideoBps > 150_000 {
                    let cappedSourceBps = clampedInt((sourceVideoBps * 0.90).rounded(.down), min: 120_000, max: 200_000_000)
                    targetBps = min(targetBps, cappedSourceBps)
                }
                rateControl = .targetBitrate(bitsPerSecond: targetBps, multiPass: false)
            } else {
                let quality = qualityOverride ?? defaultQuality(
                    preset: preset,
                    codec: codec,
                    isScreenRecording: source.isLikelyScreenRecording
                )
                rateControl = .constantQuality(min(0.90, max(0.25, quality)))
            }
        }

        let (codedSize, orientedSize) = computeScaledSizes(
            naturalSize: source.naturalSize,
            orientedSize: source.orientedSize,
            maxLongSide: maxLongSide,
            maxShortSide: maxShortSide
        )

        let maxFrameRate: Double?
        if maximumFrameRate == .original {
            maxFrameRate = nil
        } else {
            let limit = Double(maximumFrameRate.rawValue)
            maxFrameRate = source.nominalFrameRate > limit + 0.5 ? limit : nil
        }

        let preserveHDR10Bit = source.isHDR && codec == .hevc
        let toneMapHDRToSDR = source.isHDR && codec == .h264
        let shouldDeduplicateStatic = enableStaticFrameDeduplication
            || source.isLikelyScreenRecording
            || (bitrateTarget == .automatic && strictFileLengthLimit == nil)

        return VideoEncodingPlan(
            codec: codec,
            codedOutputSize: codedSize,
            orientedOutputSize: orientedSize,
            rateControl: rateControl,
            maxFrameRate: maxFrameRate,
            keyFrameIntervalSeconds: source.isLikelyScreenRecording ? 8.0 : 4.0,
            allowFrameReordering: true,
            preserveHDR10Bit: preserveHDR10Bit,
            toneMapHDRToSDR: toneMapHDRToSDR,
            includeAudio: effectiveIncludeAudio,
            audioBitrate: audioBitrate,
            audioChannels: audioChannels,
            enableStaticFrameDeduplication: shouldDeduplicateStatic
        )
    }

    static func correctiveBitratePlan(
        from previous: VideoEncodingPlan,
        source: VideoSourceProfile,
        strictFileLengthLimit: Int64,
        actualBytes: Int64
    ) -> VideoEncodingPlan? {
        guard case .targetBitrate(let currentVideoBps, _) = previous.rateControl,
              actualBytes > 0 else {
            return nil
        }
        let ratio = (Double(strictFileLengthLimit) / Double(actualBytes)) * 0.88
        let newVideoBps = clampedInt((Double(currentVideoBps) * ratio).rounded(.down), min: 90_000, max: 200_000_000)
        guard newVideoBps < currentVideoBps else { return nil }

        let adaptiveCaps = adaptiveDimensionCap(forVideoBitrate: newVideoBps, codec: previous.codec)
        let (codedSize, orientedSize) = computeScaledSizes(
            naturalSize: source.naturalSize,
            orientedSize: source.orientedSize,
            maxLongSide: min(adaptiveCaps.longSide, max(previous.orientedOutputSize.width, previous.orientedOutputSize.height)),
            maxShortSide: min(adaptiveCaps.shortSide, min(previous.orientedOutputSize.width, previous.orientedOutputSize.height))
        )

        let reducedAudioBitrate = previous.includeAudio
            ? min(previous.audioBitrate, newVideoBps < 450_000 ? 48_000 : 64_000)
            : 0
        let reducedAudioChannels = (previous.includeAudio && (newVideoBps < 450_000 || reducedAudioBitrate < 64_000))
            ? 1
            : previous.audioChannels

        return VideoEncodingPlan(
            codec: previous.codec,
            codedOutputSize: codedSize,
            orientedOutputSize: orientedSize,
            rateControl: .targetBitrate(bitsPerSecond: newVideoBps, multiPass: true),
            maxFrameRate: previous.maxFrameRate,
            keyFrameIntervalSeconds: previous.keyFrameIntervalSeconds,
            allowFrameReordering: previous.allowFrameReordering,
            preserveHDR10Bit: previous.preserveHDR10Bit,
            toneMapHDRToSDR: previous.toneMapHDRToSDR,
            includeAudio: previous.includeAudio,
            audioBitrate: reducedAudioBitrate,
            audioChannels: reducedAudioChannels,
            enableStaticFrameDeduplication: previous.enableStaticFrameDeduplication
        )
    }

    static func defaultQuality(
        preset: VideoOutputPreset,
        codec: ResolvedVideoCodec,
        isScreenRecording: Bool
    ) -> Double {
        let base: Double
        switch (codec, preset) {
        case (.hevc, .high1080p): base = 0.56
        case (.hevc, .standard720p), (.hevc, .share25MB): base = 0.48
        case (.hevc, .compact10MB): base = 0.42
        case (.h264, .high1080p): base = 0.58
        case (.h264, .standard720p), (.h264, .share25MB): base = 0.50
        case (.h264, .compact10MB): base = 0.44
        }
        return isScreenRecording ? max(0.38, base - 0.03) : base
    }

    static func bitrateCapFallbackPlan(
        from previous: VideoEncodingPlan,
        source: VideoSourceProfile
    ) -> VideoEncodingPlan? {
        guard case .constantQuality = previous.rateControl else { return nil }
        let duration = max(0.25, source.effectiveDurationSeconds)
        let sourceTotalBps = Double(source.fileSizeBytes) * 8.0 / duration
        let audioBps = previous.includeAudio ? Double(previous.audioBitrate) : 0
        let availableSourceVideoBps = max(0, sourceTotalBps - audioBps)

        let pixels = Double(previous.orientedOutputSize.width * previous.orientedOutputSize.height)
        let fpsScale = min(2.0, max(0.5, (previous.maxFrameRate ?? source.nominalFrameRate) / 30.0))
        let minWorthwhileVideoBps = max(250_000.0, pixels * (previous.codec == .hevc ? 0.65 : 1.0) * fpsScale)
        let reasonableCeilingBps = reasonableVideoBitrateCeiling(plan: previous, source: source)

        let targetVideoBps = clampedInt(
            min(availableSourceVideoBps * 0.72, reasonableCeilingBps).rounded(.down),
            min: 0,
            max: 200_000_000
        )
        guard Double(targetVideoBps) >= minWorthwhileVideoBps else {
            return nil
        }

        return VideoEncodingPlan(
            codec: previous.codec,
            codedOutputSize: previous.codedOutputSize,
            orientedOutputSize: previous.orientedOutputSize,
            rateControl: .targetBitrate(bitsPerSecond: targetVideoBps, multiPass: false),
            maxFrameRate: previous.maxFrameRate,
            keyFrameIntervalSeconds: previous.keyFrameIntervalSeconds,
            allowFrameReordering: previous.allowFrameReordering,
            preserveHDR10Bit: previous.preserveHDR10Bit,
            toneMapHDRToSDR: previous.toneMapHDRToSDR,
            includeAudio: previous.includeAudio,
            audioBitrate: previous.audioBitrate,
            audioChannels: previous.audioChannels,
            enableStaticFrameDeduplication: previous.enableStaticFrameDeduplication
        )
    }

    static func reasonableVideoBitrateCeiling(
        plan: VideoEncodingPlan,
        source: VideoSourceProfile
    ) -> Double {
        let pixels = Double(plan.orientedOutputSize.width * plan.orientedOutputSize.height)
        let fpsScale = min(2.0, max(0.5, (plan.maxFrameRate ?? source.nominalFrameRate) / 30.0))
        return max(900_000.0, pixels * (plan.codec == .hevc ? 2.2 : 3.4) * fpsScale)
    }

    static func isSourceBitrateBloated(
        sourceTotalBps: Double,
        plan: VideoEncodingPlan,
        source: VideoSourceProfile
    ) -> Bool {
        let ceiling = reasonableVideoBitrateCeiling(plan: plan, source: source)
        let audioBps = plan.includeAudio ? Double(plan.audioBitrate) : 0
        return (sourceTotalBps - audioBps) > ceiling
    }

    private static func resolveCodec(
        source: VideoSourceProfile,
        preference: VideoCodecPreference
    ) -> ResolvedVideoCodec {
        switch preference {
        case .h264:
            return .h264
        case .hevc:
            return .hevc
        case .automatic:
            return (source.isHDR || source.sourceCodec == .hevc) ? .hevc : .h264
        }
    }

    private static func selectAudioParameters(
        totalBps: Double,
        source: VideoSourceProfile,
        isTightBudget: Bool
    ) -> (bitrate: Int, channels: Int) {
        let maxAudioBudget = clampedInt((totalBps * 0.20).rounded(.down), min: 32_000, max: 512_000)
        let desired: Int
        let channels: Int
        if totalBps < 600_000 {
            desired = 48_000
            channels = 1
        } else if totalBps < 1_800_000 || source.isLikelyScreenRecording {
            desired = 64_000
            channels = (isTightBudget && totalBps < 1_000_000) || source.audioChannelCount == 1 ? 1 : min(2, max(1, source.audioChannelCount))
        } else {
            desired = 96_000
            channels = min(2, max(1, source.audioChannelCount))
        }
        let sourceCapped = source.sourceAudioBitrate.map { min(desired, clampedInt($0.rounded(), min: 32_000, max: 512_000)) } ?? desired
        let finalBitrate = max(32_000, min(sourceCapped, maxAudioBudget))
        let finalChannels = finalBitrate < 64_000 ? 1 : channels
        return (finalBitrate, finalChannels)
    }

    private static func clampedInt(_ value: Double, min minValue: Int, max maxValue: Int) -> Int {
        guard value.isFinite else { return minValue }
        let clamped = Swift.min(Double(maxValue), Swift.max(Double(minValue), value))
        return Int(clamped)
    }

    private static func adaptiveDimensionCap(
        forVideoBitrate videoBps: Int,
        codec: ResolvedVideoCodec
    ) -> (longSide: CGFloat, shortSide: CGFloat) {
        switch codec {
        case .hevc:
            if videoBps >= 1_800_000 { return (1920, 1080) }
            if videoBps >= 700_000 { return (1280, 720) }
            if videoBps >= 300_000 { return (960, 540) }
            return (640, 360)
        case .h264:
            if videoBps >= 2_800_000 { return (1920, 1080) }
            if videoBps >= 1_100_000 { return (1280, 720) }
            if videoBps >= 450_000 { return (960, 540) }
            return (640, 360)
        }
    }

    private static func presetDimensionCap(
        for preset: VideoOutputPreset,
        hasStrictLimit: Bool
    ) -> (longSide: CGFloat, shortSide: CGFloat) {
        switch preset {
        case .high1080p:
            return (1920, 1080)
        case .standard720p, .share25MB:
            return hasStrictLimit ? (1920, 1080) : (1280, 720)
        case .compact10MB:
            return (1280, 720)
        }
    }

    static func computeScaledSizes(
        naturalSize: CGSize,
        orientedSize: CGSize,
        maxLongSide: CGFloat,
        maxShortSide: CGFloat
    ) -> (coded: CGSize, oriented: CGSize) {
        let sourceLong = max(orientedSize.width, orientedSize.height)
        let sourceShort = min(orientedSize.width, orientedSize.height)
        let scale = min(
            1.0,
            min(
                maxLongSide / max(sourceLong, 1),
                maxShortSide / max(sourceShort, 1)
            )
        )

        func evenRounded(_ value: CGFloat) -> CGFloat {
            let safeValue = value.isFinite ? Swift.min(32_768.0, Swift.max(2.0, value)) : 2.0
            let integer = max(2, Int(safeValue.rounded(.toNearestOrEven)))
            return CGFloat(integer & ~1)
        }

        let coded = CGSize(
            width: min(evenRounded(naturalSize.width), evenRounded(naturalSize.width * scale)),
            height: min(evenRounded(naturalSize.height), evenRounded(naturalSize.height * scale))
        )
        let oriented = CGSize(
            width: min(evenRounded(orientedSize.width), evenRounded(orientedSize.width * scale)),
            height: min(evenRounded(orientedSize.height), evenRounded(orientedSize.height * scale))
        )
        return (coded, oriented)
    }
}
