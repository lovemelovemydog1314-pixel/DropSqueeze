import Foundation
import PDFKit

struct CompressedPDF {
    let outputURL: URL
    let originalByteCount: Int64
    let resultByteCount: Int64
}

enum PDFCompressionError: LocalizedError {
    case unreadable
    case encrypted
    case digitallySigned
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .unreadable: return BackgroundLocalization.tr("无法读取 PDF，原文件已保留")
        case .encrypted: return BackgroundLocalization.tr("加密 PDF 暂不处理，原文件已保留")
        case .digitallySigned: return BackgroundLocalization.tr("已签名 PDF 不会重写，原文件已保留")
        case .writeFailed: return BackgroundLocalization.tr("PDF 优化失败，原文件已保留")
        }
    }
}

enum PDFCompressor {
    static func compressFile(at inputURL: URL, outputDirectory: URL? = nil) throws -> CompressedPDF? {
        let sourceData = try Data(contentsOf: inputURL, options: [.mappedIfSafe])
        guard let document = PDFDocument(data: sourceData) else {
            throw PDFCompressionError.unreadable
        }
        guard !document.isEncrypted, !document.isLocked else { throw PDFCompressionError.encrypted }
        guard document.pageCount > 0, let catalog = document.documentRef?.catalog else {
            throw PDFCompressionError.unreadable
        }
        guard sourceData.range(of: Data("/ByteRange".utf8)) == nil, !hasSignature(in: catalog) else {
            throw PDFCompressionError.digitallySigned
        }

        let directory = outputDirectory ?? inputURL.deletingLastPathComponent()
        let temporaryURL = directory.appendingPathComponent(".dropsqueeze-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: temporaryURL) }

        let didWrite: Bool
        if #available(macOS 13.4, *) {
            let options: [PDFDocumentWriteOption: Any] = [
                .optimizeImagesForScreenOption: true,
                .saveImagesAsJPEGOption: true
            ]
            didWrite = document.write(to: temporaryURL, withOptions: options)
        } else {
            didWrite = document.write(to: temporaryURL)
        }
        guard didWrite else {
            throw PDFCompressionError.writeFailed
        }

        let fileManager = FileManager.default
        let sourceSize = Int64(sourceData.count)
        guard let resultSize = try fileManager.attributesOfItem(atPath: temporaryURL.path)[.size] as? NSNumber,
              resultSize.int64Value > 0 else {
            throw PDFCompressionError.writeFailed
        }
        guard resultSize.int64Value < sourceSize else { return nil }

        let stem = inputURL.deletingPathExtension().lastPathComponent
        let outputURL = try SidecarOutput.publish(temporaryURL, stem: stem, tag: "-compressed", extension: "pdf")
        return CompressedPDF(
            outputURL: outputURL,
            originalByteCount: sourceSize,
            resultByteCount: resultSize.int64Value
        )
    }

    private static func hasSignature(in catalog: CGPDFDictionaryRef) -> Bool {
        var permissions: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(catalog, "Perms", &permissions), let permissions {
            for key in ["DocMDP", "UR", "UR3"] {
                var value: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(permissions, key, &value) { return true }
            }
        }

        var form: CGPDFDictionaryRef?
        var fields: CGPDFArrayRef?
        guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
              CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { return false }
        var pending = [(fields, false)]
        var visited: Set<CGPDFDictionaryRef> = []
        while let (children, parentIsSignature) = pending.popLast() {
            for index in 0..<CGPDFArrayGetCount(children) {
                var field: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(children, index, &field), let field,
                      visited.insert(field).inserted else { continue }
                var fieldType: UnsafePointer<CChar>?
                CGPDFDictionaryGetName(field, "FT", &fieldType)
                let isSignature = fieldType.map { String(cString: $0) == "Sig" } ?? parentIsSignature
                var value: CGPDFDictionaryRef?
                if isSignature, CGPDFDictionaryGetDictionary(field, "V", &value) { return true }
                var subfields: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(field, "Kids", &subfields), let subfields {
                    pending.append((subfields, isSignature))
                }
            }
        }
        return false
    }
}
