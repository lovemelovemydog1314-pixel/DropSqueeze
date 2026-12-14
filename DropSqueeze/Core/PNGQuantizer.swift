import Accelerate
import CoreGraphics
import Foundation

enum PNGQuantizer {
    struct DecodedPixels {
        let rgba: [UInt8]
        let width: Int
        let height: Int
    }

    static let maxInspectablePixels = 16_000_000

    static func decodeUnpremultipliedRGBA8(cgImage: CGImage) -> DecodedPixels? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0, width <= maxInspectablePixels / height else { return nil }

        let bytesPerRow = width * 4
        let totalBytes = bytesPerRow * height
        var premultiplied = [UInt8](repeating: 0, count: totalBytes)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        )

        let drew = premultiplied.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let context = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo.rawValue
                  ) else {
                return false
            }
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }

        var straight = [UInt8](repeating: 0, count: totalBytes)
        let unpremultipliedOK = premultiplied.withUnsafeMutableBytes { srcPtr in
            straight.withUnsafeMutableBytes { dstPtr in
                var srcBuf = vImage_Buffer(
                    data: srcPtr.baseAddress,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: bytesPerRow
                )
                var dstBuf = vImage_Buffer(
                    data: dstPtr.baseAddress,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: bytesPerRow
                )
                return vImageUnpremultiplyData_RGBA8888(&srcBuf, &dstBuf, vImage_Flags(kvImageNoFlags)) == kvImageNoError
            }
        }
        if !unpremultipliedOK {
            for i in stride(from: 0, to: totalBytes, by: 4) {
                let a = Int(premultiplied[i + 3])
                if a == 0 {
                    straight[i] = 0
                    straight[i + 1] = 0
                    straight[i + 2] = 0
                    straight[i + 3] = 0
                } else if a == 255 {
                    straight[i] = premultiplied[i]
                    straight[i + 1] = premultiplied[i + 1]
                    straight[i + 2] = premultiplied[i + 2]
                    straight[i + 3] = 255
                } else {
                    straight[i] = UInt8(min(255, (Int(premultiplied[i]) * 255 + a / 2) / a))
                    straight[i + 1] = UInt8(min(255, (Int(premultiplied[i + 1]) * 255 + a / 2) / a))
                    straight[i + 2] = UInt8(min(255, (Int(premultiplied[i + 2]) * 255 + a / 2) / a))
                    straight[i + 3] = UInt8(a)
                }
            }
        } else {
            // Normalize fully transparent pixels to (0,0,0,0) for better deflate entropy.
            for i in stride(from: 0, to: totalBytes, by: 4) where straight[i + 3] == 0 {
                straight[i] = 0
                straight[i + 1] = 0
                straight[i + 2] = 0
            }
        }

        return DecodedPixels(rgba: straight, width: width, height: height)
    }

    static func quantizeToIndexedPNG(
        rgba: [UInt8],
        width: Int,
        height: Int,
        quality: Double,
        maxColors: Int,
        dpiX: Int?,
        dpiY: Int?,
        stripMetadata: Bool
    ) -> Data? {
        let pixelCount = width * height
        guard width > 0, height > 0, rgba.count == pixelCount * 4 else { return nil }
        let targetColors = min(256, max(2, maxColors))

        // 1. Fast exact palette path for <= targetColors unique RGBA values.
        if let exact = tryExactPalette(
            rgba: rgba,
            pixelCount: pixelCount,
            width: width,
            height: height,
            maxColors: targetColors,
            dpiX: dpiX,
            dpiY: dpiY,
            includeSRGB: !stripMetadata
        ) {
            return exact
        }

        // 2. Build weighted perceptual histogram in OKLab + alpha space.
        let strideStep = pixelCount > 4_000_000 ? 4 : (pixelCount > 1_500_000 ? 2 : 1)
        var histogram = [UInt32: Int](minimumCapacity: min(65_536, pixelCount / strideStep))
        var hasTransparent = false
        for pixelIndex in stride(from: 0, to: pixelCount, by: strideStep) {
            let offset = pixelIndex * 4
            let a = rgba[offset + 3]
            let color: RGBA8
            if a == 0 {
                hasTransparent = true
                color = RGBA8(r: 0, g: 0, b: 0, a: 0)
            } else {
                if a < 255 { hasTransparent = true }
                color = RGBA8(r: rgba[offset], g: rgba[offset + 1], b: rgba[offset + 2], a: a)
            }
            histogram[color.packed, default: 0] += 1
        }

        var entries = [HistogramEntry]()
        entries.reserveCapacity(histogram.count)
        for (packed, count) in histogram {
            let c = RGBA8(packed: packed)
            let lab = toPerceptual(c)
            entries.append(HistogramEntry(color: c, lab: lab, weight: Float(count)))
        }

        // Reserve one slot for pure transparency if needed.
        let opaqueSlots = hasTransparent ? max(2, targetColors - 1) : targetColors
        var nonZeroEntries = entries.filter { $0.color.a > 0 }
        var centroids = medianCut(entries: &nonZeroEntries, maxClusters: opaqueSlots)
        refineKMeans(entries: nonZeroEntries, centroids: &centroids, iterations: 4)

        var palette = [RGBA8]()
        palette.reserveCapacity(targetColors)
        var seen = Set<UInt32>()
        if hasTransparent {
            let zero = RGBA8(r: 0, g: 0, b: 0, a: 0)
            palette.append(zero)
            seen.insert(zero.packed)
        }
        for c in centroids {
            let rgbaColor = fromPerceptual(c)
            if seen.insert(rgbaColor.packed).inserted {
                palette.append(rgbaColor)
            }
        }
        if palette.isEmpty {
            palette.append(RGBA8(r: 0, g: 0, b: 0, a: 255))
        }

        let paletteLab = palette.map { toPerceptual($0) }
        let (indices, rmse) = mapWithSerpentineDither(
            rgba: rgba,
            width: width,
            height: height,
            palette: palette,
            paletteLab: paletteLab
        )

        // Quality guard: abort quantization if perceptual distortion exceeds quality-derived limit.
        let clampedQ = min(0.96, max(0.4, quality))
        let maxAllowedRMSE = Float(0.055 - (clampedQ - 0.4) * (0.032 / 0.56))
        if rmse > maxAllowedRMSE {
            return nil
        }

        return PNGStreamEncoder.encodeIndexedPNG(
            indices: indices,
            palette: palette,
            width: width,
            height: height,
            dpiX: stripMetadata ? nil : dpiX,
            dpiY: stripMetadata ? nil : dpiY,
            includeSRGB: !stripMetadata
        )
    }

    // MARK: - Exact Palette Path

    private static func tryExactPalette(
        rgba: [UInt8],
        pixelCount: Int,
        width: Int,
        height: Int,
        maxColors: Int,
        dpiX: Int?,
        dpiY: Int?,
        includeSRGB: Bool
    ) -> Data? {
        var palette = [RGBA8]()
        palette.reserveCapacity(min(maxColors, 256))
        var lookup = [UInt32: UInt8](minimumCapacity: min(maxColors, 256))
        var indices = [UInt8](repeating: 0, count: pixelCount)

        let success = rgba.withUnsafeBufferPointer { src in
            for i in 0..<pixelCount {
                let off = i * 4
                let a = src[off + 3]
                let c = a == 0
                    ? RGBA8(r: 0, g: 0, b: 0, a: 0)
                    : RGBA8(r: src[off], g: src[off + 1], b: src[off + 2], a: a)
                let key = c.packed
                if let existing = lookup[key] {
                    indices[i] = existing
                } else {
                    if palette.count >= maxColors {
                        return false
                    }
                    let newIdx = UInt8(palette.count)
                    palette.append(c)
                    lookup[key] = newIdx
                    indices[i] = newIdx
                }
            }
            return true
        }
        guard success else { return nil }
        return PNGStreamEncoder.encodeIndexedPNG(
            indices: indices,
            palette: palette,
            width: width,
            height: height,
            dpiX: includeSRGB ? dpiX : nil,
            dpiY: includeSRGB ? dpiY : nil,
            includeSRGB: includeSRGB
        )
    }

    // MARK: - Perceptual OKLab + Alpha Space

    private struct LabA {
        var l: Float
        var a: Float
        var b: Float
        var alpha: Float
    }

    private struct HistogramEntry {
        let color: RGBA8
        let lab: LabA
        let weight: Float
    }

    private struct Box {
        var range: Range<Int>
        var varianceScore: Float
        var splitAxis: Int
    }

    private static let srgbToLinearLUT: [Float] = {
        (0...255).map { i in
            let v = Float(i) / 255.0
            return v <= 0.04045 ? (v / 12.92) : powf((v + 0.055) / 1.055, 2.4)
        }
    }()

    @inline(__always)
    private static func toPerceptual(_ c: RGBA8) -> LabA {
        let af = Float(c.a) / 255.0
        let r = srgbToLinearLUT[Int(c.r)]
        let g = srgbToLinearLUT[Int(c.g)]
        let b = srgbToLinearLUT[Int(c.b)]

        let l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        let m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        let s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b

        let l_ = cbrtf(l)
        let m_ = cbrtf(m)
        let s_ = cbrtf(s)

        let okL = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let okA = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let okB = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_

        // Premultiply chroma/luminance weight by alpha to prevent low-alpha halos.
        let w = 0.2 + 0.8 * af
        return LabA(l: okL * w, a: okA * w, b: okB * w, alpha: af * 0.75)
    }

    @inline(__always)
    private static func fromPerceptual(_ lab: LabA) -> RGBA8 {
        let af = min(1.0, max(0.0, lab.alpha / 0.75))
        if af <= 0.002 {
            return RGBA8(r: 0, g: 0, b: 0, a: 0)
        }
        let w = 0.2 + 0.8 * af
        let okL = lab.l / w
        let okA = lab.a / w
        let okB = lab.b / w

        let l_ = okL + 0.3963377774 * okA + 0.2158037573 * okB
        let m_ = okL - 0.1055613458 * okA - 0.0638541728 * okB
        let s_ = okL - 0.0894841775 * okA - 1.2914855480 * okB

        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_

        let rLin = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let gLin = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let bLin = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s

        return RGBA8(
            r: linearToSRGB(rLin),
            g: linearToSRGB(gLin),
            b: linearToSRGB(bLin),
            a: UInt8(min(255, max(0, Int((af * 255.0).rounded()))))
        )
    }

    @inline(__always)
    private static func linearToSRGB(_ v: Float) -> UInt8 {
        let clamped = min(1.0, max(0.0, v))
        let srgb = clamped <= 0.0031308
            ? 12.92 * clamped
            : 1.055 * powf(clamped, 1.0 / 2.4) - 0.055
        return UInt8(min(255, max(0, Int((srgb * 255.0).rounded()))))
    }

    // MARK: - Median-Cut + K-Means Refinement

    private static func medianCut(entries: inout [HistogramEntry], maxClusters: Int) -> [LabA] {
        guard !entries.isEmpty else { return [] }
        if entries.count <= maxClusters {
            return entries.map(\.lab)
        }

        var boxes = [makeBox(entries: entries, range: 0..<entries.count)]
        boxes.reserveCapacity(maxClusters)

        while boxes.count < maxClusters {
            guard let bestIdx = boxes.indices.max(by: { boxes[$0].varianceScore < boxes[$1].varianceScore }),
                  boxes[bestIdx].range.count > 1,
                  boxes[bestIdx].varianceScore > 1e-7 else {
                break
            }
            let box = boxes.remove(at: bestIdx)
            let range = box.range
            let axis = box.splitAxis

            entries[range].sort { lhs, rhs in
                switch axis {
                case 0: return lhs.lab.l < rhs.lab.l
                case 1: return lhs.lab.a < rhs.lab.a
                case 2: return lhs.lab.b < rhs.lab.b
                default: return lhs.lab.alpha < rhs.lab.alpha
                }
            }

            var totalWeight: Float = 0
            for i in range { totalWeight += entries[i].weight }
            let halfWeight = totalWeight * 0.5
            var accWeight: Float = 0
            var split = range.lowerBound + 1
            for i in range {
                accWeight += entries[i].weight
                if accWeight >= halfWeight {
                    split = min(range.upperBound - 1, max(range.lowerBound + 1, i + 1))
                    break
                }
            }

            boxes.append(makeBox(entries: entries, range: range.lowerBound..<split))
            boxes.append(makeBox(entries: entries, range: split..<range.upperBound))
        }

        return boxes.map { box in
            var sumL: Float = 0, sumA: Float = 0, sumB: Float = 0, sumAl: Float = 0, sumW: Float = 0
            for i in box.range {
                let w = entries[i].weight
                sumL += entries[i].lab.l * w
                sumA += entries[i].lab.a * w
                sumB += entries[i].lab.b * w
                sumAl += entries[i].lab.alpha * w
                sumW += w
            }
            let inv = sumW > 0 ? 1.0 / sumW : 1.0
            return LabA(l: sumL * inv, a: sumA * inv, b: sumB * inv, alpha: sumAl * inv)
        }
    }

    private static func makeBox(entries: [HistogramEntry], range: Range<Int>) -> Box {
        guard range.count > 1 else {
            return Box(range: range, varianceScore: 0, splitAxis: 0)
        }
        var sumL: Float = 0, sumA: Float = 0, sumB: Float = 0, sumAl: Float = 0, sumW: Float = 0
        for i in range {
            let w = entries[i].weight
            let lab = entries[i].lab
            sumL += lab.l * w
            sumA += lab.a * w
            sumB += lab.b * w
            sumAl += lab.alpha * w
            sumW += w
        }
        let inv = sumW > 0 ? 1.0 / sumW : 1.0
        let mL = sumL * inv, mA = sumA * inv, mB = sumB * inv, mAl = sumAl * inv

        var vL: Float = 0, vA: Float = 0, vB: Float = 0, vAl: Float = 0
        for i in range {
            let w = entries[i].weight
            let lab = entries[i].lab
            let dL = lab.l - mL
            let dA = lab.a - mA
            let dB = lab.b - mB
            let dAl = lab.alpha - mAl
            vL += dL * dL * w
            vA += dA * dA * w
            vB += dB * dB * w
            vAl += dAl * dAl * w
        }

        var axis = 0
        var maxV = vL
        if vA > maxV { maxV = vA; axis = 1 }
        if vB > maxV { maxV = vB; axis = 2 }
        if vAl > maxV { axis = 3 }
        return Box(range: range, varianceScore: vL + vA + vB + vAl, splitAxis: axis)
    }

    private static func refineKMeans(entries: [HistogramEntry], centroids: inout [LabA], iterations: Int) {
        let k = centroids.count
        guard k > 1, !entries.isEmpty else { return }

        var sumL = [Float](repeating: 0, count: k)
        var sumA = [Float](repeating: 0, count: k)
        var sumB = [Float](repeating: 0, count: k)
        var sumAl = [Float](repeating: 0, count: k)
        var sumW = [Float](repeating: 0, count: k)

        for _ in 0..<iterations {
            for idx in 0..<k {
                sumL[idx] = 0
                sumA[idx] = 0
                sumB[idx] = 0
                sumAl[idx] = 0
                sumW[idx] = 0
            }

            for entry in entries {
                var bestIdx = 0
                var bestDist = Float.greatestFiniteMagnitude
                let lab = entry.lab
                for ci in 0..<k {
                    let c = centroids[ci]
                    let dL = lab.l - c.l
                    let dA = lab.a - c.a
                    let dB = lab.b - c.b
                    let dAl = lab.alpha - c.alpha
                    let dist = dL * dL + dA * dA + dB * dB + dAl * dAl
                    if dist < bestDist {
                        bestDist = dist
                        bestIdx = ci
                    }
                }
                let w = entry.weight
                sumL[bestIdx] += lab.l * w
                sumA[bestIdx] += lab.a * w
                sumB[bestIdx] += lab.b * w
                sumAl[bestIdx] += lab.alpha * w
                sumW[bestIdx] += w
            }

            for ci in 0..<k where sumW[ci] > 0 {
                let inv = 1.0 / sumW[ci]
                centroids[ci] = LabA(
                    l: sumL[ci] * inv,
                    a: sumA[ci] * inv,
                    b: sumB[ci] * inv,
                    alpha: sumAl[ci] * inv
                )
            }
        }
    }

    // MARK: - Serpentine Floyd-Steinberg Mapping

    private static func mapWithSerpentineDither(
        rgba: [UInt8],
        width: Int,
        height: Int,
        palette: [RGBA8],
        paletteLab: [LabA]
    ) -> (indices: [UInt8], rmse: Float) {
        let pixelCount = width * height
        var indices = [UInt8](repeating: 0, count: pixelCount)
        var cache = [UInt32: (index: UInt8, labDist: Float)](minimumCapacity: 4096)

        var errCur = [Float](repeating: 0, count: (width + 2) * 4)
        var errNext = [Float](repeating: 0, count: (width + 2) * 4)

        var totalSqError: Double = 0
        let k = palette.count

        @inline(__always)
        func nearest(r: Int, g: Int, b: Int, a: Int) -> (index: UInt8, labDist: Float) {
            let packed = UInt32(r) | (UInt32(g) << 8) | (UInt32(b) << 16) | (UInt32(a) << 24)
            if let hit = cache[packed] {
                return hit
            }
            let target = toPerceptual(RGBA8(r: UInt8(r), g: UInt8(g), b: UInt8(b), a: UInt8(a)))
            var bestIdx = 0
            var bestDist = Float.greatestFiniteMagnitude
            for ci in 0..<k {
                let c = paletteLab[ci]
                let dL = target.l - c.l
                let dA = target.a - c.a
                let dB = target.b - c.b
                let dAl = target.alpha - c.alpha
                let dist = dL * dL + dA * dA + dB * dB + dAl * dAl
                if dist < bestDist {
                    bestDist = dist
                    bestIdx = ci
                }
            }
            let result = (UInt8(bestIdx), bestDist)
            if cache.count < 65_536 {
                cache[packed] = result
            }
            return result
        }

        rgba.withUnsafeBufferPointer { src in
            for y in 0..<height {
                let reverse = (y & 1) == 1
                errNext.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }

                let xSequence = reverse
                    ? stride(from: width - 1, through: 0, by: -1)
                    : stride(from: 0, through: width - 1, by: 1)

                for x in xSequence {
                    let pixIdx = y * width + x
                    let off = pixIdx * 4
                    let sr = Int(src[off])
                    let sg = Int(src[off + 1])
                    let sb = Int(src[off + 2])
                    let sa = Int(src[off + 3])

                    if sa == 0 {
                        let match = nearest(r: 0, g: 0, b: 0, a: 0)
                        indices[pixIdx] = match.index
                        continue
                    }

                    let eIdx = (x + 1) * 4
                    let dr = min(255, max(0, sr + Int(errCur[eIdx].rounded())))
                    let dg = min(255, max(0, sg + Int(errCur[eIdx + 1].rounded())))
                    let db = min(255, max(0, sb + Int(errCur[eIdx + 2].rounded())))
                    let da = min(255, max(0, sa + Int(errCur[eIdx + 3].rounded())))

                    let match = nearest(r: dr, g: dg, b: db, a: da)
                    indices[pixIdx] = match.index
                    totalSqError += Double(match.labDist)

                    // Suppress dithering noise on flat regions where match is already close.
                    if match.labDist < 0.00018 {
                        continue
                    }

                    let chosen = palette[Int(match.index)]
                    let er = min(32.0, max(-32.0, Float(dr - Int(chosen.r))))
                    let eg = min(32.0, max(-32.0, Float(dg - Int(chosen.g))))
                    let eb = min(32.0, max(-32.0, Float(db - Int(chosen.b))))
                    let ea = min(24.0, max(-24.0, Float(da - Int(chosen.a))))

                    let dir = reverse ? -1 : 1
                    let fwd = (x + 1 + dir) * 4
                    let diagBack = (x + 1 - dir) * 4
                    let down = (x + 1) * 4
                    let diagFwd = (x + 1 + dir) * 4

                    errCur[fwd] += er * (7.0 / 16.0)
                    errCur[fwd + 1] += eg * (7.0 / 16.0)
                    errCur[fwd + 2] += eb * (7.0 / 16.0)
                    errCur[fwd + 3] += ea * (7.0 / 16.0)

                    errNext[diagBack] += er * (3.0 / 16.0)
                    errNext[diagBack + 1] += eg * (3.0 / 16.0)
                    errNext[diagBack + 2] += eb * (3.0 / 16.0)
                    errNext[diagBack + 3] += ea * (3.0 / 16.0)

                    errNext[down] += er * (5.0 / 16.0)
                    errNext[down + 1] += eg * (5.0 / 16.0)
                    errNext[down + 2] += eb * (5.0 / 16.0)
                    errNext[down + 3] += ea * (5.0 / 16.0)

                    errNext[diagFwd] += er * (1.0 / 16.0)
                    errNext[diagFwd + 1] += eg * (1.0 / 16.0)
                    errNext[diagFwd + 2] += eb * (1.0 / 16.0)
                    errNext[diagFwd + 3] += ea * (1.0 / 16.0)
                }

                swap(&errCur, &errNext)
            }
        }

        let rmse = Float(sqrt(totalSqError / Double(max(1, pixelCount))))
        return (indices, rmse)
    }
}
