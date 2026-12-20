import AppKit
import Foundation
import XCTest
@testable import WeChatCaptureEngine
@testable import WeChatForAgentCore
@testable import WeChatShareKit

final class UIButtonPolishRegressionTests: XCTestCase {
    // MARK: - #3 SettingsSectionVisibility (Hide Dead Scene Presets Section)

    func testSettingsSectionVisibilityHidesScenePresetsWhenNoShippedSlotUsesThem() {
        // Shipped slots currently only contain `.copyToCodex`, so the unreachable section must stay hidden.
        XCTAssertEqual(ShareSlotAction.shippedSlots, [.copyToCodex])
        XCTAssertFalse(SettingsSectionVisibility.showScenePresets(for: ShareSlotAction.shippedSlots))
        XCTAssertFalse(SettingsSectionVisibility.showScenePresets(for: []))
        XCTAssertFalse(SettingsSectionVisibility.showScenePresets(for: [.copyToCodex, .archiveOnly]))

        // Re-enabling either `.sendToCodex` or `.collectBatch` reveals the section again.
        XCTAssertTrue(SettingsSectionVisibility.showScenePresets(for: [.sendToCodex]))
        XCTAssertTrue(SettingsSectionVisibility.showScenePresets(for: [.collectBatch]))
        XCTAssertTrue(SettingsSectionVisibility.showScenePresets(for: [.copyToCodex, .sendToCodex]))
        XCTAssertTrue(SettingsSectionVisibility.showScenePresets(for: [.copyToCodex, .collectBatch]))
        XCTAssertTrue(SettingsSectionVisibility.showScenePresets(for: ShareSlotAction.allCases))
    }

    // MARK: - #4 ExportPreviewWindow Redacted Target Path Consistency

    func testPreviewTargetRelativePathMatchesActualExportedFileWithRedactionOnAndOff() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wfa-preview-slug-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let exporter = MarkdownExporter()
        let phoneDraft = ChatSessionDraft(
            title: "客户 13800138000",
            isGroup: false,
            source: .clipboardPaste,
            messages: [
                ChatMessage(sender: "客户", side: .peer, text: "请按 13800138000 联系我"),
            ]
        )

        // Redaction ON: preview path MUST redact the phone in the title slug and match `export(...)`.
        let previewRedactedPath = exporter.previewTargetRelativePath(forTitle: phoneDraft.title, redaction: .allEnabled)
        XCTAssertEqual(previewRedactedPath, "chats/客户_PHONE_1.md")
        let exportedRedacted = try exporter.export(draft: phoneDraft, to: root, redaction: .allEnabled, mergeExisting: false)
        XCTAssertEqual(exportedRedacted.summary.relativePath, previewRedactedPath)
        XCTAssertFalse(exportedRedacted.summary.fileURL.lastPathComponent.contains("13800138000"))

        // Redaction OFF: preview path preserves raw digits and still matches `export(...)`.
        let previewUnredactedPath = exporter.previewTargetRelativePath(forTitle: phoneDraft.title, redaction: .disabled)
        XCTAssertEqual(previewUnredactedPath, "chats/客户_13800138000.md")
        let exportedUnredacted = try exporter.export(draft: phoneDraft, to: root, redaction: .disabled, mergeExisting: false)
        XCTAssertEqual(exportedUnredacted.summary.relativePath, previewUnredactedPath)

        // Email in title with redaction ON also matches `export(...)`.
        let emailDraft = ChatSessionDraft(
            title: "合作方 alice@example.com",
            isGroup: false,
            source: .clipboardPaste,
            messages: [
                ChatMessage(sender: "Alice", side: .peer, text: "合同见附件"),
            ]
        )
        let previewEmailPath = exporter.previewTargetRelativePath(forTitle: emailDraft.title, redaction: .allEnabled)
        XCTAssertEqual(previewEmailPath, "chats/合作方_EMAIL_1.md")
        let exportedEmail = try exporter.export(draft: emailDraft, to: root, redaction: .allEnabled, mergeExisting: false)
        XCTAssertEqual(exportedEmail.summary.relativePath, previewEmailPath)
    }

    // MARK: - #8 MainPopoverView Compact Permission Banner Policy

    func testPopoverPermissionBannerModeAcrossAllFourStates() {
        XCTAssertEqual(
            DockPermissionPolicy.popoverBannerMode(
                for: PermissionStatus(hasScreenRecording: false, hasAccessibility: false)
            ),
            .fullRecoveryCard
        )
        XCTAssertEqual(
            DockPermissionPolicy.popoverBannerMode(
                for: PermissionStatus(hasScreenRecording: false, hasAccessibility: true)
            ),
            .fullRecoveryCard
        )
        // Once Screen Recording is granted, missing optional Accessibility collapses to a single compact pill.
        XCTAssertEqual(
            DockPermissionPolicy.popoverBannerMode(
                for: PermissionStatus(hasScreenRecording: true, hasAccessibility: false)
            ),
            .compactOptionalAccessibility
        )
        XCTAssertEqual(
            DockPermissionPolicy.popoverBannerMode(
                for: PermissionStatus(hasScreenRecording: true, hasAccessibility: true)
            ),
            .hidden
        )
    }

    // MARK: - #9 QuickPicker Selection Index Clamping & Wraparound

    func testQuickPickerSelectionPolicyClampsOutOfBoundsAndWrapsCleanly() {
        // Empty match list always clamps to 0.
        XCTAssertEqual(QuickPickerSelectionPolicy.clampedIndex(0, matchCount: 0), 0)
        XCTAssertEqual(QuickPickerSelectionPolicy.clampedIndex(5, matchCount: 0), 0)
        XCTAssertEqual(QuickPickerSelectionPolicy.clampedIndex(-2, matchCount: 0), 0)

        // Shrinking list clamps out-of-bounds selection to the last valid row.
        XCTAssertEqual(QuickPickerSelectionPolicy.clampedIndex(5, matchCount: 2), 1)
        XCTAssertEqual(QuickPickerSelectionPolicy.clampedIndex(2, matchCount: 1), 0)
        XCTAssertEqual(QuickPickerSelectionPolicy.clampedIndex(-1, matchCount: 3), 0)
        XCTAssertEqual(QuickPickerSelectionPolicy.clampedIndex(1, matchCount: 3), 1)

        // Down/Up movement clamps stale out-of-bounds indices first before stepping.
        XCTAssertEqual(QuickPickerSelectionPolicy.moveDown(from: 0, matchCount: 3), 1)
        XCTAssertEqual(QuickPickerSelectionPolicy.moveDown(from: 2, matchCount: 3), 0)
        XCTAssertEqual(QuickPickerSelectionPolicy.moveDown(from: 9, matchCount: 2), 0)
        XCTAssertEqual(QuickPickerSelectionPolicy.moveDown(from: 1, matchCount: 0), 0)

        XCTAssertEqual(QuickPickerSelectionPolicy.moveUp(from: 0, matchCount: 3), 2)
        XCTAssertEqual(QuickPickerSelectionPolicy.moveUp(from: 2, matchCount: 3), 1)
        XCTAssertEqual(QuickPickerSelectionPolicy.moveUp(from: 9, matchCount: 3), 1)
        XCTAssertEqual(QuickPickerSelectionPolicy.moveUp(from: 0, matchCount: 0), 0)
    }

    // MARK: - #10 MainPopoverView Footer Agent Skill Readiness

    func testAgentIntegrationFooterEvaluatesBothCodexAndClaudeCode() {
        // Claude Code only + CLI -> ready!
        let claudeOnly = AgentIntegrationFooterState.evaluate(
            codexStatus: .notInstalled(clientDetected: false),
            claudeStatus: .installed,
            isCLIInstalled: true
        )
        XCTAssertFalse(claudeOnly.codexReady)
        XCTAssertTrue(claudeOnly.claudeReady)
        XCTAssertTrue(claudeOnly.anySkillInstalled)
        XCTAssertFalse(claudeOnly.needsUpdate)
        XCTAssertTrue(claudeOnly.allReady)
        XCTAssertEqual(claudeOnly.headline, "Agent Skill + wechat-ctx 已就绪")
        XCTAssertEqual(claudeOnly.subtitle, "Codex – · Claude Code ✓ · wechat-ctx ✓")
        XCTAssertEqual(claudeOnly.actionButtonTitle, "复制索引")

        // Codex only + CLI -> ready!
        let codexOnly = AgentIntegrationFooterState.evaluate(
            codexStatus: .installed,
            claudeStatus: .notInstalled(clientDetected: false),
            isCLIInstalled: true
        )
        XCTAssertTrue(codexOnly.allReady)
        XCTAssertEqual(codexOnly.headline, "Agent Skill + wechat-ctx 已就绪")
        XCTAssertEqual(codexOnly.subtitle, "Codex ✓ · Claude Code – · wechat-ctx ✓")
        XCTAssertEqual(codexOnly.actionButtonTitle, "复制索引")

        // Claude installed without CLI -> not ready yet, offers "同步" instead of "一键安装".
        let claudeNoCLI = AgentIntegrationFooterState.evaluate(
            codexStatus: .notInstalled(clientDetected: false),
            claudeStatus: .installed,
            isCLIInstalled: false
        )
        XCTAssertTrue(claudeNoCLI.anySkillInstalled)
        XCTAssertFalse(claudeNoCLI.allReady)
        XCTAssertEqual(claudeNoCLI.headline, "一键接入 Codex / Claude Code")
        XCTAssertEqual(claudeNoCLI.actionButtonTitle, "同步")

        // Either skill needing update blocks `allReady` and shows sync prompt.
        let needsUpdate = AgentIntegrationFooterState.evaluate(
            codexStatus: .installed,
            claudeStatus: .needsUpdate,
            isCLIInstalled: true
        )
        XCTAssertFalse(needsUpdate.allReady)
        XCTAssertTrue(needsUpdate.needsUpdate)
        XCTAssertEqual(needsUpdate.headline, "Skill 需要同步更新")
        XCTAssertEqual(needsUpdate.actionButtonTitle, "同步")

        // Neither skill installed.
        let none = AgentIntegrationFooterState.evaluate(
            codexStatus: .notInstalled(clientDetected: false),
            claudeStatus: .notInstalled(clientDetected: false),
            isCLIInstalled: false
        )
        XCTAssertFalse(none.anySkillInstalled)
        XCTAssertFalse(none.allReady)
        XCTAssertEqual(none.headline, "一键接入 Codex / Claude Code")
        XCTAssertEqual(none.actionButtonTitle, "一键安装")
    }

    // MARK: - #11 Fail-Closed Sensitive Pasteboard Guard for `cleanClipboardInstant`

    @MainActor
    func testReadSafePlainTextBlocksSensitivePasteboardsAndAllowsNormalText() {
        let pb = NSPasteboard(name: NSPasteboard.Name("wfa-test-safe-pb-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        // Empty pasteboard
        pb.clearContents()
        XCTAssertEqual(WeChatClipboardWatcher.readSafePlainText(from: pb), .empty)

        // Whitespace-only pasteboard
        pb.clearContents()
        pb.setString("   \n\t  ", forType: .string)
        XCTAssertEqual(WeChatClipboardWatcher.readSafePlainText(from: pb), .empty)

        // Regular chat text passes cleanly
        pb.clearContents()
        pb.setString("Alice 10:00\n确认一下今天下午的评审时间", forType: .string)
        XCTAssertFalse(WeChatClipboardWatcher.containsSensitiveContent(in: pb))
        XCTAssertEqual(
            WeChatClipboardWatcher.readSafePlainText(from: pb),
            .text("Alice 10:00\n确认一下今天下午的评审时间")
        )

        // Every sensitive pasteboard marker fails closed without returning `.text`
        let sensitiveMarkers = [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType",
            "app.rawmemory.vault.blind-copy",
            "com.agilebits.onepassword",
        ]
        for marker in sensitiveMarkers {
            pb.clearContents()
            let item = NSPasteboardItem()
            item.setString("synthetic-secret-value", forType: .string)
            item.setData(Data(), forType: NSPasteboard.PasteboardType(marker))
            pb.writeObjects([item])

            XCTAssertTrue(
                WeChatClipboardWatcher.containsSensitiveContent(in: pb),
                "Expected sensitive detection for marker \(marker)"
            )
            XCTAssertEqual(
                WeChatClipboardWatcher.readSafePlainText(from: pb),
                .sensitiveBlocked,
                "Expected fail-closed `.sensitiveBlocked` for marker \(marker)"
            )
        }
    }
}
