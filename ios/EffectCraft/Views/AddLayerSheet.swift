import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct AddLayerSheet: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @Environment(\.dismiss) private var dismiss

    @State private var textContent: String = "نص جديد"
    @State private var textSize: Double = 84
    @State private var textColorHex: String = "#ffffff"
    @State private var textRTL: Bool = true

    @State private var solidName: String = "خلفية لونية"
    @State private var solidColorHex: String = "#1e1b4b"

    @State private var shapeKind: String = "rounded"
    @State private var shapeFillHex: String = "#e0368f"
    @State private var shapeStrokeHex: String = "#ffffff"
    @State private var shapeStrokeWidth: Double = 4

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showFileImporter: Bool = false

    private let colorSwatches = ["#ffffff", "#e0368f", "#38bdf8", "#a855f7", "#22c55e", "#f59e0b", "#ef4444", "#1e1b4b", "#090b10"]
    private let shapeKinds = [
        ("rect", "مستطيل", "rectangle.fill"),
        ("rounded", "دائري الحواف", "rectangle.roundedtop.fill"),
        ("ellipse", "دائرة", "circle.fill"),
        ("star", "نجمة", "star.fill"),
        ("polygon", "مضلع", "hexagon.fill"),
    ]

    var body: some View {
        NavigationStack {
            List {
                // نول + طبقة تعديل مثل After Effects بالأعلى مباشرة!
                Section("طبقات التحكم والتأثيرات (مثل After Effects)") {
                    Button {
                        Task {
                            await engine.addNullLayer()
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "viewfinder")
                                .font(.title3)
                                .foregroundStyle(.purple)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("كائن نول — Null Object")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.white)
                                Text("اربط به عدة طبقات (Parent) لتحريكها معاً بالكي فريم والاهتزاز")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Button {
                        Task {
                            await engine.addAdjustmentLayer()
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "circle.lefthalf.filled")
                                .font(.title3)
                                .foregroundStyle(.orange)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("طبقة تعديل — Adjustment Layer")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.white)
                                Text("أضف عليها التأثيرات (الأفكتات) لتُطبّق على كل الطبقات أسفلها")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                // استيراد فيديو وصور
                Section("استيراد فيديو وصور وملفات") {
                    PhotosPicker(selection: $selectedPhotoItem, matching: .any(of: [.images, .videos])) {
                        Label("استيراد فيديو أو صورة من ألبوم الآيفون", systemImage: "photo.on.rectangle.angled")
                            .foregroundStyle(.white)
                    }
                    .onChange(of: selectedPhotoItem) { _, newItem in
                        guard let newItem else { return }
                        Task { await loadPhotoPickerItem(newItem) }
                    }

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("استيراد من الملفات (MP4, MOV, PNG, SVG, PSD, Lottie, AEP)", systemImage: "doc.badge.plus")
                            .foregroundStyle(.white)
                    }
                }

                // طبقة نص
                Section("طبقة نص") {
                    TextField("اكتب النص هنا...", text: $textContent)
                    HStack {
                        Text("الحجم: \(Int(textSize))")
                            .font(.caption)
                        Slider(value: $textSize, in: 16...240)
                            .environment(\.layoutDirection, .leftToRight)
                            .tint(Color.accentColor)
                    }
                    Toggle("اتجاه عربي من اليمين لليسار (RTL)", isOn: $textRTL)
                        .tint(Color.accentColor)
                    swatchRow(selectedHex: $textColorHex)
                    Button {
                        Task {
                            await engine.addTextLayer(text: textContent, size: textSize, colorHex: textColorHex, rtl: textRTL)
                            dismiss()
                        }
                    } label: {
                        Label("إضافة طبقة نص", systemImage: "textformat")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                // طبقة شكل
                Section("طبقة شكل (Shape)") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(shapeKinds, id: \.0) { kind, label, icon in
                                Button {
                                    shapeKind = kind
                                } label: {
                                    Label(label, systemImage: icon)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(shapeKind == kind ? Color.accentColor : Color.white.opacity(0.1), in: Capsule())
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                    }
                    swatchRow(selectedHex: $shapeFillHex)
                    Button {
                        Task {
                            await engine.addShapeLayer(
                                kind: shapeKind,
                                name: "شكل \(shapeKind)",
                                fillHex: shapeFillHex,
                                strokeHex: shapeStrokeHex,
                                strokeWidth: shapeStrokeWidth
                            )
                            dismiss()
                        }
                    } label: {
                        Label("إضافة شكل", systemImage: "pentagon.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                // طبقة خلفية لونية
                Section("طبقة لون (Solid)") {
                    TextField("اسم الطبقة", text: $solidName)
                    swatchRow(selectedHex: $solidColorHex)
                    Button {
                        Task {
                            await engine.addSolidLayer(name: solidName, colorHex: solidColorHex)
                            dismiss()
                        }
                    } label: {
                        Label("إضافة خلفية لونية", systemImage: "square.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                // كاميرا وإضاءة 3D
                Section("ثلاثي الأبعاد (3D)") {
                    Button {
                        Task {
                            await engine.addCameraLayer()
                            dismiss()
                        }
                    } label: {
                        Label("كاميرا 3D (Camera)", systemImage: "video.fill")
                    }

                    Button {
                        Task {
                            await engine.addLightLayer()
                            dismiss()
                        }
                    } label: {
                        Label("إضاءة 3D (Light)", systemImage: "lightbulb.fill")
                    }
                }
            }
            .navigationTitle("إضافة طبقة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.movie, .image, .audio, .json, .data],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    Task {
                        await engine.handleIncomingURL(url)
                        dismiss()
                    }
                }
            }
        }
    }

    private func swatchRow(selectedHex: Binding<String>) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(colorSwatches, id: \.self) { hex in
                    Circle()
                        .fill(Color(hex: hex))
                        .frame(width: 26, height: 26)
                        .overlay(
                            Circle()
                                .stroke(selectedHex.wrappedValue == hex ? Color.white : Color.white.opacity(0.2), lineWidth: selectedHex.wrappedValue == hex ? 2.5 : 1)
                        )
                        .onTapGesture {
                            selectedHex.wrappedValue = hex
                        }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func loadPhotoPickerItem(_ item: PhotosPickerItem) async {
        do {
            if let data = try await item.loadTransferable(type: Data.self) {
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "png"
                let fileName = "import_\(Int(Date().timeIntervalSince1970)).\(ext)"
                let dest = engine.mediaDirectory().appendingPathComponent(fileName)
                try data.write(to: dest)
                await engine.importMediaFile(dest)
                dismiss()
            }
        } catch {
            engine.errorMessage = "فشل استيراد الملف من الصور: \(error.localizedDescription)"
        }
    }
}

private extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
