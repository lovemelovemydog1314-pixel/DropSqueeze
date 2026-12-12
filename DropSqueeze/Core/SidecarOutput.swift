import Darwin
import Foundation

enum SidecarOutput {
    private static let fallbackMoveLock = NSLock()

    /// The completed temporary file and its final name are in the same directory.
    static func publish(_ file: URL, stem: String, tag: String = "", extension fileExtension: String) throws -> URL {
        let directory = file.deletingLastPathComponent()
        var index = 1
        while true {
            let suffix = tag + (index == 1 ? "" : "-\(index)") + ".\(fileExtension)"
            // Long source names still need space for the extension and collision suffix.
            var name = ""
            var remainingBytes = 255 - suffix.utf8.count
            for character in stem {
                let length = String(character).utf8.count
                guard length <= remainingBytes else { break }
                name.append(character)
                remainingBytes -= length
            }
            if name.isEmpty { name = "compressed" }
            let candidate = directory.appendingPathComponent(name + suffix)
            if candidate.standardizedFileURL.path == file.standardizedFileURL.path { return file }
            if renamex_np(file.path, candidate.path, UInt32(RENAME_EXCL)) == 0 { return candidate }
            switch errno {
            case EEXIST:
                let fileID = try? file.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
                let candidateID = try? candidate.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
                if let fileID, let candidateID, fileID.isEqual(candidateID) {
                    if rename(file.path, candidate.path) == 0 { return candidate }
                    return file
                }
                index += 1
            case ENOTSUP:
                // Some volumes, including exFAT, lack exclusive rename. Serialize the
                // Foundation move there so two in-app exports cannot claim the same name.
                fallbackMoveLock.lock()
                defer { fallbackMoveLock.unlock() }
                do {
                    try FileManager.default.moveItem(at: file, to: candidate)
                    return candidate
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    index += 1
                }
            default:
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: candidate.path])
            }
        }
    }
}
