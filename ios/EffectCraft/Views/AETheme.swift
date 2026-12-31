import SwiftUI

/// Authentic Adobe After Effects dark charcoal palette & compact controls.
enum AETheme {
    static let chrome = Color(red: 0.085, green: 0.085, blue: 0.095)
    static let panel = Color(red: 0.135, green: 0.135, blue: 0.145)
    static let panelDark = Color(red: 0.105, green: 0.105, blue: 0.115)
    static let header = Color(red: 0.175, green: 0.175, blue: 0.185)
    static let rowAlt = Color(red: 0.155, green: 0.155, blue: 0.165)
    static let border = Color.black.opacity(0.65)
    static let hairline = Color.white.opacity(0.09)
    static let blue = Color(red: 0.24, green: 0.62, blue: 1.0)
    static let selection = Color(red: 0.16, green: 0.30, blue: 0.46)
    static let greenBar = Color(red: 0.18, green: 0.68, blue: 0.32)
    static let keyYellow = Color(red: 0.98, green: 0.82, blue: 0.24)
    static let textPrimary = Color(white: 0.90)
    static let textSecondary = Color(white: 0.58)
}

/// After Effects-style blue scrubbable numeric value.
/// Drag horizontally to smoothly scrub values, or tap to enter an exact number.
struct AEDragNumber: View {
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let suffix: String
    let decimals: Int
    let onChange: (Double) -> Void

    @State private var dragStartValue: Double?
    @State private var showEditAlert = false
    @State private var textDraft = ""

    init(
        value: Double,
        range: ClosedRange<Double>,
        step: Double = 1.0,
        suffix: String = "",
        decimals: Int = 1,
        onChange: @escaping (Double) -> Void
    ) {
        self.value = value
        self.range = range
        self.step = step
        self.suffix = suffix
        self.decimals = decimals
        self.onChange = onChange
    }

    var body: some View {
        Text(String(format: "%.\(decimals)f%@", value, suffix))
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(AETheme.blue)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
            .onTapGesture {
                textDraft = String(format: "%.\(decimals)f", value)
                showEditAlert = true
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { gesture in
                        if dragStartValue == nil {
                            dragStartValue = value
                        }
                        let base = dragStartValue ?? value
                        let delta = Double(gesture.translation.width) * step
                        let clamped = min(max(base + delta, range.lowerBound), range.upperBound)
                        onChange(clamped)
                    }
                    .onEnded { _ in
                        dragStartValue = nil
                    }
            )
            .alert("تعديل القيمة", isPresented: $showEditAlert) {
                TextField("أدخل الرقم", text: $textDraft)
                    .keyboardType(.decimalPad)
                Button("إلغاء", role: .cancel) {}
                Button("تطبيق") {
                    let normalized = textDraft.replacingOccurrences(of: ",", with: ".")
                    if let parsed = Double(normalized) {
                        let clamped = min(max(parsed, range.lowerBound), range.upperBound)
                        onChange(clamped)
                    }
                }
            }
    }
}
