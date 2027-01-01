import CoreGraphics
import EffectCraftCore
import Foundation
import Photos
import SwiftUI
import UIKit

@MainActor
final class EffectCraftEngine: ObservableObject {
    // MARK: - Published Studio State

    @Published var isStudioOpen: Bool = false
    @Published var currentProjectURL: URL?
    @Published private(set) var savedProjects: [SavedProject] = []

    @Published private(set) var snapshot: StudioSnapshot?
    @Published private(set) var currentFrame: CGImage?
    @Published var currentTime: Double = 0.0
    @Published var isPlaying: Bool = false
    @Published var previewResolution: PreviewResolution = .half {
        didSet { scheduleFrameRender() }
    }
    @Published var showTransparencyGrid: Bool = false {
        didSet { scheduleFrameRender() }
    }

    @Published private(set) var renderMs: Double = 0.0
    @Published private(set) var usedGpu: Bool = false
    @Published private(set) var effectsCatalog: [EffectSpec] = []
    @Published private(set) var hasCopiedEffects: Bool = false
    @Published var isExporting: Bool = false
    @Published var exportProgress: Double = 0.0
    @Published var lastExportURL: URL?
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    // Phase B & C: Auto-Save, Crash Recovery & Segmented Export Recovery
    @Published var saveStatus: ProjectSaveStatus = .idle
    @Published private(set) var recoverableSessions: [RecoverableProjectSession] = []
    @Published private(set) var lastAutoSavedAt: Date?
    let exportRecovery = ExportRecoveryManager()

    // MARK: - Private Engine Handle & Serial Queue

    private var handle: OpaquePointer?
    private let engineQueue = DispatchQueue(label: "ai.storyteller.effectcraft.engine", qos: .userInitiated)
    private var memoryWarningObserver: NSObjectProtocol?
    private var playbackTask: Task<Void, Never>?
    private var pendingRenderWork: Task<Void, Never>?
    private var autoSaveDebounceTask: Task<Void, Never>?
    private var lastSavedRevision: UInt64 = 0
    private var dirtySinceDate: Date?
    private var isPerformingAutoSave: Bool = false
    private lazy var recoveryManager = ProjectRecoveryManager(projectsRoot: projectsDirectory())

    var activeComp: CompInfo? { snapshot?.comp }

    var selectedLayerId: UInt64? {
        snapshot?.summary.selectedLayers.first
    }

    var selectedLayer: LayerInfo? {
        guard let id = selectedLayerId else { return nil }
        return activeComp?.layers.first(where: { $0.id == id })
    }

    var effectsById: [String: EffectSpec] {
        Dictionary(uniqueKeysWithValues: effectsCatalog.map { ($0.id, $0) })
    }

    // MARK: - Lifecycle

    init() {
        setupEnvironment()
        createSession()
        observeMemoryWarnings()

        Task {
            await loadInitialWorkspace()
        }
    }

    deinit {
        playbackTask?.cancel()
        pendingRenderWork?.cancel()
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        let h = handle
        engineQueue.sync {
            if let h {
                ec_session_free(h)
            }
        }
    }

    private func setupEnvironment() {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("EffectCraft", isDirectory: true)
        if let appSupport {
            try? fm.createDirectory(at: appSupport, withIntermediateDirectories: true)
        }
        let fontsDir = Bundle.main.resourceURL?.path ?? ""
        let cfgPath = appSupport?.path ?? ""
        cfgPath.withCString { cfgPtr in
            fontsDir.withCString { fontPtr in
                ec_init_environment(cfgPtr, fontPtr)
            }
        }
    }

    private func createSession() {
        engineQueue.sync {
            self.handle = ec_session_new(true)
        }
    }

    private func observeMemoryWarnings() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.purgeCaches()
            }
        }
    }

    private func loadInitialWorkspace() async {
        refreshSavedProjects()
        await loadEffectsCatalog()
        await refreshSnapshot()
    }

    // MARK: - Low-Level FFI Helpers

    private func runOnEngine<T>(_ work: @escaping (OpaquePointer) -> T) async -> T? {
        guard let h = handle else { return nil }
        return await withCheckedContinuation { continuation in
            engineQueue.async {
                continuation.resume(returning: work(h))
            }
        }
    }

    private func runOnEngineOptional<T>(_ work: @escaping (OpaquePointer) -> T?) async -> T? {
        guard let h = handle else { return nil }
        return await withCheckedContinuation { continuation in
            engineQueue.async {
                continuation.resume(returning: work(h))
            }
        }
    }

    @discardableResult
    func execute(_ commandId: String, params: [String: Any] = [:], refresh: Bool = false) async -> Bool {
        let jsonStr: String
        if let data = try? JSONSerialization.data(withJSONObject: params, options: []),
           let str = String(data: data, encoding: .utf8)
        {
            jsonStr = str
        } else {
            jsonStr = "{}"
        }

        let raw: String? = await runOnEngineOptional { h -> String? in
            commandId.withCString { cmdPtr -> String? in
                jsonStr.withCString { paramsPtr -> String? in
                    guard let ptr = ec_execute(h, cmdPtr, paramsPtr) else { return nil }
                    defer { ec_string_free(ptr) }
                    return String(cString: ptr)
                }
            }
        }

        guard let raw, let rawData = raw.data(using: .utf8),
              let env = try? JSONDecoder().decode(ECEnvelope<JSONValue>.self, from: rawData)
        else {
            errorMessage = "Engine communication error for \(commandId)"
            return false
        }

        if !env.ok {
            errorMessage = env.error ?? "Command failed: \(commandId)"
            return false
        }

        errorMessage = nil
        if refresh {
            await refreshSnapshotAndRender()
        }
        return true
    }

    func refreshSnapshot() async {
        let raw: String? = await runOnEngineOptional { h -> String? in
            guard let ptr = ec_get_snapshot(h) else { return nil }
            defer { ec_string_free(ptr) }
            return String(cString: ptr)
        }
        guard let raw, let data = raw.data(using: .utf8) else { return }
        do {
            let env = try JSONDecoder().decode(ECEnvelope<StudioSnapshot>.self, from: data)
            if env.ok, let snap = env.data {
                let prevRev = self.snapshot?.revision
                self.snapshot = snap
                self.currentTime = snap.summary.time
                if let prevRev, snap.revision != prevRev {
                    self.scheduleDebouncedAutoSave(newRevision: snap.revision)
                }
            } else if let err = env.error {
                self.errorMessage = err
            }
        } catch {
            self.errorMessage = "Snapshot decode error: \(error.localizedDescription)"
        }
    }

    func refreshSnapshotAndRender() async {
        await refreshSnapshot()
        await renderCurrentFrame()
    }

    func loadEffectsCatalog() async {
        let raw: String? = await runOnEngineOptional { h -> String? in
            guard let ptr = ec_list_effects(h, nil) else { return nil }
            defer { ec_string_free(ptr) }
            return String(cString: ptr)
        }
        guard let raw, let data = raw.data(using: .utf8) else { return }
        if let env = try? JSONDecoder().decode(ECEnvelope<[EffectSpec]>.self, from: data),
           env.ok, let list = env.data
        {
            self.effectsCatalog = list
        }
    }

    // MARK: - Frame Rendering (Metal GPU / CPU Fallback)

    func scheduleFrameRender() {
        pendingRenderWork?.cancel()
        pendingRenderWork = Task { [weak self] in
            await self?.renderCurrentFrame()
        }
    }

    func renderCurrentFrame() async {
        let t = currentTime
        let maxSide = previewResolution.maxSide
        let transparent = showTransparencyGrid

        let rendered: (CGImage?, Double, Bool, String?)? = await runOnEngine { h in
            let buf = ec_render_frame(h, 0, t, maxSide, transparent)
            defer { ec_frame_free(buf) }

            if let errPtr = buf.error {
                return (nil, 0.0, false, String(cString: errPtr))
            }
            guard let dataPtr = buf.data, buf.width > 0, buf.height > 0, buf.len > 0 else {
                return (nil, buf.render_ms, buf.used_gpu, nil)
            }
            let image = Self.makeCGImage(
                from: dataPtr,
                length: Int(buf.len),
                width: Int(buf.width),
                height: Int(buf.height),
                hasAlpha: transparent
            )
            return (image, buf.render_ms, buf.used_gpu, nil)
        }

        guard let (img, ms, gpu, err) = rendered else { return }
        if let err {
            self.errorMessage = err
            return
        }
        if let img {
            self.currentFrame = img
        }
        self.renderMs = ms
        self.usedGpu = gpu
    }

    private nonisolated static func makeCGImage(
        from pointer: UnsafeMutablePointer<UInt8>,
        length: Int,
        width: Int,
        height: Int,
        hasAlpha: Bool
    ) -> CGImage? {
        let bytes = Data(bytes: pointer, count: length)
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: CGBitmapInfo = hasAlpha
            ? CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
            : CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    func purgeCaches() {
        Task {
            _ = await runOnEngine { h in
                ec_purge_caches(h)
            }
        }
    }

    // MARK: - Playback & Timeline Scrubbing

    func togglePlayback() {
        if isPlaying {
            stopPlayback()
        } else {
            startPlayback()
        }
    }

    func startPlayback() {
        guard let comp = activeComp, comp.duration > 0 else { return }
        isPlaying = true
        playbackTask?.cancel()
        playbackTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isPlaying, let comp = self.activeComp else { break }
                let fps = max(comp.frameRate, 1.0)
                let frameStep = 1.0 / fps
                let frameStart = Date()

                var next = self.currentTime + frameStep
                if next >= comp.duration {
                    next = 0.0
                }
                self.currentTime = next
                _ = await self.execute("time.set", params: ["time": next], refresh: false)
                await self.renderCurrentFrame()

                let elapsed = Date().timeIntervalSince(frameStart)
                let sleepNs = UInt64(max(0.004, frameStep - elapsed) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: sleepNs)
            }
        }
    }

    func stopPlayback() {
        isPlaying = false
        playbackTask?.cancel()
        playbackTask = nil
    }

    func seek(to seconds: Double) async {
        stopPlayback()
        let clamped = max(0.0, min(seconds, activeComp?.duration ?? seconds))
        currentTime = clamped
        _ = await execute("time.set", params: ["time": clamped], refresh: false)
        await renderCurrentFrame()
        await refreshSnapshot()
    }

    func stepFrames(_ delta: Int) async {
        stopPlayback()
        let cmd = delta >= 0 ? "time.nextFrame" : "time.prevFrame"
        for _ in 0..<abs(delta) {
            _ = await execute(cmd, params: [:], refresh: false)
        }
        await refreshSnapshotAndRender()
    }

    // MARK: - High-Level Editing Actions

    func openDemoProject() async {
        stopPlayback()
        if await execute("file.openDemoProject", params: [:], refresh: true) {
            currentProjectURL = nil
            isStudioOpen = true
            if selectedLayerId == nil, let first = activeComp?.layers.first(where: { $0.switches.video && !$0.switches.lock }) ?? activeComp?.layers.first {
                await selectLayer(id: first.id)
            }
            statusMessage = "تم تحميل المشروع التجريبي"
        }
    }

    func newComposition(preset: CompPreset, name: String? = nil, backgroundHex: String = "#0e1018") async {
        await createNewProject(
            name: name ?? preset.name,
            width: preset.width,
            height: preset.height,
            fps: preset.fps,
            duration: preset.duration,
            backgroundHex: backgroundHex
        )
    }

    func createNewProject(
        name: String,
        width: Int,
        height: Int,
        fps: Double,
        duration: Double,
        backgroundHex: String = "#0e1018"
    ) async {
        stopPlayback()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = trimmed.isEmpty ? "مشروع جديد" : trimmed
        let sanitized = baseName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let projectURL = uniqueProjectURL(baseName: sanitized)

        _ = await execute("file.newProject", params: [:], refresh: false)
        let ok = await execute(
            "comp.new",
            params: [
                "name": baseName,
                "width": width,
                "height": height,
                "frameRate": fps,
                "duration": duration,
                "background": backgroundHex,
                "open": true,
            ],
            refresh: true
        )
        if ok {
            currentProjectURL = projectURL
            isStudioOpen = true
            _ = await performAtomicSave(to: projectURL, showToast: false, markClean: false)
            statusMessage = "تم إنشاء \(baseName)"
        }
    }

    func openComposition(id: UInt64) async {
        stopPlayback()
        _ = await execute("comp.open", params: ["comp": id], refresh: true)
        if selectedLayerId == nil, let first = activeComp?.layers.first(where: { $0.switches.video && !$0.switches.lock }) ?? activeComp?.layers.first {
            await selectLayer(id: first.id)
        }
    }

    func addTextLayer(text: String, size: Double = 72, colorHex: String = "#ffffff", rtl: Bool = false) async {
        var params: [String: Any] = [
            "text": text,
            "size": size,
            "fill": colorHex,
            "justify": "center",
        ]
        if rtl {
            params["direction"] = "rtl"
        }
        if await execute("layer.newText", params: params, refresh: true) {
            statusMessage = "تمت إضافة طبقة نص"
        }
    }

    func addSolidLayer(name: String, colorHex: String) async {
        if await execute("layer.newSolid", params: ["name": name, "color": colorHex], refresh: true) {
            statusMessage = "تمت إضافة خلفية لونية"
        }
    }

    func addShapeLayer(kind: String, name: String, fillHex: String, strokeHex: String, strokeWidth: Double) async {
        let params: [String: Any] = [
            "kind": kind,
            "name": name,
            "fill": fillHex,
            "stroke": strokeHex,
            "strokeWidth": strokeWidth,
        ]
        if await execute("layer.newShape", params: params, refresh: true) {
            statusMessage = "تمت إضافة طبقة شكل"
        }
    }

    func addNullLayer(name: String = "نول Null") async {
        if await execute("layer.newNull", params: ["name": name], refresh: true) {
            statusMessage = "تمت إضافة كائن نول (Null) — اربط الطبقات به من الخصائص"
        }
    }

    func addAdjustmentLayer(name: String = "طبقة تعديل FX") async {
        if await execute("layer.newAdjustment", params: ["name": name], refresh: true) {
            statusMessage = "تمت إضافة طبقة تعديل — أي تأثير عليها يطبّق على ما تحتها"
        }
    }

    func addCameraLayer() async {
        if await execute("layer.newCamera", params: [:], refresh: true) {
            statusMessage = "تمت إضافة كاميرا 3D"
        }
    }

    func addLightLayer() async {
        if await execute("layer.newLight", params: [:], refresh: true) {
            statusMessage = "تمت إضافة إضاءة 3D"
        }
    }

    func selectLayer(id: UInt64) async {
        _ = await execute("layer.select", params: ["layers": [id]], refresh: false)
        await refreshSnapshot()
    }

    func setLayerParent(layerId: UInt64, parentId: UInt64?) async {
        var params: [String: Any] = ["layers": [layerId]]
        if let parentId {
            params["parent"] = parentId
        } else {
            params["parent"] = NSNull()
        }
        if await execute("layer.setParent", params: params, refresh: true) {
            statusMessage = parentId == nil ? "تم فك ربط الطبقة" : "تم ربط الطبقة بنجاح (Parent)"
        }
    }

    func parentAllOtherLayers(to parentId: UInt64) async {
        guard let layers = activeComp?.layers else { return }
        let childIds = layers
            .filter { $0.id != parentId && !$0.switches.lock && $0.parent == nil }
            .map(\.id)
        guard !childIds.isEmpty else {
            statusMessage = "لا توجد طبقات غير مربوطة لربطها بهذا الـ Null"
            return
        }
        if await execute("layer.setParent", params: ["layers": childIds, "parent": parentId], refresh: true) {
            statusMessage = "تم ربط \(childIds.count) طبقة بالـ Null بنجاح"
        }
    }

    func moveLayerOrder(layerId: UInt64, up: Bool) async {
        let dir = up ? "forward" : "backward"
        _ = await execute("layer.arrange", params: ["layers": [layerId], "to": dir], refresh: true)
    }

    func deleteSelectedLayers() async {
        var params: [String: Any] = [:]
        if let lid = selectedLayerId {
            params["layers"] = [lid]
        }
        if await execute("edit.clear", params: params, refresh: true) {
            statusMessage = "تم حذف الطبقة"
        }
    }

    func duplicateSelectedLayers() async {
        if await execute("edit.duplicate", params: [:], refresh: true) {
            statusMessage = "تم تكرار الطبقة"
        }
    }

    // MARK: - تقطيع وقص وحذف الأجزاء (Split, Trim, Lift, Extract)

    func splitSelectedLayer() async {
        guard let layer = selectedLayer else {
            errorMessage = "اختر طبقة أولاً لتقطيعها"
            return
        }
        guard currentTime > layer.inPoint + 0.01 && currentTime < layer.outPoint - 0.01 else {
            errorMessage = "حرّك المؤشر الأزرق داخل مدة الطبقة ثم اضغط تقطيع"
            return
        }
        if await execute("edit.splitLayer", params: ["layers": [layer.id]], refresh: true) {
            statusMessage = "تم تقطيع الطبقة عند المؤشر ✂️"
        }
    }

    func trimInToPlayhead() async {
        guard let lid = selectedLayerId else {
            errorMessage = "اختر طبقة أولاً لقص بدايتها"
            return
        }
        if await execute("layer.timing", params: ["layers": [lid], "op": "trimInToTime"], refresh: true) {
            statusMessage = "تم قص وحذف الجزء قبل المؤشر"
        }
    }

    func trimOutToPlayhead() async {
        guard let lid = selectedLayerId else {
            errorMessage = "اختر طبقة أولاً لقص نهايتها"
            return
        }
        if await execute("layer.timing", params: ["layers": [lid], "op": "trimOutToTime"], refresh: true) {
            statusMessage = "تم قص وحذف الجزء بعد المؤشر"
        }
    }

    func moveLayerInToPlayhead() async {
        guard let lid = selectedLayerId else { return }
        if await execute("layer.timing", params: ["layers": [lid], "op": "moveInToTime"], refresh: true) {
            statusMessage = "تم سحب بداية الطبقة إلى المؤشر"
        }
    }

    func moveLayerOutToPlayhead() async {
        guard let lid = selectedLayerId else { return }
        if await execute("layer.timing", params: ["layers": [lid], "op": "moveOutToTime"], refresh: true) {
            statusMessage = "تم سحب نهاية الطبقة إلى المؤشر"
        }
    }

    func setLayerTimingRange(layerId: UInt64, inPoint: Double? = nil, outPoint: Double? = nil, delta: Double? = nil, mergeKey: String? = nil) async {
        var params: [String: Any] = ["layers": [layerId]]
        if let inPoint { params["in"] = inPoint }
        if let outPoint { params["out"] = outPoint }
        if let delta { params["delta"] = delta }
        if let mergeKey { params["merge"] = mergeKey }
        _ = await execute("layer.timing", params: params, refresh: false)
        await renderCurrentFrame()
        await refreshSnapshot()
    }

    func nudgeLayerFrames(_ frames: Int) async {
        guard let lid = selectedLayerId else { return }
        let cmd: String
        switch frames {
        case ...(-10): cmd = "layer.moveEarlier10"
        case ..<0: cmd = "layer.moveEarlier"
        case 10...: cmd = "layer.moveLater10"
        default: cmd = "layer.moveLater"
        }
        _ = await execute(cmd, params: ["layers": [lid]], refresh: true)
    }

    func setWorkAreaStart() async {
        if await execute("comp.workArea", params: ["set": "begin"], refresh: true) {
            statusMessage = "تم تحديد بداية الجزء [ عند المؤشر"
        }
    }

    func setWorkAreaEnd() async {
        if await execute("comp.workArea", params: ["set": "end"], refresh: true) {
            statusMessage = "تم تحديد نهاية الجزء ] عند المؤشر"
        }
    }

    func liftWorkArea(selectedOnly: Bool = false) async {
        var params: [String: Any] = [:]
        if selectedOnly, let lid = selectedLayerId {
            params["layers"] = [lid]
        }
        if await execute("edit.liftWorkArea", params: params, refresh: true) {
            statusMessage = "تم حذف الجزء المحدد (مع ترك فراغ)"
        }
    }

    func extractWorkArea(selectedOnly: Bool = false) async {
        var params: [String: Any] = [:]
        if selectedOnly, let lid = selectedLayerId {
            params["layers"] = [lid]
        }
        if await execute("edit.extractWorkArea", params: params, refresh: true) {
            statusMessage = "تم حذف الجزء المحدد وضم الفيديو"
        }
    }

    func trimCompToWorkArea() async {
        if await execute("comp.trimToWorkArea", params: [:], refresh: true) {
            statusMessage = "تم قص المشهد بالكامل على منطقة العمل"
        }
    }

    // MARK: - الحافظة والتنظيم (Copy, Cut, Paste, Pre-compose, Markers, Labels)

    func cutSelectedLayers() async {
        guard let lid = selectedLayerId else { return }
        if await execute("edit.cut", params: ["layers": [lid]], refresh: true) {
            statusMessage = "تم قص الطبقة إلى الحافظة"
        }
    }

    func copySelectedLayers() async {
        guard let lid = selectedLayerId else { return }
        if await execute("edit.copy", params: ["layers": [lid]], refresh: false) {
            statusMessage = "تم نسخ الطبقة"
        }
    }

    func pasteClipboard() async {
        if await execute("edit.paste", params: [:], refresh: true) {
            statusMessage = "تم اللصق بنجاح"
        }
    }

    func selectAllLayers() async {
        _ = await execute("edit.selectAll", params: [:], refresh: true)
    }

    func precomposeSelectedLayer(name: String = "مشهد مدمج (Pre-comp)") async {
        guard let lid = selectedLayerId else {
            errorMessage = "اختر طبقة أولاً للتجميع"
            return
        }
        if await execute("layer.precompose", params: ["layers": [lid], "name": name, "mode": "move"], refresh: true) {
            statusMessage = "تم تجميع الطبقة في Pre-comp"
        }
    }

    func unprecomposeSelectedLayer() async {
        guard let lid = selectedLayerId else { return }
        if await execute("layer.unprecompose", params: ["layer": lid, "force": true], refresh: true) {
            statusMessage = "تم فك تجميع الـ Pre-comp"
        }
    }

    func setLayerLabel(layerId: UInt64, label: String) async {
        _ = await execute("edit.label", params: ["layers": [layerId], "label": label], refresh: true)
    }

    func addMarker(onLayer: Bool = true) async {
        if onLayer, let lid = selectedLayerId {
            if await execute("layer.addMarker", params: ["layers": [lid]], refresh: true) {
                statusMessage = "تم إضافة علامة (Marker) على الطبقة"
            }
        } else {
            if await execute("comp.addMarker", params: [:], refresh: true) {
                statusMessage = "تم إضافة علامة (Marker) على التايملاين"
            }
        }
    }

    // MARK: - السرعة والزمن (Speed, Reverse, Freeze Frame, Time Remap)

    func setLayerStretch(percent: Double) async {
        guard let lid = selectedLayerId else {
            errorMessage = "اختر طبقة أولاً لتغيير السرعة"
            return
        }
        if await execute("layer.timeStretch", params: ["layers": [lid], "percent": percent], refresh: true) {
            let speed = 100.0 / max(1.0, abs(percent))
            statusMessage = String(format: "تم ضبط السرعة إلى %.2g×", speed)
        }
    }

    func reverseLayerTime() async {
        guard let lid = selectedLayerId else {
            errorMessage = "اختر طبقة أولاً لعكسها"
            return
        }
        if await execute("layer.timeReverse", params: ["layers": [lid]], refresh: true) {
            statusMessage = "تم عكس اتجاه التشغيل (Reverse)"
        }
    }

    func freezeLayerFrame() async {
        guard let lid = selectedLayerId else {
            errorMessage = "اختر طبقة أولاً لتجميد اللقطة"
            return
        }
        if await execute("layer.freezeFrame", params: ["layers": [lid]], refresh: true) {
            statusMessage = "تم تجميد اللقطة عند المؤشر (Freeze Frame)"
        }
    }

    func enableTimeRemap() async {
        guard let lid = selectedLayerId else {
            errorMessage = "اختر طبقة فيديو أو مشهد لتفعيل Time Remap"
            return
        }
        if await execute("layer.enableTimeRemap", params: ["layers": [lid]], refresh: true) {
            statusMessage = "تم تفعيل Time Remap (يمكنك تحريك السرعة بالكي فريم)"
        }
    }

    // MARK: - التحويلات السريعة والماسك والتراك مات

    func applyLayerTransformOp(_ op: String, message: String) async {
        guard let lid = selectedLayerId else {
            errorMessage = "اختر طبقة أولاً"
            return
        }
        if await execute("layer.transform", params: ["layer": lid, "op": op], refresh: true) {
            statusMessage = message
        }
    }

    func addLayerMask(shape: String, label: String) async {
        guard let lid = selectedLayerId else {
            errorMessage = "اختر طبقة أولاً لإضافة ماسك"
            return
        }
        if await execute("layer.addMask", params: ["layer": lid, "shape": shape], refresh: true) {
            statusMessage = "تم إضافة \(label)"
        }
    }

    func invertLayerMask() async {
        guard let lid = selectedLayerId else { return }
        if await execute("layer.mask.invert", params: ["layer": lid], refresh: true) {
            statusMessage = "تم عكس الماسك"
        }
    }

    func removeAllMasks() async {
        guard let lid = selectedLayerId else { return }
        if await execute("layer.mask.removeAll", params: ["layers": [lid]], refresh: true) {
            statusMessage = "تم حذف جميع الماسكات"
        }
    }

    // MARK: - Phase 3: Professional Masking, Bezier Path Editing & Roto Brush Commands

    func addShapeMask(shape: String, rect: [Double]? = nil, mode: String = "Add", label: String) async {
        guard let lid = selectedLayerId else {
            errorMessage = "اختر طبقة أولاً لإضافة ماسك"
            return
        }
        var params: [String: Any] = ["layer": lid, "shape": shape, "mode": mode]
        if let rect, rect.count == 4 {
            params["rect"] = rect
        } else {
            params["fitToLayer"] = true
        }
        if await execute("layer.addMask", params: params, refresh: true) {
            statusMessage = "تم إضافة \(label)"
        }
    }

    @discardableResult
    func createMaskFromPath(
        vertices: [[Double]],
        inTangents: [[Double]]? = nil,
        outTangents: [[Double]]? = nil,
        closed: Bool = false,
        mode: String = "Add"
    ) async -> Bool {
        guard let lid = selectedLayerId, !vertices.isEmpty else { return false }
        var params: [String: Any] = [
            "layer": lid,
            "vertices": vertices,
            "closed": closed,
            "mode": mode,
        ]
        if let inTangents { params["inTangents"] = inTangents }
        if let outTangents { params["outTangents"] = outTangents }
        return await execute("mask.new", params: params, refresh: true)
    }

    func addMaskVertex(
        layerId: UInt64,
        maskUid: UInt64,
        point: [Double],
        inTangent: [Double] = [0, 0],
        outTangent: [Double] = [0, 0],
        index: Int? = nil
    ) async {
        var params: [String: Any] = [
            "layer": layerId,
            "mask": maskUid,
            "point": point,
            "in": inTangent,
            "out": outTangent,
        ]
        if let index { params["index"] = index }
        _ = await execute("mask.addVertex", params: params, refresh: true)
    }

    func setMaskVertex(
        layerId: UInt64,
        maskUid: UInt64,
        index: Int,
        point: [Double]? = nil,
        inTangent: [Double]? = nil,
        outTangent: [Double]? = nil,
        mergeKey: String? = nil
    ) async {
        var params: [String: Any] = [
            "layer": layerId,
            "mask": maskUid,
            "index": index,
        ]
        if let point { params["point"] = point }
        if let inTangent { params["in"] = inTangent }
        if let outTangent { params["out"] = outTangent }
        if let mergeKey { params["merge"] = mergeKey }
        _ = await execute("mask.setVertex", params: params, refresh: false)
        await renderCurrentFrame()
        await refreshSnapshot()
    }

    func insertMaskVertex(layerId: UInt64, maskUid: UInt64, segment: Int, t: Double = 0.5) async {
        let clamped = min(max(t, 0.05), 0.95)
        if await execute("mask.insertVertex", params: ["layer": layerId, "mask": maskUid, "segment": segment, "t": clamped], refresh: true) {
            statusMessage = "تمت إضافة نقطة على المسار"
        }
    }

    func deleteMaskVertex(layerId: UInt64, maskUid: UInt64, index: Int) async {
        let verts: [[String: Any]] = [["layer": layerId, "mask": maskUid, "index": index]]
        if await execute("mask.deleteVertices", params: ["vertices": verts], refresh: true) {
            statusMessage = "تم حذف النقطة"
        }
    }

    func convertMaskVertex(layerId: UInt64, maskUid: UInt64, index: Int, smooth: Bool) async {
        if await execute("mask.convertVertex", params: ["layer": layerId, "mask": maskUid, "index": index, "smooth": smooth], refresh: true) {
            statusMessage = smooth ? "تم تحويل النقطة إلى ناعمة (Smooth)" : "تم تحويل النقطة إلى زاوية (Corner)"
        }
    }

    func setMaskClosed(layerId: UInt64, maskUid: UInt64, closed: Bool) async {
        if await execute("mask.setClosed", params: ["layer": layerId, "mask": maskUid, "closed": closed], refresh: true) {
            statusMessage = closed ? "تم إغلاق مسار الماسك" : "تم فتح مسار الماسك"
        }
    }

    func setMaskMode(layerId: UInt64, maskUid: UInt64, mode: String) async {
        _ = await execute("layer.mask.mode", params: ["layer": layerId, "mask": maskUid, "mode": mode], refresh: true)
    }

    func toggleMaskInvert(layerId: UInt64, maskUid: UInt64, value: Bool? = nil) async {
        var params: [String: Any] = ["layer": layerId, "mask": maskUid]
        if let value { params["value"] = value }
        _ = await execute("layer.mask.invert", params: params, refresh: true)
    }

    func toggleMaskLock(layerId: UInt64, maskUid: UInt64, value: Bool? = nil) async {
        var params: [String: Any] = ["layer": layerId, "mask": maskUid]
        if let value { params["value"] = value }
        _ = await execute("layer.mask.lock", params: params, refresh: true)
    }

    func toggleMaskEnabled(layerId: UInt64, maskUid: UInt64, enabled: Bool) async {
        _ = await execute("prop.setGroupEnabled", params: ["layer": layerId, "prop": maskUid, "value": enabled], refresh: true)
    }

    func renameMask(layerId: UInt64, maskUid: UInt64, name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if await execute("prop.renameGroup", params: ["layer": layerId, "prop": maskUid, "name": trimmed], refresh: true) {
            statusMessage = "تمت إعادة تسمية الماسك"
        }
    }

    func duplicateMask(layerId: UInt64, maskUid: UInt64) async {
        if await execute("prop.duplicateGroup", params: ["layer": layerId, "prop": maskUid], refresh: true) {
            statusMessage = "تم تكرار الماسك"
        }
    }

    func resetMask(layerId: UInt64, maskUid: UInt64) async {
        if await execute("layer.mask.reset", params: ["layer": layerId, "mask": maskUid], refresh: true) {
            statusMessage = "تمت إعادة ضبط الماسك"
        }
    }

    func removeMask(layerId: UInt64, maskUid: UInt64) async {
        if await execute("mask.remove", params: ["layer": layerId, "mask": maskUid], refresh: true) {
            statusMessage = "تم حذف الماسك"
        }
    }

    func toggleMaskRotoBezier(layerId: UInt64, maskUid: UInt64, value: Bool) async {
        _ = await execute("path.rotoBezier", params: ["layer": layerId, "mask": maskUid, "value": value], refresh: true)
    }

    // MARK: - Roto Brush & Refine Edge (Color/Edge Segmentation + Frame Propagation)

    func paintRotoStroke(layerId: UInt64, kind: String, points: [[Double]], radius: Double) async {
        guard !points.isEmpty else { return }
        let params: [String: Any] = [
            "layer": layerId,
            "kind": kind,
            "points": points,
            "radius": max(1.0, radius),
        ]
        if await execute("roto.stroke", params: params, refresh: true) {
            let label: String
            switch kind {
            case "fg": label = "تحديد المقدمة (Foreground)"
            case "bg": label = "طرح الخلفية (Background)"
            case "refine": label = "تنعيم الحواف (Refine Edge)"
            default: label = "تحديث Roto Brush"
            }
            statusMessage = "تم تطبيق ضربة \(label)"
        }
    }

    func propagateRoto(layerId: UInt64, direction: String = "both", wait: Bool = true) async {
        let params: [String: Any] = [
            "layer": layerId,
            "direction": direction,
            "wait": wait,
        ]
        if await execute("roto.propagate", params: params, refresh: true) {
            statusMessage = "تم نشر تحديد الروتو على الفريمات المجاورة ✓"
        }
    }

    func setRotoOptions(diameter: Double? = nil, refineDiameter: Double? = nil, view: String? = nil) async {
        var params: [String: Any] = [:]
        if let diameter { params["diameter"] = diameter }
        if let refineDiameter { params["refineDiameter"] = refineDiameter }
        if let view { params["view"] = view }
        _ = await execute("roto.options", params: params, refresh: true)
    }

    func setRotoFrozen(layerId: UInt64, frozen: Bool) async {
        let cmd = frozen ? "roto.freeze" : "roto.unfreeze"
        var params: [String: Any] = ["layer": layerId]
        if frozen { params["wait"] = true }
        if await execute(cmd, params: params, refresh: true) {
            statusMessage = frozen ? "تم تجميد قناع الروتو (Frozen)" : "تم فك تجميد قناع الروتو"
        }
    }

    func clearRotoStrokes(layerId: UInt64, frame: Int? = nil) async {
        var params: [String: Any] = ["layer": layerId]
        if let frame { params["frame"] = frame }
        if await execute("roto.clearStrokes", params: params, refresh: true) {
            statusMessage = frame == nil ? "تم مسح جميع ضربات الروتو" : "تم مسح ضربات هذا الفريم"
        }
    }

    // MARK: - Phase A: Auto Roto Tracking C-FFI Bridge (Apple Vision <-> Rust TrackCache)

    /// Extracts a clean pre-Roto RGBA8 `CGImage` of `layerId` at `frameIndex` for Apple Vision.
    func renderLayerSourceFrame(layerId: UInt64, frameIndex: Int, maxSide: UInt32 = 576) async -> CGImage? {
        await runOnEngineOptional { h -> CGImage? in
            let buf = ec_render_layer_source(h, layerId, Int64(frameIndex), maxSide)
            defer { ec_frame_free(buf) }
            guard buf.error == nil, let ptr = buf.data, buf.width > 0, buf.height > 0, buf.len > 0 else {
                return nil
            }
            return Self.makeCGImage(
                from: ptr,
                length: Int(buf.len),
                width: Int(buf.width),
                height: Int(buf.height),
                hasAlpha: true
            )
        }
    }

    /// Queries layer pixel size, frame limits, current frame, and per-frame tracking confidence from Rust.
    func fetchRotoLayerInfo(layerId: UInt64) async -> RotoLayerInfoPayload? {
        let raw: String? = await runOnEngineOptional { h -> String? in
            guard let ptr = ec_roto_layer_info(h, layerId) else { return nil }
            defer { ec_string_free(ptr) }
            return String(cString: ptr)
        }
        guard let raw, let data = raw.data(using: .utf8),
              let env = try? JSONDecoder().decode(ECEnvelope<RotoLayerInfoPayload>.self, from: data),
              env.ok
        else { return nil }
        return env.data
    }

    /// Injects Apple Vision / tracked per-frame mattes directly into `ec.matte.rotobrush` `TrackCache`.
    @discardableResult
    func applyTrackedRotoMattes(
        layerId: UInt64,
        width: Int,
        height: Int,
        baseFrame: Int,
        spanStart: Int,
        spanEnd: Int,
        seedPoint: [Double],
        replaceAll: Bool,
        frames: [(frame: Int, matte: [UInt8], refine: [UInt8], confidence: Double, occluded: Bool)]
    ) async -> Bool {
        let frameDicts: [[String: Any]] = frames.map { item in
            [
                "frame": item.frame,
                "matteB64": Data(item.matte).base64EncodedString(),
                "refineB64": Data(item.refine).base64EncodedString(),
                "confidence": item.confidence,
                "occluded": item.occluded,
            ]
        }
        let payload: [String: Any] = [
            "layer": layerId,
            "width": width,
            "height": height,
            "baseFrame": baseFrame,
            "spanStart": spanStart,
            "spanEnd": spanEnd,
            "seedPoint": seedPoint,
            "replaceAll": replaceAll,
            "frames": frameDicts,
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: jsonData, encoding: .utf8)
        else { return false }

        let raw: String? = await runOnEngineOptional { h -> String? in
            jsonStr.withCString { cstr in
                guard let ptr = ec_roto_apply_tracked_mattes(h, cstr) else { return nil }
                defer { ec_string_free(ptr) }
                return String(cString: ptr)
            }
        }
        guard let raw, let data = raw.data(using: .utf8),
              let env = try? JSONDecoder().decode(ECEnvelope<JSONValue>.self, from: data)
        else { return false }

        if !env.ok {
            errorMessage = env.error ?? "تعذّر تطبيق بيانات التتبع على الطبقة"
            return false
        }
        await refreshSnapshotAndRender()
        return true
    }

    /// Runs the pure-Rust bidirectional temporal object tracker (used when Vision finds no photographic instance).
    @discardableResult
    func runRustAutoRotoTrack(
        layerId: UInt64,
        point: [Double],
        frame: Int,
        startFrame: Int,
        endFrame: Int,
        direction: String = "both"
    ) async -> Bool {
        let payload: [String: Any] = [
            "layer": layerId,
            "point": point,
            "frame": frame,
            "startFrame": startFrame,
            "endFrame": endFrame,
            "direction": direction,
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: jsonData, encoding: .utf8)
        else { return false }

        let raw: String? = await runOnEngineOptional { h -> String? in
            jsonStr.withCString { cstr in
                guard let ptr = ec_roto_auto_track(h, cstr) else { return nil }
                defer { ec_string_free(ptr) }
                return String(cString: ptr)
            }
        }
        guard let raw, let data = raw.data(using: .utf8),
              let env = try? JSONDecoder().decode(ECEnvelope<JSONValue>.self, from: data)
        else { return false }

        if !env.ok {
            errorMessage = env.error ?? "فشل التتبع التلقائي"
            return false
        }
        await refreshSnapshotAndRender()
        return true
    }

    /// Applies real Edge Refinement, Reduce Chatter, and Edge Color Decontamination parameters
    /// directly onto the layer's `ec.matte.rotobrush` effect in Rust.
    func updateRotoEdgeRefinement(layerId: UInt64, settings: EdgeRefinementSettings, qualityEnum: Int) async {
        guard let tree = snapshot?.selectedLayerTree,
              tree.id == layerId,
              let fxGroup = tree.properties.findGroup(named: "effects"),
              let rotoFx = fxGroup.children?.first(where: { $0.effect == "ec.matte.rotobrush" })
        else { return }

        let base = rotoFx.path
        let updates: [(String, Any)] = [
            ("\(base)/quality", qualityEnum),
            ("\(base)/rotoBrushMatte/feather", settings.feather),
            ("\(base)/rotoBrushMatte/contrast", settings.contrast),
            ("\(base)/rotoBrushMatte/shiftEdge", settings.shiftEdge),
            ("\(base)/rotoBrushMatte/reduceChatter", settings.reduceChatter),
            ("\(base)/refineEdgeMatte/smooth", settings.refineSmooth),
            ("\(base)/refineEdgeMatte/feather", settings.refineFeather),
            ("\(base)/refineEdgeMatte/reduceChatter", settings.reduceChatter),
            ("\(base)/refineEdgeMatte/decontaminateEdgeColors", settings.decontaminateColors),
            ("\(base)/refineEdgeMatte/decontamination/decontaminationAmount", settings.decontaminationAmount),
            ("\(base)/refineEdgeMatte/decontamination/increaseDecontaminationRadius", settings.decontaminationRadius),
        ]
        let mergeKey = "roto-edge-refine-\(layerId)"
        for (path, value) in updates {
            _ = await execute("prop.set", params: ["layer": layerId, "path": path, "value": value, "merge": mergeKey], refresh: false)
        }
        await renderCurrentFrame()
        await refreshSnapshot()
    }

    func setTrackMatte(op: String, label: String) async {
        guard let lid = selectedLayerId else { return }
        if await execute("layer.trackMatte", params: ["layers": [lid], "op": op], refresh: true) {
            statusMessage = "تم ضبط Track Matte: \(label)"
        }
    }

    func toggleLayerSwitch(layerId: UInt64, switchName: String) async {
        _ = await execute("layer.setSwitch", params: ["layers": [layerId], "switch": switchName], refresh: true)
    }

    func setBlendMode(layerId: UInt64, mode: String) async {
        _ = await execute("layer.setBlendMode", params: ["layers": [layerId], "mode": mode], refresh: true)
    }

    func renameLayer(layerId: UInt64, name: String) async {
        _ = await execute("layer.rename", params: ["layer": layerId, "name": name], refresh: true)
    }

    func setTextContent(layerId: UInt64, text: String) async {
        if await execute("layer.setText", params: ["layer": layerId, "text": text], refresh: true) {
            statusMessage = "تم تحديث النص"
        }
    }

    func moveLayerPosition(deltaX: Double, deltaY: Double, merge: Bool = true) async {
        guard let lid = selectedLayerId else { return }
        var params: [String: Any] = [
            "layer": lid,
            "op": "offsetPosition",
            "delta": [deltaX, deltaY],
        ]
        if merge {
            params["merge"] = "ios-drag-\(lid)"
        }
        _ = await execute("layer.transform", params: params, refresh: false)
        await renderCurrentFrame()
    }

    func resetLayerTransform(layerId: UInt64) async {
        if await execute("layer.transform", params: ["layer": layerId, "op": "reset"], refresh: true) {
            statusMessage = "تمت إعادة ضبط التحويلات"
        }
    }

    func applyEffect(_ idOrName: String, displayName: String? = nil) async {
        guard selectedLayerId != nil else {
            errorMessage = "اختر طبقة أولاً (أو أضف طبقة تعديل FX) لتطبيق التأثير"
            return
        }
        if await execute("effect.apply", params: ["effect": idOrName], refresh: true) {
            statusMessage = "تم تطبيق تأثير \(displayName ?? idOrName)"
        }
    }

    func removeEffect(layerId: UInt64, effectUid: UInt64) async {
        if await execute("effect.remove", params: ["layer": layerId, "effect": effectUid], refresh: true) {
            statusMessage = "تم حذف التأثير"
        }
    }

    func toggleEffect(layerId: UInt64, effectUid: UInt64) async {
        _ = await execute("effect.toggle", params: ["layer": layerId, "effect": effectUid], refresh: true)
    }

    func reorderEffect(layerId: UInt64, effectUid: UInt64, toOneBasedIndex: Int) async {
        let clamped = max(1, toOneBasedIndex)
        if await execute("effect.reorder", params: ["layer": layerId, "effect": effectUid, "index": clamped], refresh: true) {
            statusMessage = "تم تغيير ترتيب التأثير"
        }
    }

    func duplicateEffect(layerId: UInt64, effectUid: UInt64) async {
        if await execute("effect.duplicate", params: ["layer": layerId, "effect": effectUid], refresh: true) {
            statusMessage = "تم تكرار التأثير"
        }
    }

    func copyEffect(layerId: UInt64, effectUid: UInt64) async {
        if await execute("effect.copy", params: ["layer": layerId, "effect": effectUid], refresh: false) {
            hasCopiedEffects = true
            statusMessage = "تم نسخ إعدادات التأثير"
        }
    }

    func pasteEffects(layerId: UInt64? = nil) async {
        var params: [String: Any] = [:]
        if let lid = layerId ?? selectedLayerId {
            params["layers"] = [lid]
        }
        if await execute("effect.paste", params: params, refresh: true) {
            statusMessage = "تم لصق التأثير بنجاح"
        }
    }

    func resetEffect(layerId: UInt64, effectUid: UInt64) async {
        if await execute("effect.reset", params: ["layer": layerId, "effect": effectUid], refresh: true) {
            statusMessage = "تمت إعادة ضبط التأثير للقيم الافتراضية"
        }
    }

    func removeAllEffects(layerId: UInt64) async {
        if await execute("effect.removeAll", params: ["layers": [layerId]], refresh: true) {
            statusMessage = "تم مسح جميع التأثيرات عن الطبقة"
        }
    }

    func resetParameter(layerId: UInt64, path: String, defaultValue: JSONValue) async {
        if await execute("prop.set", params: ["layer": layerId, "path": path, "value": defaultValue.toFoundation()], refresh: true) {
            statusMessage = "تمت إعادة ضبط الخاصية"
        }
    }

    /// Applies a multi-effect `EffectPreset` to the selected layer, restoring all parameters & keyframes.
    func applyEffectPreset(_ preset: EffectPreset) async {
        guard let lid = selectedLayerId else {
            errorMessage = "اختر طبقة أولاً (أو أضف طبقة تعديل FX) لتطبيق البريسيت"
            return
        }

        for item in preset.items {
            guard await execute("effect.apply", params: ["layers": [lid], "effect": item.effectId], refresh: false) else {
                continue
            }
            await refreshSnapshot()

            guard let fxGroup = snapshot?.selectedLayerTree?.properties.findGroup(named: "effects"),
                  let newFx = fxGroup.children?.last
            else { continue }

            if !item.enabled {
                _ = await execute("effect.toggle", params: ["layer": lid, "effect": newFx.uid, "value": false], refresh: false)
            }

            let leaves = newFx.flattenedLeaves()
            for savedParam in item.parameters {
                let targetLeaf = leaves.first(where: { leaf in
                    leaf.matchId?.caseInsensitiveCompare(savedParam.matchPath) == .orderedSame
                        || leaf.path.lowercased().hasSuffix("/\(savedParam.matchPath.lowercased())")
                        || leaf.name.caseInsensitiveCompare(savedParam.matchPath) == .orderedSame
                })
                guard let leaf = targetLeaf else { continue }

                if savedParam.keyframes.isEmpty {
                    _ = await execute(
                        "prop.set",
                        params: ["layer": lid, "path": leaf.path, "value": savedParam.value.toFoundation()],
                        refresh: false
                    )
                } else {
                    for kf in savedParam.keyframes {
                        _ = await execute(
                            "prop.addKey",
                            params: [
                                "layer": lid,
                                "path": leaf.path,
                                "time": kf.time,
                                "timeBase": "comp",
                                "value": kf.value.toFoundation(),
                            ],
                            refresh: false
                        )
                    }
                    if let firstInterp = savedParam.keyframes.first?.interpolation {
                        let mode: String = {
                            switch firstInterp {
                            case .linear: return "linear"
                            case .hold: return "hold"
                            case .easeIn: return "in"
                            case .easeOut: return "out"
                            case .easeInOut, .customBezier: return "both"
                            }
                        }()
                        await applyInterpolation(layerId: lid, path: leaf.path, mode: mode)
                    }
                }
            }
        }

        await refreshSnapshotAndRender()
        statusMessage = "تم تطبيق بريسيت «\(preset.name)»"
    }

    /// Captures the selected layer's current effect stack (parameters + keyframes) into a reusable `EffectPreset`.
    func captureEffectPreset(name: String, category: EffectCategory, description: String) -> EffectPreset? {
        guard let tree = snapshot?.selectedLayerTree,
              let layer = activeComp?.layers.first(where: { $0.id == tree.id }),
              let fxGroup = tree.properties.findGroup(named: "effects"),
              let applied = fxGroup.children,
              !applied.isEmpty
        else { return nil }

        let stretchFactor = layer.stretch / 100.0
        var items: [EffectPresetItem] = []

        for fx in applied {
            guard let effectId = fx.effect else { continue }
            var savedParams: [EffectPresetParameter] = []

            for leaf in fx.flattenedLeaves() {
                let relPath = leaf.matchId ?? leaf.path.replacingOccurrences(of: "\(fx.path)/", with: "")
                guard let val = leaf.value, let presetVal = Self.presetValue(from: val) else { continue }
                let savedKeys: [EffectPresetKeyframe] = (leaf.keys ?? []).compactMap { k in
                    guard let kv = Self.presetValue(from: k.value) else { return nil }
                    let compT = max(0.0, layer.start + k.time * stretchFactor)
                    let interp: KeyframeInterpolation
                    if k.outInterp.lowercased().contains("hold") {
                        interp = .hold
                    } else if k.inInterp.lowercased().contains("bezier") || k.outInterp.lowercased().contains("bezier") {
                        interp = .easeInOut
                    } else {
                        interp = .linear
                    }
                    return EffectPresetKeyframe(time: compT, value: kv, interpolation: interp)
                }
                savedParams.append(EffectPresetParameter(matchPath: relPath, value: presetVal, keyframes: savedKeys))
            }

            items.append(EffectPresetItem(
                effectId: effectId,
                displayName: fx.name,
                enabled: fx.enabled ?? true,
                parameters: savedParams
            ))
        }

        guard !items.isEmpty else { return nil }
        return EffectPreset(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "بريسيت مخصص" : name,
            category: category,
            description: description.isEmpty ? "\(items.count) تأثير محفوظ مع الإعدادات والكي فريم" : description,
            thumbnailGradient: ["#2563eb", "#7c3aed"],
            isBuiltIn: false,
            items: items
        )
    }

    private static func presetValue(from json: JSONValue) -> PresetParamValue? {
        switch json {
        case .number(let n): return .number(n)
        case .bool(let b): return .bool(b)
        case .string(let s): return .string(s)
        case .array:
            if let arr = json.doubleArray { return .vector(arr) }
            return nil
        default: return nil
        }
    }

    func setProperty(layerId: UInt64, path: String, value: Any, merge: Bool = false) async {
        var params: [String: Any] = [
            "layer": layerId,
            "path": path,
            "value": value,
        ]
        if merge {
            params["merge"] = "ios-prop-\(layerId)-\(path)"
        }
        _ = await execute("prop.set", params: params, refresh: false)
        await renderCurrentFrame()
        await refreshSnapshot()
    }

    func togglePropertyAnimation(layerId: UInt64, path: String) async {
        if await execute("prop.toggleAnimation", params: ["layer": layerId, "path": path], refresh: true) {
            statusMessage = "تم تبديل تفعيل الكي فريم"
        }
    }

    func toggleKeyframe(layerId: UInt64, path: String) async {
        if await execute("prop.toggleKey", params: ["layer": layerId, "path": path], refresh: true) {
            statusMessage = "تم تحديث الكي فريم عند الوقت الحالي"
        }
    }

    /// Smart After Effects keyframe button: enables animation & drops keyframe 1 if not animated,
    /// or toggles a keyframe at the current time if already animated.
    func smartToggleKeyframe(layerId: UInt64, node: PropNode) async {
        if node.isAnimated {
            await toggleKeyframe(layerId: layerId, path: node.path)
        } else {
            if await execute("prop.toggleAnimation", params: ["layer": layerId, "path": node.path], refresh: true) {
                statusMessage = "تمت إضافة أول كي فريم لـ \(node.name)"
            }
        }
    }

    func jumpToKeyframe(layer: LayerInfo, prop: PropNode, forward: Bool) async {
        let keyCompTimes = (prop.keys ?? []).map { layer.start + $0.time * (layer.stretch / 100.0) }.sorted()
        guard !keyCompTimes.isEmpty else { return }
        let eps = 0.015
        if forward {
            if let next = keyCompTimes.first(where: { $0 > currentTime + eps }) {
                await seek(to: next)
            } else if let first = keyCompTimes.first {
                await seek(to: first)
            }
        } else {
            if let prev = keyCompTimes.last(where: { $0 < currentTime - eps }) {
                await seek(to: prev)
            } else if let last = keyCompTimes.last {
                await seek(to: last)
            }
        }
    }

    func applyInterpolation(layerId: UInt64, path: String, mode: String) async {
        _ = await execute("prop.select", params: ["layer": layerId, "path": path, "selectKeys": true], refresh: false)
        switch mode {
        case "both", "in", "out":
            if await execute("keys.easyEase", params: ["which": mode], refresh: true) {
                statusMessage = "تم تطبيق حركة ناعمة (Easy Ease)"
            }
        case "linear":
            if await execute("keys.interpolation", params: ["interpolation": "linear"], refresh: true) {
                statusMessage = "تم تحويل الكي فريم إلى خطي (Linear)"
            }
        case "hold":
            if await execute("keys.interpolation", params: ["interpolation": "hold"], refresh: true) {
                statusMessage = "تم تحويل الكي فريم إلى تثبيت (Hold)"
            }
        default:
            break
        }
    }

    func setExpression(layerId: UInt64, path: String, expression: String) async {
        if await execute(
            "prop.setExpression",
            params: ["layer": layerId, "path": path, "expression": expression, "enabled": !expression.isEmpty],
            refresh: true
        ) {
            statusMessage = expression.isEmpty ? "تم حذف التعبير البرمجي" : "تم تطبيق التعبير البرمجي"
        }
    }

    func applyEasyEase(which: String = "both") async {
        if let lid = selectedLayerId,
           let tree = snapshot?.selectedLayerTree,
           let animated = tree.properties.flattenedLeaves().first(where: \.isAnimated)
        {
            await applyInterpolation(layerId: lid, path: animated.path, mode: which)
        } else {
            _ = await execute("keys.easyEase", params: ["which": which], refresh: true)
        }
    }

    func undo() async {
        _ = await execute("edit.undo", params: [:], refresh: true)
    }

    func redo() async {
        _ = await execute("edit.redo", params: [:], refresh: true)
    }

    // MARK: - Files, Media Import & Project Persistence

    func projectsDirectory() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("Projects", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func thumbnailsDirectory() -> URL {
        let dir = projectsDirectory().appendingPathComponent(".thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func thumbnailURL(for projectURL: URL) -> URL {
        let base = projectURL.deletingPathExtension().lastPathComponent
        return thumbnailsDirectory().appendingPathComponent("\(base).png")
    }

    private func uniqueProjectURL(baseName: String) -> URL {
        let fm = FileManager.default
        let dir = projectsDirectory()
        var candidate = dir.appendingPathComponent("\(baseName).ecproj")
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName) \(suffix).ecproj")
            suffix += 1
        }
        return candidate
    }

    func refreshSavedProjects() {
        let fm = FileManager.default
        let dir = projectsDirectory()
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        if let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
            let items: [SavedProject] = urls.compactMap { url in
                let ext = url.pathExtension.lowercased()
                guard ext == "ecproj" || ext == "ecprojx" else { return nil }
                let vals = try? url.resourceValues(forKeys: Set(keys))
                let modified = vals?.contentModificationDate ?? Date.distantPast
                let size = Int64(vals?.fileSize ?? 0)
                let thumb = thumbnailURL(for: url)
                let hasThumb = fm.fileExists(atPath: thumb.path)
                return SavedProject(
                    url: url,
                    name: url.deletingPathExtension().lastPathComponent,
                    modifiedAt: modified,
                    fileSizeBytes: size,
                    thumbnailURL: hasThumb ? thumb : nil
                )
            }
            savedProjects = items.sorted { $0.modifiedAt > $1.modifiedAt }
        } else {
            savedProjects = []
        }
        recoverableSessions = recoveryManager.scanRecoverableSessions()
        exportRecovery.configure(exportsDirectory: exportsDirectory())
    }

    private func saveThumbnail(for projectURL: URL) {
        guard let cg = currentFrame else { return }
        let uiImage = UIImage(cgImage: cg)
        if let png = uiImage.pngData() {
            try? png.write(to: thumbnailURL(for: projectURL), options: .atomic)
        }
    }

    // MARK: - Phase B: Atomic Auto-Save, Checkpoints & Crash Recovery

    func scheduleDebouncedAutoSave(newRevision: UInt64) {
        guard isStudioOpen, currentProjectURL != nil, !isPlaying, !isExporting else { return }
        guard newRevision != lastSavedRevision else { return }
        saveStatus = .unsavedChanges
        if dirtySinceDate == nil {
            dirtySinceDate = Date()
        }

        // Enforce a 20-second max-dirty ceiling so continuous edits still flush checkpoints
        let dirtyElapsed = Date().timeIntervalSince(dirtySinceDate ?? Date())
        let delaySec: Double = dirtyElapsed >= 20.0 ? 0.25 : 2.5

        autoSaveDebounceTask?.cancel()
        autoSaveDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            await self.performAtomicSave(showToast: false, markClean: false)
        }
    }

    /// Immediately flushes an atomic checkpoint when the app moves to background or becomes inactive.
    func flushAutoSaveForBackground() async {
        guard isStudioOpen, currentProjectURL != nil else { return }
        autoSaveDebounceTask?.cancel()
        let rev = snapshot?.revision ?? 0
        if rev != lastSavedRevision || dirtySinceDate != nil {
            await performAtomicSave(showToast: false, markClean: false)
        }
    }

    @discardableResult
    func performAtomicSave(to explicitURL: URL? = nil, showToast: Bool = true, markClean: Bool = false) async -> Bool {
        guard !isPerformingAutoSave else { return false }
        let targetURL: URL
        if let explicitURL {
            targetURL = explicitURL
        } else if let current = currentProjectURL {
            targetURL = current
        } else {
            let fallback = activeComp?.name ?? "مشروعي"
            let sanitized = fallback.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            targetURL = uniqueProjectURL(baseName: sanitized)
        }

        isPerformingAutoSave = true
        saveStatus = .saving
        defer { isPerformingAutoSave = false }

        let stagingURL = recoveryManager.makeStagingURL(for: targetURL)
        let savedToStage = await execute("file.saveAs", params: ["path": stagingURL.path], refresh: false)
        guard savedToStage else {
            try? FileManager.default.removeItem(at: stagingURL)
            saveStatus = .failed(errorMessage ?? "فشل كتابة الملف المؤقت")
            return false
        }

        let rev = snapshot?.revision ?? 0
        do {
            _ = try recoveryManager.atomicCommitStagedFile(
                stagedURL: stagingURL,
                to: targetURL,
                revision: rev,
                markClean: markClean
            )
            currentProjectURL = targetURL
            lastSavedRevision = rev
            dirtySinceDate = nil
            let now = Date()
            lastAutoSavedAt = now
            saveStatus = .saved(now)
            saveThumbnail(for: targetURL)
            refreshSavedProjects()
            if showToast {
                statusMessage = "تم حفظ \(targetURL.deletingPathExtension().lastPathComponent) ✓"
            }
            return true
        } catch {
            saveStatus = .failed(error.localizedDescription)
            if showToast {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    func validCheckpointsForCurrentProject() -> [(url: URL, record: ProjectCheckpointRecord)] {
        guard let url = currentProjectURL else { return [] }
        return recoveryManager.validCheckpoints(for: url)
    }

    func restoreRecoverableSession(_ session: RecoverableProjectSession) async {
        stopPlayback()
        do {
            let restoredURL = try recoveryManager.restoreCheckpoint(session)
            if await execute("file.open", params: ["path": restoredURL.path], refresh: true) {
                currentProjectURL = restoredURL
                isStudioOpen = true
                lastSavedRevision = snapshot?.revision ?? 0
                dirtySinceDate = nil
                recoveryManager.markSessionActive(projectURL: restoredURL, revision: lastSavedRevision)
                saveStatus = .recovered(Date())
                if selectedLayerId == nil, let first = activeComp?.layers.first(where: { $0.switches.video && !$0.switches.lock }) ?? activeComp?.layers.first {
                    await selectLayer(id: first.id)
                }
                saveThumbnail(for: restoredURL)
                refreshSavedProjects()
                statusMessage = "تمت استعادة آخر نسخة سليمة من «\(session.projectName)» ✓"
            }
        } catch {
            errorMessage = "فشلت الاستعادة: \(error.localizedDescription)"
        }
    }

    func restoreCheckpointFromHistory(url checkpointURL: URL, record: ProjectCheckpointRecord) async {
        guard let target = currentProjectURL else { return }
        let session = RecoverableProjectSession(
            id: record.id,
            projectKey: recoveryManager.projectKey(for: target),
            projectName: target.deletingPathExtension().lastPathComponent,
            originalProjectURL: target,
            checkpointURL: checkpointURL,
            checkpoint: record,
            reason: .newerCheckpoint
        )
        await restoreRecoverableSession(session)
    }

    func dismissRecoverableSession(_ session: RecoverableProjectSession) {
        recoveryManager.dismissRecovery(for: session.projectKey)
        recoverableSessions = recoveryManager.scanRecoverableSessions()
    }

    func openSavedProject(_ project: SavedProject) async {
        stopPlayback()
        if await execute("file.open", params: ["path": project.url.path], refresh: true) {
            currentProjectURL = project.url
            isStudioOpen = true
            lastSavedRevision = snapshot?.revision ?? 0
            dirtySinceDate = nil
            saveStatus = .saved(project.modifiedAt)
            recoveryManager.markSessionActive(projectURL: project.url, revision: lastSavedRevision)
            if selectedLayerId == nil, let first = activeComp?.layers.first(where: { $0.switches.video && !$0.switches.lock }) ?? activeComp?.layers.first {
                await selectLayer(id: first.id)
            }
            saveThumbnail(for: project.url)
            refreshSavedProjects()
        } else {
            // If main project file failed to open (possibly damaged), offer immediate recovery if a valid checkpoint exists
            recoverableSessions = recoveryManager.scanRecoverableSessions()
            if let match = recoverableSessions.first(where: { $0.originalProjectURL.standardizedFileURL == project.url.standardizedFileURL }) {
                statusMessage = "ملف المشروع تالف — جاري استعادة آخر نسخة سليمة..."
                await restoreRecoverableSession(match)
            }
        }
    }

    func saveCurrentProject() async {
        autoSaveDebounceTask?.cancel()
        _ = await performAtomicSave(showToast: true, markClean: false)
    }

    func closeProjectToHome() async {
        stopPlayback()
        autoSaveDebounceTask?.cancel()
        if let url = currentProjectURL {
            _ = await performAtomicSave(to: url, showToast: false, markClean: true)
            recoveryManager.markCleanShutdown(projectURL: url, revision: snapshot?.revision ?? 0)
        }
        isStudioOpen = false
        saveStatus = .idle
        refreshSavedProjects()
    }

    func deleteSavedProject(_ project: SavedProject) async {
        let fm = FileManager.default
        try? fm.removeItem(at: project.url)
        try? fm.removeItem(at: thumbnailURL(for: project.url))
        recoveryManager.removeRecoveryData(for: project.url)
        if currentProjectURL == project.url {
            stopPlayback()
            autoSaveDebounceTask?.cancel()
            currentProjectURL = nil
            currentFrame = nil
            isStudioOpen = false
            _ = await execute("file.newProject", params: [:], refresh: false)
            await refreshSnapshot()
        }
        refreshSavedProjects()
        statusMessage = "تم حذف \(project.name)"
    }

    func deleteCurrentProject() async {
        if let url = currentProjectURL {
            let fm = FileManager.default
            try? fm.removeItem(at: url)
            try? fm.removeItem(at: thumbnailURL(for: url))
            recoveryManager.removeRecoveryData(for: url)
        }
        stopPlayback()
        autoSaveDebounceTask?.cancel()
        currentProjectURL = nil
        currentFrame = nil
        isStudioOpen = false
        _ = await execute("file.newProject", params: [:], refresh: false)
        await refreshSnapshot()
        refreshSavedProjects()
        statusMessage = "تم حذف المشروع"
    }

    func renameSavedProject(_ project: SavedProject, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sanitized = trimmed
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let dest = uniqueProjectURL(baseName: sanitized)
        let fm = FileManager.default
        do {
            try fm.moveItem(at: project.url, to: dest)
            let oldThumb = thumbnailURL(for: project.url)
            let newThumb = thumbnailURL(for: dest)
            if fm.fileExists(atPath: oldThumb.path) {
                try? fm.moveItem(at: oldThumb, to: newThumb)
            }
            if currentProjectURL == project.url {
                currentProjectURL = dest
            }
            refreshSavedProjects()
            statusMessage = "تمت إعادة التسمية إلى \(sanitized)"
        } catch {
            errorMessage = "فشلت إعادة التسمية: \(error.localizedDescription)"
        }
    }

    func duplicateSavedProject(_ project: SavedProject) {
        let dest = uniqueProjectURL(baseName: "\(project.name) نسخة")
        let fm = FileManager.default
        do {
            try fm.copyItem(at: project.url, to: dest)
            let oldThumb = thumbnailURL(for: project.url)
            let newThumb = thumbnailURL(for: dest)
            if fm.fileExists(atPath: oldThumb.path) {
                try? fm.copyItem(at: oldThumb, to: newThumb)
            }
            refreshSavedProjects()
            statusMessage = "تم تكرار \(project.name)"
        } catch {
            errorMessage = "فشل التكرار: \(error.localizedDescription)"
        }
    }

    func exportsDirectory() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func mediaDirectory() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func saveProject(named filename: String) async -> URL? {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "مشروعي" : trimmed
        let clean = base.hasSuffix(".ecproj") ? base : "\(base).ecproj"
        let url = projectsDirectory().appendingPathComponent(clean)
        if await performAtomicSave(to: url, showToast: true, markClean: false) {
            return url
        }
        return nil
    }

    func handleIncomingURL(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let ext = url.pathExtension.lowercased()
        let isProjectFile = ext == "ecproj" || ext == "ecprojx"
        let localCopy = copyIntoSandbox(url: url, folder: isProjectFile ? projectsDirectory() : mediaDirectory())
        guard let localCopy else {
            errorMessage = "تعذّر الوصول إلى الملف المختار"
            return
        }

        switch ext {
        case "ecproj", "ecprojx":
            if await execute("file.open", params: ["path": localCopy.path], refresh: true) {
                currentProjectURL = localCopy
                isStudioOpen = true
                lastSavedRevision = snapshot?.revision ?? 0
                recoveryManager.markSessionActive(projectURL: localCopy, revision: lastSavedRevision)
                saveThumbnail(for: localCopy)
                refreshSavedProjects()
                statusMessage = "تم فتح \(localCopy.lastPathComponent)"
            }
        case "lottie", "json":
            if await execute("file.importLottie", params: ["path": localCopy.path], refresh: true) {
                isStudioOpen = true
                statusMessage = "تم استيراد Lottie: \(localCopy.lastPathComponent)"
            }
        case "aep", "aepx":
            if await execute("file.importAep", params: ["path": localCopy.path], refresh: true) {
                isStudioOpen = true
                statusMessage = "تم استيراد مشروع After Effects"
            }
        default:
            if await execute("file.import", params: ["paths": [localCopy.path], "addToComp": true], refresh: true) {
                isStudioOpen = true
                statusMessage = "تم استيراد \(localCopy.lastPathComponent)"
            }
        }
    }

    func importMediaFile(_ localURL: URL) async {
        if await execute("file.import", params: ["paths": [localURL.path], "addToComp": true], refresh: true) {
            statusMessage = "تمت إضافة \(localURL.lastPathComponent)"
        }
    }

    private func copyIntoSandbox(url: URL, folder: URL) -> URL? {
        let dest = folder.appendingPathComponent(url.lastPathComponent)
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            let stamped = folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(url.lastPathComponent)")
            try? fm.copyItem(at: url, to: stamped)
            return stamped
        }
        try? fm.copyItem(at: url, to: dest)
        return fm.fileExists(atPath: dest.path) ? dest : nil
    }

    // MARK: - Pure-Rust Video / Image / Lottie Export & Phase C Segmented Export Hook

    /// Renders a single time-bounded segment (or full output) directly to `outputPath` via Rust `ec_export_comp`.
    func exportRawSegmentToPath(
        outputPath: String,
        formatRaw: String,
        resolutionDiv: UInt32,
        startSec: Double,
        endSec: Double
    ) async -> Bool {
        let raw: String? = await runOnEngineOptional { h -> String? in
            outputPath.withCString { pathPtr -> String? in
                formatRaw.withCString { fmtPtr -> String? in
                    guard let ptr = ec_export_comp(h, pathPtr, fmtPtr, resolutionDiv, startSec, endSec) else {
                        return nil
                    }
                    defer { ec_string_free(ptr) }
                    return String(cString: ptr)
                }
            }
        }
        guard let raw, let data = raw.data(using: .utf8),
              let env = try? JSONDecoder().decode(ECEnvelope<JSONValue>.self, from: data)
        else {
            errorMessage = "تعذّر التواصل مع المحرك أثناء التصدير"
            return false
        }
        if !env.ok {
            errorMessage = env.error ?? "فشل التصدير"
            return false
        }
        return true
    }

    func exportComposition(
        format: ExportFormatOption,
        resolutionDiv: UInt32,
        startSec: Double = -1.0,
        endSec: Double = -1.0
    ) async -> URL? {
        await exportRecovery.startExport(
            engine: self,
            format: format,
            resolutionDiv: resolutionDiv,
            startSec: startSec,
            endSec: endSec
        )
    }

    func saveExportToPhotos(url: URL, isVideo: Bool) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            errorMessage = "تم رفض صلاحية حفظ الصور في الآيفون"
            return false
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                if isVideo {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                }
            }
            statusMessage = "تم الحفظ في ألبوم صور الآيفون"
            return true
        } catch {
            errorMessage = "فشل الحفظ في الصور: \(error.localizedDescription)"
            return false
        }
    }
}
