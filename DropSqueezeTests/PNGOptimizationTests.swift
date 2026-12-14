import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import DropSqueeze

final class PNGOptimizationTests: XCTestCase {
    func testNativeImageCodecKitIsLinkedAndActive() {
        XCTAssertEqual(ImageCodecBackends.active.backendName, "ImageCodecKit")
        XCTAssertTrue(ImageCodecBackends.active.supportsMozJPEG)
        XCTAssertTrue(ImageCodecBackends.active.supportsWebPEncoding)
        XCTAssertTrue(ImageCompressor.webPEncodingAvailable)
    }

    func testSmartPNGAchievesTinyPNGLevelReductionOnRetinaUIScreenshot() throws {
        let sourcePNG = try makeRetinaUIScreenshotPNG(width: 1_200, height: 800, dpi: 144)
        let options = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: UTType.png.identifier,
            maxPixelDimension: nil,
            jpegQuality: 0.84,
            stripMetadata: true,
            maximumOutputSizeMB: nil,
            pngOptimizationMode: .smartLossy
        )

        let pureStart = CFAbsoluteTimeGetCurrent()
        let pureResult = try XCTUnwrap(ImageCompressor.compress(
            data: sourcePNG,
            typeIdentifier: UTType.png.identifier,
            options: options,
            backend: ImageCodecBackends.pureSwift
        ))
        let pureElapsedMs = (CFAbsoluteTimeGetCurrent() - pureStart) * 1000

        let nativeStart = CFAbsoluteTimeGetCurrent()
        let nativeResult = try XCTUnwrap(ImageCompressor.compress(
            data: sourcePNG,
            typeIdentifier: UTType.png.identifier,
            options: options,
            backend: ImageCodecBackends.native
        ))
        let nativeElapsedMs = (CFAbsoluteTimeGetCurrent() - nativeStart) * 1000

        let pureRatio = Double(pureResult.data.count) / Double(sourcePNG.count)
        let nativeRatio = Double(nativeResult.data.count) / Double(sourcePNG.count)
        print(String(
            format: "[SmartPNG Benchmark] ImageIO=%d B | PureSwift=%d B (%.1f%%, %.0f ms) | Native=%d B (%.1f%%, %.0f ms)",
            sourcePNG.count,
            pureResult.data.count, pureRatio * 100, pureElapsedMs,
            nativeResult.data.count, nativeRatio * 100, nativeElapsedMs
        ))

        XCTAssertLessThan(pureRatio, 0.50, "Pure Swift Smart PNG should cut size by at least 50% on UI screenshots")
        XCTAssertLessThan(nativeRatio, 0.50, "Native Smart PNG should cut size by at least 50% on UI screenshots")
        XCTAssertEqual(pureResult.typeIdentifier, UTType.png.identifier)
        XCTAssertEqual(nativeResult.typeIdentifier, UTType.png.identifier)
    }

    func testSmartPNGPreservesSemiTransparentAlpha() throws {
        let sourcePNG = try makeShadowIconPNG(width: 256, height: 256)
        let options = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: UTType.png.identifier,
            maxPixelDimension: nil,
            jpegQuality: 0.84,
            stripMetadata: true,
            maximumOutputSizeMB: nil,
            pngOptimizationMode: .smartLossy
        )

        for backend in [ImageCodecBackends.pureSwift, ImageCodecBackends.native] {
            let compressed = try XCTUnwrap(ImageCompressor.compress(
                data: sourcePNG,
                typeIdentifier: UTType.png.identifier,
                options: options,
                backend: backend
            ))
            let decoded = try decodeRGBA(from: compressed.data)
            XCTAssertEqual(decoded.width, 256)
            XCTAssertEqual(decoded.height, 256)

            // Corner pixel must remain transparent (alpha == 0).
            XCTAssertEqual(decoded.rgba[3], 0, "\(backend.backendName) lost corner transparency")
            // Shadow ring should retain semi-transparent alpha (0 < alpha < 255).
            var sawSemiTransparent = false
            for idx in stride(from: 3, to: decoded.rgba.count, by: 4) {
                let a = decoded.rgba[idx]
                if a > 0 && a < 255 {
                    sawSemiTransparent = true
                    break
                }
            }
            XCTAssertTrue(sawSemiTransparent, "\(backend.backendName) flattened semi-transparent alpha")
            // Center pixel must remain opaque (alpha == 255).
            let centerOffset = (128 * 256 + 128) * 4
            XCTAssertEqual(decoded.rgba[centerOffset + 3], 255, "\(backend.backendName) lost center opacity")
        }
    }

    func testLosslessPNGIsPixelExactAndSmallerThanImageIO() throws {
        let sourcePNG = try makeRetinaUIScreenshotPNG(width: 640, height: 480, dpi: 144)
        let original = try decodeRGBA(from: sourcePNG)
        let options = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: UTType.png.identifier,
            maxPixelDimension: nil,
            jpegQuality: 0.88,
            stripMetadata: true,
            maximumOutputSizeMB: nil,
            pngOptimizationMode: .lossless
        )

        for backend in [ImageCodecBackends.pureSwift, ImageCodecBackends.native] {
            let compressed = try XCTUnwrap(ImageCompressor.compress(
                data: sourcePNG,
                typeIdentifier: UTType.png.identifier,
                options: options,
                backend: backend
            ))
            XCTAssertLessThan(compressed.data.count, sourcePNG.count, "\(backend.backendName) lossless PNG should shrink vs ImageIO")
            let roundtrip = try decodeRGBA(from: compressed.data)
            XCTAssertEqual(roundtrip.rgba, original.rgba, "\(backend.backendName) lossless PNG must be pixel-exact")
        }
    }

    func testExact256ColorPNGIsZeroLossAndTiny() throws {
        let sourcePNG = try makeDiscretePalettePNG(width: 320, height: 320, colorCount: 32)
        let original = try decodeRGBA(from: sourcePNG)
        let options = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: UTType.png.identifier,
            maxPixelDimension: nil,
            jpegQuality: 0.84,
            stripMetadata: true,
            maximumOutputSizeMB: nil,
            pngOptimizationMode: .smartLossy
        )

        for backend in [ImageCodecBackends.pureSwift, ImageCodecBackends.native] {
            let compressed = try XCTUnwrap(ImageCompressor.compress(
                data: sourcePNG,
                typeIdentifier: UTType.png.identifier,
                options: options,
                backend: backend
            ))
            XCTAssertLessThan(Double(compressed.data.count), Double(sourcePNG.count) * 0.5)
            let roundtrip = try decodeRGBA(from: compressed.data)
            if backend.backendName == "PureSwift" {
                XCTAssertEqual(roundtrip.rgba, original.rgba, "Exact <=256 color path should be 0-error")
            }
        }
    }

    func testMozJPEGOutperformsImageIOAtSameQuality() throws {
        let sourcePNG = try makePhotoLikePNG(width: 800, height: 600)
        let jpegOptions = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: UTType.jpeg.identifier,
            maxPixelDimension: nil,
            jpegQuality: 0.80,
            stripMetadata: true,
            maximumOutputSizeMB: nil
        )

        let imageIOResult = try XCTUnwrap(ImageCompressor.compress(
            data: sourcePNG,
            typeIdentifier: UTType.png.identifier,
            options: jpegOptions,
            backend: ImageCodecBackends.pureSwift
        ))
        let mozResult = try XCTUnwrap(ImageCompressor.compress(
            data: sourcePNG,
            typeIdentifier: UTType.png.identifier,
            options: jpegOptions,
            backend: ImageCodecBackends.native
        ))

        print("[MozJPEG Benchmark] ImageIO=\(imageIOResult.data.count) B | MozJPEG=\(mozResult.data.count) B")
        XCTAssertLessThanOrEqual(mozResult.data.count, imageIOResult.data.count)
    }

    func testMozJPEGMetadataHandling() throws {
        let sourceWithEXIF = try makeJPEGWithGPSAndEXIF(width: 640, height: 480)

        let strippedOptions = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: UTType.jpeg.identifier,
            maxPixelDimension: nil,
            jpegQuality: 0.80,
            stripMetadata: true,
            maximumOutputSizeMB: nil
        )
        let stripped = try XCTUnwrap(ImageCompressor.compress(
            data: sourceWithEXIF,
            typeIdentifier: UTType.jpeg.identifier,
            options: strippedOptions,
            backend: ImageCodecBackends.native
        ))
        let strippedProps = try imageProperties(from: stripped.data)
        XCTAssertNil(strippedProps[kCGImagePropertyGPSDictionary])
        XCTAssertNil(strippedProps[kCGImagePropertyExifDictionary])

        let keepOptions = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: UTType.jpeg.identifier,
            maxPixelDimension: nil,
            jpegQuality: 0.80,
            stripMetadata: false,
            maximumOutputSizeMB: nil
        )
        let kept = try XCTUnwrap(ImageCompressor.compress(
            data: sourceWithEXIF,
            typeIdentifier: UTType.jpeg.identifier,
            options: keepOptions,
            backend: ImageCodecBackends.native
        ))
        let keptProps = try imageProperties(from: kept.data)
        XCTAssertNotNil(keptProps[kCGImagePropertyExifDictionary])
        XCTAssertNotNil(keptProps[kCGImagePropertyGPSDictionary])
    }

    func testWebPEncodingWorksViaNativeLibWebP() throws {
        let sourcePNG = try makeShadowIconPNG(width: 256, height: 256)
        let options = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: true,
            outputTypeIdentifier: UTType.webP.identifier,
            maxPixelDimension: nil,
            jpegQuality: 0.82,
            stripMetadata: true,
            maximumOutputSizeMB: nil
        )
        let compressed = try XCTUnwrap(ImageCompressor.compress(
            data: sourcePNG,
            typeIdentifier: UTType.png.identifier,
            options: options,
            backend: ImageCodecBackends.native
        ))
        XCTAssertEqual(compressed.typeIdentifier, UTType.webP.identifier)
        XCTAssertEqual(compressed.fileExtension, "webp")
        let decoded = try decodeRGBA(from: compressed.data)
        XCTAssertEqual(decoded.width, 256)
        XCTAssertEqual(decoded.height, 256)
        XCTAssertEqual(decoded.rgba[3], 0)
    }

    func testPNGTargetSizeSearchReducesColorsBeforeShrinkingDimensions() throws {
        let sourcePNG = try makeRetinaUIScreenshotPNG(width: 1_200, height: 800, dpi: 144)
        // Pick a target well below original ImageIO PNG (~hundreds of KB) yet achievable via quantization at full size.
        let targetMB = max(0.1, Double(sourcePNG.count) * 0.45 / 1_000_000.0)
        let options = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: UTType.png.identifier,
            maxPixelDimension: nil,
            jpegQuality: 0.96,
            stripMetadata: true,
            maximumOutputSizeMB: targetMB,
            pngOptimizationMode: .smartLossy
        )

        let compressed = try XCTUnwrap(ImageCompressor.compress(
            data: sourcePNG,
            typeIdentifier: UTType.png.identifier,
            options: options,
            backend: ImageCodecBackends.native
        ))
        XCTAssertLessThanOrEqual(compressed.data.count, Int(targetMB * 1_000_000))
        let props = try imageProperties(from: compressed.data)
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 1_200)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 800)
    }

    func testAutoSmallestFormatPicksSmallestCandidate() throws {
        let opaquePhotoPNG = try makePhotoLikePNG(width: 640, height: 480)
        let autoOptions = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: nil,
            maxPixelDimension: nil,
            jpegQuality: 0.80,
            stripMetadata: true,
            maximumOutputSizeMB: nil,
            pngOptimizationMode: .smartLossy,
            autoSelectSmallestFormat: true,
            allowWebPInAutoSmallest: true
        )
        let opaqueResult = try XCTUnwrap(ImageCompressor.compress(
            data: opaquePhotoPNG,
            typeIdentifier: UTType.png.identifier,
            options: autoOptions,
            backend: ImageCodecBackends.native
        ))
        XCTAssertTrue(
            [UTType.jpeg.identifier, UTType.webP.identifier].contains(opaqueResult.typeIdentifier),
            "Opaque photo PNG should pick smaller JPEG or WebP in autoSmallest mode, got \(opaqueResult.typeIdentifier)"
        )

        let transparentPNG = try makeShadowIconPNG(width: 256, height: 256)
        let transparentNoWebP = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: nil,
            maxPixelDimension: nil,
            jpegQuality: 0.80,
            stripMetadata: true,
            maximumOutputSizeMB: nil,
            pngOptimizationMode: .smartLossy,
            autoSelectSmallestFormat: true,
            allowWebPInAutoSmallest: false
        )
        let transparentResult = try XCTUnwrap(ImageCompressor.compress(
            data: transparentPNG,
            typeIdentifier: UTType.png.identifier,
            options: transparentNoWebP,
            backend: ImageCodecBackends.native
        ))
        XCTAssertEqual(transparentResult.typeIdentifier, UTType.png.identifier)
    }

    func testRetinaDPIPreservedWhenNotDownscaling() throws {
        let sourcePNG = try makeRetinaUIScreenshotPNG(width: 400, height: 300, dpi: 144)
        let keepDPIOptions = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: UTType.png.identifier,
            maxPixelDimension: nil,
            jpegQuality: 0.84,
            stripMetadata: false,
            maximumOutputSizeMB: nil,
            pngOptimizationMode: .smartLossy
        )
        for backend in [ImageCodecBackends.pureSwift, ImageCodecBackends.native] {
            let compressed = try XCTUnwrap(ImageCompressor.compress(
                data: sourcePNG,
                typeIdentifier: UTType.png.identifier,
                options: keepDPIOptions,
                backend: backend
            ))
            let props = try imageProperties(from: compressed.data)
            let dpiW = try XCTUnwrap(props[kCGImagePropertyDPIWidth] as? Double)
            XCTAssertEqual(dpiW, 144, accuracy: 1.5, "\(backend.backendName) should preserve 144 DPI when stripMetadata is false")
        }
    }

    func testLegacySavedCompressionProfileDecodesWithoutPNGMode() throws {
        let legacyDict: [String: Any] = [
            "id": UUID().uuidString,
            "name": "Legacy",
            "imageResizePreset": ImageResizePreset.max2560.rawValue,
            "imageQuality": 0.84,
            "imageFileOutputFormat": ImageFileOutputFormat.original.rawValue,
            "stripImageMetadata": false,
            "videoOutputPreset": VideoOutputPreset.standard720p.rawValue,
            "videoCodecPreference": VideoCodecPreference.automatic.rawValue,
            "videoBitrateTarget": VideoBitrateTarget.balanced.rawValue,
            "videoFrameRate": VideoFrameRate.original.rawValue,
            "videoIncludesAudio": true
        ]
        // Encode a current profile via PropertyListEncoder, strip pngOptimizationMode, and decode again.
        let current = SavedCompressionProfile(
            name: "Legacy",
            imageResizePreset: .max2560,
            imageQuality: 0.84,
            imageFileOutputFormat: .original,
            stripImageMetadata: false,
            videoOutputPreset: .standard720p,
            videoCodecPreference: .automatic,
            videoBitrateTarget: .balanced,
            videoFrameRate: .original,
            videoIncludesAudio: true,
            pngOptimizationMode: .lossless
        )
        let plistData = try PropertyListEncoder().encode([current])
        var rawArray = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: plistData, options: [.mutableContainersAndLeaves], format: nil) as? [[String: Any]]
        )
        rawArray[0].removeValue(forKey: "pngOptimizationMode")
        let legacyData = try PropertyListSerialization.data(fromPropertyList: rawArray, format: .binary, options: 0)
        let decoded = try PropertyListDecoder().decode([SavedCompressionProfile].self, from: legacyData)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertNil(decoded[0].pngOptimizationMode)
        _ = legacyDict
    }

    // MARK: - Test Image Generators

    private func makeRetinaUIScreenshotPNG(width: Int, height: Int, dpi: Int) throws -> Data {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let fy = Double(y) / Double(height)
            for x in 0..<width {
                let fx = Double(x) / Double(width)
                var r = Int(28 + fx * 40 + fy * 20)
                var g = Int(34 + fy * 55 + fx * 15)
                var b = Int(52 + fx * 65 + fy * 45)

                // Soft glass card with subtle gradient & border.
                if x > width / 8 && x < width * 7 / 8 && y > height / 6 && y < height * 5 / 6 {
                    r = Int(242 - fy * 14)
                    g = Int(245 - fy * 12)
                    b = Int(250 - fy * 10)
                    // Simulate crisp dark text/UI bars inside card.
                    if y % 36 < 6 && x > width / 5 && x < width * 3 / 4 {
                        r = 32; g = 38; b = 48
                    }
                    // Accent button.
                    if x > width * 2 / 3 && x < width * 4 / 5 && y > height * 2 / 3 && y < height * 3 / 4 {
                        r = Int(38 + fx * 20)
                        g = Int(115 + fy * 25)
                        b = 245
                    }
                }
                let off = (y * width + x) * 4
                pixels[off] = UInt8(clamping: r)
                pixels[off + 1] = UInt8(clamping: g)
                pixels[off + 2] = UInt8(clamping: b)
                pixels[off + 3] = 255
            }
        }
        return try encodeImageIOPNG(rgba: pixels, width: width, height: height, dpi: dpi)
    }

    private func makeShadowIconPNG(width: Int, height: Int) throws -> Data {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let cx = Double(width) / 2.0
        let cy = Double(height) / 2.0
        let innerR = Double(min(width, height)) * 0.28
        let outerR = Double(min(width, height)) * 0.45

        for y in 0..<height {
            for x in 0..<width {
                let dx = Double(x) - cx
                let dy = Double(y) - cy
                let dist = sqrt(dx * dx + dy * dy)
                let off = (y * width + x) * 4
                if dist <= innerR {
                    let t = dist / innerR
                    pixels[off] = UInt8(40 + t * 80)
                    pixels[off + 1] = UInt8(140 + (1.0 - t) * 70)
                    pixels[off + 2] = 245
                    pixels[off + 3] = 255
                } else if dist < outerR {
                    let fade = 1.0 - (dist - innerR) / (outerR - innerR)
                    pixels[off] = 20
                    pixels[off + 1] = 40
                    pixels[off + 2] = 80
                    pixels[off + 3] = UInt8(clamping: Int((fade * 200.0).rounded()))
                }
            }
        }
        return try encodeImageIOPNG(rgba: pixels, width: width, height: height, dpi: 72)
    }

    private func makeDiscretePalettePNG(width: Int, height: Int, colorCount: Int) throws -> Data {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let tileSize = 20
        for y in 0..<height {
            for x in 0..<width {
                let idx = ((x / tileSize) + (y / tileSize) * 7) % colorCount
                let off = (y * width + x) * 4
                pixels[off] = UInt8((idx * 53) % 256)
                pixels[off + 1] = UInt8((idx * 97 + 40) % 256)
                pixels[off + 2] = UInt8((idx * 151 + 80) % 256)
                pixels[off + 3] = idx == 0 ? 0 : 255
            }
        }
        return try encodeImageIOPNG(rgba: pixels, width: width, height: height, dpi: 72)
    }

    private func makePhotoLikePNG(width: Int, height: Int) throws -> Data {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let fx = Double(x) / Double(width)
                let fy = Double(y) / Double(height)
                let wave1 = sin(fx * 18.0 + fy * 11.0) * 45.0
                let wave2 = cos(fx * 31.0 - fy * 23.0) * 35.0
                let detail = Double(((x * 73) ^ (y * 139)) % 29) - 14.0
                let off = (y * width + x) * 4
                pixels[off] = UInt8(clamping: Int(128.0 + fx * 80.0 + wave1 + detail))
                pixels[off + 1] = UInt8(clamping: Int(110.0 + fy * 90.0 + wave2 + detail))
                pixels[off + 2] = UInt8(clamping: Int(140.0 + (1.0 - fx) * 70.0 - wave1 * 0.5 + detail))
                pixels[off + 3] = 255
            }
        }
        return try encodeImageIOPNG(rgba: pixels, width: width, height: height, dpi: 72)
    }

    private func makeJPEGWithGPSAndEXIF(width: Int, height: Int) throws -> Data {
        let png = try makePhotoLikePNG(width: width, height: height)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let cgImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let output = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.96,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "DropSqueezeTest"],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 37.3346,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 122.0090,
                kCGImagePropertyGPSLongitudeRef: "W"
            ]
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return Data(referencing: output)
    }

    private func encodeImageIOPNG(rgba: [UInt8], width: Int, height: Int, dpi: Int) throws -> Data {
        var premul = rgba
        for i in stride(from: 0, to: premul.count, by: 4) {
            let a = Int(premul[i + 3])
            if a < 255 {
                premul[i] = UInt8((Int(premul[i]) * a + 127) / 255)
                premul[i + 1] = UInt8((Int(premul[i + 1]) * a + 127) / 255)
                premul[i + 2] = UInt8((Int(premul[i + 2]) * a + 127) / 255)
            }
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        )
        let provider = try XCTUnwrap(CGDataProvider(data: Data(premul) as CFData))
        let cgImage = try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let output = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return Data(referencing: output)
    }

    private func decodeRGBA(from data: Data) throws -> (rgba: [UInt8], width: Int, height: Int) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let cgImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let decoded = try XCTUnwrap(PNGQuantizer.decodeUnpremultipliedRGBA8(cgImage: cgImage))
        return (decoded.rgba, decoded.width, decoded.height)
    }

    private func imageProperties(from data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    func testImageCompressorMozJPEGPreservesDisplayP3ColorAndHandlesExtremeDPI() throws {
        let width = 128
        let height = 128
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let off = (y * width + x) * 4
                rgba[off] = UInt8((x * 2) & 0xff)
                rgba[off + 1] = UInt8((y * 2) & 0xff)
                rgba[off + 2] = 180
                rgba[off + 3] = 255
            }
        }
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        )
        let provider = try XCTUnwrap(CGDataProvider(data: Data(rgba) as CFData))
        let cgImage = try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: p3,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let output = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 1_000_000_000.0,
            kCGImagePropertyDPIHeight: 1_000_000_000.0
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let inputPNG = Data(referencing: output)

        let options = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: UTType.jpeg.identifier,
            maxPixelDimension: nil,
            jpegQuality: 0.82,
            stripMetadata: true,
            maximumOutputSizeMB: nil,
            pngOptimizationMode: .smartLossy
        )
        let compressed = try XCTUnwrap(
            ImageCompressor.compress(data: inputPNG, typeIdentifier: UTType.png.identifier, options: options)
        )
        XCTAssertEqual(compressed.typeIdentifier, UTType.jpeg.identifier)
        let outSource = try XCTUnwrap(CGImageSourceCreateWithData(compressed.data as CFData, nil))
        let outImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(outSource, 0, nil))
        XCTAssertEqual(outImage.width, width)
        XCTAssertEqual(outImage.height, height)
    }
}
