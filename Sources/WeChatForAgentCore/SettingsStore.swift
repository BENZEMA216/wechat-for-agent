import Darwin
import Foundation

/// Atomic JSON settings store with 0o600 permissions and fail-closed corruption backup.
public final class SettingsStore {
    public let fileURL: URL
    private let fm = FileManager.default

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.fileURL = appSupport
                .appendingPathComponent("RAW CONTEXT", isDirectory: true)
                .appendingPathComponent("WeChatForAgent", isDirectory: true)
                .appendingPathComponent("settings.json")
        }
    }

    /// Fail-closed fallback returned whenever an existing `settings.json` is corrupt/unreadable:
    /// disables passive ambient capture & auto-archiving and enables redaction so previously excluded
    /// chats can never be silently captured after settings corruption.
    public static func failClosedFallback() -> AppSettings {
        AppSettings(
            defaultRedaction: .allEnabled,
            ambientEnabled: false,
            ambientOCREnabled: false,
            ambientNotifEnabled: false,
            captureScopeMode: .whitelistOnly,
            watchedTitles: [],
            excludedTitles: [],
            rawMemorySyncEnabled: false,
            clipboardAutoWatchEnabled: false,
            clipboardAutoArchiveEnabled: false,
            rawMemoryHubEnabled: false,
            rawMemoryIncludeLocalOnly: false,
            captureImagesInOCR: false,
            enrichLinksAndOriginalMedia: false
        )
    }

    private var corruptSentinelURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent(".settings.json.corrupt-lock")
    }

    public func load() -> AppSettings {
        guard fm.fileExists(atPath: fileURL.path) else {
            if fm.fileExists(atPath: corruptSentinelURL.path) {
                return Self.failClosedFallback()
            }
            return AppSettings()
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            return try decoder.decode(AppSettings.self, from: data)
        } catch {
            // Race-free fail-closed recovery for concurrent processes & repeat launches:
            // 1) Write the 0o600 corrupt sentinel FIRST (before touching `settings.json`).
            // 2) Copy corrupt `settings.json` to a timestamped 0o600 backup (never creating a missing-file window).
            // 3) Atomically replace `settings.json` in place with `failClosedFallback()` via `rename(2)`.
            let ts = Int(Date().timeIntervalSince1970)
            let dir = fileURL.deletingLastPathComponent()
            let fallback = Self.failClosedFallback()
            _ = fm.createFile(
                atPath: corruptSentinelURL.path,
                contents: Data("corrupt_at=\(ts)\n".utf8),
                attributes: [.posixPermissions: 0o600]
            )
            _ = chmod(corruptSentinelURL.path, 0o600)

            var backup = dir.appendingPathComponent("settings.json.corrupt-\(ts)")
            if fm.fileExists(atPath: backup.path) {
                backup = dir.appendingPathComponent("settings.json.corrupt-\(ts)-\(UUID().uuidString.prefix(8))")
            }
            if let corruptData = try? Data(contentsOf: fileURL) {
                _ = fm.createFile(atPath: backup.path, contents: corruptData, attributes: [.posixPermissions: 0o600])
                _ = chmod(backup.path, 0o600)
            }
            try? save(fallback, clearCorruptSentinel: false)
            return fallback
        }
    }

    public func save(_ settings: AppSettings) throws {
        try save(settings, clearCorruptSentinel: true)
    }

    private func save(_ settings: AppSettings, clearCorruptSentinel: Bool) throws {
        let dir = fileURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        let tmp = dir.appendingPathComponent(".settings.json.tmp.\(UUID().uuidString)")
        // Create temp file directly with 0o600 so there is zero umask exposure window.
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        _ = chmod(tmp.path, 0o600)
        if Darwin.rename(tmp.path, fileURL.path) != 0 {
            let err = Darwin.errno
            try? fm.removeItem(at: tmp)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
        if clearCorruptSentinel {
            try? fm.removeItem(at: corruptSentinelURL)
        }
    }
}
