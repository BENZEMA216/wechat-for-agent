import AppKit
import Foundation
import UniformTypeIdentifiers
import WeChatShareKit

/// Headless Share Extension principal class.
///
/// It shows no UI: it copies every attachment WeChat (or any app) hands over into the
/// shared ShareInbox, commits the batch atomically, pings the host app and completes the
/// request immediately so the share sheet closes without stealing focus.
@objc(RCWeChatShareViewController)
final class ShareViewController: NSViewController {
    private var didStart = false

    override func loadView() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        self.view = view
        preferredContentSize = .zero
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard !didStart else { return }
        didStart = true

        Task { @MainActor [weak self] in
            await self?.handleShare()
        }
    }

    @MainActor
    private func handleShare() async {
        guard let context = extensionContext else { return }
        let action = ShareSlotAction.fromBundle()
        let inputItems = context.inputItems.compactMap { $0 as? NSExtensionItem }
        let providers = inputItems.flatMap { $0.attachments ?? [] }
        let titleHint = inputItems.lazy
            .compactMap { $0.attributedTitle?.string ?? $0.attributedContentText?.string }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }

        let inbox = ShareInboxPaths.default
        var stagingDir: URL?
        do {
            guard !providers.isEmpty else { throw ShareImportError.empty }
            let batchID = UUID().uuidString
            let dir = try await Self.createStagingBatchWakingHost(inbox, batchID: batchID)
            stagingDir = dir

            let items = try await ShareAttachmentImporter(stagingDir: dir).importAll(providers)
            guard !items.isEmpty else { throw ShareImportError.empty }

            let manifest = ShareBatchManifest(
                batchID: batchID,
                createdAt: Date(),
                action: action,
                items: items,
                sourceTitleHint: titleHint.map { String($0.prefix(200)) }
            )
            try inbox.commitStagingBatch(stagingDir: dir, manifest: manifest)
            stagingDir = nil

            ShareInboxSignal.post()
            Self.launchHostIfNeeded()
            context.completeRequest(returningItems: nil, completionHandler: nil)
        } catch {
            if let stagingDir { inbox.discardStagingBatch(stagingDir) }
            NSLog("[WeChatForAgentShare] share import failed: %@", String(describing: error))
            context.cancelRequest(withError: error as NSError)
        }
    }

    /// The sandbox only lets the extension write inside ShareInbox/. If the host has never run,
    /// the folders above it may not exist yet: wake the host (it calls `ensureDirectories()` at
    /// launch) and retry for up to ~4s before giving up.
    @MainActor
    private static func createStagingBatchWakingHost(_ inbox: ShareInboxPaths, batchID: String) async throws -> URL {
        do {
            return try inbox.createStagingBatch(batchID: batchID)
        } catch {
            launchHostIfNeeded()
            var lastError = error
            for _ in 0..<16 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                do {
                    return try inbox.createStagingBatch(batchID: batchID)
                } catch {
                    lastError = error
                }
            }
            throw lastError
        }
    }

    /// Best-effort, non-activating launch of the containing host app.
    @MainActor
    private static func launchHostIfNeeded() {
        let hostID = ShareInboxConstants.hostBundleID
        guard NSRunningApplication.runningApplications(withBundleIdentifier: hostID).isEmpty else { return }

        // .../WeChat for Agent.app/Contents/PlugIns/Foo.appex -> WeChat for Agent.app
        let appURL = Bundle.main.bundleURL
            .deletingLastPathComponent()  // PlugIns
            .deletingLastPathComponent()  // Contents
            .deletingLastPathComponent()  // .app
        guard appURL.pathExtension == "app",
              Bundle(url: appURL)?.bundleIdentifier == hostID else { return }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
            if let error {
                NSLog("[WeChatForAgentShare] host launch skipped: %@", String(describing: error))
            }
        }
    }
}

// MARK: - Import

enum ShareImportError: Error, LocalizedError {
    case empty
    case tooLarge(limit: Int64)
    case unsupported(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .empty: return "Nothing to share."
        case let .tooLarge(limit): return "Shared content exceeds \(limit / 1024 / 1024) MiB."
        case let .unsupported(types): return "Unsupported share content: \(types)"
        case let .unreadable(detail): return "Could not read shared content: \(detail)"
        }
    }
}

/// Copies item-provider payloads into `<stagingDir>/items/` with sanitized names and 0o600 perms.
final class ShareAttachmentImporter: @unchecked Sendable {
    private let itemsDir: URL
    private let lock = NSLock()
    private var totalBytes: Int64 = 0
    private var usedNames = Set<String>()
    private var counter = 0

    init(stagingDir: URL) {
        itemsDir = stagingDir.appendingPathComponent(ShareInboxConstants.itemsDirectoryName, isDirectory: true)
    }

    @MainActor
    func importAll(_ providers: [NSItemProvider]) async throws -> [ShareManifestItem] {
        var results: [ShareManifestItem] = []
        var lastError: Error?
        for provider in providers {
            do {
                if let item = try await importOne(provider) { results.append(item) }
            } catch ShareImportError.tooLarge(let limit) {
                throw ShareImportError.tooLarge(limit: limit)
            } catch {
                lastError = error
                NSLog("[WeChatForAgentShare] skipped attachment: %@", String(describing: error))
            }
        }
        if results.isEmpty, let lastError { throw lastError }
        return results
    }

    @MainActor
    private func importOne(_ provider: NSItemProvider) async throws -> ShareManifestItem? {
        let registered = provider.registeredTypeIdentifiers

        // 1. File URL (WeChat "转发到其他应用" ZIP, Finder files): keeps the original filename.
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            do {
                return try await importFileURL(provider)
            } catch ShareImportError.tooLarge(let limit) {
                throw ShareImportError.tooLarge(limit: limit)
            } catch {
                // Fall through to data/text representations only for non-size errors.
            }
        }

        // 2. Any data-backed representation (zip, image, pdf, generic data).
        let dataTypes = registered.filter { id in
            guard let type = UTType(id) else { return false }
            return type.conforms(to: .data) && !type.conforms(to: .text)
        }
        let preferred = dataTypes.sorted { rank($0) < rank($1) }
        for typeID in preferred {
            do {
                return try await importFileRepresentation(provider, typeIdentifier: typeID)
            } catch ShareImportError.tooLarge(let limit) {
                throw ShareImportError.tooLarge(limit: limit)
            } catch {
                // Try next representation.
            }
        }

        // 3. Plain text / URLs shared as text.
        if let textType = registered.first(where: { UTType($0)?.conforms(to: .text) == true })
            ?? (provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) ? UTType.url.identifier : nil) {
            return try await importText(provider, typeIdentifier: textType)
        }

        throw ShareImportError.unsupported(registered.joined(separator: ","))
    }

    private func rank(_ typeID: String) -> Int {
        guard let type = UTType(typeID) else { return 9 }
        if type.conforms(to: .zip) { return 0 }
        if type.conforms(to: .archive) { return 1 }
        if type.conforms(to: .image) || type.conforms(to: .movie) { return 2 }
        if type.conforms(to: .pdf) { return 3 }
        if type == .data { return 8 }
        return 5
    }

    // MARK: Loaders

    @MainActor
    private func importFileURL(_ provider: NSItemProvider) async throws -> ShareManifestItem {
        let url: URL = try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                if let error { return continuation.resume(throwing: error) }
                if let url = item as? URL { return continuation.resume(returning: url) }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    return continuation.resume(returning: url)
                }
                if let string = item as? String, let url = URL(string: string), url.isFileURL {
                    return continuation.resume(returning: url)
                }
                continuation.resume(throwing: ShareImportError.unreadable("file-url item"))
            }
        }
        guard url.isFileURL else { throw ShareImportError.unreadable("not a file URL") }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey])
        if values?.isDirectory == true {
            throw ShareImportError.unsupported("directory")
        }
        let typeID = values?.contentType?.identifier
            ?? UTType(filenameExtension: url.pathExtension)?.identifier
            ?? UTType.data.identifier
        return try copyFile(at: url, originalName: url.lastPathComponent, typeIdentifier: typeID)
    }

    @MainActor
    private func importFileRepresentation(_ provider: NSItemProvider, typeIdentifier: String) async throws -> ShareManifestItem {
        let suggested = provider.suggestedName
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { [self] url, error in
                // The temporary file is deleted when this handler returns: copy synchronously.
                if let error { return continuation.resume(throwing: error) }
                guard let url else { return continuation.resume(throwing: ShareImportError.unreadable(typeIdentifier)) }
                var name = suggested ?? url.lastPathComponent
                if (name as NSString).pathExtension.isEmpty,
                   let ext = UTType(typeIdentifier)?.preferredFilenameExtension {
                    name += ".\(ext)"
                }
                do {
                    continuation.resume(returning: try copyFile(at: url, originalName: name, typeIdentifier: typeIdentifier))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @MainActor
    private func importText(_ provider: NSItemProvider, typeIdentifier: String) async throws -> ShareManifestItem {
        let text: String = try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, error in
                if let error { return continuation.resume(throwing: error) }
                switch item {
                case let string as String: continuation.resume(returning: string)
                case let attributed as NSAttributedString: continuation.resume(returning: attributed.string)
                case let url as URL: continuation.resume(returning: url.absoluteString)
                case let data as Data:
                    if let string = String(data: data, encoding: .utf8) {
                        continuation.resume(returning: string)
                    } else {
                        continuation.resume(throwing: ShareImportError.unreadable("non-UTF-8 text"))
                    }
                default:
                    continuation.resume(throwing: ShareImportError.unreadable("text item"))
                }
            }
        }
        let data = Data(text.utf8)
        guard !data.isEmpty else { throw ShareImportError.empty }
        let name = (provider.suggestedName.map { ($0 as NSString).pathExtension.isEmpty ? "\($0).txt" : $0 }) ?? "shared-text.txt"
        return try writeData(data, originalName: name, typeIdentifier: UTType.utf8PlainText.identifier)
    }

    // MARK: Writing

    /// Charges `bytes` against the per-batch cap; throws once the cap would be exceeded.
    private func charge(_ bytes: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        guard totalBytes + bytes <= ShareInboxConstants.maxBatchBytes else {
            throw ShareImportError.tooLarge(limit: ShareInboxConstants.maxBatchBytes)
        }
        totalBytes += bytes
    }

    private func refund(_ bytes: Int64) {
        guard bytes > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        totalBytes = max(0, totalBytes - bytes)
    }

    private func reserve(bytes: Int64, originalName: String) throws -> (URL, String) {
        try charge(bytes)
        lock.lock()
        defer { lock.unlock() }
        counter += 1
        var name = String(format: "%03d-%@", counter, Self.sanitize(originalName))
        while usedNames.contains(name) { name = "x" + name }
        usedNames.insert(name)
        return (itemsDir.appendingPathComponent(name, isDirectory: false), name)
    }

    /// Streams the bytes of a regular file into a fresh 0o600 file (O_EXCL|O_NOFOLLOW).
    /// Rejects leaf symlinks at the source with `O_NOFOLLOW`; every written byte is charged against the cap.
    private func copyFile(at source: URL, originalName: String, typeIdentifier: String) throws -> ShareManifestItem {
        let src = open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard src >= 0 else {
            if errno == ELOOP {
                throw ShareImportError.unsupported("symlink")
            }
            throw ShareImportError.unreadable("open source (errno \(errno))")
        }
        defer { close(src) }
        var st = stat()
        guard fstat(src, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
            throw ShareImportError.unsupported("non-regular file")
        }

        let (destination, name) = try reserve(bytes: 0, originalName: originalName)
        let dst = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard dst >= 0 else { throw ShareImportError.unreadable("create \(name) (errno \(errno))") }
        var written: Int64 = 0
        var charged: Int64 = 0
        do {
            defer { close(dst) }
            let chunkSize = 1 << 20
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 16)
            defer { buffer.deallocate() }
            while true {
                let n = read(src, buffer, chunkSize)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw ShareImportError.unreadable("read \(name) (errno \(errno))")
                }
                if n == 0 { break }
                try charge(Int64(n))
                charged += Int64(n)
                var offset = 0
                while offset < n {
                    let w = write(dst, buffer.advanced(by: offset), n - offset)
                    if w < 0 {
                        if errno == EINTR { continue }
                        throw ShareImportError.unreadable("write \(name) (errno \(errno))")
                    }
                    offset += w
                }
                written += Int64(n)
            }
            _ = fchmod(dst, 0o600)
        } catch {
            _ = unlink(destination.path)
            refund(charged)
            throw error
        }
        let finalSize = written
        return ShareManifestItem(
            relativePath: "\(ShareInboxConstants.itemsDirectoryName)/\(name)",
            originalFilename: originalName,
            typeIdentifier: typeIdentifier,
            byteSize: finalSize
        )
    }

    private func writeData(_ data: Data, originalName: String, typeIdentifier: String) throws -> ShareManifestItem {
        let byteCount = Int64(data.count)
        let (destination, name) = try reserve(bytes: byteCount, originalName: originalName)
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            refund(byteCount)
            throw ShareImportError.unreadable("create \(name) (errno \(errno))")
        }
        defer { close(fd) }
        let ok = data.withUnsafeBytes { raw -> Bool in
            guard var base = raw.baseAddress else { return true }
            var remaining = raw.count
            while remaining > 0 {
                let w = write(fd, base, remaining)
                if w < 0 { if errno == EINTR { continue }; return false }
                remaining -= w
                base = base.advanced(by: w)
            }
            return true
        }
        guard ok else {
            _ = unlink(destination.path)
            refund(byteCount)
            throw ShareImportError.unreadable("write \(name)")
        }
        _ = fchmod(fd, 0o600)
        return ShareManifestItem(
            relativePath: "\(ShareInboxConstants.itemsDirectoryName)/\(name)",
            originalFilename: originalName,
            typeIdentifier: typeIdentifier,
            byteSize: byteCount
        )
    }

    /// Keeps the last path component only, strips separators/control chars and leading dots,
    /// caps length while preserving the extension.
    static func sanitize(_ raw: String) -> String {
        let last = (raw as NSString).lastPathComponent
        let forbidden = CharacterSet(charactersIn: "/:\\\0").union(.controlCharacters).union(.newlines)
        var cleaned = String(String.UnicodeScalarView(last.unicodeScalars.map { forbidden.contains($0) ? "_" : $0 }))
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty { cleaned = "attachment" }
        let ext = (cleaned as NSString).pathExtension
        let stem = (cleaned as NSString).deletingPathExtension
        let maxStem = 120
        if stem.count > maxStem {
            cleaned = String(stem.prefix(maxStem)) + (ext.isEmpty ? "" : ".\(String(ext.prefix(16)))")
        }
        return cleaned
    }
}
