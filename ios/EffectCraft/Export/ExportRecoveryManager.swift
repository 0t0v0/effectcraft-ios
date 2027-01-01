import AVFoundation
import Foundation
import UIKit

/// Coordinates iOS background-aware segmented video exports, per-segment `AVURLAsset` + SHA-256
/// validation, checkpoint resumption, honest restart reporting, and lossless `AVMutableComposition` assembly.
@MainActor
final class ExportRecoveryManager: ObservableObject {
    @Published var activeJob: ExportJobManifest?
    @Published var recoverableJob: ExportJobManifest?
    @Published var isExporting: Bool = false
    @Published var progress: Double = 0.0
    @Published var statusText: String = ""
    @Published var restartNotice: String?
    @Published var completedOutputURL: URL?

    private var store: ExportCheckpointStore?
    private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
    private var pauseRequested: Bool = false
    private var cancelRequested: Bool = false
    private var backgroundExpiring: Bool = false

    func configure(exportsDirectory: URL) {
        if store == nil {
            store = ExportCheckpointStore(exportsRoot: exportsDirectory)
        }
        refreshRecoverableJobs()
    }

    func refreshRecoverableJobs() {
        guard let store else { return }
        recoverableJob = store.listIncompleteJobs().first
    }

    func requestPause() {
        pauseRequested = true
        statusText = "جاري الإيقاف المؤقت بعد اكتمال الجزء الحالي..."
    }

    func requestCancel() {
        cancelRequested = true
        statusText = "جاري إلغاء التصدير..."
    }

    func discardRecoverableJob() {
        guard let store, let job = recoverableJob else { return }
        store.cleanupJob(jobId: job.jobId)
        recoverableJob = nil
        restartNotice = nil
        refreshRecoverableJobs()
    }

    // MARK: - Start Fresh Segmented Export

    func startExport(
        engine: EffectCraftEngine,
        format: ExportFormatOption,
        resolutionDiv: UInt32,
        startSec: Double,
        endSec: Double
    ) async -> URL? {
        configure(exportsDirectory: engine.exportsDirectory())
        guard let store, let comp = engine.activeComp else { return nil }

        let actualStart = startSec >= 0 ? startSec : 0.0
        let actualEnd = (endSec > actualStart) ? endSec : max(actualStart + 0.1, comp.duration)
        let job = store.createJob(
            projectPath: engine.currentProjectURL?.path,
            projectName: engine.currentProjectURL?.deletingPathExtension().lastPathComponent ?? comp.name,
            projectRevision: engine.snapshot?.revision ?? 0,
            compId: comp.id,
            compName: comp.name,
            formatRaw: format.rawValue,
            fileExtension: format.fileExtension,
            resolutionDiv: resolutionDiv,
            startSec: actualStart,
            endSec: actualEnd,
            fps: max(1.0, comp.frameRate),
            segmentDurationSec: 4.0
        )
        restartNotice = nil
        return await executeJob(job, startIndex: 0, engine: engine)
    }

    // MARK: - Resume Interrupted Export (With Strict Integrity Validation & Honest Restart Reporting)

    func resumeRecoverableJob(engine: EffectCraftEngine) async -> URL? {
        configure(exportsDirectory: engine.exportsDirectory())
        guard let store, let job = recoverableJob else { return nil }

        let currentRev = engine.snapshot?.revision ?? 0
        let decision = store.evaluateResume(
            job: job,
            currentProjectPath: engine.currentProjectURL?.path,
            currentRevision: currentRev
        )

        switch decision {
        case .canResume(let nextIdx, let validCount, let total):
            // Also verify each completed video segment is readable by AVFoundation before trusting it
            for i in 0..<validCount {
                let segURL = store.segmentURL(jobId: job.jobId, segment: job.segments[i])
                let validAV = await validateVideoAssetReadable(url: segURL)
                if !validAV {
                    let msg = "فشل فحص مسار الفيديو للجزء رقم \(i + 1) — سيتم إعادة التصدير من البداية لضمان سلامة الملف."
                    restartNotice = msg
                    store.cleanupJob(jobId: job.jobId)
                    recoverableJob = nil
                    if let fmt = ExportFormatOption(rawValue: job.formatRaw) {
                        return await startExport(
                            engine: engine,
                            format: fmt,
                            resolutionDiv: job.resolutionDiv,
                            startSec: job.startSec,
                            endSec: job.endSec
                        )
                    }
                    return nil
                }
            }
            restartNotice = nil
            statusText = "استئناف التصدير من الجزء \(nextIdx + 1) من \(total) (تم التحقق من \(validCount) أجزاء سابقة ✓)"
            return await executeJob(job, startIndex: nextIdx, engine: engine)

        case .mustRestart(let reason):
            // Explicitly report why resume was refused instead of pretending it resumed!
            restartNotice = "لا يمكن استئناف التصدير السابق: \(reason)"
            store.cleanupJob(jobId: job.jobId)
            recoverableJob = nil
            if let fmt = ExportFormatOption(rawValue: job.formatRaw) {
                return await startExport(
                    engine: engine,
                    format: fmt,
                    resolutionDiv: job.resolutionDiv,
                    startSec: job.startSec,
                    endSec: job.endSec
                )
            }
            return nil
        }
    }

    // MARK: - Segmented Render Loop + Background Task + Lossless Assembly

    private func executeJob(
        _ initialJob: ExportJobManifest,
        startIndex: Int,
        engine: EffectCraftEngine
    ) async -> URL? {
        guard let store else { return nil }
        var job = initialJob
        job.status = .running
        store.saveManifest(job)

        engine.stopPlayback()
        activeJob = job
        isExporting = true
        engine.isExporting = true
        completedOutputURL = nil
        pauseRequested = false
        cancelRequested = false
        backgroundExpiring = false
        progress = job.progressFraction

        beginBackgroundExportTask()
        defer {
            endBackgroundExportTask()
            isExporting = false
            engine.isExporting = false
            refreshRecoverableJobs()
        }

        let total = job.segments.count
        for i in startIndex..<total {
            if cancelRequested {
                job.status = .cancelled
                store.saveManifest(job)
                store.cleanupJob(jobId: job.jobId)
                activeJob = nil
                statusText = "تم إلغاء التصدير وحذف الأجزاء المؤقتة"
                return nil
            }
            if pauseRequested || backgroundExpiring {
                job.status = .paused
                store.saveManifest(job)
                activeJob = job
                recoverableJob = job
                statusText = backgroundExpiring
                    ? "تم إيقاف التصدير مؤقتاً لحماية التقدم في الخلفية (\(job.completedSegmentCount)/\(total) أجزاء محفوظة)"
                    : "تم الإيقاف المؤقت — محفوظ \(job.completedSegmentCount) من \(total) أجزاء للاستئناف لاحقاً"
                return nil
            }

            let seg = job.segments[i]
            statusText = total > 1
                ? "جاري رندر الجزء \(i + 1) من \(total) (\(String(format: "%.1fs–%.1fs", seg.startSec, seg.endSec)))..."
                : "جاري الرندر والتصدير بمحرك EffectCraft..."

            let stagingURL = store.stagingSegmentURL(jobId: job.jobId, index: i, ext: job.fileExtension)
            let ok = await engine.exportRawSegmentToPath(
                outputPath: stagingURL.path,
                formatRaw: job.formatRaw,
                resolutionDiv: job.resolutionDiv,
                startSec: total > 1 ? seg.startSec : job.startSec,
                endSec: total > 1 ? seg.endSec : job.endSec
            )

            if !ok {
                try? FileManager.default.removeItem(at: stagingURL)
                job.status = .failed
                job.lastError = engine.errorMessage ?? "فشل رندر الجزء \(i + 1)"
                store.saveManifest(job)
                activeJob = job
                recoverableJob = job
                statusText = "توقف التصدير عند الجزء \(i + 1) — يمكنك الاستئناف لاحقاً"
                return nil
            }

            // Validate rendered video segment via AVFoundation when exporting video formats
            var measuredDur = seg.endSec - seg.startSec
            if ExportJobManifest.formatSupportsSegmentedResume(job.formatRaw) {
                let asset = AVURLAsset(url: stagingURL)
                let dur = (try? await asset.load(.duration)) ?? .zero
                let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
                if tracks.isEmpty || CMTimeGetSeconds(dur) <= 0.01 {
                    try? FileManager.default.removeItem(at: stagingURL)
                    job.status = .failed
                    job.lastError = "الجزء \(i + 1) لم ينتج مسار فيديو صالح"
                    store.saveManifest(job)
                    activeJob = job
                    recoverableJob = job
                    return nil
                }
                measuredDur = CMTimeGetSeconds(dur)
            }

            guard store.commitSegment(job: &job, segmentIndex: i, stagingURL: stagingURL, renderedDurationSec: measuredDur) else {
                job.status = .failed
                job.lastError = "فشل حفظ وتوثيق الجزء \(i + 1)"
                store.saveManifest(job)
                activeJob = job
                recoverableJob = job
                return nil
            }

            activeJob = job
            progress = Double(i + 1) / Double(total) * (total > 1 ? 0.92 : 0.98)
            engine.exportProgress = progress
        }

        // Final Validation & Atomic Assembly
        job.status = .assembling
        store.saveManifest(job)
        statusText = total > 1 ? "جاري التحقق من الأجزاء وتجميع الملف النهائي بدون فقد جودة..." : "جاري التحقق النهائي من الملف..."

        let validated = store.validateAllSegmentsBeforeAssembly(job: job)
        guard case .success(let segmentURLs) = validated else {
            if case .failure(let err) = validated {
                job.status = .failed
                job.lastError = err.localizedDescription
                store.saveManifest(job)
                engine.errorMessage = err.localizedDescription
            }
            return nil
        }

        let finalURL = uniqueFinalOutputURL(fileName: job.outputFileName, in: store.exportsRoot)
        let assembledStaging = store.jobDirectory(for: job.jobId).appendingPathComponent(".assembled_\(UUID().uuidString).\(job.fileExtension)")
        defer { try? FileManager.default.removeItem(at: assembledStaging) }

        do {
            if segmentURLs.count == 1 {
                try FileManager.default.copyItem(at: segmentURLs[0], to: assembledStaging)
            } else {
                try await concatenateVideoSegmentsLosslessly(segmentURLs: segmentURLs, to: assembledStaging, fileExtension: job.fileExtension)
                let finalValid = await validateVideoAssetReadable(url: assembledStaging)
                guard finalValid else {
                    throw NSError(domain: "ExportRecovery", code: 3, userInfo: [NSLocalizedDescriptionKey: "الملف المجمّع لم يجتز فحص السلامة"])
                }
            }

            try FileManager.default.moveItem(at: assembledStaging, to: finalURL)
            job.status = .completed
            store.saveManifest(job)
            store.cleanupJob(jobId: job.jobId)

            progress = 1.0
            engine.exportProgress = 1.0
            completedOutputURL = finalURL
            engine.lastExportURL = finalURL
            activeJob = nil
            recoverableJob = nil
            statusText = "اكتمل التصدير بنجاح ✓"
            engine.statusMessage = "تم التصدير بنجاح: \(finalURL.lastPathComponent)"
            return finalURL
        } catch {
            job.status = .failed
            job.lastError = error.localizedDescription
            store.saveManifest(job)
            activeJob = job
            recoverableJob = job
            engine.errorMessage = "فشل تجميع التصدير: \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - AVFoundation Lossless Segment Assembly & Background Task Helpers

    private func validateVideoAssetReadable(url: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let asset = AVURLAsset(url: url)
        do {
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let dur = try await asset.load(.duration)
            return !tracks.isEmpty && CMTimeGetSeconds(dur) > 0.01
        } catch {
            return false
        }
    }

    private func concatenateVideoSegmentsLosslessly(segmentURLs: [URL], to outputURL: URL, fileExtension: String) async throws {
        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NSError(domain: "ExportRecovery", code: 10, userInfo: [NSLocalizedDescriptionKey: "تعذّر إنشاء مسار فيديو للدمج"])
        }
        var compAudio: AVMutableCompositionTrack?
        var cursor = CMTime.zero

        for segURL in segmentURLs {
            let asset = AVURLAsset(url: segURL)
            let duration = try await asset.load(.duration)
            let range = CMTimeRange(start: .zero, duration: duration)

            if let vTrack = try await asset.loadTracks(withMediaType: .video).first {
                try compVideo.insertTimeRange(range, of: vTrack, at: cursor)
            }
            if let aTrack = try await asset.loadTracks(withMediaType: .audio).first {
                if compAudio == nil {
                    compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                }
                try? compAudio?.insertTimeRange(range, of: aTrack, at: cursor)
            }
            cursor = CMTimeAdd(cursor, duration)
        }

        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw NSError(domain: "ExportRecovery", code: 11, userInfo: [NSLocalizedDescriptionKey: "تعذّر تهيئة AVAssetExportSession"])
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = (fileExtension.lowercased() == "mov") ? .mov : .mp4
        exporter.shouldOptimizeForNetworkUse = true

        await exporter.export()
        if exporter.status != .completed {
            throw exporter.error ?? NSError(domain: "ExportRecovery", code: 12, userInfo: [NSLocalizedDescriptionKey: "فشل دمج الأجزاء"])
        }
    }

    private func uniqueFinalOutputURL(fileName: String, in dir: URL) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(fileName)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem)_\(n).\(ext)")
            n += 1
        }
        return candidate
    }

    private func beginBackgroundExportTask() {
        endBackgroundExportTask()
        bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "EffectCraftSegmentedExport") { [weak self] in
            Task { @MainActor in
                self?.backgroundExpiring = true
                self?.endBackgroundExportTask()
            }
        }
    }

    private func endBackgroundExportTask() {
        if bgTaskId != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskId)
            bgTaskId = .invalid
        }
    }
}
