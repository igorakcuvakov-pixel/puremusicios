import SwiftUI

/// Метрики строки трека — одни на все списки (по образцу треклиста Яндекс Музыки): без разделителей, шаг 77,
/// обложка 52 со скруглением 4, отступ слева 16, до текста 12, название 17 medium, подпись 15, «⋯» серым —
/// зона 44 pt, центр в 27 pt от правого края.
enum TrackRowStyle {
    static let artwork: CGFloat = 52
    static let artworkRadius: CGFloat = 4
    static let leadingInset: CGFloat = 16
    static let gap: CGFloat = 12
    /// Шаг строк с обложкой (обложка 52 + по 12,5 сверху и снизу).
    static let height: CGFloat = 77
    /// Нумерованная строка (альбом): обложки нет, строка ниже.
    static let numberedHeight: CGFloat = 60
    static let numberWidth: CGFloat = 28
    /// Зона нажатия кнопки справа.
    static let hit: CGFloat = 44
    /// Правый край зоны 44 pt — в 5 pt от края экрана: центр «⋯» в 27 pt от края.
    static let trailingInset: CGFloat = 5
    static let titleFont = Font.body.weight(.medium)
    static let subtitleFont = Font.subheadline
    /// Подложка играющей строки во всю ширину (#1C1C1E).
    static let highlight = Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255)
    /// Затемнение обложки играющей строки.
    static let artworkShade = 0.6
    /// Точка «играет» по центру обложки.
    static let dot: CGFloat = 10
}

/// Слева в строке: обложка или номер (треклист альбома, где обложка у всех одна).
enum TrackRowLeading: Equatable {
    case artwork(Artwork?)
    case number(Int)
}

/// Играет ли строка: нет, на паузе, играет (точка пульсирует).
enum TrackRowPlayback: Equatable {
    case none, paused, playing

    init(current: Bool, isPlaying: Bool) {
        self = current ? (isPlaying ? .playing : .paused) : .none
    }

    var isCurrent: Bool { self != .none }
}

/// Строка трека: обложка (или номер), название, подпись, правый край (`trailing`: «⋯», ⤓, ♥, длительность).
/// Играющая — подложка во всю ширину, обложка темнеет, на ней жёлтая точка (пульсирует, пока играет).
/// Тап по строке — `action` (nil — строка не нажимается). Сама снимает разделитель и отступы ячейки List,
/// поэтому одинаково стоит и в List, и в LazyVStack.
struct TrackListRow<Caption: View, Trailing: View>: View {
    let leading: TrackRowLeading
    let title: String
    /// Исполнители через запятую и прочее серым; nil — без строки (свою даёт `caption`).
    var subtitle: String?
    var playback: TrackRowPlayback = .none
    /// Ищется поток: крутилка на обложке (или вместо номера).
    var resolving = false
    /// Ожидающий трек: обложка бледнее, название серым.
    var muted = false
    /// Нет на YouTube: вся строка бледная.
    var dimmed = false
    var action: (() -> Void)?
    let caption: Caption
    let trailing: Trailing

    /// `action` обязателен (nil — строка не нажимается): иначе первое замыкание после скобок молча стало бы им,
    /// а не `caption`.
    init(leading: TrackRowLeading, title: String, subtitle: String? = nil, playback: TrackRowPlayback = .none,
         resolving: Bool = false, muted: Bool = false, dimmed: Bool = false, action: (() -> Void)?,
         @ViewBuilder caption: () -> Caption = { EmptyView() },
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.leading = leading
        self.title = title
        self.subtitle = subtitle
        self.playback = playback
        self.resolving = resolving
        self.muted = muted
        self.dimmed = dimmed
        self.action = action
        self.caption = caption()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                action?()
            } label: {
                HStack(spacing: TrackRowStyle.gap) {
                    leadingView
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(TrackRowStyle.titleFont)
                            .foregroundStyle(muted ? Color.secondary : Color.primary)
                            .lineLimit(1)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(TrackRowStyle.subtitleFont)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        caption
                    }
                    Spacer(minLength: 8)
                }
                .padding(.leading, TrackRowStyle.leadingInset)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(action == nil)
            trailing
                .frame(minWidth: TrackRowStyle.hit, minHeight: TrackRowStyle.hit)
                .padding(.trailing, TrackRowStyle.trailingInset)
        }
        .frame(minHeight: leading.isNumber ? TrackRowStyle.numberedHeight : TrackRowStyle.height)
        .background(playback.isCurrent ? TrackRowStyle.highlight : Color.clear)
        .opacity(dimmed ? 0.38 : 1)
        .accessibilityValue(playback == .playing ? "Играет" : playback == .paused ? "На паузе" : "")
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.black)
    }

    @ViewBuilder private var leadingView: some View {
        switch leading {
        case .artwork(let artwork):
            CoverImage(artwork: artwork, size: TrackRowStyle.artwork, cornerRadius: TrackRowStyle.artworkRadius)
                .opacity(muted ? 0.5 : 1)
                .overlay {
                    if resolving {
                        ZStack {
                            Color.black.opacity(0.5)
                            ProgressView()
                        }
                        .clipShape(RoundedRectangle(cornerRadius: TrackRowStyle.artworkRadius))
                    } else if playback.isCurrent {
                        ZStack {
                            Color.black.opacity(TrackRowStyle.artworkShade)
                            NowPlayingDot(playing: playback == .playing)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: TrackRowStyle.artworkRadius))
                    }
                }
                .accessibilityHidden(true)
        case .number(let number):
            Group {
                if resolving {
                    ProgressView().controlSize(.small)
                } else if playback.isCurrent {
                    NowPlayingDot(playing: playback == .playing)
                } else {
                    Text("\(number)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: TrackRowStyle.numberWidth)
            .accessibilityHidden(true)
        }
    }
}

private extension TrackRowLeading {
    var isNumber: Bool {
        if case .number = self { true } else { false }
    }
}

/// Жёлтая точка играющей строки: пока играет — мягко дышит, на паузе (и с «Уменьшением движения») — стоит.
struct NowPlayingDot: View {
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let dot = Circle()
            .fill(Color.accentColor)
            .frame(width: TrackRowStyle.dot, height: TrackRowStyle.dot)
        if playing && !reduceMotion && scenePhase == .active {
            dot.phaseAnimator([false, true]) { content, expanded in
                content
                    .scaleEffect(expanded ? 1.2 : 0.8)
                    .opacity(expanded ? 1 : 0.7)
            } animation: { _ in
                .easeInOut(duration: 0.8)
            }
        } else {
            dot
        }
    }
}

/// «⋯» строки: серое, зона 44 pt, меню — `items`.
struct RowMenuButton<Items: View>: View {
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu {
            items()
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: TrackRowStyle.hit, height: TrackRowStyle.hit)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.borderless)
        .tint(Color.secondary)
        .accessibilityLabel("Ещё")
    }
}

extension View {
    /// Список треков: plain, чёрный фон, без разделителей (строки `TrackListRow` снимают свои сами).
    func trackListStyle() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.black)
    }

    /// Любая строка списка треков, кроме `TrackListRow` (ошибка, подсказка, переход к альбому): без разделителя, на чёрном.
    func trackListItem() -> some View {
        listRowSeparator(.hidden)
            .listRowBackground(Color.black)
            .listRowInsets(EdgeInsets(top: 8, leading: TrackRowStyle.leadingInset, bottom: 8,
                                      trailing: TrackRowStyle.leadingInset))
    }
}
