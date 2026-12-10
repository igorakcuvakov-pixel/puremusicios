import Settings
import SwiftUI

/// «Живая обложка» (план 11): включить, стиль, цвет, сила, плавно или по битам, сила тряски, фон, отдача. Движение —
/// всегда от баса (бочка и бас). Пишет сразу в `SettingsStore`.
struct LiveCoverScreen: View {
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        let config = settings[.liveCover]
        List {
            Section {
                Toggle("Живая обложка", isOn: $settings[.liveCover].isOn)
            } footer: {
                Text("Обложка на «Сейчас играет» двигается только под настоящий звук — под бас (бочка и бас): громкий голос или тарелки без баса её не качают. Слушает свой движок (сохранённые треки), ленту эквалайзера (поток при включённом эквалайзере) или доли и бас из анализа трека. Нет ни того, ни другого — обложка стоит. «Винил» крутится по позиции трека: играет — крутится, пауза — стоит. Работает, только пока «Сейчас играет» открыт и музыка играет; в режиме энергосбережения — стоит.")
            }
            Section("Стиль") {
                ForEach(LiveCoverSettings.Style.allCases) { style in
                    Button {
                        settings[.liveCover].style = style
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(style.title).foregroundStyle(.primary)
                                Text(style.caption).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if config.style == style {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(config.style == style ? .isSelected : [])
                }
            }
            .disabled(!config.isOn)
            Section {
                LabeledContent("Цвет", value: config.tint.title)
                HStack(spacing: 0) {
                    ForEach(LiveCoverSettings.Tint.allCases) { tint in
                        Button {
                            settings[.liveCover].tint = tint
                        } label: {
                            TintSwatch(tint: tint, isSelected: config.tint == tint)
                        }
                        .buttonStyle(.borderless)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(tint.title)
                        .accessibilityAddTraits(config.tint == tint ? .isSelected : [])
                    }
                }
                .padding(.vertical, 2)
            } footer: {
                Text("Цвет ореола, кругов, полос «Спектра», ленты «Волны» и поля «Ауры». «Из обложки» — у каждого трека свой.")
            }
            .disabled(!config.isOn)
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Сила")
                    Slider(value: $settings[.liveCover].intensity, in: 0...1) {
                        Text("Сила")
                    } minimumValueLabel: {
                        Text("мягко").font(.caption).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("сильно").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Обложка ходит за бочкой и басом; тихий и громкий трек — одинаково.")
            }
            .disabled(!config.isOn)
            Section {
                Picker("Движение", selection: $settings[.liveCover].motion) {
                    ForEach(LiveCoverSettings.Motion.allCases) { motion in
                        Text(motion.title).tag(motion)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Движение")
            } footer: {
                Text("«Плавно» — обложка идёт за басом. «По битам» — толчок на каждой доле (из анализа трека или по ударам бочки) и спад до следующей; нет долей — обложка стоит. Яркость по битам меняется не чаще трёх раз в секунду.")
            }
            .disabled(!config.isOn)
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Сила тряски", value: Self.shakeTitle(config.shake))
                    Slider(value: $settings[.liveCover].shake, in: 0...1) {
                        Text("Сила тряски")
                    } minimumValueLabel: {
                        Text("выкл").font(.caption).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("сильно").font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityValue(Self.shakeTitle(config.shake))
                }
                Toggle("Фон в такт", isOn: $settings[.liveCover].background)
            } footer: {
                Text("Тряска — на сильных долях; ползунок до упора влево — без тряски. С «Уменьшением движения» в настройках iPhone обложка только мягко дышит: без тряски, толчков, кругов, вспышек, полос, ленты, ауры и вращения «Винила». Вспышки ореола — не чаще трёх раз в секунду.")
            }
            .disabled(!config.isOn)
            Section {
                Picker("Отдача на долях", selection: $settings[.liveCover].haptics) {
                    ForEach(LiveCoverSettings.Haptics.allCases) { haptics in
                        Text(haptics.title).tag(haptics)
                    }
                }
            } footer: {
                Text("iPhone толкается в руку на долях и сильных ударах — не чаще четырёх раз в секунду. Только пока «Сейчас играет» открыт и музыка играет; без долей и ударов (нет сигнала) — молчит.")
            }
            .disabled(!config.isOn)
            Section {
                Button("Сбросить", role: .destructive) {
                    settings.reset(.liveCover)
                }
                .disabled(config == .standard)
            }
        }
        .navigationTitle("Живая обложка")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func shakeTitle(_ value: Double) -> String {
        value <= 0 ? "Выкл" : "\(Int((value * 100).rounded())) %"
    }
}

/// Кружок цвета: палитра — сам цвет, «Из обложки» — радуга со значком картинки; выбранный обведён.
private struct TintSwatch: View {
    let tint: LiveCoverSettings.Tint
    let isSelected: Bool

    var body: some View {
        ZStack {
            if let rgb = tint.rgb {
                Circle().fill(Color(red: rgb.red, green: rgb.green, blue: rgb.blue))
            } else {
                Circle().fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red],
                                              center: .center))
                Image(systemName: "photo").font(.caption.bold()).foregroundStyle(.white)
            }
        }
        .frame(width: 30, height: 30)
        .overlay { Circle().stroke(.black.opacity(0.12), lineWidth: 0.5) }
        .padding(3)
        .overlay { Circle().stroke(isSelected ? Color.primary : .clear, lineWidth: 2) }
        .contentShape(Circle())
    }
}
