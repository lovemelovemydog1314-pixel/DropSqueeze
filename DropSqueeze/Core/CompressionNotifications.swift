import Foundation
import UserNotifications

private enum CompressionNotificationIdentifiers {
    static let clipboardCategory = "DROPSQUEEZE_CLIPBOARD_COMPRESSION"
    static let undoAction = "DROPSQUEEZE_UNDO_CLIPBOARD_COMPRESSION"
}

enum CompressionNotice {
    case clipboard(fileCount: Int, originalBytes: Int64, resultBytes: Int64, undoID: UUID)
    case files(fileCount: Int, originalBytes: Int64, resultBytes: Int64, includesFormatConversion: Bool)
}

@MainActor
final class CompressionNotificationController: NSObject, UNUserNotificationCenterDelegate {
    private let center: UNUserNotificationCenter?
    private var authorizationTask: Task<Bool, Never>?
    private var authorizationTaskID: UUID?
    var onUndoClipboardCompression: ((UUID) -> Void)?

    init(center: UNUserNotificationCenter? = nil) {
        if let center {
            self.center = center
        } else if Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil {
            self.center = UNUserNotificationCenter.current()
        } else {
            self.center = nil
        }
        super.init()
        self.center?.delegate = self
        registerNotificationActions()
    }

    private func registerNotificationActions() {
        guard let center else { return }
        let undoAction = UNNotificationAction(
            identifier: CompressionNotificationIdentifiers.undoAction,
            title: L10n.tr("撤销"),
            options: []
        )
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: CompressionNotificationIdentifiers.clipboardCategory,
                actions: [undoAction],
                intentIdentifiers: [],
                options: []
            )
        ])
    }

    func post(_ notice: CompressionNotice) {
        guard center != nil else { return }
        registerNotificationActions()
        let content = UNMutableNotificationContent()
        let identifier: String

        switch notice {
        case .clipboard(let fileCount, let originalBytes, let resultBytes, let undoID):
            content.title = fileCount == 1 ? L10n.tr("剪贴板内容已压缩") : L10n.tr("剪贴板文件已压缩")
            content.body = Self.summary(
                fileCount: fileCount,
                originalBytes: originalBytes,
                resultBytes: resultBytes
            )
            content.categoryIdentifier = CompressionNotificationIdentifiers.clipboardCategory
            content.userInfo = ["undoID": undoID.uuidString]
            identifier = "clipboard-\(undoID.uuidString)"

        case .files(let fileCount, let originalBytes, let resultBytes, let includesFormatConversion):
            if includesFormatConversion {
                content.title = fileCount == 1 ? L10n.tr("文件格式转换完成") : L10n.tr("文件处理完成")
            } else {
                content.title = fileCount == 1 ? L10n.tr("文件压缩完成") : L10n.tr("批量压缩完成")
            }
            content.body = Self.summary(
                fileCount: fileCount,
                originalBytes: originalBytes,
                resultBytes: resultBytes
            ) + " · " + L10n.tr("原文件已保留")
            identifier = "files-\(UUID().uuidString)"
        }

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        Task { await addWhenAuthorized(request) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        guard response.actionIdentifier == CompressionNotificationIdentifiers.undoAction,
              let rawID = response.notification.request.content.userInfo["undoID"] as? String,
              let undoID = UUID(uuidString: rawID) else {
            completionHandler()
            return
        }

        Task { @MainActor [weak self] in
            self?.onUndoClipboardCompression?(undoID)
            completionHandler()
        }
    }

    private func addWhenAuthorized(_ request: UNNotificationRequest) async {
        guard let center else { return }
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            let task: Task<Bool, Never>
            let taskID: UUID
            if let existing = authorizationTask, let existingID = authorizationTaskID {
                task = existing
                taskID = existingID
            } else {
                let newID = UUID()
                let newTask = Task { [center] in
                    _ = try? await center.requestAuthorization(options: [.alert])
                    let updated = await center.notificationSettings()
                    return updated.authorizationStatus != .denied
                        && updated.authorizationStatus != .notDetermined
                }
                authorizationTask = newTask
                authorizationTaskID = newID
                task = newTask
                taskID = newID
            }
            let granted = await task.value
            if authorizationTaskID == taskID {
                authorizationTask = nil
                authorizationTaskID = nil
            }
            guard granted else { return }
        } else if settings.authorizationStatus == .denied {
            return
        }
        try? await center.add(request)
    }

    private static func summary(fileCount: Int, originalBytes: Int64, resultBytes: Int64) -> String {
        let count = fileCount == 1 ? "" : L10n.tr("%d 项 · ", fileCount)
        let original = ByteCountFormatter.string(fromByteCount: originalBytes, countStyle: .file)
        let result = ByteCountFormatter.string(fromByteCount: resultBytes, countStyle: .file)
        let change: String
        if originalBytes > resultBytes {
            let savedPercent = Int((Double(originalBytes - resultBytes) / Double(originalBytes)) * 100)
            change = L10n.tr("节省 %d%%", savedPercent)
        } else if resultBytes > originalBytes {
            let increase = ByteCountFormatter.string(fromByteCount: resultBytes - originalBytes, countStyle: .file)
            change = L10n.tr("增加 %@", increase)
        } else {
            change = L10n.tr("体积不变")
        }
        return "\(count)\(original) → \(result) · \(change)"
    }
}
