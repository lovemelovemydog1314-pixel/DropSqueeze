import CoreServices
import Darwin
import Foundation

enum DirectoryWatcherRetryPolicy {
    /// Wait times used between attempts to compress a file that failed for a temporary reason.
    static let delays: [TimeInterval] = [10, 60, 300]
}

struct DirectoryWatcherEvent {
    let url: URL
    /// 0 for the first delivery, 1... for automatic retries of a file that failed earlier.
    let retryAttempt: Int
}

/// Watches a folder and reports files once they look stable on disk.
///
/// A file is only reported after two consecutive scans agree on its size and modification date, so
/// half-written screenshots are not processed. If the handler reports a file back as failed for a
/// transient reason, the watcher re-delivers it after a backoff instead of forgetting about it.
@MainActor
final class DirectoryWatcher {
    /// The handler returns the URLs it could not process for a temporary reason.
    typealias Handler = ([DirectoryWatcherEvent]) async -> Set<URL>

    nonisolated static var retryDelays: [TimeInterval] { DirectoryWatcherRetryPolicy.delays }

    private struct FileStamp: Equatable {
        let size: Int64
        let modifiedAt: Date
        let createdAt: Date?
        let device: Int32?
        let inode: UInt64?
    }

    private struct Delivery {
        let event: DirectoryWatcherEvent
        let stamp: FileStamp

        var path: String { event.url.path }
    }

    private final class WeakWatcherBox: @unchecked Sendable {
        weak var watcher: DirectoryWatcher?
        init(_ watcher: DirectoryWatcher) {
            self.watcher = watcher
        }
    }

    private final class WatcherCleanupBox: @unchecked Sendable {
        var eventStream: FSEventStreamRef?
        var initialScan: Task<[String: FileStamp]?, Never>?
        var debounceWork: DispatchWorkItem?
        var retryWork: DispatchWorkItem?
        var deliveryTask: Task<Void, Never>?
        var weakBox: WeakWatcherBox?

        deinit {
            weakBox?.watcher = nil
            initialScan?.cancel()
            debounceWork?.cancel()
            retryWork?.cancel()
            deliveryTask?.cancel()
            if let stream = eventStream {
                if Thread.isMainThread {
                    FSEventStreamStop(stream)
                    FSEventStreamInvalidate(stream)
                    FSEventStreamRelease(stream)
                } else {
                    DispatchQueue.main.async {
                        FSEventStreamStop(stream)
                        FSEventStreamInvalidate(stream)
                        FSEventStreamRelease(stream)
                    }
                }
            }
        }
    }

    private let directoryURL: URL
    private let rule: FolderWatchRule
    private let onNewFiles: Handler
    private let retryDelays: [TimeInterval]
    private let resources = WatcherCleanupBox()
    private var knownFiles: [String: FileStamp] = [:]
    private var pendingFiles: [String: FileStamp] = [:]
    private var retryAttempts: [String: Int] = [:]
    private var retrySchedule: [String: Date] = [:]
    private var deliveryQueue: [Delivery] = []
    private var generation = 0
    private var scanVersion = 0
    private var initialChangedPaths: Set<String> = []
    private var hasBaseline = false

    private var eventStream: FSEventStreamRef? {
        get { resources.eventStream }
        set { resources.eventStream = newValue }
    }
    private var initialScan: Task<[String: FileStamp]?, Never>? {
        get { resources.initialScan }
        set { resources.initialScan = newValue }
    }
    private var debounceWork: DispatchWorkItem? {
        get { resources.debounceWork }
        set { resources.debounceWork = newValue }
    }
    private var retryWork: DispatchWorkItem? {
        get { resources.retryWork }
        set { resources.retryWork = newValue }
    }
    private var deliveryTask: Task<Void, Never>? {
        get { resources.deliveryTask }
        set { resources.deliveryTask = newValue }
    }

    init(
        directoryURL: URL,
        rule: FolderWatchRule = FolderWatchRule(),
        retryDelays: [TimeInterval] = DirectoryWatcher.retryDelays,
        onNewFiles: @escaping Handler
    ) {
        self.directoryURL = directoryURL
        self.rule = rule
        self.retryDelays = retryDelays
        self.onNewFiles = onNewFiles
    }

    @discardableResult
    func start() -> Bool {
        guard eventStream == nil else { return true }
        generation += 1
        hasBaseline = false
        let directory = directoryURL
        let scanRule = rule
        initialScan = Task.detached(priority: .utility) {
            Self.currentCandidates(directoryURL: directory, rule: scanRule)
        }
        let box = WeakWatcherBox(self)
        resources.weakBox = box
        var context = FSEventStreamContext(
            version: 0,
            info: UnsafeMutableRawPointer(Unmanaged.passUnretained(box).toOpaque()),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<WeakWatcherBox>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<WeakWatcherBox>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let paths = [directoryURL.path] as CFArray
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            Self.handleEvent,
            &context,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.75,
            UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagUseCFTypes)
        ) else {
            initialScan?.cancel()
            initialScan = nil
            resources.weakBox = nil
            return false
        }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            initialScan?.cancel()
            initialScan = nil
            resources.weakBox = nil
            return false
        }
        eventStream = stream
        let startGeneration = generation
        Task { @MainActor [weak self] in
            await self?.consumeInitialScanIfNeeded(generation: startGeneration)
        }
        return true
    }

    func stop() {
        generation += 1
        scanVersion += 1
        hasBaseline = false
        initialScan?.cancel()
        initialScan = nil
        initialChangedPaths.removeAll()
        knownFiles.removeAll()
        debounceWork?.cancel()
        debounceWork = nil
        retryWork?.cancel()
        retryWork = nil
        deliveryTask?.cancel()
        deliveryTask = nil
        deliveryQueue.removeAll()
        pendingFiles.removeAll()
        retryAttempts.removeAll()
        retrySchedule.removeAll()
        resources.weakBox = nil
        guard let eventStream else { return }
        FSEventStreamStop(eventStream)
        FSEventStreamInvalidate(eventStream)
        FSEventStreamRelease(eventStream)
        self.eventStream = nil
    }

    private static let handleEvent: FSEventStreamCallback = { _, info, numEvents, pathsPointer, flagsPointer, _ in
        guard let info else { return }
        let box = Unmanaged<WeakWatcherBox>.fromOpaque(info).takeUnretainedValue()
        let paths = unsafeBitCast(pathsPointer, to: NSArray.self) as? [String] ?? []
        let flags = Array(UnsafeBufferPointer(start: flagsPointer, count: min(numEvents, paths.count)))
        let changedFiles = zip(paths, flags).compactMap { path, flag -> String? in
            (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)) == 0
                ? DirectoryWatcher.normalizedPath(path)
                : nil
        }
        MainActor.assumeIsolated {
            guard let watcher = box.watcher else { return }
            if watcher.initialScan != nil { watcher.initialChangedPaths.formUnion(changedFiles) }
            watcher.scheduleScan()
        }
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func consumeInitialScanIfNeeded(generation currentGeneration: Int) async {
        guard let initialScan else { return }
        let baseline = await initialScan.value
        guard currentGeneration == generation, self.initialScan != nil else { return }
        self.initialScan = nil
        if let baseline {
            knownFiles = baseline.filter { path, _ in
                !initialChangedPaths.contains(Self.normalizedPath(path))
            }
            hasBaseline = true
        } else {
            hasBaseline = false
        }
        initialChangedPaths.removeAll()
    }

    private func scheduleScan() {
        guard eventStream != nil else { return }
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in await self?.scanForChanges() }
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func scanForChanges() async {
        guard eventStream != nil else { return }
        let currentGeneration = generation
        scanVersion += 1
        let version = scanVersion
        await consumeInitialScanIfNeeded(generation: currentGeneration)
        guard currentGeneration == generation, version == scanVersion else { return }
        let directory = directoryURL
        let scanRule = rule
        let current = await Task.detached(priority: .utility) {
            Self.currentCandidates(directoryURL: directory, rule: scanRule)
        }.value
        guard currentGeneration == generation, version == scanVersion, let current else { return }
        if !hasBaseline {
            knownFiles = current
            hasBaseline = true
            return
        }
        knownFiles = knownFiles.filter { current[$0.key] != nil }
        retryAttempts = retryAttempts.filter { current[$0.key] != nil }
        retrySchedule = retrySchedule.filter { current[$0.key] != nil }
        pendingFiles = pendingFiles.filter { path, pendingStamp in
            guard let currentStamp = current[path] else { return false }
            return currentStamp != knownFiles[path] && currentStamp == pendingStamp
        }
        var deliveries: [Delivery] = []
        for (path, stamp) in current where knownFiles[path] != stamp {
            if pendingFiles[path] == stamp {
                let event = DirectoryWatcherEvent(url: URL(fileURLWithPath: path), retryAttempt: 0)
                deliveries.append(Delivery(event: event, stamp: stamp))
                knownFiles[path] = stamp
                pendingFiles.removeValue(forKey: path)
                retryAttempts[path] = 0
                retrySchedule.removeValue(forKey: path)
            } else {
                pendingFiles[path] = stamp
            }
        }
        armRetryTimer()
        enqueue(deliveries)
        if !pendingFiles.isEmpty { scheduleScan() }
    }

    // MARK: - Delivery

    private func enqueue(_ events: [Delivery]) {
        guard !events.isEmpty else { return }
        deliveryQueue.append(contentsOf: events)
        startDeliveryIfNeeded()
    }

    private func startDeliveryIfNeeded() {
        guard deliveryTask == nil, !deliveryQueue.isEmpty else { return }
        let currentGeneration = generation
        deliveryTask = Task { [weak self] in
            await self?.drainDeliveries(generation: currentGeneration)
        }
    }

    private func drainDeliveries(generation: Int) async {
        while generation == self.generation, !deliveryQueue.isEmpty {
            let batch = deliveryQueue.filter(isCurrentDelivery)
            deliveryQueue.removeAll(keepingCapacity: true)
            guard !batch.isEmpty else { continue }
            let retryURLs = await onNewFiles(batch.map(\.event))
            guard generation == self.generation else { return }
            scheduleRetries(for: batch.filter { retryURLs.contains($0.event.url) && isCurrentDelivery($0) })
        }
        guard generation == self.generation else { return }
        deliveryTask = nil
    }

    // MARK: - Retries

    private func isCurrentDelivery(_ delivery: Delivery) -> Bool {
        knownFiles[delivery.path] == delivery.stamp && pendingFiles[delivery.path] == nil
    }

    private func scheduleRetries(for deliveries: [Delivery]) {
        guard !deliveries.isEmpty else { return }
        let now = Date()
        for delivery in deliveries {
            let path = delivery.path
            let attempt = retryAttempts[path] ?? 0
            guard attempt < retryDelays.count else {
                retrySchedule.removeValue(forKey: path)
                continue
            }
            retryAttempts[path] = attempt + 1
            retrySchedule[path] = now.addingTimeInterval(retryDelays[attempt])
        }
        armRetryTimer()
    }

    private func armRetryTimer() {
        retryWork?.cancel()
        retryWork = nil
        guard let earliest = retrySchedule.values.min() else { return }
        let delay = max(0, earliest.timeIntervalSinceNow)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.fireDueRetries() }
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func fireDueRetries() {
        guard eventStream != nil else { return }
        retryWork = nil
        let now = Date()
        let duePaths = retrySchedule.filter { $0.value <= now }.map(\.key).sorted()
        guard !duePaths.isEmpty else {
            armRetryTimer()
            return
        }
        var deliveries: [Delivery] = []
        for path in duePaths {
            retrySchedule.removeValue(forKey: path)
            guard let stamp = knownFiles[path], pendingFiles[path] == nil,
                  FileManager.default.fileExists(atPath: path) else {
                retryAttempts.removeValue(forKey: path)
                continue
            }
            let event = DirectoryWatcherEvent(
                url: URL(fileURLWithPath: path),
                retryAttempt: retryAttempts[path] ?? 1
            )
            deliveries.append(Delivery(event: event, stamp: stamp))
        }
        enqueue(deliveries)
        armRetryTimer()
    }

    // MARK: - Scanning

    private nonisolated static func currentCandidates(directoryURL: URL, rule: FolderWatchRule) -> [String: FileStamp]? {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey
        ]
        var candidates: [String: FileStamp] = [:]
        func addCandidate(_ url: URL) {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let size = values.fileSize,
                  rule.accepts(url, size: Int64(size)),
                  let modifiedAt = values.contentModificationDate else { return }
            var status = stat()
            let hasStat = stat(url.path, &status) == 0
            candidates[url.path] = FileStamp(
                size: Int64(size),
                modifiedAt: modifiedAt,
                createdAt: values.creationDate,
                device: hasStat ? status.st_dev : nil,
                inode: hasStat ? status.st_ino : nil
            )
        }

        if rule.includeSubfolders {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  FileManager.default.isReadableFile(atPath: directoryURL.path) else { return nil }
            var rootFailed = false
            let rootPath = directoryURL.standardizedFileURL.path
            guard let enumerator = FileManager.default.enumerator(
                at: directoryURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, _ in
                    if url.standardizedFileURL.path == rootPath { rootFailed = true }
                    return true
                }
            ) else { return nil }
            for case let url as URL in enumerator { addCandidate(url) }
            if rootFailed { return nil }
        } else {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { return nil }
            for url in entries { addCandidate(url) }
        }
        return candidates
    }
}
