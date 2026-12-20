import Darwin
import Foundation
import WeChatForAgentCore
import WeChatShareKit

/// Host-side consumer of the Share Extension inbox (`~/Library/Application Support/WeChatForAgent/ShareInbox/Ready`).
///
/// Wake-ups come from two independent sources (belt-and-suspenders):
/// 1. `ShareInboxSignal` distributed notification posted by the sandboxed `.appex` after it commits a batch.
/// 2. A `DispatchSource` vnode watcher on `Ready/` (`.write` fires on the atomic staging → ready rename).
/// A drain also runs immediately on `start()`, because the `.appex` may have launched us and posted before
/// we were listening.
///
/// All filesystem / ZIP / parsing work runs OFF the main actor; only delivery callbacks run on it.
/// Every batch is marked processed after it is handled — including corrupt ones (after `onBatchFailed`) —
/// so a bad batch can never cause an infinite retry loop.
@MainActor
final class ShareInboxWatcher {
    struct IncomingShareBatch: Sendable {
        let batchDir: URL
        let manifest: ShareBatchManifest
        let parsed: ParsedNativeForward
    }

    var onBatchReady: ((IncomingShareBatch) -> Void)?
    var onBatchFailed: ((ShareSlotAction, String) -> Void)?

    private(set) var isRunning = false

    private var signalObserver: NSObjectProtocol?
    private var directorySource: DispatchSourceFileSystemObject?
    private var inFlightBatchIDs: Set<String> = []
    private var isDraining = false
    private var drainRequested = false

    private var attachmentsRootProvider: (() -> URL)?
    private var selfNamesProvider: (() -> [String])?
    private var titleHintProvider: (() -> String?)?
    private var redactionProvider: (() -> RedactionOptions)?

    private enum Outcome: Sendable {
        case ready(IncomingShareBatch)
        case failed(ShareSlotAction, String)
    }

    init() {}

    func start(
        attachmentsRootProvider: @escaping () -> URL,
        selfNamesProvider: @escaping () -> [String],
        titleHintProvider: @escaping () -> String?,
        redactionProvider: (() -> RedactionOptions)? = nil
    ) {
        stop()
        self.attachmentsRootProvider = attachmentsRootProvider
        self.selfNamesProvider = selfNamesProvider
        self.titleHintProvider = titleHintProvider
        self.redactionProvider = redactionProvider
        isRunning = true

        let paths = ShareInboxPaths.default
        // Cheap mkdir calls; must exist before the vnode watcher can open `Ready/`.
        // The sandboxed appex cannot create folders above ShareInbox/ itself.
        try? paths.ensureDirectories()
        Task.detached(priority: .utility) {
            paths.pruneProcessed()
        }

        signalObserver = ShareInboxSignal.observe(queue: .main) { [weak self] in
            Task { @MainActor in
                self?.drainReadyBatches()
            }
        }
        installDirectoryWatcher(at: paths.readyRoot)
        drainReadyBatches()
    }

    func stop() {
        if let observer = signalObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            signalObserver = nil
        }
        if let source = directorySource {
            source.cancel() // file descriptor is closed in the cancel handler
            directorySource = nil
        }
        isRunning = false
        drainRequested = false
    }

    // MARK: - Directory Watcher

    private func installDirectoryWatcher(at url: URL) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in
                self?.drainReadyBatches()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        directorySource = source
        source.resume()
    }

    // MARK: - Drain

    /// Processes every ready batch sequentially (oldest first). Coalesces concurrent wake-ups:
    /// if a drain is already running, one more pass is scheduled after it finishes.
    func drainReadyBatches() {
        guard isRunning else { return }
        if isDraining {
            drainRequested = true
            return
        }
        isDraining = true

        let paths = ShareInboxPaths.default
        let attachmentsRoot = attachmentsRootProvider?()
            ?? AppSettings().exportDirectoryURL.appendingPathComponent("attachments", isDirectory: true)
        let selfNames = selfNamesProvider?() ?? []
        let fallbackHint = titleHintProvider?()
        let explicitRedaction = redactionProvider?()

        Task { [weak self] in
            let dirs = await Task.detached(priority: .userInitiated) {
                paths.listReadyBatchDirectories()
            }.value

            for dir in dirs {
                guard let self else { return }
                guard self.isRunning else {
                    self.isDraining = false
                    return
                }
                let key = dir.lastPathComponent
                guard !self.inFlightBatchIDs.contains(key) else { continue }
                self.inFlightBatchIDs.insert(key)

                let outcome = await Task.detached(priority: .userInitiated) {
                    Self.process(
                        batchDir: dir,
                        paths: paths,
                        attachmentsRoot: attachmentsRoot,
                        selfNames: selfNames,
                        fallbackTitleHint: fallbackHint,
                        explicitRedaction: explicitRedaction
                    )
                }.value

                // `markBatchProcessed` always removes the directory from `Ready/`, so the ID can be released.
                self.inFlightBatchIDs.remove(key)
                guard self.isRunning else {
                    self.isDraining = false
                    return
                }
                switch outcome {
                case .ready(let batch):
                    self.onBatchReady?(batch)
                case .failed(let action, let message):
                    self.onBatchFailed?(action, message)
                }
            }

            guard let self else { return }
            self.isDraining = false
            if self.drainRequested {
                self.drainRequested = false
                self.drainReadyBatches()
            }
        }
    }

    nonisolated private static func process(
        batchDir: URL,
        paths: ShareInboxPaths,
        attachmentsRoot: URL,
        selfNames: [String],
        fallbackTitleHint: String?,
        explicitRedaction: RedactionOptions?
    ) -> Outcome {
        let manifest: ShareBatchManifest
        do {
            manifest = try paths.readManifest(in: batchDir)
        } catch {
            paths.markBatchProcessed(batchDir)
            return .failed(.copyToCodex, "无法读取转发清单：\(error.localizedDescription)")
        }

        // Fail closed: the batch was written by the sandboxed appex, so every item path is untrusted.
        // `validatedURL` enforces `items/<file>`, no traversal, no symlinks / hard links, regular files only.
        let fileURLs: [URL]
        do {
            fileURLs = try manifest.items.map { try manifest.validatedURL(for: $0, in: batchDir) }
        } catch {
            paths.markBatchProcessed(batchDir)
            return .failed(manifest.action, "转发内容未通过安全校验，已丢弃：\(error.localizedDescription)")
        }
        let hint = manifest.sourceTitleHint.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitleHint
        let effectiveRedaction = explicitRedaction ?? SettingsStore().load().defaultRedaction
        do {
            let parsed = try WeChatNativeForwardParser().parseSharedFiles(
                fileURLs,
                batchID: manifest.batchID,
                attachmentsRoot: attachmentsRoot,
                titleHint: hint,
                selfNames: selfNames,
                redaction: effectiveRedaction
            )
            paths.markBatchProcessed(batchDir)
            return .ready(IncomingShareBatch(batchDir: batchDir, manifest: manifest, parsed: parsed))
        } catch {
            paths.markBatchProcessed(batchDir)
            return .failed(manifest.action, error.localizedDescription)
        }
    }
}
