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
    @Published private(set) var isExporting: Bool = false
    @Published private(set) var exportProgress: Double = 0.0
    @Published private(set) var lastExportURL: URL?
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    // MARK: - Private Engine Handle & Serial Queue

    private var handle: OpaquePointer?
    private let engineQueue = DispatchQueue(label: "ai.storyteller.effectcraft.engine", qos: .userInitiated)
    private var memoryWarningObserver: NSObjectProtocol?
    private var playbackTask: Task<Void, Never>?
    private var pendingRenderWork: Task<Void, Never>?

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
                self.snapshot = snap
                self.currentTime = snap.summary.time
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
            statusMessage = "Demo project loaded"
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
        let baseName = trimmed.isEmpty ? "Untitled Project" : trimmed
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
            _ = await execute("file.saveAs", params: ["path": projectURL.path], refresh: false)
            currentProjectURL = projectURL
            isStudioOpen = true
            saveThumbnail(for: projectURL)
            refreshSavedProjects()
            statusMessage = "Created \(baseName)"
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
            statusMessage = "Added text layer"
        }
    }

    func addSolidLayer(name: String, colorHex: String) async {
        if await execute("layer.newSolid", params: ["name": name, "color": colorHex], refresh: true) {
            statusMessage = "Added solid layer"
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
            statusMessage = "Added \(kind) shape"
        }
    }

    func addNullLayer() async {
        _ = await execute("layer.newNull", params: [:], refresh: true)
    }

    func addAdjustmentLayer() async {
        _ = await execute("layer.newAdjustment", params: [:], refresh: true)
    }

    func addCameraLayer() async {
        _ = await execute("layer.newCamera", params: [:], refresh: true)
    }

    func addLightLayer() async {
        _ = await execute("layer.newLight", params: [:], refresh: true)
    }

    func selectLayer(id: UInt64) async {
        _ = await execute("layer.select", params: ["layers": [id]], refresh: false)
        await refreshSnapshot()
    }

    func deleteSelectedLayers() async {
        _ = await execute("edit.delete", params: [:], refresh: true)
    }

    func duplicateSelectedLayers() async {
        _ = await execute("edit.duplicate", params: [:], refresh: true)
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
        _ = await execute("layer.setText", params: ["layer": layerId, "text": text], refresh: true)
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
        _ = await execute("layer.transform", params: ["layer": layerId, "op": "reset"], refresh: true)
    }

    func applyEffect(_ idOrName: String) async {
        guard selectedLayerId != nil else {
            errorMessage = "Select a layer before applying an effect"
            return
        }
        if await execute("effect.apply", params: ["effect": idOrName], refresh: true) {
            statusMessage = "Applied \(idOrName)"
        }
    }

    func removeEffect(layerId: UInt64, effectUid: UInt64) async {
        _ = await execute("effect.remove", params: ["layer": layerId, "effect": effectUid], refresh: true)
    }

    func toggleEffect(layerId: UInt64, effectUid: UInt64) async {
        _ = await execute("effect.toggle", params: ["layer": layerId, "effect": effectUid], refresh: true)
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
        _ = await execute("prop.toggleAnimation", params: ["layer": layerId, "path": path], refresh: true)
    }

    func toggleKeyframe(layerId: UInt64, path: String) async {
        _ = await execute("prop.toggleKey", params: ["layer": layerId, "path": path], refresh: true)
    }

    func setExpression(layerId: UInt64, path: String, expression: String) async {
        _ = await execute(
            "prop.setExpression",
            params: ["layer": layerId, "path": path, "expression": expression, "enabled": !expression.isEmpty],
            refresh: true
        )
    }

    func applyEasyEase(which: String = "both") async {
        _ = await execute("keys.easyEase", params: ["which": which], refresh: true)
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
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            savedProjects = []
            return
        }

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
    }

    private func saveThumbnail(for projectURL: URL) {
        guard let cg = currentFrame else { return }
        let uiImage = UIImage(cgImage: cg)
        if let png = uiImage.pngData() {
            try? png.write(to: thumbnailURL(for: projectURL), options: .atomic)
        }
    }

    func openSavedProject(_ project: SavedProject) async {
        stopPlayback()
        if await execute("file.open", params: ["path": project.url.path], refresh: true) {
            currentProjectURL = project.url
            isStudioOpen = true
            if selectedLayerId == nil, let first = activeComp?.layers.first(where: { $0.switches.video && !$0.switches.lock }) ?? activeComp?.layers.first {
                await selectLayer(id: first.id)
            }
            saveThumbnail(for: project.url)
            refreshSavedProjects()
        }
    }

    func saveCurrentProject() async {
        if let url = currentProjectURL {
            if await execute("file.saveAs", params: ["path": url.path], refresh: false) {
                saveThumbnail(for: url)
                refreshSavedProjects()
                statusMessage = "Saved \(url.deletingPathExtension().lastPathComponent)"
            }
        } else {
            let fallback = activeComp?.name ?? "My Project"
            _ = await saveProject(named: fallback)
        }
    }

    func closeProjectToHome() async {
        stopPlayback()
        if let url = currentProjectURL {
            _ = await execute("file.saveAs", params: ["path": url.path], refresh: false)
            saveThumbnail(for: url)
        }
        isStudioOpen = false
        refreshSavedProjects()
    }

    func deleteSavedProject(_ project: SavedProject) async {
        let fm = FileManager.default
        try? fm.removeItem(at: project.url)
        try? fm.removeItem(at: thumbnailURL(for: project.url))
        if currentProjectURL == project.url {
            stopPlayback()
            currentProjectURL = nil
            currentFrame = nil
            isStudioOpen = false
            _ = await execute("file.newProject", params: [:], refresh: false)
            await refreshSnapshot()
        }
        refreshSavedProjects()
        statusMessage = "Deleted \(project.name)"
    }

    func deleteCurrentProject() async {
        if let url = currentProjectURL {
            let fm = FileManager.default
            try? fm.removeItem(at: url)
            try? fm.removeItem(at: thumbnailURL(for: url))
        }
        stopPlayback()
        currentProjectURL = nil
        currentFrame = nil
        isStudioOpen = false
        _ = await execute("file.newProject", params: [:], refresh: false)
        await refreshSnapshot()
        refreshSavedProjects()
        statusMessage = "Project deleted"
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
            statusMessage = "Renamed to \(sanitized)"
        } catch {
            errorMessage = "Rename failed: \(error.localizedDescription)"
        }
    }

    func duplicateSavedProject(_ project: SavedProject) {
        let dest = uniqueProjectURL(baseName: "\(project.name) Copy")
        let fm = FileManager.default
        do {
            try fm.copyItem(at: project.url, to: dest)
            let oldThumb = thumbnailURL(for: project.url)
            let newThumb = thumbnailURL(for: dest)
            if fm.fileExists(atPath: oldThumb.path) {
                try? fm.copyItem(at: oldThumb, to: newThumb)
            }
            refreshSavedProjects()
            statusMessage = "Duplicated \(project.name)"
        } catch {
            errorMessage = "Duplicate failed: \(error.localizedDescription)"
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
        let base = trimmed.isEmpty ? "MyProject" : trimmed
        let clean = base.hasSuffix(".ecproj") ? base : "\(base).ecproj"
        let url = projectsDirectory().appendingPathComponent(clean)
        if await execute("file.saveAs", params: ["path": url.path], refresh: true) {
            currentProjectURL = url
            saveThumbnail(for: url)
            refreshSavedProjects()
            statusMessage = "Saved \(clean)"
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
            errorMessage = "Could not access selected file"
            return
        }

        switch ext {
        case "ecproj", "ecprojx":
            if await execute("file.open", params: ["path": localCopy.path], refresh: true) {
                currentProjectURL = localCopy
                isStudioOpen = true
                saveThumbnail(for: localCopy)
                refreshSavedProjects()
                statusMessage = "Opened \(localCopy.lastPathComponent)"
            }
        case "lottie", "json":
            if await execute("file.importLottie", params: ["path": localCopy.path], refresh: true) {
                isStudioOpen = true
                statusMessage = "Imported Lottie \(localCopy.lastPathComponent)"
            }
        case "aep", "aepx":
            if await execute("file.importAep", params: ["path": localCopy.path], refresh: true) {
                isStudioOpen = true
                statusMessage = "Imported After Effects project"
            }
        default:
            if await execute("file.import", params: ["paths": [localCopy.path], "addToComp": true], refresh: true) {
                isStudioOpen = true
                statusMessage = "Imported \(localCopy.lastPathComponent)"
            }
        }
    }

    func importMediaFile(_ localURL: URL) async {
        if await execute("file.import", params: ["paths": [localURL.path], "addToComp": true], refresh: true) {
            statusMessage = "Added \(localURL.lastPathComponent)"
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

    // MARK: - Pure-Rust Video / Image / Lottie Export

    func exportComposition(
        format: ExportFormatOption,
        resolutionDiv: UInt32,
        startSec: Double = -1.0,
        endSec: Double = -1.0
    ) async -> URL? {
        stopPlayback()
        isExporting = true
        exportProgress = 0.1
        lastExportURL = nil
        defer {
            isExporting = false
        }

        let compName = (activeComp?.name ?? "EffectCraft")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "_")
        let stamp = Int(Date().timeIntervalSince1970)
        let fileName = "\(compName)_\(stamp).\(format.fileExtension)"
        let outURL = exportsDirectory().appendingPathComponent(fileName)

        let raw: String? = await runOnEngineOptional { h -> String? in
            outURL.path.withCString { pathPtr -> String? in
                format.rawValue.withCString { fmtPtr -> String? in
                    guard let ptr = ec_export_comp(h, pathPtr, fmtPtr, resolutionDiv, startSec, endSec) else {
                        return nil
                    }
                    defer { ec_string_free(ptr) }
                    return String(cString: ptr)
                }
            }
        }

        exportProgress = 1.0
        guard let raw, let data = raw.data(using: .utf8),
              let env = try? JSONDecoder().decode(ECEnvelope<JSONValue>.self, from: data)
        else {
            errorMessage = "Export failed to communicate with engine"
            return nil
        }

        if !env.ok {
            errorMessage = env.error ?? "Export failed"
            return nil
        }

        lastExportURL = outURL
        statusMessage = "Exported \(fileName)"
        return outURL
    }

    func saveExportToPhotos(url: URL, isVideo: Bool) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            errorMessage = "Photos permission denied"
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
            statusMessage = "Saved to Photos"
            return true
        } catch {
            errorMessage = "Failed to save to Photos: \(error.localizedDescription)"
            return false
        }
    }
}
