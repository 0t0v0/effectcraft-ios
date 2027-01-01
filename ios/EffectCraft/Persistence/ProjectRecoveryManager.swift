import CryptoKit
import Foundation

// MARK: - Project Save Status & Recovery Models

public enum ProjectSaveStatus: Equatable, Sendable {
    case idle
    case unsavedChanges
    case saving
    case saved(Date)
    case recovered(Date)
    case failed(String)

    public var arabicLabel: String {
        switch self {
        case .idle: return "جاهز"
        case .unsavedChanges: return "تغييرات غير محفوظة"
        case .saving: return "جاري الحفظ..."
        case .saved: return "تم الحفظ تلقائياً"
        case .recovered: return "تمت الاستعادة ✓"
        case .failed: return "تعذّر الحفظ"
        }
    }
}

public struct ProjectCheckpointRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let fileName: String
    public let revision: UInt64
    public let savedAt: Date
    public let byteSize: Int64
    public let sha256: String

    public init(id: String, fileName: String, revision: UInt64, savedAt: Date, byteSize: Int64, sha256: String) {
        self.id = id
        self.fileName = fileName
        self.revision = revision
        self.savedAt = savedAt
        self.byteSize = byteSize
        self.sha256 = sha256
    }
}

public struct ProjectRecoveryManifest: Codable, Equatable, Sendable {
    public let projectKey: String
    public var projectPath: String
    public var projectName: String
    public var lastSavedRevision: UInt64
    public var lastSavedAt: Date
    public var lastValidSha256: String
    public var cleanShutdown: Bool
    public var checkpoints: [ProjectCheckpointRecord]
}

public struct RecoverableProjectSession: Identifiable, Equatable, Sendable {
    public let id: String
    public let projectKey: String
    public let projectName: String
    public let originalProjectURL: URL
    public let checkpointURL: URL
    public let checkpoint: ProjectCheckpointRecord
    public let reason: RecoveryReason

    public enum RecoveryReason: String, Codable, Equatable, Sendable {
        case uncleanShutdown
        case newerCheckpoint
        case corruptedMainProject

        public var arabicDescription: String {
            switch self {
            case .uncleanShutdown:
                return "تم إغلاق التطبيق بشكل غير متوقع قبل إتمام الحفظ النهائي."
            case .newerCheckpoint:
                return "توجد نسخة حفظ تلقائي أحدث من آخر حفظ يدوي للمشروع."
            case .corruptedMainProject:
                return "ملف المشروع الرئيسي تالف أو غير مكتمل — يمكن استعادة آخر نقطة حفظ سليمة."
            }
        }
    }
}

public struct AtomicSaveResult: Equatable, Sendable {
    public let targetURL: URL
    public let checkpoint: ProjectCheckpointRecord
    public let sha256: String
    public let byteSize: Int64
}

public enum ProjectRecoveryError: Error, LocalizedError, Equatable {
    case stagingMissing
    case corruptedStagingData(String)
    case noValidCheckpointFound
    case ioFailure(String)

    public var errorDescription: String? {
        switch self {
        case .stagingMissing: return "الملف المؤقت للحفظ غير موجود"
        case .corruptedStagingData(let why): return "تم رفض ملف حفظ تالف لحماية مشروعك: \(why)"
        case .noValidCheckpointFound: return "لا توجد نقطة استعادة سليمة"
        case .ioFailure(let why): return "خطأ أثناء كتابة المشروع: \(why)"
        }
    }
}

// MARK: - Atomic Project Persistence & Crash Recovery Store

/// Manages atomic `.ecproj` commits, SHA-256 integrity validation, rolling checkpoints,
/// unclean-shutdown markers, and crash recovery without ever overwriting a valid project
/// with a partial or corrupted file.
public final class ProjectRecoveryManager: @unchecked Sendable {
    public let projectsRoot: URL
    public let recoveryRoot: URL
    public let maxCheckpointsPerProject: Int

    public init(projectsRoot: URL, maxCheckpointsPerProject: Int = 5) {
        self.projectsRoot = projectsRoot
        self.recoveryRoot = projectsRoot.appendingPathComponent(".recovery", isDirectory: true)
        self.maxCheckpointsPerProject = max(2, maxCheckpointsPerProject)
        try? FileManager.default.createDirectory(at: recoveryRoot, withIntermediateDirectories: true)
    }

    // MARK: - Hashing & Structural Validation

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Validates that a staged or checkpoint `.ecproj` file is non-empty valid JSON object
    /// and returns `(byteSize, sha256)`.
    public static func validateProjectFile(at url: URL) throws -> (byteSize: Int64, sha256: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw ProjectRecoveryError.stagingMissing
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw ProjectRecoveryError.ioFailure(error.localizedDescription)
        }
        guard data.count >= 2 else {
            throw ProjectRecoveryError.corruptedStagingData("الملف فارغ")
        }
        do {
            let obj = try JSONSerialization.jsonObject(with: data, options: [])
            guard obj is [String: Any] else {
                throw ProjectRecoveryError.corruptedStagingData("بنية JSON غير صالحة للمشروع")
            }
        } catch let err as ProjectRecoveryError {
            throw err
        } catch {
            throw ProjectRecoveryError.corruptedStagingData("JSON غير مكتمل: \(error.localizedDescription)")
        }
        return (Int64(data.count), sha256Hex(of: data))
    }

    public func projectKey(for projectURL: URL) -> String {
        let raw = projectURL.deletingPathExtension().lastPathComponent
        let hash = Self.sha256Hex(of: Data(projectURL.standardizedFileURL.path.utf8)).prefix(10)
        let safe = raw.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return "\(safe)_\(hash)"
    }

    private func sessionDirectory(forKey key: String) -> URL {
        recoveryRoot.appendingPathComponent(key, isDirectory: true)
    }

    private func checkpointsDirectory(forKey key: String) -> URL {
        sessionDirectory(forKey: key).appendingPathComponent("checkpoints", isDirectory: true)
    }

    private func manifestURL(forKey key: String) -> URL {
        sessionDirectory(forKey: key).appendingPathComponent("manifest.json")
    }

    /// Generates a unique sibling temporary staging URL for the Rust engine to write into.
    public func makeStagingURL(for targetURL: URL) -> URL {
        let dir = targetURL.deletingLastPathComponent()
        let base = targetURL.lastPathComponent
        return dir.appendingPathComponent(".\(base).staging.\(UUID().uuidString).tmp")
    }

    /// Marks an open project session active (`cleanShutdown = false`) so forced termination
    /// or crash is reliably detected on the next launch.
    public func markSessionActive(projectURL: URL, revision: UInt64) {
        let key = projectKey(for: projectURL)
        var manifest = loadManifest(forKey: key) ?? ProjectRecoveryManifest(
            projectKey: key,
            projectPath: projectURL.path,
            projectName: projectURL.deletingPathExtension().lastPathComponent,
            lastSavedRevision: revision,
            lastSavedAt: Date(),
            lastValidSha256: "",
            cleanShutdown: false,
            checkpoints: []
        )
        manifest.projectPath = projectURL.path
        manifest.projectName = projectURL.deletingPathExtension().lastPathComponent
        manifest.cleanShutdown = false
        saveManifest(manifest)
    }

    /// Marks an open project session cleanly closed (`cleanShutdown = true`).
    public func markCleanShutdown(projectURL: URL, revision: UInt64) {
        let key = projectKey(for: projectURL)
        guard var manifest = loadManifest(forKey: key) else { return }
        manifest.cleanShutdown = true
        manifest.lastSavedRevision = max(manifest.lastSavedRevision, revision)
        manifest.lastSavedAt = Date()
        saveManifest(manifest)
    }

    /// Validates `stagedURL`, stores a rolling SHA-256 checkpoint, and atomically replaces `targetURL`.
    /// If `stagedURL` is corrupted or truncated, `targetURL` is left 100% untouched and the staging file is deleted.
    public func atomicCommitStagedFile(
        stagedURL: URL,
        to targetURL: URL,
        revision: UInt64,
        markClean: Bool = false
    ) throws -> AtomicSaveResult {
        let fm = FileManager.default
        defer {
            if fm.fileExists(atPath: stagedURL.path) {
                try? fm.removeItem(at: stagedURL)
            }
        }

        // 1. Strict validation BEFORE touching the real project file
        let (byteSize, sha256) = try Self.validateProjectFile(at: stagedURL)

        let key = projectKey(for: targetURL)
        let cpDir = checkpointsDirectory(forKey: key)
        try? fm.createDirectory(at: cpDir, withIntermediateDirectories: true)

        let now = Date()
        let cpId = "\(Int(now.timeIntervalSince1970 * 1000))_rev\(revision)"
        let cpFileName = "cp_\(cpId).ecproj"
        let cpURL = cpDir.appendingPathComponent(cpFileName)

        // 2. Persist verified checkpoint copy first
        if fm.fileExists(atPath: cpURL.path) {
            try? fm.removeItem(at: cpURL)
        }
        do {
            try fm.copyItem(at: stagedURL, to: cpURL)
        } catch {
            throw ProjectRecoveryError.ioFailure("تعذّر حفظ نقطة الاستعادة: \(error.localizedDescription)")
        }

        // 3. Atomically replace target `.ecproj` (safe against mid-write power loss / crash)
        let parentDir = targetURL.deletingLastPathComponent()
        try? fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        do {
            if fm.fileExists(atPath: targetURL.path) {
                _ = try fm.replaceItemAt(targetURL, withItemAt: stagedURL, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: stagedURL, to: targetURL)
            }
        } catch {
            throw ProjectRecoveryError.ioFailure(error.localizedDescription)
        }

        // 4. Update rolling checkpoints & manifest atomically
        let record = ProjectCheckpointRecord(
            id: cpId,
            fileName: cpFileName,
            revision: revision,
            savedAt: now,
            byteSize: byteSize,
            sha256: sha256
        )
        var manifest = loadManifest(forKey: key) ?? ProjectRecoveryManifest(
            projectKey: key,
            projectPath: targetURL.path,
            projectName: targetURL.deletingPathExtension().lastPathComponent,
            lastSavedRevision: revision,
            lastSavedAt: now,
            lastValidSha256: sha256,
            cleanShutdown: markClean,
            checkpoints: []
        )
        manifest.projectPath = targetURL.path
        manifest.projectName = targetURL.deletingPathExtension().lastPathComponent
        manifest.lastSavedRevision = revision
        manifest.lastSavedAt = now
        manifest.lastValidSha256 = sha256
        manifest.cleanShutdown = markClean
        manifest.checkpoints.append(record)

        // Prune oldest checkpoints beyond retention ceiling
        while manifest.checkpoints.count > maxCheckpointsPerProject {
            let dropped = manifest.checkpoints.removeFirst()
            let droppedURL = cpDir.appendingPathComponent(dropped.fileName)
            try? fm.removeItem(at: droppedURL)
        }
        saveManifest(manifest)

        return AtomicSaveResult(targetURL: targetURL, checkpoint: record, sha256: sha256, byteSize: byteSize)
    }

    // MARK: - Crash / Corruption Detection & Recovery

    /// Scans all recovery manifests and returns verified recoverable sessions sorted newest first.
    public func scanRecoverableSessions() -> [RecoverableProjectSession] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: recoveryRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var found: [RecoverableProjectSession] = []
        for dir in dirs {
            let key = dir.lastPathComponent
            guard let manifest = loadManifest(forKey: key),
                  let (cpURL, cp) = latestValidCheckpoint(in: manifest)
            else { continue }

            let mainURL = URL(fileURLWithPath: manifest.projectPath)
            let mainValidation = try? Self.validateProjectFile(at: mainURL)

            let reason: RecoverableProjectSession.RecoveryReason?
            if mainValidation == nil {
                reason = .corruptedMainProject
            } else if !manifest.cleanShutdown {
                reason = .uncleanShutdown
            } else if let mv = mainValidation, mv.sha256 != cp.sha256 {
                let mainMod = (try? mainURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if cp.savedAt > mainMod.addingTimeInterval(1.0) {
                    reason = .newerCheckpoint
                } else {
                    reason = nil
                }
            } else {
                reason = nil
            }

            if let reason {
                found.append(RecoverableProjectSession(
                    id: "\(manifest.projectKey)_\(cp.id)",
                    projectKey: manifest.projectKey,
                    projectName: manifest.projectName,
                    originalProjectURL: mainURL,
                    checkpointURL: cpURL,
                    checkpoint: cp,
                    reason: reason
                ))
            }
        }
        return found.sorted { $0.checkpoint.savedAt > $1.checkpoint.savedAt }
    }

    /// Returns all valid checkpoints for a specific project (newest first) for manual rollback UI.
    public func validCheckpoints(for projectURL: URL) -> [(url: URL, record: ProjectCheckpointRecord)] {
        let key = projectKey(for: projectURL)
        guard let manifest = loadManifest(forKey: key) else { return [] }
        let cpDir = checkpointsDirectory(forKey: key)
        var out: [(URL, ProjectCheckpointRecord)] = []
        for cp in manifest.checkpoints.reversed() {
            let url = cpDir.appendingPathComponent(cp.fileName)
            if let v = try? Self.validateProjectFile(at: url), v.sha256 == cp.sha256 {
                out.append((url, cp))
            }
        }
        return out
    }

    /// Restores a verified checkpoint atomically back onto the project's primary `.ecproj` path.
    public func restoreCheckpoint(_ session: RecoverableProjectSession) throws -> URL {
        let fm = FileManager.default
        let validated = try Self.validateProjectFile(at: session.checkpointURL)
        guard validated.sha256 == session.checkpoint.sha256 else {
            throw ProjectRecoveryError.corruptedStagingData("توقيع SHA-256 لنقطة الاستعادة غير مطابق")
        }

        let staging = makeStagingURL(for: session.originalProjectURL)
        try? fm.removeItem(at: staging)
        try fm.copyItem(at: session.checkpointURL, to: staging)

        let parent = session.originalProjectURL.deletingLastPathComponent()
        try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
        if fm.fileExists(atPath: session.originalProjectURL.path) {
            _ = try fm.replaceItemAt(session.originalProjectURL, withItemAt: staging, backupItemName: nil, options: [])
        } else {
            try fm.moveItem(at: staging, to: session.originalProjectURL)
        }

        if var manifest = loadManifest(forKey: session.projectKey) {
            manifest.cleanShutdown = true
            manifest.lastValidSha256 = validated.sha256
            manifest.lastSavedRevision = session.checkpoint.revision
            manifest.lastSavedAt = Date()
            saveManifest(manifest)
        }
        return session.originalProjectURL
    }

    /// Dismisses a recovery prompt by marking the manifest cleanly closed without deleting valid checkpoints.
    public func dismissRecovery(for projectKey: String) {
        guard var manifest = loadManifest(forKey: projectKey) else { return }
        manifest.cleanShutdown = true
        saveManifest(manifest)
    }

    /// Cleans up recovery directory when a user permanently deletes a project.
    public func removeRecoveryData(for projectURL: URL) {
        let key = projectKey(for: projectURL)
        try? FileManager.default.removeItem(at: sessionDirectory(forKey: key))
    }

    // MARK: - Private Manifest Helpers

    private func latestValidCheckpoint(in manifest: ProjectRecoveryManifest) -> (URL, ProjectCheckpointRecord)? {
        let cpDir = checkpointsDirectory(forKey: manifest.projectKey)
        for cp in manifest.checkpoints.reversed() {
            let url = cpDir.appendingPathComponent(cp.fileName)
            if let v = try? Self.validateProjectFile(at: url), v.sha256 == cp.sha256 {
                return (url, cp)
            }
        }
        return nil
    }

    private func loadManifest(forKey key: String) -> ProjectRecoveryManifest? {
        let url = manifestURL(forKey: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ProjectRecoveryManifest.self, from: data)
    }

    private func saveManifest(_ manifest: ProjectRecoveryManifest) {
        let dir = sessionDirectory(forKey: manifest.projectKey)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(manifest) {
            try? data.write(to: manifestURL(forKey: manifest.projectKey), options: .atomic)
        }
    }
}
