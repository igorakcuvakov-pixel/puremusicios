import Presentation
import Settings
import SwiftUI

/// «Экран «Сейчас играет»» (план 11): схема-превью сверху, ряды и плитки — тумблер у каждого и ручка перетаскивания
/// («Править»; долгое нажатие на строку — тоже), мелочи — тумблеры, «Сбросить» — экран редизайна A.
/// Пишет сразу в `SettingsStore`: «Сейчас играет» перерисуется по новой раскладке.
struct PlayerLayoutScreen: View {
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        let layout = settings[.playerLayout]
        List {
            Section {
                PlayerLayoutPreview(layout: layout)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
            Section {
                ForEach(layout.rows, id: \.element) { slot in
                    // Тумблер выключается сам, а не вся строка: выключенную строку нельзя было бы перетащить.
                    HStack {
                        Text(slot.element.title)
                        Spacer(minLength: 8)
                        if slot.element.isRequired {
                            Text("всегда").foregroundStyle(.secondary)
                        } else {
                            Toggle(slot.element.title, isOn: rowBinding(slot.element)).labelsHidden()
                        }
                    }
                }
                .onMove { source, destination in
                    edit { $0.moveRows(from: source, to: destination) }
                }
            } header: {
                Text("Ряды сверху вниз")
            } footer: {
                Text("«Назад, пауза, вперёд» не выключаются. Выключенная обложка всё равно уступит место тексту песни, если включить «Текст».")
            }
            Section {
                ForEach(layout.tiles, id: \.element) { slot in
                    HStack {
                        Label(slot.element.title, systemImage: slot.element.systemImage)
                        Spacer(minLength: 8)
                        Toggle(slot.element.title, isOn: tileBinding(slot.element))
                            .labelsHidden()
                            .disabled(!layout.canEnable(slot.element))
                    }
                }
                .onMove { source, destination in
                    edit { $0.moveTiles(from: source, to: destination) }
                }
            } header: {
                Text("Плитки слева направо")
            } footer: {
                Text("Не больше \(PlayerScreenLayout.maxTiles) — шестая не помещается по ширине. Долгое нажатие на «Эквалайзер» включает и выключает его.")
            }
            Section("Мелочи") {
                ForEach(PlayerDetail.allCases) { detail in
                    Toggle(detail.title, isOn: detailBinding(detail))
                }
            }
            Section {
                Button("Сбросить", role: .destructive) {
                    settings.reset(.playerLayout)
                }
                .disabled(layout == .standard)
            } footer: {
                Text("Вернёт экран, как он задуман: обложка, название, перемотка, кнопки и плитки «Текст», «Очередь», «Эквалайзер», «Радио».")
            }
        }
        .navigationTitle("Сейчас играет")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
    }

    private func edit(_ change: (inout PlayerScreenLayout) -> Void) {
        var layout = settings[.playerLayout]
        change(&layout)
        settings[.playerLayout] = layout
    }

    private func rowBinding(_ row: PlayerRow) -> Binding<Bool> {
        Binding { settings[.playerLayout].isOn(row) } set: { on in edit { $0.set(row, on: on) } }
    }

    private func tileBinding(_ tile: PlayerTile) -> Binding<Bool> {
        Binding { settings[.playerLayout].isOn(tile) } set: { on in edit { $0.set(tile, on: on) } }
    }

    private func detailBinding(_ detail: PlayerDetail) -> Binding<Bool> {
        Binding { settings[.playerLayout].shows(detail) } set: { on in edit { $0.set(detail, on: on) } }
    }
}

/// Схема экрана по раскладке: телефон в цвет макета A, ряды прямоугольниками, плитки — знаками.
struct PlayerLayoutPreview: View {
    let layout: PlayerScreenLayout
    private let scene = CoverPalette.scene(CoverPalette.fallback)

    var body: some View {
        let rows = layout.visibleRows
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                dot("chevron.down")
                Spacer(minLength: 0)
                if layout.shows(.radioCapsule) {
                    Capsule().fill(Color(scene.surface)).frame(width: 46, height: 12)
                }
                Spacer(minLength: 0)
                if layout.shows(.moreMenu) { dot("ellipsis") } else { Color.clear.frame(width: 16, height: 16) }
            }
            .padding(.bottom, 8)
            ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                if index == rows.count - 1, row != .cover {
                    Spacer(minLength: 6).layoutPriority(-2)
                }
                preview(row)
                    .padding(.top, index == 0 || row == .tiles && index == rows.count - 1 ? 0 : 8)
            }
            if rows.last == nil { Spacer(minLength: 0) }
        }
        .padding(12)
        .frame(width: 168, height: 320)
        .background(Color(scene.background), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(.white.opacity(0.15), lineWidth: 1))
        .foregroundStyle(Color(scene.text))
        .padding(.vertical, 6)
        .animation(.snappy, value: layout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Схема экрана: " + rows.map(\.title).joined(separator: ", "))
    }

    @ViewBuilder private func preview(_ row: PlayerRow) -> some View {
        switch row {
        case .cover:
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.white.opacity(0.18))
                .aspectRatio(1, contentMode: .fit)
                .overlay { Image(systemName: "music.note").font(.system(size: 22)).opacity(0.5) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(-1)
        case .title:
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(.white).frame(width: 78, height: 7)
                    Capsule().fill(Color(scene.text).opacity(0.7)).frame(width: 52, height: 5)
                }
                Spacer(minLength: 0)
                if layout.shows(.like) { Image(systemName: "heart").font(.system(size: 9)) }
            }
        case .progress:
            VStack(spacing: 3) {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(scene.track))
                    Capsule().fill(.white).frame(width: 52)
                }
                .frame(height: 3)
                HStack {
                    Capsule().fill(Color(scene.muted)).frame(width: 12, height: 3)
                    Spacer(minLength: 0)
                    if layout.shows(.quality) { Capsule().fill(Color(scene.muted)).frame(width: 36, height: 3) }
                    Spacer(minLength: 0)
                    Capsule().fill(Color(scene.muted)).frame(width: 12, height: 3)
                }
            }
        case .transport:
            HStack(spacing: 18) {
                Image(systemName: "backward.fill").font(.system(size: 10))
                Circle().fill(.white).frame(width: 26, height: 26)
                    .overlay { Image(systemName: "play.fill").font(.system(size: 10)).foregroundStyle(Color(scene.background)) }
                Image(systemName: "forward.fill").font(.system(size: 10))
            }
        case .volume:
            HStack(spacing: 5) {
                Image(systemName: "speaker.fill").font(.system(size: 7))
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(scene.track))
                    Capsule().fill(.white).frame(width: 60)
                }
                .frame(height: 3)
                Image(systemName: "speaker.wave.3.fill").font(.system(size: 7))
            }
        case .tiles:
            HStack(spacing: 4) {
                ForEach(layout.visibleTiles) { tile in
                    Image(systemName: tile.systemImage)
                        .font(.system(size: 9, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .frame(height: 22)
                        .background(Color(scene.surface), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
    }

    private func dot(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 7, weight: .semibold))
            .frame(width: 16, height: 16)
            .background(Color(scene.surface), in: Circle())
    }
}
