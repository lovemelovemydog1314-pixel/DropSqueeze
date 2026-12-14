import Foundation
import zlib

struct RGBA8: Hashable, Sendable {
    var r: UInt8
    var g: UInt8
    var b: UInt8
    var a: UInt8

    @inlinable
    var packed: UInt32 {
        UInt32(r) | (UInt32(g) << 8) | (UInt32(b) << 16) | (UInt32(a) << 24)
    }

    @inlinable
    init(r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    @inlinable
    init(packed: UInt32) {
        self.r = UInt8(truncatingIfNeeded: packed)
        self.g = UInt8(truncatingIfNeeded: packed >> 8)
        self.b = UInt8(truncatingIfNeeded: packed >> 16)
        self.a = UInt8(truncatingIfNeeded: packed >> 24)
    }
}

enum PNGStreamEncoder {
    private static let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]

    static func encodeIndexedPNG(
        indices: [UInt8],
        palette: [RGBA8],
        width: Int,
        height: Int,
        dpiX: Int? = nil,
        dpiY: Int? = nil,
        includeSRGB: Bool = true
    ) -> Data? {
        guard width > 0, height > 0,
              !palette.isEmpty, palette.count <= 256,
              indices.count == width * height else {
            return nil
        }

        // Put semi-transparent colors first so tRNS omits trailing opaque entries.
        let sortedOrder = (0..<palette.count).sorted { lhs, rhs in
            let la = palette[lhs].a < 255
            let ra = palette[rhs].a < 255
            if la != ra { return la && !ra }
            return lhs < rhs
        }

        var remap = [UInt8](repeating: 0, count: 256)
        var sortedPalette = [RGBA8]()
        sortedPalette.reserveCapacity(palette.count)
        for (newIndex, oldIndex) in sortedOrder.enumerated() {
            remap[oldIndex] = UInt8(newIndex)
            sortedPalette.append(palette[oldIndex])
        }

        let bitDepth: UInt8
        switch sortedPalette.count {
        case ...2: bitDepth = 1
        case ...4: bitDepth = 2
        case ...16: bitDepth = 4
        default: bitDepth = 8
        }

        let remapped = indices.map { remap[Int($0)] }
        let rowBytes = (width * Int(bitDepth) + 7) / 8
        var filteredNone = Data(capacity: (rowBytes + 1) * height)

        remapped.withUnsafeBufferPointer { src in
            if bitDepth == 8 {
                var row = [UInt8](repeating: 0, count: rowBytes)
                for y in 0..<height {
                    filteredNone.append(0)
                    let base = y * width
                    for x in 0..<width {
                        row[x] = src[base + x]
                    }
                    filteredNone.append(contentsOf: row)
                }
            } else {
                let pixelsPerByte = 8 / Int(bitDepth)
                let shiftStep = Int(bitDepth)
                var row = [UInt8](repeating: 0, count: rowBytes)
                for y in 0..<height {
                    filteredNone.append(0)
                    row.withUnsafeMutableBufferPointer { dst in
                        dst.initialize(repeating: 0)
                        let base = y * width
                        for x in 0..<width {
                            let byteIdx = x / pixelsPerByte
                            let slot = pixelsPerByte - 1 - (x % pixelsPerByte)
                            dst[byteIdx] |= src[base + x] << (slot * shiftStep)
                        }
                    }
                    filteredNone.append(contentsOf: row)
                }
            }
        }

        var bestIDAT = deflateBest(filteredNone)
        if bitDepth == 8 {
            var packedRows = [UInt8](repeating: 0, count: width * height)
            for i in 0..<remapped.count { packedRows[i] = remapped[i] }
            let adaptive = filterScanlines(pixels: packedRows, width: width, height: height, bpp: 1)
            if let adaptiveDeflated = deflateBest(adaptive),
               bestIDAT.map({ adaptiveDeflated.count < $0.count }) ?? true {
                bestIDAT = adaptiveDeflated
            }
        }
        guard let idatPayload = bestIDAT else { return nil }

        var plte = Data(capacity: sortedPalette.count * 3)
        var lastTransparentIndex: Int?
        for (i, c) in sortedPalette.enumerated() {
            plte.append(c.r)
            plte.append(c.g)
            plte.append(c.b)
            if c.a < 255 { lastTransparentIndex = i }
        }

        var trns: Data?
        if let lastTransparentIndex {
            var alphaBytes = Data(capacity: lastTransparentIndex + 1)
            for i in 0...lastTransparentIndex {
                alphaBytes.append(sortedPalette[i].a)
            }
            trns = alphaBytes
        }

        return assemblePNG(
            width: width,
            height: height,
            bitDepth: bitDepth,
            colorType: 3,
            plte: plte,
            trns: trns,
            idat: idatPayload,
            dpiX: dpiX,
            dpiY: dpiY,
            includeSRGB: includeSRGB
        )
    }

    static func encodeLosslessPNG(
        rgba: [UInt8],
        width: Int,
        height: Int,
        dpiX: Int? = nil,
        dpiY: Int? = nil,
        includeSRGB: Bool = true
    ) -> Data? {
        guard width > 0, height > 0, rgba.count == width * height * 4 else { return nil }

        var hasAlpha = false
        var isGrayscale = true
        let pixelCount = width * height

        rgba.withUnsafeBufferPointer { buf in
            var idx = 0
            for _ in 0..<pixelCount {
                let r = buf[idx]
                let g = buf[idx + 1]
                let b = buf[idx + 2]
                let a = buf[idx + 3]
                if a != 255 { hasAlpha = true }
                if r != g || g != b { isGrayscale = false }
                if hasAlpha && !isGrayscale { break }
                idx += 4
            }
        }

        let colorType: UInt8
        let bpp: Int
        let packed: [UInt8]

        switch (isGrayscale, hasAlpha) {
        case (true, false):
            colorType = 0
            bpp = 1
            var out = [UInt8](repeating: 0, count: pixelCount)
            for i in 0..<pixelCount { out[i] = rgba[i * 4] }
            packed = out
        case (true, true):
            colorType = 4
            bpp = 2
            var out = [UInt8](repeating: 0, count: pixelCount * 2)
            for i in 0..<pixelCount {
                out[i * 2] = rgba[i * 4]
                out[i * 2 + 1] = rgba[i * 4 + 3]
            }
            packed = out
        case (false, false):
            colorType = 2
            bpp = 3
            var out = [UInt8](repeating: 0, count: pixelCount * 3)
            for i in 0..<pixelCount {
                out[i * 3] = rgba[i * 4]
                out[i * 3 + 1] = rgba[i * 4 + 1]
                out[i * 3 + 2] = rgba[i * 4 + 2]
            }
            packed = out
        case (false, true):
            colorType = 6
            bpp = 4
            packed = rgba
        }

        let filtered = filterScanlines(pixels: packed, width: width, height: height, bpp: bpp)
        guard let idatPayload = deflateBest(filtered) else { return nil }

        return assemblePNG(
            width: width,
            height: height,
            bitDepth: 8,
            colorType: colorType,
            plte: nil,
            trns: nil,
            idat: idatPayload,
            dpiX: dpiX,
            dpiY: dpiY,
            includeSRGB: includeSRGB
        )
    }

    // MARK: - Scanline Filtering

    private static func filterScanlines(pixels: [UInt8], width: Int, height: Int, bpp: Int) -> Data {
        let rowBytes = width * bpp
        var output = Data(capacity: (rowBytes + 1) * height)
        var prevRow = [UInt8](repeating: 0, count: rowBytes)
        var candidateSub = [UInt8](repeating: 0, count: rowBytes)
        var candidateUp = [UInt8](repeating: 0, count: rowBytes)
        var candidateAvg = [UInt8](repeating: 0, count: rowBytes)
        var candidatePaeth = [UInt8](repeating: 0, count: rowBytes)

        pixels.withUnsafeBufferPointer { src in
            for y in 0..<height {
                let rowStart = y * rowBytes
                var sadNone = 0
                var sadSub = 0
                var sadUp = 0
                var sadAvg = 0
                var sadPaeth = 0

                for x in 0..<rowBytes {
                    let cur = Int(src[rowStart + x])
                    let left = x >= bpp ? Int(src[rowStart + x - bpp]) : 0
                    let up = Int(prevRow[x])
                    let upLeft = x >= bpp ? Int(prevRow[x - bpp]) : 0

                    sadNone += cur < 128 ? cur : 256 - cur

                    let subVal = UInt8((cur - left) & 0xff)
                    candidateSub[x] = subVal
                    let sSub = Int(subVal)
                    sadSub += sSub < 128 ? sSub : 256 - sSub

                    let upVal = UInt8((cur - up) & 0xff)
                    candidateUp[x] = upVal
                    let sUp = Int(upVal)
                    sadUp += sUp < 128 ? sUp : 256 - sUp

                    let avgVal = UInt8((cur - ((left + up) >> 1)) & 0xff)
                    candidateAvg[x] = avgVal
                    let sAvg = Int(avgVal)
                    sadAvg += sAvg < 128 ? sAvg : 256 - sAvg

                    let p = left + up - upLeft
                    let pa = abs(p - left)
                    let pb = abs(p - up)
                    let pc = abs(p - upLeft)
                    let predictor: Int
                    if pa <= pb && pa <= pc {
                        predictor = left
                    } else if pb <= pc {
                        predictor = up
                    } else {
                        predictor = upLeft
                    }
                    let paethVal = UInt8((cur - predictor) & 0xff)
                    candidatePaeth[x] = paethVal
                    let sPaeth = Int(paethVal)
                    sadPaeth += sPaeth < 128 ? sPaeth : 256 - sPaeth
                }

                var bestFilter: UInt8 = 0
                var bestSAD = sadNone
                if sadSub < bestSAD { bestSAD = sadSub; bestFilter = 1 }
                if sadUp < bestSAD { bestSAD = sadUp; bestFilter = 2 }
                if sadAvg < bestSAD { bestSAD = sadAvg; bestFilter = 3 }
                if sadPaeth < bestSAD { bestFilter = 4 }

                output.append(bestFilter)
                switch bestFilter {
                case 0:
                    output.append(src.baseAddress!.advanced(by: rowStart), count: rowBytes)
                case 1:
                    output.append(contentsOf: candidateSub)
                case 2:
                    output.append(contentsOf: candidateUp)
                case 3:
                    output.append(contentsOf: candidateAvg)
                default:
                    output.append(contentsOf: candidatePaeth)
                }

                prevRow.withUnsafeMutableBufferPointer { prevBuf in
                    for x in 0..<rowBytes {
                        prevBuf[x] = src[rowStart + x]
                    }
                }
            }
        }
        return output
    }

    // MARK: - zlib Deflate

    private static func deflateBest(_ raw: Data) -> Data? {
        let defaultData = deflate(raw, strategy: Z_DEFAULT_STRATEGY)
        let filteredData = deflate(raw, strategy: Z_FILTERED)
        switch (defaultData, filteredData) {
        case let (a?, b?): return a.count <= b.count ? a : b
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    private static func deflate(_ raw: Data, strategy: Int32) -> Data? {
        guard !raw.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_BEST_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS,
            8,
            strategy,
            zlibVersion(),
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        let bound = Int(deflateBound(&stream, uLong(raw.count)))
        var output = Data(count: bound)

        let finishStatus: Int32 = raw.withUnsafeBytes { srcBytes in
            output.withUnsafeMutableBytes { dstBytes in
                guard let srcPtr = srcBytes.bindMemory(to: Bytef.self).baseAddress,
                      let dstPtr = dstBytes.bindMemory(to: Bytef.self).baseAddress else {
                    return Z_STREAM_ERROR
                }
                stream.next_in = UnsafeMutablePointer(mutating: srcPtr)
                stream.avail_in = uInt(raw.count)
                stream.next_out = dstPtr
                stream.avail_out = uInt(bound)
                return zlib.deflate(&stream, Z_FINISH)
            }
        }

        guard finishStatus == Z_STREAM_END else { return nil }
        output.count = Int(stream.total_out)
        return output
    }

    // MARK: - Chunk Assembly

    private static func assemblePNG(
        width: Int,
        height: Int,
        bitDepth: UInt8,
        colorType: UInt8,
        plte: Data?,
        trns: Data?,
        idat: Data,
        dpiX: Int?,
        dpiY: Int?,
        includeSRGB: Bool
    ) -> Data {
        var png = Data(capacity: 128 + (plte?.count ?? 0) + (trns?.count ?? 0) + idat.count)
        png.append(contentsOf: signature)

        var ihdr = Data(capacity: 13)
        appendUInt32BE(&ihdr, UInt32(width))
        appendUInt32BE(&ihdr, UInt32(height))
        ihdr.append(bitDepth)
        ihdr.append(colorType)
        ihdr.append(0) // compression: deflate
        ihdr.append(0) // filter: adaptive
        ihdr.append(0) // interlace: none
        appendChunk(&png, type: "IHDR", payload: ihdr)

        if includeSRGB {
            appendChunk(&png, type: "sRGB", payload: Data([0]))
        }

        if let dpiX, let dpiY, (1...100_000).contains(dpiX), (1...100_000).contains(dpiY) {
            let ppmX = UInt32((Double(dpiX) * 39.37007874).rounded())
            let ppmY = UInt32((Double(dpiY) * 39.37007874).rounded())
            var phys = Data(capacity: 9)
            appendUInt32BE(&phys, ppmX)
            appendUInt32BE(&phys, ppmY)
            phys.append(1) // meter
            appendChunk(&png, type: "pHYs", payload: phys)
        }

        if let plte {
            appendChunk(&png, type: "PLTE", payload: plte)
        }
        if let trns, !trns.isEmpty {
            appendChunk(&png, type: "tRNS", payload: trns)
        }
        appendChunk(&png, type: "IDAT", payload: idat)
        appendChunk(&png, type: "IEND", payload: Data())
        return png
    }

    private static func appendChunk(_ out: inout Data, type: String, payload: Data) {
        let typeBytes = Array(type.utf8)
        appendUInt32BE(&out, UInt32(payload.count))
        out.append(contentsOf: typeBytes)
        out.append(payload)

        var crc = uLong(zlib.crc32(0, nil, 0))
        crc = typeBytes.withUnsafeBufferPointer { ptr in
            zlib.crc32(crc, ptr.baseAddress, uInt(ptr.count))
        }
        if !payload.isEmpty {
            crc = payload.withUnsafeBytes { ptr in
                zlib.crc32(crc, ptr.bindMemory(to: Bytef.self).baseAddress, uInt(payload.count))
            }
        }
        appendUInt32BE(&out, UInt32(truncatingIfNeeded: crc))
    }

    private static func appendUInt32BE(_ out: inout Data, _ value: UInt32) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { out.append(contentsOf: $0) }
    }
}
