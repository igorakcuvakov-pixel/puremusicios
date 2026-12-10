import Equalizer
import SwiftUI

/// «Ручная настройка» (план 10, часть 2): 10 полос 31…16к по ±12 дБ, «Расширенно» — частота и Q выбранной полосы.
/// График над секцией обновляется сразу (`eq.chain.curve`); ручные полосы складываются со вкусом и тонкомпенсацией.
struct EQManualSection: View {
    @Environment(EQController.self) private var eq
    @State private var advanced = false
    @State private var band = 5
    @State private var confirmsReset = false

    var body: some View {
        let manual = eq.manual
        Section("Ручная настройка") {
            ForEach(0..<ManualEQ.bandCount, id: \.self) { i in
                gainRow(i, manual: manual)
            }
            Toggle("Расширенно", isOn: $advanced)
            if advanced { advancedRows(manual) }
            Button("Сбросить", role: .destructive) { confirmsReset = true }
                .disabled(eq.activeProfile.manual == nil)
                .confirmationDialog("Сбросить ручные полосы профиля «\(eq.activeProfile.name)»?",
                                    isPresented: $confirmsReset, titleVisibility: .visible) {
                    Button("Сбросить", role: .destructive) { eq.resetManual() }
                }
        }
        .disabled(!eq.isEditable)
    }

    /// «125  ——●——  +3»: подпись полосы, ползунок ±12 шагом 0,5, значение.
    private func gainRow(_ i: Int, manual: ManualEQ) -> some View {
        let gain = manual.resolvedGain(i)
        return HStack(spacing: 10) {
            Text(ManualEQ.labels[i])
                .font(.footnote.monospacedDigit())
                .frame(width: 34, alignment: .leading)
            Slider(value: Binding(get: { gain }, set: { eq.setManualGain(i, $0) }),
                   in: ManualEQ.gainRange, step: ManualEQ.gainStep)
            Text(EQFormat.gain(gain))
                .font(.footnote.monospacedDigit())
                .frame(width: 40, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(EQFormat.spokenHz(manual.resolvedHz(i)))
        .accessibilityValue(EQFormat.spokenDB(gain))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: eq.setManualGain(i, gain + ManualEQ.gainStep)
            case .decrement: eq.setManualGain(i, gain - ManualEQ.gainStep)
            @unknown default: break
            }
        }
    }

    // MARK: - Расширенно

    @ViewBuilder private func advancedRows(_ manual: ManualEQ) -> some View {
        Picker("Полоса", selection: $band) {
            ForEach(0..<ManualEQ.bandCount, id: \.self) { i in
                Text(Self.title(i)).tag(i)
            }
        }
        let hz = manual.resolvedHz(band)
        let q = manual.resolvedQ(band)
        logSlider(title: ManualEQ.kind(band) == .peak ? "Частота" : "Угол полки", value: hz,
                  range: ManualEQ.hzRange(band), text: EQFormat.hz(hz), spoken: EQFormat.spokenHz(hz)) {
            eq.setManualHz(band, $0)
        }
        logSlider(title: "Добротность", value: q, range: ManualEQ.qRange(band), text: EQFormat.q(q),
                  spoken: EQFormat.compact(q)) {
            eq.setManualQ(band, $0)
        }
        Text("Частота — ±½ октавы от подписи полосы. Q: больше — уже полоса"
             + (ManualEQ.kind(band) == .peak ? "" : "; у полки выше 1,41 нельзя — появится горб"))
            .font(.footnote).foregroundStyle(.secondary)
    }

    /// «31 Гц», «1 кГц» — как подписи полос.
    static func title(_ i: Int) -> String {
        let label = ManualEQ.labels[i]
        return label.hasSuffix("к") ? String(label.dropLast()) + " кГц" : label + " Гц"
    }

    /// Ползунок в логарифмической шкале (частота, Q): равные шаги ползунка — равные доли октавы.
    private func logSlider(title: String, value: Double, range: ClosedRange<Double>, text: String, spoken: String,
                           set: @escaping @MainActor (Double) -> Void) -> some View {
        let span = log(range.upperBound / range.lowerBound)
        let position = Binding<Double>(
            get: { log(value / range.lowerBound) / span },
            set: { set(range.lowerBound * exp($0 * span)) }
        )
        return VStack(alignment: .leading) {
            LabeledContent(title, value: text)
            Slider(value: position, in: 0...1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) полосы \(EQFormat.spokenHz(ManualEQ.nominalHz[band]))")
        .accessibilityValue(spoken)
        .accessibilityAdjustableAction { direction in
            let t = log(value / range.lowerBound) / span
            let next = direction == .increment ? min(1, t + 0.05) : max(0, t - 0.05)
            set(range.lowerBound * exp(next * span))
        }
    }
}
