import SwiftUI
import Core
import Presentation

/// «Исполнитель «X»» — у одного исполнителя; у нескольких — «Исполнители» → «К какому исполнителю?»
/// (план 16, решение 8). credits пуст — делится строка artist (`ArtistCredit.choices`).
struct ArtistMenuItems: View {
    let artist: String?
    let credits: [ArtistCredit]
    @Environment(AppModel.self) private var app

    var body: some View {
        let choices = ArtistCredit.choices(artist: artist, credits: credits)
        if choices.count == 1, let only = choices.first {
            Button {
                app.showArtist(ArtistModel.Target(only))
            } label: {
                Label("Исполнитель «\(only.name)»", systemImage: "music.microphone")
            }
        } else if choices.count > 1 {
            Menu {
                ArtistChoiceList(choices: choices)
            } label: {
                Label("Исполнители", systemImage: "music.microphone")
            }
        }
    }
}

/// «К какому исполнителю?» — список имён; тап открывает страницу исполнителя.
struct ArtistChoiceList: View {
    let choices: [ArtistCredit]
    @Environment(AppModel.self) private var app

    var body: some View {
        Section("К какому исполнителю?") {
            ForEach(choices, id: \.self) { credit in
                Button(credit.name) {
                    app.showArtist(ArtistModel.Target(credit))
                }
            }
        }
    }
}

/// Имя исполнителя как ссылка (план 19): один — тап открывает его страницу, несколько — тот же выбор, что в «⋯».
/// Подчёркнутое имя и подсказка VoiceOver; нет имени — обычный текст.
struct ArtistLink: View {
    let artist: String?
    let credits: [ArtistCredit]
    /// Цвет имени; по умолчанию — вторичный (на «Сцене обложки» — светлый оттенок обложки).
    var tint: Color?
    @Environment(AppModel.self) private var app

    var body: some View {
        let choices = ArtistCredit.choices(artist: artist, credits: credits)
        if choices.count == 1, let only = choices.first {
            Button {
                app.showArtist(ArtistModel.Target(only))
            } label: {
                label
            }
            .buttonStyle(.plain)
            .accessibilityHint("Открыть страницу исполнителя")
        } else if choices.count > 1 {
            Menu {
                ArtistChoiceList(choices: choices)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .accessibilityHint("Выбрать исполнителя и открыть его страницу")
        } else {
            Text(artist ?? "").foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary)).lineLimit(1)
        }
    }

    private var label: some View {
        Text(artist ?? "")
            .underline(true, pattern: .dot)
            .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
            .lineLimit(1)
            .contentShape(Rectangle())
    }
}
