import AVFoundation
import CoreMedia
import Foundation

enum SourceVideoCodecType: String, Sendable, Equatable {
    case h264
    case hevc
    case proRes
    case other
}

struct VideoSourceProfile: Sendable {
    let url: URL
    let fileSizeBytes: Int64
    let durationSeconds: Double
    let effectiveDurationSeconds: Double
    let naturalSize: CGSize
    let orientedSize: CGSize
    let preferredTransform: CGAffineTransform
    let nominalFrameRate: Double
    let sourceVideoBitrate: Double?
    let sourceCodec: SourceVideoCodecType
    let isHDR: Bool
    let colorPrimaries: String?
    let transferFunction: String?
    let yCbCrMatrix: String?
    let hasAudio: Bool
    let audioChannelCount: Int
    let sourceAudioBitrate: Double?
    let isLikelyScreenRecording: Bool
}

enum VideoInspector {
    private static let screenRecordingKeywords: [String] = [
        "screen recording",
        "screen-recording",
        "屏幕录制",
        "录屏",
        "螢幕錄製",
        "螢幕錄影",
        "螢幕錄屏",
        "画面収録",
        "スクリーン収録",
        "화면 기록"
    ]

    static func inspect(
        asset: AVAsset,
        url: URL,
        fileSizeBytes: Int64,
        trimRange: VideoTrimRange?
    ) async throws -> VideoSourceProfile {
        let duration = try await asset.load(.duration)
        let durationSeconds = duration.seconds
        guard durationSeconds.isFinite, durationSeconds > 0 else {
            throw VideoTranscodingError.cannotCreateExport
        }
        let effectiveDurationSeconds = trimRange?.durationSeconds ?? durationSeconds
        guard effectiveDurationSeconds.isFinite, effectiveDurationSeconds > 0 else {
            throw VideoTranscodingError.cannotCreateExport
        }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let primaryVideoTrack = videoTracks.first else {
            throw VideoTranscodingError.cannotCreateExport
        }

        let naturalSize = try await primaryVideoTrack.load(.naturalSize)
        let preferredTransform = try await primaryVideoTrack.load(.preferredTransform)
        let orientedBounds = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let orientedSize = CGSize(width: abs(orientedBounds.width), height: abs(orientedBounds.height))
        guard naturalSize.width.isFinite, naturalSize.height.isFinite,
              orientedSize.width.isFinite, orientedSize.height.isFinite,
              naturalSize.width > 0, naturalSize.height > 0,
              orientedSize.width > 0, orientedSize.height > 0,
              max(naturalSize.width, naturalSize.height) <= 32_768,
              max(orientedSize.width, orientedSize.height) <= 32_768 else {
            throw VideoTranscodingError.cannotCreateExport
        }

        let nominalRate = Double(try await primaryVideoTrack.load(.nominalFrameRate))
        let nominalFrameRate = (nominalRate.isFinite && nominalRate > 0) ? min(nominalRate, 240.0) : 30.0

        let estimatedVideoDataRate = Double(try await primaryVideoTrack.load(.estimatedDataRate))
        let sourceVideoBitrate = (estimatedVideoDataRate.isFinite && estimatedVideoDataRate > 0)
            ? min(estimatedVideoDataRate, 1_000_000_000.0)
            : nil

        let formatDescriptions = try await primaryVideoTrack.load(.formatDescriptions)
        var sourceCodec: SourceVideoCodecType = .other
        var isHDR = false
        var colorPrimaries: String?
        var transferFunction: String?
        var yCbCrMatrix: String?

        if let description = formatDescriptions.first {
            sourceCodec = codecType(from: CMFormatDescriptionGetMediaSubType(description))
            let extensions = CMFormatDescriptionGetExtensions(description) as? [CFString: Any]
            colorPrimaries = extensions?[kCMFormatDescriptionExtension_ColorPrimaries] as? String
            transferFunction = extensions?[kCMFormatDescriptionExtension_TransferFunction] as? String
            yCbCrMatrix = extensions?[kCMFormatDescriptionExtension_YCbCrMatrix] as? String

            if let transfer = transferFunction {
                let pq = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String
                let hlg = kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String
                if transfer == pq || transfer == hlg {
                    isHDR = true
                }
            }
            if !isHDR, let primaries = colorPrimaries,
               primaries == (kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String) {
                isHDR = true
            }
        }

        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let hasAudio = !audioTracks.isEmpty
        var audioChannelCount = 0
        var sourceAudioBitrate: Double?
        if let primaryAudio = audioTracks.first {
            let rate = Double(try await primaryAudio.load(.estimatedDataRate))
            if rate.isFinite && rate > 0 {
                sourceAudioBitrate = min(rate, 10_000_000.0)
            }
            let audioFormats = try await primaryAudio.load(.formatDescriptions)
            if let audioDesc = audioFormats.first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(audioDesc) {
                audioChannelCount = max(1, Int(asbd.pointee.mChannelsPerFrame))
            } else {
                audioChannelCount = 2
            }
        }

        let lowerName = url.deletingPathExtension().lastPathComponent.lowercased()
        let matchesKeyword = screenRecordingKeywords.contains(where: lowerName.contains)
        let isMacDisplayDimensions = max(orientedSize.width, orientedSize.height) >= 2200
            && Int(orientedSize.width) != 3840 && Int(orientedSize.width) != 4096
            && Int(orientedSize.height) != 2160
        let isLikelyScreenRecording = matchesKeyword || (isMacDisplayDimensions && !isHDR)

        return VideoSourceProfile(
            url: url,
            fileSizeBytes: fileSizeBytes,
            durationSeconds: durationSeconds,
            effectiveDurationSeconds: effectiveDurationSeconds,
            naturalSize: naturalSize,
            orientedSize: orientedSize,
            preferredTransform: preferredTransform,
            nominalFrameRate: nominalFrameRate,
            sourceVideoBitrate: sourceVideoBitrate,
            sourceCodec: sourceCodec,
            isHDR: isHDR,
            colorPrimaries: colorPrimaries,
            transferFunction: transferFunction,
            yCbCrMatrix: yCbCrMatrix,
            hasAudio: hasAudio,
            audioChannelCount: audioChannelCount,
            sourceAudioBitrate: sourceAudioBitrate,
            isLikelyScreenRecording: isLikelyScreenRecording
        )
    }

    private static func codecType(from subtype: FourCharCode) -> SourceVideoCodecType {
        let bytes: [UInt8] = [
            UInt8((subtype >> 24) & 0xff),
            UInt8((subtype >> 16) & 0xff),
            UInt8((subtype >> 8) & 0xff),
            UInt8(subtype & 0xff)
        ]
        let fourCC = String(bytes: bytes, encoding: .ascii)?.lowercased() ?? ""
        switch fourCC {
        case "avc1", "avc3":
            return .h264
        case "hvc1", "hev1":
            return .hevc
        case "apch", "apcn", "apcs", "apco", "ap4h", "ap4x":
            return .proRes
        default:
            return .other
        }
    }
}
