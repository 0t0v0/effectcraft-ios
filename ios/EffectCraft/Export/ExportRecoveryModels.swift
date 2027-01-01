import CryptoKit
import Foundation

// MARK: - Segmented Export Recovery Models (Pure Foundation + CryptoKit, Unit-Testable)

public enum ExportSegmentStatus: String, Codable, Equatable, Sendable {
    case pending
    case completed
    case invalid
}

public struct ExportSegmentState: Codable, Equatable, Identifiable, Sendable {
    public let index: Int
    public let startSec: Double
    public let endSec: Double
    public let fileName: String
    public var status: ExportSegmentStatus
    public var byteSize: Int64
    public var sha256: String
    public var renderedDurationSec: Double

    public var id: Int { index }

    public init(
        index: Int,
        startSec: Double,
        endSec: Double,
        fileName: String,
        status: ExportSegmentStatus = .pending,
        byteSize: Int64 = 0,
        sha256: String = "",
        renderedDurationSec: Double = 0
    ) {
        self.index = index
        self.startSec = startSec
        self.endSec = endSec
        self.fileName = fileName
        self.status = status
        self.byteSize = byteSize
        self.sha256 = sha256
        self.renderedDurationSec = renderedDurationSec
    }
}

public enum ExportJobStatus: String, Codable, Equatable, Sendable {
    case pending
    case running
    case paused
    case assembling
    case completed
    case failed
    case cancelled
}

public struct ExportJobManifest: Codable, Equatable, Identifiable, Sendable {
    public let jobId: String
    public let projectPath: String?
    public let projectName: String
    public let projectRevision: UInt64
    public let compId: UInt64
    public let compName: String
    public let formatRaw: String
    public let fileExtension: String
    public let resolutionDiv: UInt32
    public let startSec: Double
    public let endSec: Double
    public let fps: Double
    public let segmentDurationSec: Double
    public let outputFileName: String
    public var status: ExportJobStatus
    public var segments: [ExportSegmentState]
    public let createdAt: Date
    public var updatedAt: Date
    public var lastError: String?

    public var id: String { jobId }

    public var completedSegmentCount: Int {
        segments.filter { $0.status == .completed }.count
    }

    public var progressFraction: Double {
        guard !segments.isEmpty else { return 0.0 }
        return Double(completedSegmentCount) / Double(segments.count)
    }

    public static func formatSupportsSegmentedResume(_ formatRaw: String) -> Bool {
        switch formatRaw.lowercased() {
        case "h264", "hevc", "prores": return true
        default: return false
        }
    }
}

/// Honest resume decision returned after cryptographically validating job metadata and segment files.
public enum ExportResumeDecision: Equatable, Sendable {
    case canResume(nextSegmentIndex: Int, validCompletedCount: Int, totalSegments: Int)
    case mustRestart(reason: String)
}

// MARK: - Export Checkpoint Persistence & Segment Validation Store

public final class ExportCheckpointStore: @unchecked Sendable {
    public let exportsRoot: URL
    public let jobsRoot: URL

    public init(exportsRoot: URL) {
        self.exportsRoot = exportsRoot
        self.jobsRoot = exportsRoot.appendingPathComponent(".export_jobs", isDirectory: true)
        try? FileManager.default.createDirectory(at: jobsRoot, withIntermediateDirectories: true)
    }

    public func jobDirectory(for jobId: String) -> URL {
        jobsRoot.appendingPathComponent(jobId, isDirectory: true)
    }

    public func manifestURL(for jobId: String) -> URL {
        jobDirectory(for: jobId).appendingPathComponent("manifest.json")
    }

    public func segmentURL(jobId: String, segment: ExportSegmentState) -> URL {
        jobDirectory(for: jobId).appendingPathComponent(segment.fileName)
    }

    public func stagingSegmentURL(jobId: String, index: Int, ext: String) -> URL {
        jobDirectory(for: jobId).appendingPathComponent(".seg_\(index)_staging_\(UUID().uuidString).\(ext)")
    }

    public static func sha256Hex(ofFile url: URL) -> (byteSize: Int64, sha256: String)? {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]), !data.isEmpty else {
            return nil
        }
        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return (Int64(data.count), hex)
    }

    /// Plans exact frame-aligned render segments so adjacent segments neither duplicate nor drop frames.
    public static func planSegments(
        startSec: Double,
        endSec: Double,
        fps: Double,
        segmentDurationSec: Double,
        fileExtension: String,
        supportsSegmentedResume: Bool
    ) -> [ExportSegmentState] {
        let safeFps = max(1.0, fps)
        let safeStart = max(0.0, startSec)
        let safeEnd = max(safeStart + (1.0 / safeFps), endSec)
        let totalDur = safeEnd - safeStart

        if !supportsSegmentedResume || segmentDurationSec <= 0 || totalDur <= segmentDurationSec * 1.15 {
            return [
                ExportSegmentState(
                    index: 0,
                    startSec: safeStart,
                    endSec: safeEnd,
                    fileName: "seg_000.\(fileExtension)"
                )
            ]
        }

        let framesPerSeg = max(1, Int((segmentDurationSec * safeFps).rounded()))
        let startFrame = Int((safeStart * safeFps).rounded())
        let endFrame = max(startFrame + 1, Int((safeEnd * safeFps).rounded()))

        var segments: [ExportSegmentState] = []
        var cursor = startFrame
        var idx = 0
        while cursor < endFrame {
            let nextFrame = min(endFrame, cursor + framesPerSeg)
            let s0 = Double(cursor) / safeFps
            let s1 = Double(nextFrame) / safeFps
            segments.append(
                ExportSegmentState(
                    index: idx,
                    startSec: s0,
                    endSec: s1,
                    fileName: String(format: "seg_%03d.%@", idx, fileExtension)
                )
            )
            cursor = nextFrame
            idx += 1
        }
        return segments
    }

    public func createJob(
        projectPath: String?,
        projectName: String,
        projectRevision: UInt64,
        compId: UInt64,
        compName: String,
        formatRaw: String,
        fileExtension: String,
        resolutionDiv: UInt32,
        startSec: Double,
        endSec: Double,
        fps: Double,
        segmentDurationSec: Double = 4.0
    ) -> ExportJobManifest {
        let jobId = "exp_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))"
        let supportsSeg = ExportJobManifest.formatSupportsSegmentedResume(formatRaw)
        let segs = Self.planSegments(
            startSec: startSec,
            endSec: endSec,
            fps: fps,
            segmentDurationSec: segmentDurationSec,
            fileExtension: fileExtension,
            supportsSegmentedResume: supportsSeg
        )
        let cleanComp = compName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "_")
        let outputName = "\(cleanComp)_\(jobId).\(fileExtension)"
        let now = Date()
        let manifest = ExportJobManifest(
            jobId: jobId,
            projectPath: projectPath,
            projectName: projectName,
            projectRevision: projectRevision,
            compId: compId,
            compName: compName,
            formatRaw: formatRaw,
            fileExtension: fileExtension,
            resolutionDiv: resolutionDiv,
            startSec: startSec,
            endSec: endSec,
            fps: fps,
            segmentDurationSec: segmentDurationSec,
            outputFileName: outputName,
            status: .running,
            segments: segs,
            createdAt: now,
            updatedAt: now,
            lastError: nil
        )
        saveManifest(manifest)
        return manifest
    }

    public func saveManifest(_ manifest: ExportJobManifest) {
        let dir = jobDirectory(for: manifest.jobId)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var copy = manifest
        copy.updatedAt = Date()
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(copy) {
            try? data.write(to: manifestURL(for: manifest.jobId), options: .atomic)
        }
    }

    public func loadManifest(jobId: String) -> ExportJobManifest? {
        guard let data = try? Data(contentsOf: manifestURL(for: jobId)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ExportJobManifest.self, from: data)
    }

    /// Lists unfinished export jobs (running/paused/assembling/failed) newest first.
    public func listIncompleteJobs() -> [ExportJobManifest] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: jobsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var jobs: [ExportJobManifest] = []
        for dir in dirs {
            if let m = loadManifest(jobId: dir.lastPathComponent),
               m.status != .completed && m.status != .cancelled
            {
                jobs.append(m)
            }
        }
        return jobs.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Atomically commits a rendered staging segment file, records its SHA-256 checksum, and persists manifest.
    public func commitSegment(
        job: inout ExportJobManifest,
        segmentIndex: Int,
        stagingURL: URL,
        renderedDurationSec: Double,
        minValidBytes: Int64 = 256
    ) -> Bool {
        let fm = FileManager.default
        defer {
            if fm.fileExists(atPath: stagingURL.path) {
                try? fm.removeItem(at: stagingURL)
            }
        }
        guard segmentIndex >= 0 && segmentIndex < job.segments.count,
              let info = Self.sha256Hex(ofFile: stagingURL),
              info.byteSize >= minValidBytes
        else {
            if segmentIndex >= 0 && segmentIndex < job.segments.count {
                job.segments[segmentIndex].status = .invalid
                saveManifest(job)
            }
            return false
        }

        let dest = segmentURL(jobId: job.jobId, segment: job.segments[segmentIndex])
        do {
            if fm.fileExists(atPath: dest.path) {
                _ = try fm.replaceItemAt(dest, withItemAt: stagingURL, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: stagingURL, to: dest)
            }
        } catch {
            return false
        }

        job.segments[segmentIndex].status = .completed
        job.segments[segmentIndex].byteSize = info.byteSize
        job.segments[segmentIndex].sha256 = info.sha256
        job.segments[segmentIndex].renderedDurationSec = renderedDurationSec
        saveManifest(job)
        return true
    }

    /// Strictly validates whether an interrupted export can truly resume from its last completed
    /// segment or MUST restart cleanly (and provides a clear human-readable Arabic reason).
    public func evaluateResume(
        job: ExportJobManifest,
        currentProjectPath: String?,
        currentRevision: UInt64,
        minValidBytes: Int64 = 256
    ) -> ExportResumeDecision {
        guard ExportJobManifest.formatSupportsSegmentedResume(job.formatRaw) else {
            return .mustRestart(reason: "صيغة \(job.formatRaw.uppercased()) لا تدعم التصدير المجزّأ، لذلك يجب إعادة التصدير من البداية.")
        }
        if let jp = job.projectPath, let cp = currentProjectPath, jp != cp {
            return .mustRestart(reason: "المشروع المفتوح حالياً مختلف عن مشروع التصدير السابق، يجب البدء من جديد.")
        }
        if job.projectRevision != currentRevision {
            return .mustRestart(reason: "تم تعديل المشروع بعد توقف التصدير (الإصدار \(job.projectRevision) ← \(currentRevision))، يجب إعادة التصدير لضمان تطابق الفريمات.")
        }
        guard !job.segments.isEmpty else {
            return .mustRestart(reason: "قائمة أجزاء التصدير فارغة، يجب إعادة التصدير.")
        }

        var validPrefix = 0
        for seg in job.segments {
            if seg.status != .completed {
                break
            }
            let url = segmentURL(jobId: job.jobId, segment: seg)
            guard let info = Self.sha256Hex(ofFile: url) else {
                return .mustRestart(reason: "الجزء رقم \(seg.index + 1) مفقود من الذاكرة، يجب إعادة التصدير من البداية.")
            }
            if info.byteSize < minValidBytes || info.byteSize != seg.byteSize || info.sha256 != seg.sha256 {
                return .mustRestart(reason: "الجزء رقم \(seg.index + 1) تالف أو غير مكتمل (فشل فحص SHA-256)، يجب إعادة التصدير من البداية.")
            }
            validPrefix += 1
        }

        if validPrefix == 0 {
            return .mustRestart(reason: "لم يكتمل أي جزء قبل التوقف، سيبدأ التصدير من الجزء الأول.")
        }
        return .canResume(
            nextSegmentIndex: validPrefix,
            validCompletedCount: validPrefix,
            totalSegments: job.segments.count
        )
    }

    /// Re-verifies every single segment before final assembly so corrupted/partial output is never produced.
    public func validateAllSegmentsBeforeAssembly(job: ExportJobManifest, minValidBytes: Int64 = 256) -> Result<[URL], Error> {
        var urls: [URL] = []
        urls.reserveCapacity(job.segments.count)
        for seg in job.segments {
            guard seg.status == .completed else {
                return .failure(NSError(domain: "ExportRecovery", code: 1, userInfo: [NSLocalizedDescriptionKey: "الجزء \(seg.index + 1) غير مكتمل"]))
            }
            let url = segmentURL(jobId: job.jobId, segment: seg)
            guard let info = Self.sha256Hex(ofFile: url),
                  info.byteSize >= minValidBytes,
                  info.byteSize == seg.byteSize,
                  info.sha256 == seg.sha256
            else {
                return .failure(NSError(domain: "ExportRecovery", code: 2, userInfo: [NSLocalizedDescriptionKey: "فشل التحقق من سلامة الجزء \(seg.index + 1) قبل الدمج النهائي"]))
            }
            urls.append(url)
        }
        return .success(urls)
    }

    public func cleanupJob(jobId: String) {
        try? FileManager.default.removeItem(at: jobDirectory(for: jobId))
    }
}
