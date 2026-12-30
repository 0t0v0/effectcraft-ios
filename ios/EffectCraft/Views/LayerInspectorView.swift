import SwiftUI
import UIKit

struct LayerInspectorView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    var onOpenEffects: () -> Void

    @State private var editingText: String = ""
    @State private var expressionTargetPath: String?
    @State private var expressionDraft: String = ""

    var body: some View {
        if let layer = engine.selectedLayer,
           let tree = engine.snapshot?.selectedLayerTree,
           tree.id == layer.id
        {
            ScrollView {
                VStack(spacing: 12) {
                    layerHeaderCard(layer)

                    if layer.type.lowercased() == "text" {
                        textEditorCard(layer, tree: tree)
                    }

                    transformCard(layer, tree: tree)
                    effectsStackCard(layer, tree: tree)
                }
                .padding(12)
            }
            .sheet(isPresented: Binding(
                get: { expressionTargetPath != nil },
                set: { if !$0 { expressionTargetPath = nil } }
            )) {
                expressionEditorSheet(layerId: layer.id)
            }
        } else {
            ContentUnavailableView(
                "No Layer Selected",
                systemImage: "slider.horizontal.3",
                description: Text("Select a layer in the Timeline to edit its Transform, Keyframes, Expressions, and Effects.")
            )
        }
    }

    // MARK: - Layer Summary, Blend Mode & Switches

    private func layerHeaderCard(_ layer: LayerInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: layer.systemIcon)
                    .foregroundStyle(layer.accentColor)
                Text(layer.name)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                Menu {
                    ForEach(StudioBlendMode.allCases) { mode in
                        Button(mode.rawValue) {
                            Task { await engine.setBlendMode(layerId: layer.id, mode: mode.rawValue) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(layer.blendMode)
                            .font(.caption.weight(.semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.1), in: Capsule())
                }
            }

            // Quick switch toggles
            HStack(spacing: 8) {
                switchChip("Eye", icon: "eye.fill", active: layer.switches.video) {
                    Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "video") }
                }
                switchChip("3D", icon: "cube.fill", active: layer.switches.threeD) {
                    Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "threeD") }
                }
                switchChip("Blur", icon: "circle.dotted.and.circle", active: layer.switches.motionBlur ?? false) {
                    Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "motionBlur") }
                }
                switchChip("FX", icon: "sparkles", active: layer.switches.fx) {
                    Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "fx") }
                }
                switchChip("Solo", icon: "smallcircle.filled.circle", active: layer.switches.solo) {
                    Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "solo") }
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private func switchChip(_ title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.caption)
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(active ? .white : .white.opacity(0.45))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(active ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(active ? Color.accentColor : Color.clear, lineWidth: 1)
            )
        }
    }

    // MARK: - Text Layer Quick Editor

    private func textEditorCard(_ layer: LayerInfo, tree: LayerTree) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Text Content", systemImage: "textformat")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.75))

            HStack(spacing: 8) {
                TextField("Edit text...", text: $editingText)
                    .textFieldStyle(.roundedBorder)
                    .onAppear {
                        editingText = layer.name
                    }
                    .onChange(of: layer.id) { _, _ in
                        editingText = layer.name
                    }

                Button("Update") {
                    Task { await engine.setTextContent(layerId: layer.id, text: editingText) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Transform Properties + Keyframes + Expressions

    private func transformCard(_ layer: LayerInfo, tree: LayerTree) -> some View {
        let compW = Double(engine.activeComp?.width ?? 1080)
        let compH = Double(engine.activeComp?.height ?? 1920)
        let posNode = tree.properties.find(path: "transform/position")
        let scaleNode = tree.properties.find(path: "transform/scale")
        let rotNode = tree.properties.find(path: "transform/rotation")
        let opacityNode = tree.properties.find(path: "transform/opacity")

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Transform", systemImage: "move.3d")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Button {
                    Task { await engine.applyEasyEase(which: "both") }
                } label: {
                    Text("Easy Ease")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.yellow.opacity(0.18), in: Capsule())
                        .foregroundStyle(.yellow)
                }
                Button {
                    Task { await engine.resetLayerTransform(layerId: layer.id) }
                } label: {
                    Text("Reset")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }

            if let posNode, let vals = posNode.value?.doubleArray, vals.count >= 2 {
                vector2Row(
                    title: "Position",
                    node: posNode,
                    layerId: layer.id,
                    x: vals[0],
                    y: vals[1],
                    xRange: -compW...compW * 2,
                    yRange: -compH...compH * 2,
                    unit: "px"
                )
            }

            if let scaleNode, let vals = scaleNode.value?.doubleArray, vals.count >= 2 {
                vector2Row(
                    title: "Scale",
                    node: scaleNode,
                    layerId: layer.id,
                    x: vals[0],
                    y: vals[1],
                    xRange: 0...400,
                    yRange: 0...400,
                    unit: "%"
                )
            }

            if let rotNode, let deg = rotNode.value?.doubleValue {
                scalarRow(
                    title: "Rotation",
                    node: rotNode,
                    layerId: layer.id,
                    value: deg,
                    range: -360...360,
                    unit: "°"
                )
            }

            if let opacityNode, let op = opacityNode.value?.doubleValue {
                scalarRow(
                    title: "Opacity",
                    node: opacityNode,
                    layerId: layer.id,
                    value: op,
                    range: 0...100,
                    unit: "%"
                )
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Active Effects Stack (Dynamic Parameter Controls)

    private func effectsStackCard(_ layer: LayerInfo, tree: LayerTree) -> some View {
        let effectsGroup = tree.properties.findGroup(named: "effects")
        let appliedEffects = effectsGroup?.children ?? []

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Effects (\(appliedEffects.count))", systemImage: "sparkles")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Button {
                    onOpenEffects()
                } label: {
                    Label("Add Effect", systemImage: "plus")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor, in: Capsule())
                }
            }

            if appliedEffects.isEmpty {
                Text("No effects applied yet. Tap Add Effect to browse all 308 GPU/CPU EffectCraft effects.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.vertical, 4)
            } else {
                ForEach(appliedEffects) { fxNode in
                    effectInstanceView(layerId: layer.id, fxNode: fxNode)
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private func effectInstanceView(layerId: UInt64, fxNode: PropNode) -> some View {
        let spec = fxNode.effect.flatMap { engine.effectsById[$0] }
        let paramsById = Dictionary(uniqueKeysWithValues: (spec?.params ?? []).map { ($0.id, $0) })

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    Task { await engine.toggleEffect(layerId: layerId, effectUid: fxNode.uid) }
                } label: {
                    Image(systemName: (fxNode.enabled ?? true) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle((fxNode.enabled ?? true) ? Color.accentColor : .white.opacity(0.4))
                }

                Text(fxNode.name)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)

                if spec?.gpu == true {
                    Text("GPU")
                        .font(.system(size: 8, weight: .black))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.green.opacity(0.16), in: Capsule())
                }

                Spacer()

                Button(role: .destructive) {
                    Task { await engine.removeEffect(layerId: layerId, effectUid: fxNode.uid) }
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.red.opacity(0.85))
                }
            }

            ForEach(fxNode.children ?? []) { paramNode in
                let paramSpec = paramNode.matchId.flatMap { paramsById[$0] }
                dynamicParamControl(layerId: layerId, node: paramNode, spec: paramSpec)
            }
        }
        .padding(10)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func dynamicParamControl(layerId: UInt64, node: PropNode, spec: EffectParamSpec?) -> some View {
        if let options = node.options ?? spec?.options, !options.isEmpty, let currentIdx = node.value?.intValue {
            HStack {
                Text(node.name)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                Picker(node.name, selection: Binding(
                    get: { currentIdx },
                    set: { idx in
                        Task { await engine.setProperty(layerId: layerId, path: node.path, value: idx) }
                    }
                )) {
                    ForEach(Array(options.enumerated()), id: \.offset) { idx, label in
                        Text(label).tag(idx)
                    }
                }
                .pickerStyle(.menu)
                .tint(Color.accentColor)
            }
        } else if let b = node.value?.boolValue {
            Toggle(isOn: Binding(
                get: { b },
                set: { newVal in
                    Task { await engine.setProperty(layerId: layerId, path: node.path, value: newVal) }
                }
            )) {
                Text(node.name)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .tint(Color.accentColor)
        } else if let num = node.value?.doubleValue {
            let lo = spec?.sliderMin ?? spec?.min ?? 0.0
            let hi = spec?.sliderMax ?? spec?.max ?? max(100.0, abs(num) * 2.0 + 10.0)
            let safeHi = hi > lo ? hi : lo + 100.0
            scalarRow(title: node.name, node: node, layerId: layerId, value: num, range: lo...safeHi, unit: "")
        } else if let arr = node.value?.doubleArray, arr.count == 2 {
            let compW = Double(engine.activeComp?.width ?? 1080)
            let compH = Double(engine.activeComp?.height ?? 1920)
            vector2Row(
                title: node.name,
                node: node,
                layerId: layerId,
                x: arr[0],
                y: arr[1],
                xRange: 0...compW,
                yRange: 0...compH,
                unit: ""
            )
        } else if let arr = node.value?.doubleArray, arr.count == 3 || arr.count == 4 {
            let r = min(max(arr[0], 0), 1)
            let g = min(max(arr[1], 0), 1)
            let b = min(max(arr[2], 0), 1)
            let a = arr.count == 4 ? min(max(arr[3], 0), 1) : 1.0
            ColorPicker(
                node.name,
                selection: Binding(
                    get: { Color(.sRGB, red: r, green: g, blue: b, opacity: a) },
                    set: { newColor in
                        let ui = UIColor(newColor)
                        var cr: CGFloat = 0
                        var cg: CGFloat = 0
                        var cb: CGFloat = 0
                        var ca: CGFloat = 1
                        ui.getRed(&cr, green: &cg, blue: &cb, alpha: &ca)
                        let payload: [Double] = arr.count == 4
                            ? [Double(cr), Double(cg), Double(cb), Double(ca)]
                            : [Double(cr), Double(cg), Double(cb)]
                        Task { await engine.setProperty(layerId: layerId, path: node.path, value: payload, merge: true) }
                    }
                ),
                supportsOpacity: arr.count == 4
            )
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.85))
        }
    }

    // MARK: - Reusable Property Controls

    private func scalarRow(
        title: String,
        node: PropNode,
        layerId: UInt64,
        value: Double,
        range: ClosedRange<Double>,
        unit: String
    ) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                keyframeButtons(layerId: layerId, node: node)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Text(String(format: "%.1f%@", value, unit))
                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                    .foregroundStyle(.white)
            }
            Slider(
                value: Binding(
                    get: { min(max(value, range.lowerBound), range.upperBound) },
                    set: { newVal in
                        Task { await engine.setProperty(layerId: layerId, path: node.path, value: newVal, merge: true) }
                    }
                ),
                in: range
            )
            .tint(Color.accentColor)
        }
    }

    private func vector2Row(
        title: String,
        node: PropNode,
        layerId: UInt64,
        x: Double,
        y: Double,
        xRange: ClosedRange<Double>,
        yRange: ClosedRange<Double>,
        unit: String
    ) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                keyframeButtons(layerId: layerId, node: node)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Text(String(format: "%.0f, %.0f %@", x, y, unit))
                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                    .foregroundStyle(.white)
            }
            HStack(spacing: 8) {
                Text("X").font(.caption2.bold()).foregroundStyle(.red.opacity(0.85))
                Slider(
                    value: Binding(
                        get: { min(max(x, xRange.lowerBound), xRange.upperBound) },
                        set: { newX in
                            Task { await engine.setProperty(layerId: layerId, path: node.path, value: [newX, y], merge: true) }
                        }
                    ),
                    in: xRange
                )
                .tint(.red.opacity(0.85))

                Text("Y").font(.caption2.bold()).foregroundStyle(.green.opacity(0.85))
                Slider(
                    value: Binding(
                        get: { min(max(y, yRange.lowerBound), yRange.upperBound) },
                        set: { newY in
                            Task { await engine.setProperty(layerId: layerId, path: node.path, value: [x, newY], merge: true) }
                        }
                    ),
                    in: yRange
                )
                .tint(.green.opacity(0.85))
            }
        }
    }

    private func keyframeButtons(layerId: UInt64, node: PropNode) -> some View {
        HStack(spacing: 5) {
            // Stopwatch (toggle animation)
            Button {
                Task { await engine.togglePropertyAnimation(layerId: layerId, path: node.path) }
            } label: {
                Image(systemName: node.isAnimated ? "stopwatch.fill" : "stopwatch")
                    .font(.system(size: 12))
                    .foregroundStyle(node.isAnimated ? .cyan : .white.opacity(0.45))
            }

            // Add/Remove keyframe diamond at CTI
            if node.isAnimated {
                Button {
                    Task { await engine.toggleKeyframe(layerId: layerId, path: node.path) }
                } label: {
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.yellow)
                }
            }

            // JS Expression button
            Button {
                expressionTargetPath = node.path
                expressionDraft = node.expression ?? ""
            } label: {
                Text("fx")
                    .font(.system(size: 9, weight: .bold, design: .serif))
                    .italic()
                    .foregroundStyle(node.expression != nil ? Color.accentColor : .white.opacity(0.4))
            }
        }
    }

    // MARK: - JavaScript Expressions Sheet

    private func expressionEditorSheet(layerId: UInt64) -> some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if let path = expressionTargetPath {
                    Text("Property: \(path)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                TextEditor(text: $expressionDraft)
                    .font(.system(.callout, design: .monospaced))
                    .frame(minHeight: 120)
                    .padding(8)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

                Text("Quick Motion Presets")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        expressionPresetButton("Wiggle", code: "wiggle(3, 35)")
                        expressionPresetButton("Loop PingPong", code: "loopOut(\"pingpong\")")
                        expressionPresetButton("Loop Cycle", code: "loopOut(\"cycle\")")
                        expressionPresetButton("Spin 90°/s", code: "time * 90")
                        expressionPresetButton("Pulse", code: "50 + Math.sin(time * 4) * 50")
                    }
                }

                Spacer()
            }
            .padding()
            .navigationTitle("JS Expression")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { expressionTargetPath = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        if let path = expressionTargetPath {
                            Task {
                                await engine.setExpression(layerId: layerId, path: path, expression: expressionDraft)
                                expressionTargetPath = nil
                            }
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func expressionPresetButton(_ label: String, code: String) -> some View {
        Button {
            expressionDraft = code
        } label: {
            Text(label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.22), in: Capsule())
                .foregroundStyle(.white)
        }
    }
}
