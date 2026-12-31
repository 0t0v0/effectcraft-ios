import SwiftUI
import UIKit

struct LayerInspectorView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    var onOpenEffects: () -> Void
    var onOpenGraphEditor: () -> Void

    @State private var editingText: String = ""
    @State private var expressionTargetPath: String?
    @State private var expressionDraft: String = ""

    var body: some View {
        if let layer = engine.selectedLayer,
           let tree = engine.snapshot?.selectedLayerTree,
           tree.id == layer.id
        {
            ScrollView {
                VStack(spacing: 8) {
                    layerHeaderCard(layer)

                    if layer.type.lowercased() == "null" {
                        nullHelperCard(layer)
                    } else if layer.type.lowercased() == "adjustment" || layer.switches.adjustment {
                        adjustmentHelperCard()
                    }

                    if layer.type.lowercased() == "text" {
                        textEditorCard(layer)
                    }

                    transformCard(layer, tree: tree)
                    effectsStackCard(layer, tree: tree)
                }
                .padding(7)
            }
            .background(AETheme.panel)
            .sheet(isPresented: Binding(
                get: { expressionTargetPath != nil },
                set: { if !$0 { expressionTargetPath = nil } }
            )) {
                expressionEditorSheet(layerId: layer.id)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                    .font(.title3)
                    .foregroundStyle(AETheme.textSecondary)
                Text("اختر طبقة من التايملاين")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(AETheme.textPrimary)
                Text("ستظهر هنا إعدادات الكي فريم، النول (Parent)، والتأثيرات.")
                    .font(.system(size: 9.5))
                    .foregroundStyle(AETheme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AETheme.panel)
        }
    }

    // MARK: - بطاقة الطبقة + ربط الـ Null (Parent) + وضع الدمج + المفاتيح

    private func layerHeaderCard(_ layer: LayerInfo) -> some View {
        let allLayers = engine.activeComp?.layers ?? []
        let otherLayers = allLayers.filter { $0.id != layer.id }
        let sortedParents = otherLayers.sorted { a, b in
            let aNull = a.type.lowercased() == "null"
            let bNull = b.type.lowercased() == "null"
            if aNull != bNull { return aNull }
            return a.index < b.index
        }
        let currentParentName = layer.parent.flatMap { pid in allLayers.first(where: { $0.id == pid })?.name }
        let blendArabic = StudioBlendMode(rawValue: layer.blendMode)?.arabicName ?? layer.blendMode

        return VStack(alignment: .leading, spacing: 10) {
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
                        Button(mode.arabicName) {
                            Task { await engine.setBlendMode(layerId: layer.id, mode: mode.rawValue) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(blendArabic)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.1), in: Capsule())
                }
            }

            // ربط الطبقة بـ Null / Parent (مثل Pick Whip في After Effects)
            HStack(spacing: 8) {
                Label("ربط الطبقة (Parent / Null):", systemImage: "link")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.purple.opacity(0.95))

                Spacer()

                Menu {
                    Button {
                        Task { await engine.setLayerParent(layerId: layer.id, parentId: nil) }
                    } label: {
                        if layer.parent == nil {
                            Label("بدون ربط (None)", systemImage: "checkmark")
                        } else {
                            Text("بدون ربط (None)")
                        }
                    }

                    if !sortedParents.isEmpty {
                        Divider()
                        ForEach(sortedParents) { candidate in
                            Button {
                                Task { await engine.setLayerParent(layerId: layer.id, parentId: candidate.id) }
                            } label: {
                                let prefix = candidate.type.lowercased() == "null" ? "🎯 " : ""
                                if layer.parent == candidate.id {
                                    Label("\(prefix)\(candidate.name)", systemImage: "checkmark")
                                } else {
                                    Text("\(prefix)\(candidate.name)")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(currentParentName ?? "بدون ربط")
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                    }
                    .foregroundStyle(currentParentName != nil ? .white : .white.opacity(0.75))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        currentParentName != nil ? Color.purple.opacity(0.55) : Color.white.opacity(0.09),
                        in: Capsule()
                    )
                }
            }

            // مفاتيح الطبقة السريعة
            HStack(spacing: 6) {
                switchChip("إظهار", icon: "eye.fill", active: layer.switches.video) {
                    Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "video") }
                }
                switchChip("3D", icon: "cube.fill", active: layer.switches.threeD) {
                    Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "threeD") }
                }
                switchChip("موشن بلور", icon: "circle.dotted.and.circle", active: layer.switches.motionBlur ?? false) {
                    Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "motionBlur") }
                }
                switchChip("تأثيرات", icon: "sparkles", active: layer.switches.fx) {
                    Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "fx") }
                }
                switchChip("تعديل FX", icon: "circle.lefthalf.filled", active: layer.switches.adjustment) {
                    Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "adjustment") }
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
                    .font(.caption2)
                Text(title)
                    .font(.system(size: 9, weight: .semibold))
                    .lineLimit(1)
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

    // MARK: - بطاقة مساعدة لطبقة النول (Null Object) وطبقة التعديل (Adjustment)

    private func nullHelperCard(_ layer: LayerInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("كائن نول (Null Object) — مثل After Effects", systemImage: "viewfinder")
                .font(.caption.weight(.bold))
                .foregroundStyle(.purple)
            Text("حرّك هذا الـ Null بالكي فريم (الموقع، الحجم، الدوران) لتحريك كل الطبقات المربوطة به معاً، أو فعّل «تعديل FX» أعلاه أو أضف طبقة تعديل لتطبيق الأفكتات على كل المشهد.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.75))

            HStack(spacing: 8) {
                Button {
                    Task { await engine.parentAllOtherLayers(to: layer.id) }
                } label: {
                    Label("ربط كل الطبقات به", systemImage: "link.badge.plus")
                        .font(.caption2.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color.purple.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(.white)
                }

                Button {
                    onOpenEffects()
                } label: {
                    Label("إضافة تأثير (308)", systemImage: "sparkles")
                        .font(.caption2.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color.accentColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(12)
        .background(Color.purple.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.purple.opacity(0.4), lineWidth: 1))
    }

    private func adjustmentHelperCard() -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("طبقة تعديل للتأثيرات (Adjustment Layer)", systemImage: "circle.lefthalf.filled")
                .font(.caption.weight(.bold))
                .foregroundStyle(.orange)
            Text("أي تأثير تضيفه هنا (مثل Glow أو Blur أو Color أو Transform) يُطبّق تلقائياً على جميع الطبقات أسفلها مع تحكم كامل بالكي فريم!")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.8))

            Button {
                onOpenEffects()
            } label: {
                Label("اختر تأثيراً من 308 تأثير", systemImage: "sparkles")
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Color.orange.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.white)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.4), lineWidth: 1))
    }

    // MARK: - تعديل النص

    private func textEditorCard(_ layer: LayerInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("محتوى النص", systemImage: "textformat")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.75))

            HStack(spacing: 8) {
                TextField("عدّل النص...", text: $editingText)
                    .textFieldStyle(.roundedBorder)
                    .onAppear {
                        editingText = layer.name
                    }
                    .onChange(of: layer.id) { _, _ in
                        editingText = layer.name
                    }

                Button("تحديث") {
                    Task { await engine.setTextContent(layerId: layer.id, text: editingText) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - التحويلات والموشن (Transform + Keyframes)

    private func transformCard(_ layer: LayerInfo, tree: LayerTree) -> some View {
        let compW = Double(engine.activeComp?.width ?? 1080)
        let compH = Double(engine.activeComp?.height ?? 1920)
        let anchorNode = tree.properties.find(path: "transform/anchor") ?? tree.properties.find(path: "transform/anchorPoint")
        let posNode = tree.properties.find(path: "transform/position")
        let scaleNode = tree.properties.find(path: "transform/scale")
        let rotNode = tree.properties.find(path: "transform/rotation")
        let opacityNode = tree.properties.find(path: "transform/opacity")

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Label("الحركة والتحويلات (الموشن)", systemImage: "move.3d")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Button {
                    onOpenGraphEditor()
                } label: {
                    Label("المنحنيات", systemImage: "chart.xyaxis.line")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.yellow.opacity(0.18), in: Capsule())
                        .foregroundStyle(.yellow)
                }
                Button {
                    Task { await engine.resetLayerTransform(layerId: layer.id) }
                } label: {
                    Text("إعادة ضبط")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }

            if let posNode, let vals = posNode.value?.doubleArray, vals.count >= 2 {
                vector2Row(
                    title: "الموقع (Position)",
                    node: posNode,
                    layer: layer,
                    x: vals[0],
                    y: vals[1],
                    xRange: -compW...compW * 2,
                    yRange: -compH...compH * 2,
                    unit: "px"
                )
            }

            if let scaleNode, let vals = scaleNode.value?.doubleArray, vals.count >= 2 {
                vector2Row(
                    title: "الحجم (Scale)",
                    node: scaleNode,
                    layer: layer,
                    x: vals[0],
                    y: vals[1],
                    xRange: 0...400,
                    yRange: 0...400,
                    unit: "%"
                )
            }

            if let rotNode, let deg = rotNode.value?.doubleValue {
                scalarRow(
                    title: "الدوران (Rotation)",
                    node: rotNode,
                    layer: layer,
                    value: deg,
                    range: -360...360,
                    unit: "°"
                )
            }

            if let opacityNode, let op = opacityNode.value?.doubleValue {
                scalarRow(
                    title: "الشفافية (Opacity)",
                    node: opacityNode,
                    layer: layer,
                    value: op,
                    range: 0...100,
                    unit: "%"
                )
            }

            if let anchorNode, let vals = anchorNode.value?.doubleArray, vals.count >= 2 {
                vector2Row(
                    title: "نقطة الارتكاز (Anchor)",
                    node: anchorNode,
                    layer: layer,
                    x: vals[0],
                    y: vals[1],
                    xRange: -compW...compW,
                    yRange: -compH...compH,
                    unit: "px"
                )
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - التأثيرات المطبّقة + الكي فريم لكل خاصية داخل التأثير

    private func effectsStackCard(_ layer: LayerInfo, tree: LayerTree) -> some View {
        let effectsGroup = tree.properties.findGroup(named: "effects")
        let appliedEffects = effectsGroup?.children ?? []

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("التأثيرات المطبّقة (\(appliedEffects.count))", systemImage: "sparkles")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Button {
                    onOpenEffects()
                } label: {
                    Label("إضافة تأثير", systemImage: "plus")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor, in: Capsule())
                }
            }

            if appliedEffects.isEmpty {
                Text("لا توجد تأثيرات على هذه الطبقة بعد. اضغط «إضافة تأثير» للاختيار من 308 تأثير والتحكم بها بالكي فريم.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.vertical, 4)
            } else {
                ForEach(appliedEffects) { fxNode in
                    effectInstanceView(layer: layer, fxNode: fxNode)
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private func effectInstanceView(layer: LayerInfo, fxNode: PropNode) -> some View {
        let spec = fxNode.effect.flatMap { engine.effectsById[$0] }
        let paramsById = Dictionary(uniqueKeysWithValues: (spec?.params ?? []).map { ($0.id, $0) })

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button {
                    Task { await engine.toggleEffect(layerId: layer.id, effectUid: fxNode.uid) }
                } label: {
                    Image(systemName: (fxNode.enabled ?? true) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle((fxNode.enabled ?? true) ? Color.accentColor : .white.opacity(0.4))
                }

                Text(fxNode.name)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)

                if spec?.gpu == true {
                    Text("Metal")
                        .font(.system(size: 8, weight: .black))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.green.opacity(0.16), in: Capsule())
                }

                Spacer()

                Button(role: .destructive) {
                    Task { await engine.removeEffect(layerId: layer.id, effectUid: fxNode.uid) }
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.red.opacity(0.85))
                }
            }

            ForEach(fxNode.children ?? []) { paramNode in
                let paramSpec = paramNode.matchId.flatMap { paramsById[$0] }
                dynamicParamControl(layer: layer, node: paramNode, spec: paramSpec)
            }
        }
        .padding(10)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func dynamicParamControl(layer: LayerInfo, node: PropNode, spec: EffectParamSpec?) -> some View {
        if let options = node.options ?? spec?.options, !options.isEmpty, let currentIdx = node.value?.intValue {
            VStack(spacing: 4) {
                HStack {
                    keyframeBar(layer: layer, node: node)
                    Text(node.name)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                    Spacer()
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
                    .tint(Color.accentColor)
                }
            }
        } else if let b = node.value?.boolValue {
            HStack {
                keyframeBar(layer: layer, node: node)
                Toggle(isOn: Binding(
                    get: { b },
                    set: { newVal in
                        Task { await engine.setProperty(layerId: layer.id, path: node.path, value: newVal) }
                    }
                )) {
                    Text(node.name)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .tint(Color.accentColor)
            }
        } else if let num = node.value?.doubleValue {
            let lo = spec?.sliderMin ?? spec?.min ?? 0.0
            let hi = spec?.sliderMax ?? spec?.max ?? max(100.0, abs(num) * 2.0 + 10.0)
            let safeHi = hi > lo ? hi : lo + 100.0
            scalarRow(title: node.name, node: node, layer: layer, value: num, range: lo...safeHi, unit: "")
        } else if let arr = node.value?.doubleArray, arr.count == 2 {
            let compW = Double(engine.activeComp?.width ?? 1080)
            let compH = Double(engine.activeComp?.height ?? 1920)
            vector2Row(
                title: node.name,
                node: node,
                layer: layer,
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
            HStack(spacing: 8) {
                keyframeBar(layer: layer, node: node)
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
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
            }
        }
    }

    // MARK: - عناصر التحكم بالخصائص والكي فريم الواضحة

    private func scalarRow(
        title: String,
        node: PropNode,
        layer: LayerInfo,
        value: Double,
        range: ClosedRange<Double>,
        unit: String
    ) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text(String(format: "%.1f%@", value, unit))
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(.white)
            }

            keyframeBar(layer: layer, node: node)

            Slider(
                value: Binding(
                    get: { min(max(value, range.lowerBound), range.upperBound) },
                    set: { newVal in
                        Task { await engine.setProperty(layerId: layer.id, path: node.path, value: newVal, merge: true) }
                    }
                ),
                in: range
            )
            .environment(\.layoutDirection, .leftToRight)
            .tint(node.isAnimated ? .yellow : Color.accentColor)
        }
    }

    private func vector2Row(
        title: String,
        node: PropNode,
        layer: LayerInfo,
        x: Double,
        y: Double,
        xRange: ClosedRange<Double>,
        yRange: ClosedRange<Double>,
        unit: String
    ) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text(String(format: "%.0f, %.0f %@", x, y, unit))
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(.white)
            }

            keyframeBar(layer: layer, node: node)

            HStack(spacing: 8) {
                Text("X").font(.caption2.bold()).foregroundStyle(.red.opacity(0.9))
                Slider(
                    value: Binding(
                        get: { min(max(x, xRange.lowerBound), xRange.upperBound) },
                        set: { newX in
                            Task { await engine.setProperty(layerId: layer.id, path: node.path, value: [newX, y], merge: true) }
                        }
                    ),
                    in: xRange
                )
                .tint(.red.opacity(0.9))

                Text("Y").font(.caption2.bold()).foregroundStyle(.green.opacity(0.9))
                Slider(
                    value: Binding(
                        get: { min(max(y, yRange.lowerBound), yRange.upperBound) },
                        set: { newY in
                            Task { await engine.setProperty(layerId: layer.id, path: node.path, value: [x, newY], merge: true) }
                        }
                    ),
                    in: yRange
                )
                .tint(.green.opacity(0.9))
            }
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    /// شريط تحكم الكي فريم الواضح لكل خاصية (إضافة/حذف كي فريم، التنقل، حركة ناعمة Easy Ease، تعبير JS)
    private func keyframeBar(layer: LayerInfo, node: PropNode) -> some View {
        let keyCount = node.keys?.count ?? 0
        return HStack(spacing: 6) {
            // الزر الرئيسي: إضافة / تبديل كي فريم عند الوقت الحالي
            Button {
                Task { await engine.smartToggleKeyframe(layerId: layer.id, node: node) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text(node.isAnimated ? "كي فريم (\(keyCount))" : "+ كي فريم")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(node.isAnimated ? .black : .yellow)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(node.isAnimated ? Color.yellow : Color.yellow.opacity(0.14), in: Capsule())
                .overlay(Capsule().stroke(Color.yellow.opacity(0.65), lineWidth: 1))
            }

            if node.isAnimated {
                // التنقل للكي فريم السابق / التالي
                Button {
                    Task { await engine.jumpToKeyframe(layer: layer, prop: node, forward: false) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.1), in: Circle())
                }

                Button {
                    Task { await engine.jumpToKeyframe(layer: layer, prop: node, forward: true) }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.1), in: Circle())
                }

                // حركة ناعمة Easy Ease مباشرة لهذه الخاصية
                Button {
                    Task { await engine.applyInterpolation(layerId: layer.id, path: node.path, mode: "both") }
                } label: {
                    Text("ناعم")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.cyan.opacity(0.16), in: Capsule())
                }

                // إيقاف/مسح جميع الكي فريمات للخاصية
                Button {
                    Task { await engine.togglePropertyAnimation(layerId: layer.id, path: node.path) }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.red.opacity(0.8))
                }
            }

            Spacer(minLength: 2)

            // تعبير JavaScript (wiggle / loopOut)
            Button {
                expressionTargetPath = node.path
                expressionDraft = node.expression ?? ""
            } label: {
                Text("fx")
                    .font(.system(size: 10, weight: .bold, design: .serif))
                    .italic()
                    .foregroundStyle(node.expression != nil ? .white : .white.opacity(0.55))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(node.expression != nil ? Color.accentColor : Color.white.opacity(0.08), in: Capsule())
            }
        }
    }

    // MARK: - محرر تعبيرات JavaScript

    private func expressionEditorSheet(layerId: UInt64) -> some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if let path = expressionTargetPath {
                    Text("الخاصية: \(path)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                TextEditor(text: $expressionDraft)
                    .font(.system(.callout, design: .monospaced))
                    .environment(\.layoutDirection, .leftToRight)
                    .frame(minHeight: 120)
                    .padding(8)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

                Text("تعبيرات حركة جاهزة (Expressions)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        expressionPresetButton("اهتزاز Wiggle", code: "wiggle(3, 35)")
                        expressionPresetButton("تكرار PingPong", code: "loopOut(\"pingpong\")")
                        expressionPresetButton("تكرار دائري", code: "loopOut(\"cycle\")")
                        expressionPresetButton("دوران مستمر", code: "time * 90")
                        expressionPresetButton("نبض Pulse", code: "50 + Math.sin(time * 4) * 50")
                    }
                }

                Spacer()
            }
            .padding()
            .navigationTitle("تعبير برمجي (JS)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { expressionTargetPath = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("تطبيق") {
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
