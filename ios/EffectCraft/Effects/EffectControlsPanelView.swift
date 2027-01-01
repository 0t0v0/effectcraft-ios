import SwiftUI
import UIKit

/// Professional Adobe After Effects–style Effect Controls Panel.
/// Exposes every real parameter of every applied Rust + Metal effect with:
/// - Expandable/collapsible effect cards & nested parameter group sections
/// - Bypass (fx) toggle, Reorder Up/Down, Duplicate, Copy, Paste, Reset Effect, Remove
/// - Sliders, scrubbable & tap-to-type numeric inputs (`AEDragNumber`), Color Pickers,
///   Dropdowns, Toggles, and Individual Parameter Reset (`↺`)
/// - Direct Keyframe integration (`⏱`, `◆`, `F9`, and one-tap jump into the Keyframe Timeline & Bezier Graph!)
/// - One-tap Save Layer Effect Stack as a Custom Preset
struct EffectControlsPanelView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @ObservedObject var presetStore: EffectPresetStore
    var onOpenEffectsBrowser: () -> Void
    var onOpenInKeyframeEditor: ((EffectParameterTrack?) -> Void)?

    @State private var collapsedEffectUids: Set<UInt64> = []
    @State private var collapsedGroupUids: Set<UInt64> = []
    @State private var showSavePresetSheet: Bool = false
    @State private var presetNameDraft: String = ""
    @State private var presetDescDraft: String = ""
    @State private var presetCategoryDraft: EffectCategory = .colorGrading

    var body: some View {
        if let layer = engine.selectedLayer,
           let tree = engine.snapshot?.selectedLayerTree,
           tree.id == layer.id
        {
            let fxGroup = tree.properties.findGroup(named: "effects")
            let appliedEffects = fxGroup?.children ?? []

            VStack(spacing: 0) {
                effectControlsHeader(layer: layer, count: appliedEffects.count)
                Divider().overlay(AETheme.border)

                if appliedEffects.isEmpty {
                    emptyEffectsPrompt
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(Array(appliedEffects.enumerated()), id: \.element.uid) { idx, fxNode in
                                effectAccordionCard(
                                    layer: layer,
                                    fxNode: fxNode,
                                    index: idx,
                                    totalCount: appliedEffects.count
                                )
                            }
                        }
                        .padding(6)
                    }
                }
            }
            .background(AETheme.panel)
            .sheet(isPresented: $showSavePresetSheet) {
                savePresetSheet
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.title3)
                    .foregroundStyle(AETheme.textSecondary)
                Text("لوحة التحكم بالتأثيرات")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(AETheme.textPrimary)
                Text("اختر طبقة من التايملاين لإضافة وتعديل وترتيب وتحريك التأثيرات عليها.")
                    .font(.system(size: 9.5))
                    .foregroundStyle(AETheme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AETheme.panel)
        }
    }

    // MARK: - Top Effect Controls Action Strip

    private func effectControlsHeader(layer: LayerInfo, count: Int) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: layer.systemIcon)
                    .font(.system(size: 9.5))
                    .foregroundStyle(layer.accentColor)
                Text(layer.name)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("(\(count) FX)")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(AETheme.blue)
                Spacer()

                // Master layer FX bypass switch
                Button {
                    Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "fx") }
                } label: {
                    Text("fx")
                        .font(.system(size: 9.5, weight: .black, design: .serif))
                        .italic()
                        .foregroundStyle(layer.switches.fx ? .white : AETheme.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(layer.switches.fx ? AETheme.blue : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                }
            }

            HStack(spacing: 4) {
                miniActionPill("+ تأثير", icon: "sparkles", tint: AETheme.blue) {
                    onOpenEffectsBrowser()
                }

                if engine.hasCopiedEffects {
                    miniActionPill("لصق", icon: "doc.on.clipboard", tint: .cyan) {
                        Task { await engine.pasteEffects(layerId: layer.id) }
                    }
                }

                if count > 0 {
                    miniActionPill("حفظ Preset", icon: "tray.and.arrow.down", tint: .purple) {
                        presetNameDraft = "\(layer.name) Look"
                        presetDescDraft = ""
                        showSavePresetSheet = true
                    }

                    Spacer(minLength: 2)

                    Button(role: .destructive) {
                        Task { await engine.removeAllEffects(layerId: layer.id) }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.red.opacity(0.9))
                            .frame(width: 22, height: 20)
                            .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                    }
                } else {
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(AETheme.panelDark)
    }

    // MARK: - Expandable Effect Card (Reorder, Duplicate, Copy, Reset, Bypass, Remove)

    private func effectAccordionCard(
        layer: LayerInfo,
        fxNode: PropNode,
        index: Int,
        totalCount: Int
    ) -> some View {
        let isEnabled = fxNode.enabled ?? true
        let isCollapsed = collapsedEffectUids.contains(fxNode.uid)
        let spec = fxNode.effect.flatMap { engine.effectsById[$0] }
        let paramsById = Dictionary(uniqueKeysWithValues: (spec?.params ?? []).map { ($0.id, $0) })

        return VStack(spacing: 0) {
            // Effect Header Bar
            HStack(spacing: 4) {
                // Expand / Collapse disclosure
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        if isCollapsed {
                            collapsedEffectUids.remove(fxNode.uid)
                        } else {
                            collapsedEffectUids.insert(fxNode.uid)
                        }
                    }
                } label: {
                    Image(systemName: isCollapsed ? "chevron.left" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(AETheme.textSecondary)
                        .frame(width: 14, height: 20)
                }

                // Individual FX Bypass Toggle
                Button {
                    Task { await engine.toggleEffect(layerId: layer.id, effectUid: fxNode.uid) }
                } label: {
                    Text("fx")
                        .font(.system(size: 9, weight: .black, design: .serif))
                        .italic()
                        .foregroundStyle(isEnabled ? .white : .white.opacity(0.3))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(isEnabled ? AETheme.blue : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 3))
                }

                Text(fxNode.name)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(isEnabled ? .white : AETheme.textSecondary)
                    .lineLimit(1)

                if spec?.gpu == true {
                    Text("GPU")
                        .font(.system(size: 7.5, weight: .black, design: .monospaced))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                }

                Spacer(minLength: 2)

                // Reorder Up / Down
                if totalCount > 1 {
                    Button {
                        Task { await engine.reorderEffect(layerId: layer.id, effectUid: fxNode.uid, toOneBasedIndex: max(1, index)) }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(index > 0 ? AETheme.textPrimary : .white.opacity(0.2))
                            .frame(width: 18, height: 18)
                    }
                    .disabled(index == 0)

                    Button {
                        Task { await engine.reorderEffect(layerId: layer.id, effectUid: fxNode.uid, toOneBasedIndex: min(totalCount, index + 2)) }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(index + 1 < totalCount ? AETheme.textPrimary : .white.opacity(0.2))
                            .frame(width: 18, height: 18)
                    }
                    .disabled(index + 1 >= totalCount)
                }

                // Effect Operations Menu (Reset, Duplicate, Copy, Delete)
                Menu {
                    Button {
                        Task { await engine.resetEffect(layerId: layer.id, effectUid: fxNode.uid) }
                    } label: { Label("إعادة ضبط التأثير (Reset)", systemImage: "arrow.counterclockwise") }

                    Button {
                        Task { await engine.duplicateEffect(layerId: layer.id, effectUid: fxNode.uid) }
                    } label: { Label("تكرار التأثير (Duplicate)", systemImage: "plus.square.on.square") }

                    Button {
                        Task { await engine.copyEffect(layerId: layer.id, effectUid: fxNode.uid) }
                    } label: { Label("نسخ إعدادات التأثير (Copy)", systemImage: "doc.on.doc") }

                    if engine.hasCopiedEffects {
                        Button {
                            Task { await engine.pasteEffects(layerId: layer.id) }
                        } label: { Label("لصق تأثير هنا (Paste)", systemImage: "doc.on.clipboard") }
                    }

                    Divider()

                    Button(role: .destructive) {
                        Task { await engine.removeEffect(layerId: layer.id, effectUid: fxNode.uid) }
                    } label: { Label("حذف التأثير", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(AETheme.textPrimary)
                        .frame(width: 20, height: 20)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(AETheme.header)

            if !isCollapsed {
                Divider().overlay(AETheme.hairline)
                VStack(spacing: 6) {
                    ForEach(fxNode.children ?? []) { child in
                        if child.isGroup {
                            parameterGroupSection(
                                layer: layer,
                                fxNode: fxNode,
                                groupNode: child,
                                paramsById: paramsById
                            )
                        } else {
                            let paramSpec = child.matchId.flatMap { paramsById[$0] }
                            parameterRow(layer: layer, fxNode: fxNode, node: child, spec: paramSpec)
                        }
                    }
                }
                .padding(6)
                .background(AETheme.panelDark.opacity(0.75))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isEnabled ? AETheme.blue.opacity(0.35) : AETheme.hairline, lineWidth: 0.8)
        )
    }

    // MARK: - Expandable Nested Parameter Group Section (e.g. Color Grading sub-groups)

    private func parameterGroupSection(
        layer: LayerInfo,
        fxNode: PropNode,
        groupNode: PropNode,
        paramsById: [String: EffectParamSpec]
    ) -> some View {
        let isCollapsed = collapsedGroupUids.contains(groupNode.uid)
        let children = groupNode.children ?? []

        return VStack(spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.12)) {
                    if isCollapsed {
                        collapsedGroupUids.remove(groupNode.uid)
                    } else {
                        collapsedGroupUids.insert(groupNode.uid)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isCollapsed ? "chevron.left" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(AETheme.blue)
                    Text(groupNode.name)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(AETheme.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Text("\(children.count)")
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundStyle(AETheme.textSecondary)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 4))
            }

            if !isCollapsed {
                VStack(spacing: 5) {
                    ForEach(children) { leaf in
                        let paramSpec = leaf.matchId.flatMap { paramsById[$0] }
                        parameterRow(layer: layer, fxNode: fxNode, node: leaf, spec: paramSpec)
                    }
                }
                .padding(.leading, 6)
            }
        }
    }

    // MARK: - Real Parameter Controls (Sliders, Numeric, Color, Dropdown, Toggle, Reset, Keyframe)

    @ViewBuilder
    private func parameterRow(
        layer: LayerInfo,
        fxNode: PropNode,
        node: PropNode,
        spec: EffectParamSpec?
    ) -> some View {
        if let options = node.options ?? spec?.options, !options.isEmpty, let currentIdx = node.value?.intValue {
            // Dropdown control
            HStack(spacing: 4) {
                keyframeMiniToggle(layer: layer, fxNode: fxNode, node: node, spec: spec, allowGraph: false)
                Text(node.name)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(AETheme.textPrimary.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Picker(node.name, selection: Binding(
                    get: { currentIdx },
                    set: { idx in
                        Task { await engine.setProperty(layerId: layer.id, path: node.path, value: idx) }
                    }
                )) {
                    ForEach(options) { opt in
                        Text(opt.label).tag(opt.value)
                    }
                }
                .pickerStyle(.menu)
                .tint(AETheme.blue)

                paramResetButton(layer: layer, node: node, spec: spec)
            }
        } else if let boolVal = node.value?.boolValue {
            // Toggle switch
            HStack(spacing: 4) {
                keyframeMiniToggle(layer: layer, fxNode: fxNode, node: node, spec: spec, allowGraph: false)
                Toggle(isOn: Binding(
                    get: { boolVal },
                    set: { newVal in
                        Task { await engine.setProperty(layerId: layer.id, path: node.path, value: newVal) }
                    }
                )) {
                    Text(node.name)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(AETheme.textPrimary.opacity(0.9))
                        .lineLimit(1)
                }
                .tint(AETheme.blue)
                paramResetButton(layer: layer, node: node, spec: spec)
            }
        } else if let num = node.value?.doubleValue {
            // Scalar Slider + Blue Scrubbable/Tap-to-Type Numeric Control + Keyframe + Bezier Graph Jump + Reset
            let lo = spec?.sliderMin ?? spec?.min ?? min(0.0, num - 100.0)
            let hi = spec?.sliderMax ?? spec?.max ?? max(100.0, abs(num) * 2.0 + 10.0)
            let safeHi = hi > lo ? hi : lo + 100.0
            let step = max(0.05, (safeHi - lo) / 200.0)
            let decimals = spec?.decimals ?? 1

            VStack(spacing: 3) {
                HStack(spacing: 4) {
                    keyframeMiniToggle(layer: layer, fxNode: fxNode, node: node, spec: spec, allowGraph: true)

                    Text(node.name)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(AETheme.textPrimary.opacity(0.92))
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    AEDragNumber(
                        value: num,
                        range: lo...safeHi,
                        step: step,
                        suffix: "",
                        decimals: decimals
                    ) { newVal in
                        Task { await engine.setProperty(layerId: layer.id, path: node.path, value: newVal, merge: true) }
                    }
                    .environment(\.layoutDirection, .leftToRight)

                    paramResetButton(layer: layer, node: node, spec: spec)
                }

                Slider(
                    value: Binding(
                        get: { min(max(num, lo), safeHi) },
                        set: { newVal in
                            Task { await engine.setProperty(layerId: layer.id, path: node.path, value: newVal, merge: true) }
                        }
                    ),
                    in: lo...safeHi
                )
                .environment(\.layoutDirection, .leftToRight)
                .tint(node.isAnimated ? AETheme.keyYellow : AETheme.blue)
                .controlSize(.mini)
            }
        } else if let arr = node.value?.doubleArray, arr.count == 2 {
            // 2D Point Control (X / Y scrubbers)
            let compW = Double(engine.activeComp?.width ?? 1080)
            let compH = Double(engine.activeComp?.height ?? 1920)
            HStack(spacing: 4) {
                keyframeMiniToggle(layer: layer, fxNode: fxNode, node: node, spec: spec, allowGraph: false)
                Text(node.name)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(AETheme.textPrimary.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 2)
                HStack(spacing: 3) {
                    AEDragNumber(value: arr[0], range: -compW...compW * 2, step: 2, suffix: "", decimals: 0) { nx in
                        Task { await engine.setProperty(layerId: layer.id, path: node.path, value: [nx, arr[1]], merge: true) }
                    }
                    Text(",").font(.system(size: 9)).foregroundStyle(AETheme.textSecondary)
                    AEDragNumber(value: arr[1], range: -compH...compH * 2, step: 2, suffix: "", decimals: 0) { ny in
                        Task { await engine.setProperty(layerId: layer.id, path: node.path, value: [arr[0], ny], merge: true) }
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
                paramResetButton(layer: layer, node: node, spec: spec)
            }
        } else if let arr = node.value?.doubleArray, arr.count == 3 || arr.count == 4 {
            // Color Picker
            let r = min(max(arr[0], 0), 1)
            let g = min(max(arr[1], 0), 1)
            let b = min(max(arr[2], 0), 1)
            let a = arr.count == 4 ? min(max(arr[3], 0), 1) : 1.0
            HStack(spacing: 4) {
                keyframeMiniToggle(layer: layer, fxNode: fxNode, node: node, spec: spec, allowGraph: false)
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
                            Task { await engine.setProperty(layerId: layer.id, path: node.path, value: payload, merge: true) }
                        }
                    ),
                    supportsOpacity: arr.count == 4
                )
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(AETheme.textPrimary.opacity(0.9))
                paramResetButton(layer: layer, node: node, spec: spec)
            }
        }
    }

    // MARK: - Keyframe Toggle + Graph Editor Jump + Parameter Reset

    private func keyframeMiniToggle(
        layer: LayerInfo,
        fxNode: PropNode,
        node: PropNode,
        spec: EffectParamSpec?,
        allowGraph: Bool
    ) -> some View {
        HStack(spacing: 2) {
            Button {
                Task { await engine.smartToggleKeyframe(layerId: layer.id, node: node) }
            } label: {
                Image(systemName: node.isAnimated ? "stopwatch.fill" : "stopwatch")
                    .font(.system(size: 10))
                    .foregroundStyle(node.isAnimated ? AETheme.keyYellow : AETheme.textSecondary)
                    .frame(width: 16, height: 18)
            }

            if allowGraph, let currentNum = node.value?.doubleValue, let onOpenInKeyframeEditor {
                Button {
                    let lo = spec?.sliderMin ?? spec?.min ?? min(0.0, currentNum - 100.0)
                    let hi = spec?.sliderMax ?? spec?.max ?? max(100.0, abs(currentNum) * 2.0 + 10.0)
                    let safeHi = hi > lo ? hi : lo + 100.0
                    let track = EffectParameterTrack(
                        effectUid: fxNode.uid,
                        effectName: fxNode.name,
                        paramName: node.name,
                        paramPath: node.path,
                        minValue: lo,
                        maxValue: safeHi,
                        dragStep: max(0.05, (safeHi - lo) / 200.0),
                        unitSuffix: "",
                        baseValue: currentNum,
                        keyframes: []
                    )
                    onOpenInKeyframeEditor(track)
                } label: {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 9))
                        .foregroundStyle(Color(red: 0.18, green: 0.92, blue: 0.78))
                        .frame(width: 15, height: 18)
                }
            }
        }
    }

    @ViewBuilder
    private func paramResetButton(layer: LayerInfo, node: PropNode, spec: EffectParamSpec?) -> some View {
        if let defVal = spec?.defaultValue {
            Button {
                Task { await engine.resetParameter(layerId: layer.id, path: node.path, defaultValue: defVal) }
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 8.5))
                    .foregroundStyle(AETheme.textSecondary)
                    .frame(width: 16, height: 16)
            }
        }
    }

    private func miniActionPill(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 8.5, weight: .bold))
                Text(title).font(.system(size: 9, weight: .bold)).lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(tint.opacity(0.26), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(tint.opacity(0.5), lineWidth: 0.7))
        }
    }

    private var emptyEffectsPrompt: some View {
        VStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.title3)
                .foregroundStyle(AETheme.blue)
            Text("لا توجد تأثيرات مطبّقة")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
            Text("اختر أي تأثير من مكتبة 308 تأثير أو طبّق بريسيت جاهز من اللوحة اليسرى.")
                .font(.system(size: 9.5))
                .foregroundStyle(AETheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10)
            Button {
                onOpenEffectsBrowser()
            } label: {
                Label("فتح مكتبة التأثيرات", systemImage: "plus")
                    .font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Save Custom Preset Sheet

    private var savePresetSheet: some View {
        NavigationStack {
            Form {
                Section("معلومات البريسيت") {
                    TextField("اسم البريسيت (مثلاً: تلوين ريلز سينمائي)", text: $presetNameDraft)
                    TextField("وصف قصير (اختياري)", text: $presetDescDraft)
                    Picker("التصنيف", selection: $presetCategoryDraft) {
                        ForEach(EffectCategory.allCases) { cat in
                            Text(cat.arabicName).tag(cat)
                        }
                    }
                }
                Section {
                    Text("سيتم حفظ جميع التأثيرات المطبّقة على الطبقة الحالية مع إعداداتها وكامل الكي فريمات كملف بريسيت قابل للاستخدام والمشاركة.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("حفظ كـ Preset مخصص")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { showSavePresetSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("حفظ") {
                        if let preset = engine.captureEffectPreset(
                            name: presetNameDraft,
                            category: presetCategoryDraft,
                            description: presetDescDraft
                        ) {
                            _ = presetStore.saveCustomPreset(preset)
                            engine.statusMessage = "تم حفظ البريسيت «\(preset.name)»"
                        }
                        showSavePresetSheet = false
                    }
                    .fontWeight(.bold)
                }
            }
        }
    }
}
