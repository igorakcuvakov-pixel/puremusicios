import SwiftUI
import Library
import Presentation

/// Кнопка «Сортировка» в панели списка (план 27): по чему (ключи экрана), направление словами («Сначала новые»),
/// свои пункты экрана (фильтры, «Сохранить этот порядок») и честная строка внизу. Выбор помнит `SortMemory`
/// (`app.sorting`) — у каждого экрана свой. Новый ключ встаёт со своим естественным направлением.
struct SortMenu<Key: SortKey & SortLabels, Extra: View>: View {
    let screen: SortScreen<Key>
    var note: String?
    @ViewBuilder var extra: () -> Extra
    @Environment(AppModel.self) private var app

    var body: some View {
        let sorting = app.sorting
        let choice = sorting.choice(for: screen)
        Menu {
            Picker("Сортировать", selection: Binding(get: { choice.key },
                                                     set: { sorting.set(SortChoice($0), for: screen) })) {
                ForEach(screen.keys, id: \.self) { key in
                    Label(key.title, systemImage: key.systemImage).tag(key)
                }
            }
            Section {
                Picker("Направление", selection: Binding(get: { choice.direction },
                                                         set: { sorting.set(SortChoice(choice.key, $0), for: screen) })) {
                    ForEach(SortDirection.allCases, id: \.self) { direction in
                        Text(choice.key.directionTitle(direction)).tag(direction)
                    }
                }
            }
            extra()
            if let note {
                Section {
                    Text(note)
                }
            }
        } label: {
            Label("Сортировка", systemImage: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Сортировка")
        .accessibilityValue("\(choice.key.title), \(choice.key.directionTitle(choice.direction))")
    }
}

extension SortMenu where Extra == EmptyView {
    init(screen: SortScreen<Key>, note: String? = nil) {
        self.init(screen: screen, note: note) { EmptyView() }
    }
}

/// Чипы фильтров над списком: нажатый — залит, повторное нажатие снимает.
struct FilterChips<Filter: Hashable>: View {
    let all: [Filter]
    let selected: Set<Filter>
    let title: (Filter) -> String
    let toggle: (Filter) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(all, id: \.self) { filter in
                    let on = selected.contains(filter)
                    Button {
                        toggle(filter)
                    } label: {
                        Text(title(filter))
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .foregroundStyle(on ? Color.black : Color.primary)
                            .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .listRowSeparator(.hidden)
    }
}
