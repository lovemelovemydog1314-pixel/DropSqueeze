import Darwin
import Foundation

enum SidecarOutput {
    private static let fallbackMoveLock = NSLock()

    /// The completed temporary file and its final name are in the same directory.
    static func publish(_ file: URL, stem: String, tag: String = "", extension fileExtension: String) throws -> URL {
        try publish(file, to: file.deletingLastPathComponent(), stem: stem, tag: tag, extension: fileExtension)
    }

    /// Publishes a completed file into `destinationDirectory`, staging across directories/volumes safely.
    static func publish(_ file: URL, to destinationDirectory: URL, stem: String, tag: String = "", extension fileExtension: String) throws -> URL {
        let fileManager = FileManager.default
        let sourceDirPath = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let destDirPath = destinationDirectory.resolvingSymlinksInPath().standardizedFileURL.path

        var workingFile = file
        var createdCopy = false
        var movedIntoDest = false
        if sourceDirPath != destDirPath {
            let stagedTemp = destinationDirectory.appendingPathComponent(".dropsqueeze-\(UUID().uuidString).tmp")
            do {
                try fileManager.moveItem(at: file, to: stagedTemp)
                movedIntoDest = true
            } catch {
                try fileManager.copyItem(at: file, to: stagedTemp)
                createdCopy = true
            }
            workingFile = stagedTemp
        }

        do {
            let published = try publishInSameDirectory(
                workingFile,
                directory: destinationDirectory,
                stem: stem,
                tag: tag,
                extension: fileExtension
            )
            if createdCopy {
                try? fileManager.removeItem(at: file)
            }
            return published
        } catch {
            if createdCopy {
                try? fileManager.removeItem(at: workingFile)
            } else if movedIntoDest {
                try? fileManager.moveItem(at: workingFile, to: file)
            }
            throw error
        }
    }

    private static func publishInSameDirectory(
        _ file: URL,
        directory: URL,
        stem: String,
        tag: String,
        extension fileExtension: String
    ) throws -> URL {
        var index = 1
        while true {
            let suffix = tag + (index == 1 ? "" : "-\(index)") + ".\(fileExtension)"
            // Long source names still need space for the extension and collision suffix (using NFD byte length for HFS+ safety).
            var name = ""
            let suffixNFDBytes = suffix.decomposedStringWithCanonicalMapping.utf8.count
            var remainingBytes = max(0, 255 - suffixNFDBytes)
            for character in stem {
                let length = String(character).decomposedStringWithCanonicalMapping.utf8.count
                guard length <= remainingBytes else { break }
                name.append(character)
                remainingBytes -= length
            }
            if name.isEmpty {
                let fallback = "compressed"
                let fallbackBytes = fallback.decomposedStringWithCanonicalMapping.utf8.count
                name = fallbackBytes <= max(0, 255 - suffixNFDBytes) ? fallback : "out"
            }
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
            case ENOTSUP, EINVAL:
                // Some volumes, including exFAT or network filesystems, lack exclusive rename.
                // Serialize the Foundation move there so two in-app exports cannot claim the same name.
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
