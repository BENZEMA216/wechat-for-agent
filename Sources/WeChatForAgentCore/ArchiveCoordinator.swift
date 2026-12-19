import Foundation

/// Single shared serialization actor coordinating ALL reads, writes, imports, and deletes
/// under `~/RawContext/WeChat/`. Prevents ambient OCR/notification writes from racing with
/// explicit user imports, excludes, or deletes (no resurrected deleted/excluded chats).
public actor ArchiveCoordinator {
    private let exporter = MarkdownExporter()
    private let bridge = RawMemoryBridge()
    private var slugEpochs: [String: UInt64] = [:]

    public init() {}

    public func currentEpoch(forTitle title: String) -> UInt64 {
        let slug = TextSanitizer.safeFileSlug(for: title).lowercased()
        return slugEpochs[slug, default: 0]
    }

    @discardableResult
    public func invalidate(title: String) -> UInt64 {
        let slug = TextSanitizer.safeFileSlug(for: title).lowercased()
        let next = slugEpochs[slug, default: 0] &+ 1
        slugEpochs[slug] = next
        return next
    }

    public func persistAmbient(
        draft: ChatSessionDraft,
        expectedEpoch: UInt64,
        settings: AppSettings
    ) -> ExportResult? {
        guard settings.allowsAmbientCapture(forTitle: draft.title) else { return nil }
        let slug = TextSanitizer.safeFileSlug(for: draft.title).lowercased()
        guard slugEpochs[slug, default: 0] == expectedEpoch else { return nil }

        guard let result = try? exporter.export(
            draft: draft,
            to: settings.exportDirectoryURL,
            redaction: settings.defaultRedaction,
            mergeExisting: true
        ) else {
            return nil
        }

        if settings.rawMemorySyncEnabled && !result.newlyAddedMessages.isEmpty {
            let deltaDraft = ChatSessionDraft(
                title: result.exportedDraft.title,
                isGroup: result.exportedDraft.isGroup,
                source: result.exportedDraft.source,
                messages: result.newlyAddedMessages,
                exportedAt: result.exportedDraft.exportedAt
            )
            let endpoint = settings.rawMemoryEndpoint
            let bridgeRef = bridge
            Task {
                _ = await bridgeRef.push(draft: deltaDraft, endpoint: endpoint)
            }
        }
        return result
    }

    public func exportExplicit(
        draft: ChatSessionDraft,
        to rootDir: URL,
        redaction: RedactionOptions,
        mergeExisting: Bool,
        pushRawMemory: Bool,
        rawMemoryEndpoint: String
    ) throws -> ExportResult {
        let result = try exporter.export(
            draft: draft,
            to: rootDir,
            redaction: redaction,
            mergeExisting: mergeExisting
        )
        if pushRawMemory {
            let deltaMessages = result.newlyAddedMessages.isEmpty && !result.mergedWithExisting
                ? result.exportedDraft.messages
                : result.newlyAddedMessages
            if !deltaMessages.isEmpty {
                let deltaDraft = ChatSessionDraft(
                    title: result.exportedDraft.title,
                    isGroup: result.exportedDraft.isGroup,
                    source: result.exportedDraft.source,
                    messages: deltaMessages,
                    exportedAt: result.exportedDraft.exportedAt
                )
                let bridgeRef = bridge
                Task {
                    _ = await bridgeRef.push(draft: deltaDraft, endpoint: rawMemoryEndpoint)
                }
            }
        }
        return result
    }

    public func deleteChat(title: String, fileURL: URL, in rootDir: URL) throws {
        _ = invalidate(title: title)
        try exporter.deleteExportedChat(fileURL: fileURL, in: rootDir)
    }

    public func listChats(in rootDir: URL) -> [ExportedChatSummary] {
        exporter.listExportedChats(in: rootDir)
    }

    public func rebuildIndex(in rootDir: URL) throws {
        try exporter.rebuildIndex(in: rootDir)
    }
}
