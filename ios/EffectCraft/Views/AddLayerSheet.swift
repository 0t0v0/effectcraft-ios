import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct AddLayerSheet: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @Environment(\.dismiss) private var dismiss

    @State private var textContent: String = "EffectCraft"
    @State private var textSize: Double = 84
    @State private var textColorHex: String = "#ffffff"
    @State private var textRTL: Bool = false

    @State private var solidName: String = "Background Solid"
    @State private var solidColorHex: String = "#1e1b4b"

    @State private var shapeKind: String = "rounded"
    @State private var shapeFillHex: String = "#e0368f"
    @State private var shapeStrokeHex: String = "#ffffff"
    @State private var shapeStrokeWidth: Double = 4

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showFileImporter: Bool = false

    private let colorSwatches = ["#ffffff", "#e0368f", "#38bdf8", "#a855f7", "#22c55e", "#f59e0b", "#ef4444", "#1e1b4b", "#090b10"]
    private let shapeKinds = [
        ("rect", "Rectangle", "rectangle.fill"),
        ("rounded", "Rounded", "rectangle.roundedtop.fill"),
        ("ellipse", "Ellipse", "circle.fill"),
        ("star", "Star", "star.fill"),
        ("polygon", "Polygon", "hexagon.fill"),
    ]

    var body: some View {
        NavigationStack {
            List {
                // Media Import (Photos & Files)
                Section("Import Footage & Media") {
                    PhotosPicker(selection: $selectedPhotoItem, matching: .any(of: [.images, .videos])) {
                        Label("Import Photo or Video from Photos", systemImage: "photo.on.rectangle.angled")
                            .foregroundStyle(.white)
                    }
                    .onChange(of: selectedPhotoItem) { _, newItem in
                        guard let newItem else { return }
                        Task { await loadPhotoPickerItem(newItem) }
                    }

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Import from Files (MP4, MOV, PNG, SVG, PSD, Lottie, AEP)", systemImage: "doc.badge.plus")
                            .foregroundStyle(.white)
                    }
                }

                // Text Layer
                Section("Text Layer") {
                    TextField("Enter text (supports Arabic & English)...", text: $textContent)
                    HStack {
                        Text("Size: \(Int(textSize)) pt")
                            .font(.caption)
                        Slider(value: $textSize, in: 16...240)
                            .tint(Color.accentColor)
                    }
                    Toggle("Right-to-Left (Arabic / RTL)", isOn: $textRTL)
                        .tint(Color.accentColor)
                    swatchRow(selectedHex: $textColorHex)
                    Button {
                        Task {
                            await engine.addTextLayer(text: textContent, size: textSize, colorHex: textColorHex, rtl: textRTL)
                            dismiss()
                        }
                    } label: {
                        Label("Add Text Layer", systemImage: "textformat")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                // Shape Layer
                Section("Shape Layer") {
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
                                name: "\(shapeKind.capitalized) Shape",
                                fillHex: shapeFillHex,
                                strokeHex: shapeStrokeHex,
                                strokeWidth: shapeStrokeWidth
                            )
                            dismiss()
                        }
                    } label: {
                        Label("Add Shape Layer", systemImage: "pentagon.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                // Solid Layer
                Section("Solid Layer") {
                    TextField("Solid Name", text: $solidName)
                    swatchRow(selectedHex: $solidColorHex)
                    Button {
                        Task {
                            await engine.addSolidLayer(name: solidName, colorHex: solidColorHex)
                            dismiss()
                        }
                    } label: {
                        Label("Add Solid Layer", systemImage: "square.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                // Compositing & 3D Utility Layers
                Section("Compositing & 3D") {
                    Button {
                        Task {
                            await engine.addAdjustmentLayer()
                            dismiss()
                        }
                    } label: {
                        Label("Adjustment Layer", systemImage: "circle.lefthalf.filled")
                    }

                    Button {
                        Task {
                            await engine.addNullLayer()
                            dismiss()
                        }
                    } label: {
                        Label("Null Object (Rigging / Parent)", systemImage: "viewfinder")
                    }

                    Button {
                        Task {
                            await engine.addCameraLayer()
                            dismiss()
                        }
                    } label: {
                        Label("3D Camera", systemImage: "video.fill")
                    }

                    Button {
                        Task {
                            await engine.addLightLayer()
                            dismiss()
                        }
                    } label: {
                        Label("3D Light", systemImage: "lightbulb.fill")
                    }
                }
            }
            .navigationTitle("Add Layer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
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
            engine.errorMessage = "Photo import failed: \(error.localizedDescription)"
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
