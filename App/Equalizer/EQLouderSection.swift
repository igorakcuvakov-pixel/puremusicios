import Equalizer
import SwiftUI

/// «Громче» (план 25) на экране эквалайзера: переключатель профиля, «Насколько» 0…100 % → до +8 дБ, сноска и подсказка
/// про «Приглушать громкие звуки» iOS. Первое включение — разовая заметка о слухе.
struct EQLouderSection: View {
    @Environment(EQController.self) private var eq
    @State private var showsHearingNote = false

    var body: some View {
        let louder = eq.louder
        Section {
            Toggle("Громче", isOn: Binding(get: { louder.on }, set: { if eq.setLouder($0) { showsHearingNote = true } }))
                .disabled(!eq.isEnabled)
            if louder.on {
                VStack(alignment: .leading) {
                    LabeledContent("Насколько", value: Self.caption(louder))
                    Slider(value: Binding(get: { louder.amount }, set: { eq.setLouderAmount($0) }), in: 0...1,
                           step: EQConstants.louderStep)
                        .accessibilityLabel("Насколько громче")
                        .accessibilityValue(Self.caption(louder))
                }
                .disabled(!eq.isEnabled)
            }
        } footer: {
            Text("Громче без перегруза: низ, середина и верх сжимаются по отдельности, последним — лимитер. Уже громкие "
                 + "записи поднимаются меньше или остаются как есть — чтобы не было искажений. Запоминается для этого "
                 + "профиля. Если iPhone сам приглушает звук в наушниках, загляните в «Настройки» → «Звуки, тактильные "
                 + "сигналы» → «Безопасность наушников» → «Приглушать громкие звуки».")
        }
        .louderHearingNote(isPresented: $showsHearingNote)
    }

    /// «50 % · до +4 дБ».
    static func caption(_ louder: Louder) -> String {
        "\(Int((louder.amount * 100).rounded())) % · до \(EQFormat.db(louder.amount * EQConstants.louderMaxDB))"
    }
}

extension View {
    /// Разовая заметка о слухе при первом включении «Громче» (флаг ставит `EQController.setLouder`).
    func louderHearingNote(isPresented: Binding<Bool>) -> some View {
        alert("Берегите слух", isPresented: isPresented) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text("«Громче» поднимает звук до +\(Int(EQConstants.louderMaxDB.rounded())) дБ. Долго слушать громко вредно для слуха: держите громкость "
                 + "пониже и делайте перерывы.")
        }
    }
}
