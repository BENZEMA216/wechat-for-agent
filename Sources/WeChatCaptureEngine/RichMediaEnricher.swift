import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision
import WeChatForAgentCore

// MARK: - Private Attachment Persistence (0o700 dir / 0o600 atomic file / SHA-256 dedup)

public enum MediaAttachmentStore: Sendable {
    /// Writes image/media bytes atomically into `<rootDir>/attachments/<prefix>_<sha256_12>.<ext>`
    /// with strict `0o700` directory and `0o600` file permissions, returning whether a new file was created.
    public static func savePrivateImageDetailed(
        data: Data,
        prefix: String = "img",
        fileExtension rawExt: String = "png",
        rootDir: URL
    ) -> (url: URL, createdNew: Bool)? {
        guard !data.isEmpty else { return nil }
        let fm = FileManager.default
        let attachmentsDir = rootDir.appendingPathComponent("attachments", isDirectory: true)
        let safePrefix = String(prefix.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
        let finalPrefix = safePrefix.isEmpty ? "img" : safePrefix
        let safeExt = String(rawExt.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        let finalExt = safeExt.isEmpty ? "png" : safeExt

        let digest = SHA256.hash(data: data)
        let shortHash = digest.map { String(format: "%02x", $0) }.joined().prefix(12)
        let destURL = attachmentsDir.appendingPathComponent("\(finalPrefix)_\(shortHash).\(finalExt)")

        do {
            try fm.createDirectory(
                at: attachmentsDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: attachmentsDir.path)

            if fm.fileExists(atPath: destURL.path) {
                _ = chmod(destURL.path, 0o600)
                return (destURL, false)
            }

            let tempURL = attachmentsDir.appendingPathComponent(".tmp_\(UUID().uuidString)")
            guard fm.createFile(
                atPath: tempURL.path,
                contents: data,
                attributes: [.posixPermissions: 0o600]
            ) else {
                return nil
            }
            _ = chmod(tempURL.path, 0o600)
            if Darwin.rename(tempURL.path, destURL.path) != 0 {
                try? fm.removeItem(at: tempURL)
                return nil
            }
            return (destURL, true)
        } catch {
            return nil
        }
    }

    /// Writes image/media bytes atomically into `<rootDir>/attachments/<prefix>_<sha256_12>.<ext>`.
    public static func savePrivateImage(
        data: Data,
        prefix: String = "img",
        fileExtension rawExt: String = "png",
        rootDir: URL
    ) -> URL? {
        savePrivateImageDetailed(data: data, prefix: prefix, fileExtension: rawExt, rootDir: rootDir)?.url
    }

    public static func abbreviateHomePath(
        _ path: String,
        homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        if path == homeDirectoryPath { return "~" }
        if path.hasPrefix(homeDirectoryPath + "/") {
            return "~" + path.dropFirst(homeDirectoryPath.count)
        }
        return path
    }

    public static func formatImageBubbleText(
        fileURL: URL,
        homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        "[图片] @\(abbreviateHomePath(fileURL.path, homeDirectoryPath: homeDirectoryPath))"
    }

    /// Encodes a `CGImage` as PNG data via thread-safe `ImageIO` (`CGImageDestination`) so background tasks
    /// never depend on AppKit's `NSBitmapImageRep`.
    public static func encodePNG(cgImage: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

// MARK: - Pure Menu Selection & Formatting Policy (Unit-Tested)

public enum RichMediaMenuPolicy: Sendable {
    public struct MenuCandidate: Equatable, Sendable {
        public let label: String
        public let screenPoint: CGPoint

        public init(label: String, screenPoint: CGPoint) {
            self.label = label
            self.screenPoint = screenPoint
        }
    }

    private static let linkCardTier0: Set<String> = [
        "复制链接", "复制网址", "复制链接地址",
        "拷贝链接", "拷贝网址", "拷贝链接地址",
        "copylink", "copyurl", "copylinkaddress",
    ]
    private static let linkCardTier1: Set<String> = [
        "复制", "拷贝", "copy",
    ]
    private static let imageTier0: Set<String> = [
        "复制图片", "拷贝图片", "copyimage",
    ]
    private static let imageTier1: Set<String> = [
        "复制", "拷贝", "copy",
    ]

    /// Normalizes a menu item title by stripping shortcut hints (`⌘C`, `Ctrl+C`) and whitespace/punctuation
    /// so exact-match allowlists never misfire on destructive actions (`删除`, `撤回`, `转发`, `多选`).
    public static func normalizedMenuLabel(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: #"\s*[⌘⌃⌥⇧]+.*$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s*\([A-Za-z]\)$"#, with: "", options: .regularExpression)
        let collapsed = s.lowercased().unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0)
                && !CharacterSet.punctuationCharacters.contains($0)
        }
        return String(String.UnicodeScalarView(collapsed))
    }

    /// Selects the highest-priority safe read-only copy menu item for a `.linkCard` or `.image` bubble.
    /// Returns `nil` when no exact allowlisted label matches (never guesses or clicks unknown items).
    public static func selectBestMenuItem(
        candidates: [MenuCandidate],
        for kind: CapturedBubbleKind
    ) -> MenuCandidate? {
        let tier0: Set<String>
        let tier1: Set<String>
        switch kind {
        case .linkCard:
            tier0 = linkCardTier0
            tier1 = linkCardTier1
        case .image:
            tier0 = imageTier0
            tier1 = imageTier1
        case .text:
            return nil
        }
        var fallbackMatch: MenuCandidate? = nil
        for candidate in candidates {
            let norm = normalizedMenuLabel(candidate.label)
            guard !norm.isEmpty else { continue }
            if tier0.contains(norm) {
                return candidate
            }
            if fallbackMatch == nil && tier1.contains(norm) {
                fallbackMatch = candidate
            }
        }
        return fallbackMatch
    }

    /// Appends a discovered URL to link-card text cleanly without duplicating it.
    public static func formatEnrichedCardText(existingText: String, url: String) -> String {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return existingText }
        let trimmedText = existingText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedText.contains(trimmedURL) {
            return trimmedText
        }
        if trimmedText.isEmpty {
            return trimmedURL
        }
        return "\(trimmedText)\n\(trimmedURL)"
    }

    public static func cardCacheKey(for text: String) -> String {
        TextSanitizer.normalizeForDedup(text)
    }
}

// MARK: - Lossless Pasteboard Snapshot & Restore Guard

@MainActor
public final class PasteboardGuard {
    private struct SavedItem {
        let entries: [(NSPasteboard.PasteboardType, Data)]
    }

    /// Cap snapshotted bytes at 32 MB to avoid OOM when a user has huge multi-representation assets copied.
    public nonisolated static let maxSnapshotBytes: Int = 32 * 1024 * 1024

    public let initialChangeCount: Int
    private let pasteboard: NSPasteboard
    private let savedItems: [SavedItem]

    private init(pasteboard: NSPasteboard, initialChangeCount: Int, savedItems: [SavedItem]) {
        self.pasteboard = pasteboard
        self.initialChangeCount = initialChangeCount
        self.savedItems = savedItems
    }

    /// Captures all current items & types from `pasteboard`, failing closed (`nil`) if:
    /// - sensitive/Vault clipboard markers are present,
    /// - any non-empty item is lazy/promised (zero readable `Data` representations — avoids wiping it), or
    /// - total snapshotted bytes exceed `maxBytes`.
    public static func capture(
        from pasteboard: NSPasteboard = .general,
        maxBytes: Int = maxSnapshotBytes
    ) -> PasteboardGuard? {
        guard !WeChatClipboardWatcher.containsSensitiveContent(in: pasteboard) else {
            return nil
        }
        let changeCount = pasteboard.changeCount
        var snapshots: [SavedItem] = []
        var totalBytes = 0
        if let items = pasteboard.pasteboardItems {
            for item in items {
                guard !item.types.isEmpty else { continue }
                var entries: [(NSPasteboard.PasteboardType, Data)] = []
                for type in item.types {
                    if let data = item.data(forType: type) {
                        totalBytes += data.count
                        if totalBytes > maxBytes {
                            return nil
                        }
                        entries.append((type, data))
                    }
                }
                // Fail closed if a non-empty item yielded zero readable data (e.g. promised file clipboard).
                guard !entries.isEmpty else { return nil }
                snapshots.append(SavedItem(entries: entries))
            }
        }
        return PasteboardGuard(pasteboard: pasteboard, initialChangeCount: changeCount, savedItems: snapshots)
    }

    /// Restores the exact snapshotted pasteboard contents and returns the resulting `changeCount`.
    @discardableResult
    public func restore() -> Int {
        pasteboard.clearContents()
        guard !savedItems.isEmpty else { return pasteboard.changeCount }
        var restored: [NSPasteboardItem] = []
        for saved in savedItems {
            let item = NSPasteboardItem()
            for (type, data) in saved.entries {
                item.setData(data, forType: type)
            }
            restored.append(item)
        }
        pasteboard.writeObjects(restored)
        return pasteboard.changeCount
    }

    /// Restores the snapshotted pasteboard ONLY if Plan B mutated it, no external app overwrote it
    /// since `expectedChangeCount`, and no sensitive clipboard content is currently present.
    @discardableResult
    public func restoreIfUncontested(didMutate: Bool, expectedChangeCount: Int) -> Int? {
        guard didMutate else { return nil }
        guard pasteboard.changeCount == expectedChangeCount else { return nil }
        guard !WeChatClipboardWatcher.containsSensitiveContent(in: pasteboard) else { return nil }
        return restore()
    }
}

// MARK: - Plan B: Accessibility + Visual-OCR Right-Click Enricher

/// Enriches visible WeChat link cards (extracting hidden real URLs) and image bubbles (fetching full-resolution
/// originals) via two-tier context-menu automation:
/// 1. Native Accessibility (`AXMenuItem`) inspection & `AXPress`,
/// 2. ScreenCaptureKit + Apple Vision OCR strictly on newly appeared Qt/native popup menu windows.
///
/// Strictly runs ONLY during explicit user-initiated capture (never passive ambient OCR), ensures global
/// user-intervention monitoring is active from Step 0, re-verifies frontmost WeChat focus before every
/// synthetic click/Escape, fails closed on sensitive/promised clipboards, and restores only uncontested writes.
@MainActor
public final class RichMediaEnricher {
    public struct EnrichmentResult: Sendable {
        public let bubbles: [CapturedBubble]
        public let enrichedLinkCount: Int
        public let upgradedOriginalImageCount: Int
    }

    private struct CachedImageRecord {
        let hash: UInt64
        let path: String
        let isOriginal: Bool
    }

    private static let maxPopupDistancePt: CGFloat = 450.0

    private let maxActionsPerSession: Int
    private var actionsUsed: Int = 0
    private var cachedCardURLs: [String: String] = [:]
    private var attemptedCardKeys: Set<String> = []
    private var cachedImages: [CachedImageRecord] = []
    private var attemptedImageHashes: [UInt64] = []

    public init(maxActionsPerSession: Int = 16) {
        self.maxActionsPerSession = max(0, maxActionsPerSession)
    }

    public func resetForSession() {
        actionsUsed = 0
        cachedCardURLs.removeAll()
        attemptedCardKeys.removeAll()
        cachedImages.removeAll()
        attemptedImageHashes.removeAll()
    }

    public func enrichFrameBubbles(
        _ inputBubbles: [CapturedBubble],
        windowID: CGWindowID,
        windowFrame: CGRect,
        ownerPID: pid_t,
        attachmentsRoot: URL,
        autoScroller: AutoScroller,
        recognizer: WeChatFrameRecognizer,
        sessionCreatedCropPaths: Set<String> = [],
        stitchedMediaPaths: Set<String> = [],
        setClipboardSuppressed: ((Bool) -> Void)? = nil,
        markSelfClipboardWrite: ((Int) -> Void)? = nil,
        onStatusLabel: ((String) -> Void)? = nil
    ) async -> EnrichmentResult {
        var bubbles = inputBubbles
        var enrichedLinkCount = 0
        var upgradedOriginalImageCount = 0

        func removeSupersededCropIfSafe(_ oldPath: String?, newPath: String) {
            guard let oldPath,
                  oldPath != newPath,
                  oldPath.contains("/attachments/img_"),
                  sessionCreatedCropPaths.contains(oldPath),
                  !stitchedMediaPaths.contains(oldPath),
                  !bubbles.contains(where: { $0.mediaPath == oldPath })
            else { return }
            try? FileManager.default.removeItem(atPath: oldPath)
        }

        // Pass 1: apply any already-cached URLs or original image paths with zero clicks.
        var pendingIndices: [Int] = []
        for idx in bubbles.indices {
            var b = bubbles[idx]
            switch b.kind {
            case .linkCard:
                guard b.sharedURL == nil else { continue }
                let key = RichMediaMenuPolicy.cardCacheKey(for: b.text)
                guard !key.isEmpty else { continue }
                if let cachedURL = cachedCardURLs[key] {
                    b.sharedURL = cachedURL
                    b.text = RichMediaMenuPolicy.formatEnrichedCardText(existingText: b.text, url: cachedURL)
                    bubbles[idx] = b
                    continue
                }
                guard !attemptedCardKeys.contains(key),
                      !b.isTopClipped && !b.isBottomClipped,
                      b.windowNormalizedRect != nil else { continue }
                pendingIndices.append(idx)

            case .image:
                guard !b.isOriginalMedia else { continue }
                if let h = b.mediaHash,
                   let match = cachedImages.first(where: { PerceptualHash.matches($0.hash, h) })
                {
                    let oldPath = b.mediaPath
                    b.mediaPath = match.path
                    b.text = MediaAttachmentStore.formatImageBubbleText(fileURL: URL(fileURLWithPath: match.path))
                    b.isOriginalMedia = match.isOriginal
                    bubbles[idx] = b
                    removeSupersededCropIfSafe(oldPath, newPath: match.path)
                    continue
                }
                if let h = b.mediaHash,
                   attemptedImageHashes.contains(where: { PerceptualHash.matches($0, h) })
                {
                    continue
                }
                guard !b.isTopClipped && !b.isBottomClipped,
                      b.windowNormalizedRect != nil else { continue }
                pendingIndices.append(idx)

            case .text:
                continue
            }
        }

        guard !pendingIndices.isEmpty,
              actionsUsed < maxActionsPerSession,
              CaptureBoundary.hasAccessibilityPermission(),
              Self.canSendSyntheticInput(mainWindowID: windowID, autoScroller: autoScroller) else {
            return EnrichmentResult(
                bubbles: bubbles,
                enrichedLinkCount: enrichedLinkCount,
                upgradedOriginalImageCount: upgradedOriginalImageCount
            )
        }

        // Fail closed on sensitive / Vault / promised / oversized clipboards.
        let pasteboard = NSPasteboard.general
        guard let pbGuard = PasteboardGuard.capture(from: pasteboard) else {
            return EnrichmentResult(
                bubbles: bubbles,
                enrichedLinkCount: enrichedLinkCount,
                upgradedOriginalImageCount: upgradedOriginalImageCount
            )
        }

        var didMutatePasteboard = false
        var lastExpectedChangeCount = pbGuard.initialChangeCount
        setClipboardSuppressed?(true)
        defer {
            if let restoredCount = pbGuard.restoreIfUncontested(
                didMutate: didMutatePasteboard,
                expectedChangeCount: lastExpectedChangeCount
            ) {
                markSelfClipboardWrite?(restoredCount)
            } else if didMutatePasteboard {
                markSelfClipboardWrite?(pasteboard.changeCount)
            }
            setClipboardSuppressed?(false)
        }

        for idx in pendingIndices {
            guard actionsUsed < maxActionsPerSession,
                  Self.canSendSyntheticInput(mainWindowID: windowID, autoScroller: autoScroller) else {
                break
            }
            var b = bubbles[idx]
            guard let normRect = b.windowNormalizedRect else { continue }

            // Mark attempted before clicking so a failing card/image is never retried across scroll steps.
            let cardKey: String?
            if b.kind == .linkCard {
                let k = RichMediaMenuPolicy.cardCacheKey(for: b.text)
                cardKey = k
                attemptedCardKeys.insert(k)
                onStatusLabel?("提取卡片链接…")
            } else {
                cardKey = nil
                if let h = b.mediaHash, PerceptualHash.hasUsableEntropy(h) {
                    attemptedImageHashes.append(h)
                }
                onStatusLabel?("提取高清原图…")
            }

            actionsUsed += 1

            let clickPt = CGPoint(
                x: windowFrame.minX + (b.kind == .linkCard ? (normRect.minX + normRect.width * 0.35) : normRect.midX) * windowFrame.width,
                y: windowFrame.minY + (b.kind == .linkCard ? (normRect.minY + normRect.height * 0.45) : normRect.midY) * windowFrame.height
            )

            let preWindowIDs = Self.currentWindowIDs(for: ownerPID)
            let preChangeCount = pasteboard.changeCount

            // 1. Ensure user-intervention monitoring is active (crucial on Step 0 before any scroll step!)
            //    and open the context menu with tagged synthetic events.
            autoScroller.ensureMonitoringUserIntervention(at: clickPt, suppressDuration: 0.45)
            guard Self.canSendSyntheticInput(mainWindowID: windowID, autoScroller: autoScroller) else { break }
            Self.postSyntheticMove(to: clickPt)
            try? await Task.sleep(nanoseconds: 25_000_000)
            guard Self.canSendSyntheticInput(mainWindowID: windowID, autoScroller: autoScroller) else { break }
            Self.postSyntheticClick(at: clickPt, button: .right)
            try? await Task.sleep(nanoseconds: 170_000_000)

            if !Self.canSendSyntheticInput(mainWindowID: windowID, autoScroller: autoScroller) {
                if CaptureBoundary.findWeChatChatWindow(requireFrontmost: true)?.windowID == windowID,
                   !Self.newPopupWindows(for: ownerPID, excluding: preWindowIDs, near: clickPt).isEmpty
                {
                    Self.postSyntheticEscape()
                }
                break
            }

            // 2. Locate and click the safe copy menu item (Tier 1 AX -> Tier 2 popup-window Vision OCR).
            let didTrigger = await triggerSafeCopyMenuItem(
                for: b.kind,
                ownerPID: ownerPID,
                mainWindowID: windowID,
                clickPoint: clickPt,
                preWindowIDs: preWindowIDs,
                autoScroller: autoScroller,
                recognizer: recognizer
            )

            if !didTrigger {
                if CaptureBoundary.findWeChatChatWindow(requireFrontmost: true)?.windowID == windowID,
                   !Self.newPopupWindows(for: ownerPID, excluding: preWindowIDs, near: clickPt).isEmpty
                {
                    Self.postSyntheticEscape()
                    try? await Task.sleep(nanoseconds: 65_000_000)
                }
                continue
            }

            // 3. Wait briefly for WeChat to populate NSPasteboard.general (up to 500ms; breaks immediately on change).
            var updated = false
            for _ in 0..<20 {
                if pasteboard.changeCount != preChangeCount {
                    updated = true
                    didMutatePasteboard = true
                    lastExpectedChangeCount = pasteboard.changeCount
                    break
                }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }

            // Dismiss any lingering menu cleanly ONLY if WeChat is still frontmost.
            if CaptureBoundary.findWeChatChatWindow(requireFrontmost: true)?.windowID == windowID,
               !Self.newPopupWindows(for: ownerPID, excluding: preWindowIDs, near: clickPt).isEmpty
            {
                Self.postSyntheticEscape()
                try? await Task.sleep(nanoseconds: 50_000_000)
            }

            guard updated else { continue }

            // 4. Parse clipboard payload and upgrade the bubble in place.
            switch b.kind {
            case .linkCard:
                if let url = WeChatClipboardWatcher.extractHTTPURL(from: pasteboard) {
                    if let cardKey, !cardKey.isEmpty {
                        cachedCardURLs[cardKey] = url
                    }
                    b.sharedURL = url
                    b.text = RichMediaMenuPolicy.formatEnrichedCardText(existingText: b.text, url: url)
                    bubbles[idx] = b
                    enrichedLinkCount += 1
                }
            case .image:
                if let payload = WeChatClipboardWatcher.extractImagePayload(from: pasteboard),
                   let savedURL = MediaAttachmentStore.savePrivateImage(
                       data: payload.data,
                       prefix: "orig",
                       fileExtension: payload.ext,
                       rootDir: attachmentsRoot
                   )
                {
                    let oldPath = b.mediaPath
                    b.mediaPath = savedURL.path
                    b.text = MediaAttachmentStore.formatImageBubbleText(fileURL: savedURL)
                    b.isOriginalMedia = true
                    bubbles[idx] = b
                    upgradedOriginalImageCount += 1
                    if let h = b.mediaHash, PerceptualHash.hasUsableEntropy(h) {
                        cachedImages.append(CachedImageRecord(hash: h, path: savedURL.path, isOriginal: true))
                    }
                    removeSupersededCropIfSafe(oldPath, newPath: savedURL.path)
                }
            case .text:
                break
            }
        }

        return EnrichmentResult(
            bubbles: bubbles,
            enrichedLinkCount: enrichedLinkCount,
            upgradedOriginalImageCount: upgradedOriginalImageCount
        )
    }

    // MARK: - Two-Tier Menu Locator (Tier 1 AX -> Tier 2 Popup-Only Visual OCR)

    private static func canSendSyntheticInput(mainWindowID: CGWindowID, autoScroller: AutoScroller) -> Bool {
        !autoScroller.isCancelled
            && !autoScroller.didUserIntervene
            && CaptureBoundary.findWeChatChatWindow(requireFrontmost: true)?.windowID == mainWindowID
    }

    private func triggerSafeCopyMenuItem(
        for kind: CapturedBubbleKind,
        ownerPID: pid_t,
        mainWindowID: CGWindowID,
        clickPoint: CGPoint,
        preWindowIDs: Set<CGWindowID>,
        autoScroller: AutoScroller,
        recognizer: WeChatFrameRecognizer
    ) async -> Bool {
        guard Self.canSendSyntheticInput(mainWindowID: mainWindowID, autoScroller: autoScroller) else {
            return false
        }

        // Tier 1: Native AXMenu / AXMenuItem lookup scoped near `clickPoint` (~5ms)
        let axItems = Self.collectAXMenuCandidates(ownerPID: ownerPID, near: clickPoint)
        if !axItems.isEmpty {
            let candidates = axItems.map { RichMediaMenuPolicy.MenuCandidate(label: $0.label, screenPoint: $0.center) }
            if let chosen = RichMediaMenuPolicy.selectBestMenuItem(candidates: candidates, for: kind),
               let match = axItems.first(where: { $0.label == chosen.label && $0.center == chosen.screenPoint })
            {
                guard Self.canSendSyntheticInput(mainWindowID: mainWindowID, autoScroller: autoScroller) else {
                    return false
                }
                if AXUIElementPerformAction(match.element, kAXPressAction as CFString) == .success {
                    return true
                }
                if match.center.x.isFinite && match.center.y.isFinite && (match.center.x != 0 || match.center.y != 0) {
                    autoScroller.ensureMonitoringUserIntervention(at: match.center, suppressDuration: 0.35)
                    Self.postSyntheticMove(to: match.center)
                    try? await Task.sleep(nanoseconds: 20_000_000)
                    guard Self.canSendSyntheticInput(mainWindowID: mainWindowID, autoScroller: autoScroller) else {
                        return false
                    }
                    Self.postSyntheticClick(at: match.center, button: .left)
                    return true
                }
            }
        }

        // Tier 2: ScreenCaptureKit + Apple Vision OCR strictly on the nearest newly appeared popup menu window.
        // Never OCR static chat canvas (prevents untrusted chat messages reading "复制"/"复制链接" from being clicked!).
        let popupWins = Self.newPopupWindows(for: ownerPID, excluding: preWindowIDs, near: clickPoint)
        guard let popup = popupWins.first,
              let captured = try? await recognizer.captureAnyWindowImage(windowID: popup.id) else {
            return false
        }

        let visualCandidates = await Task.detached(priority: .userInitiated) {
            Self.recognizeMenuCandidates(in: captured.image, screenFrame: captured.windowFrame)
        }.value

        guard let chosen = RichMediaMenuPolicy.selectBestMenuItem(candidates: visualCandidates, for: kind) else {
            return false
        }

        // Re-verify frontmost focus, non-cancellation, and that the popup window is still on screen and contains `chosen`.
        guard Self.canSendSyntheticInput(mainWindowID: mainWindowID, autoScroller: autoScroller),
              let livePopupFrame = Self.windowFrameIfOnScreen(windowID: popup.id, ownerPID: ownerPID),
              livePopupFrame.insetBy(dx: -2, dy: -2).contains(chosen.screenPoint) else {
            return false
        }

        autoScroller.ensureMonitoringUserIntervention(at: chosen.screenPoint, suppressDuration: 0.35)
        Self.postSyntheticMove(to: chosen.screenPoint)
        try? await Task.sleep(nanoseconds: 25_000_000)
        guard Self.canSendSyntheticInput(mainWindowID: mainWindowID, autoScroller: autoScroller),
              let liveFrameAgain = Self.windowFrameIfOnScreen(windowID: popup.id, ownerPID: ownerPID),
              liveFrameAgain.insetBy(dx: -2, dy: -2).contains(chosen.screenPoint) else {
            return false
        }
        Self.postSyntheticClick(at: chosen.screenPoint, button: .left)
        return true
    }

    // MARK: - AX & Vision Helpers

    private struct AXMenuCandidate {
        let label: String
        let center: CGPoint
        let element: AXUIElement
    }

    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, max(0, point.x - rect.maxX))
        let dy = max(rect.minY - point.y, max(0, point.y - rect.maxY))
        return hypot(dx, dy)
    }

    private static func collectAXMenuCandidates(ownerPID: pid_t, near clickPoint: CGPoint) -> [AXMenuCandidate] {
        let appAX = AXUIElementCreateApplication(ownerPID)
        var out: [AXMenuCandidate] = []
        var visited = 0

        func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
            var val: AnyObject?
            return AXUIElementCopyAttributeValue(el, name as CFString, &val) == .success ? val : nil
        }

        func elementRect(_ el: AXUIElement) -> CGRect? {
            var pos = CGPoint.zero
            var sz = CGSize.zero
            guard let pVal = attr(el, kAXPositionAttribute as String), CFGetTypeID(pVal) == AXValueGetTypeID(),
                  let sVal = attr(el, kAXSizeAttribute as String), CFGetTypeID(sVal) == AXValueGetTypeID() else {
                return nil
            }
            AXValueGetValue(pVal as! AXValue, .cgPoint, &pos)
            AXValueGetValue(sVal as! AXValue, .cgSize, &sz)
            guard pos.x.isFinite, pos.y.isFinite, sz.width >= 16, sz.height >= 12 else { return nil }
            return CGRect(origin: pos, size: sz)
        }

        func walk(_ el: AXUIElement, depth: Int, inMenu: Bool) {
            guard depth <= 6, visited < 240, out.count < 40 else { return }
            visited += 1
            let role = (attr(el, kAXRoleAttribute as String) as? String) ?? ""
            let isMenuContainer = inMenu || role == (kAXMenuRole as String) || role == "AXMenu"
            if role == (kAXMenuItemRole as String) || role == "AXMenuItem" || (isMenuContainer && role == "AXButton") {
                if let enabled = attr(el, kAXEnabledAttribute as String) as? Bool, !enabled {
                    return
                }
                guard let rect = elementRect(el),
                      Self.distance(from: clickPoint, to: rect) <= Self.maxPopupDistancePt else {
                    return
                }
                let title = ((attr(el, kAXTitleAttribute as String) as? String)
                    ?? (attr(el, kAXDescriptionAttribute as String) as? String)
                    ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty && title.count <= 24 {
                    out.append(AXMenuCandidate(
                        label: title,
                        center: CGPoint(x: rect.midX, y: rect.midY),
                        element: el
                    ))
                }
                return
            }
            if let children = attr(el, kAXChildrenAttribute as String) as? [AXUIElement] {
                for c in children {
                    walk(c, depth: depth + 1, inMenu: isMenuContainer)
                }
            }
        }

        if let windows = attr(appAX, kAXWindowsAttribute as String) as? [AXUIElement] {
            for win in windows {
                walk(win, depth: 0, inMenu: false)
            }
        }
        if let children = attr(appAX, kAXChildrenAttribute as String) as? [AXUIElement] {
            for child in children {
                let role = (attr(child, kAXRoleAttribute as String) as? String) ?? ""
                if role == (kAXMenuRole as String) || role == "AXMenu" || role == "AXWindow" {
                    walk(child, depth: 0, inMenu: role == (kAXMenuRole as String))
                }
            }
        }
        return out
    }

    private nonisolated static func recognizeMenuCandidates(
        in image: CGImage,
        screenFrame: CGRect
    ) -> [RichMediaMenuPolicy.MenuCandidate] {
        var resultsOut: [RichMediaMenuPolicy.MenuCandidate] = []
        let req = VNRecognizeTextRequest { r, _ in
            guard let obs = r.results as? [VNRecognizedTextObservation] else { return }
            for o in obs {
                guard let top = o.topCandidates(1).first, top.confidence >= 0.45 else { continue }
                let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text.count <= 24 else { continue }
                let bb = o.boundingBox
                // Convert Vision bottom-left [0..1] bbox to Quartz top-left global screen point.
                let cx = screenFrame.minX + bb.midX * screenFrame.width
                let cy = screenFrame.minY + (1.0 - bb.midY) * screenFrame.height
                resultsOut.append(RichMediaMenuPolicy.MenuCandidate(label: text, screenPoint: CGPoint(x: cx, y: cy)))
            }
        }
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hans", "en-US"]
        req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
        return resultsOut
    }

    private static func currentWindowIDs(for ownerPID: pid_t) -> Set<CGWindowID> {
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        var ids = Set<CGWindowID>()
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == ownerPID,
                  let wid = w[kCGWindowNumber as String] as? CGWindowID else { continue }
            ids.insert(wid)
        }
        return ids
    }

    private static func windowFrameIfOnScreen(windowID: CGWindowID, ownerPID: pid_t) -> CGRect? {
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == ownerPID,
                  (w[kCGWindowNumber as String] as? CGWindowID) == windowID,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict) else { continue }
            return rect
        }
        return nil
    }

    private static func newPopupWindows(
        for ownerPID: pid_t,
        excluding preIDs: Set<CGWindowID>,
        near clickPoint: CGPoint
    ) -> [(id: CGWindowID, frame: CGRect)] {
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        var found: [(id: CGWindowID, frame: CGRect, dist: CGFloat)] = []
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == ownerPID,
                  let wid = w[kCGWindowNumber as String] as? CGWindowID,
                  !preIDs.contains(wid),
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict),
                  rect.width >= 60 && rect.width <= 380,
                  rect.height >= 36 && rect.height <= 680 else { continue }
            let d = Self.distance(from: clickPoint, to: rect)
            guard d <= Self.maxPopupDistancePt else { continue }
            found.append((wid, rect, d))
        }
        found.sort { $0.dist < $1.dist }
        return found.map { ($0.id, $0.frame) }
    }

    // MARK: - Tagged Synthetic CGEvent Helpers

    private static func postSyntheticMove(to point: CGPoint) {
        if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
            move.setIntegerValueField(.eventSourceUserData, value: AutoScroller.syntheticEventTag)
            move.post(tap: .cghidEventTap)
        }
    }

    private static func postSyntheticClick(at point: CGPoint, button: CGMouseButton) {
        let downType: CGEventType = (button == .right) ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = (button == .right) ? .rightMouseUp : .leftMouseUp
        if let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: point, mouseButton: button) {
            down.setIntegerValueField(.eventSourceUserData, value: AutoScroller.syntheticEventTag)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: point, mouseButton: button) {
            up.setIntegerValueField(.eventSourceUserData, value: AutoScroller.syntheticEventTag)
            up.post(tap: .cghidEventTap)
        }
    }

    private static func postSyntheticEscape() {
        if let down = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true) {
            down.setIntegerValueField(.eventSourceUserData, value: AutoScroller.syntheticEventTag)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false) {
            up.setIntegerValueField(.eventSourceUserData, value: AutoScroller.syntheticEventTag)
            up.post(tap: .cghidEventTap)
        }
    }
}
