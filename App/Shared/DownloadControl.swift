import SwiftUI
import Downloader
import Presentation
import Sourcing

/// Кольцо хода загрузки со «стопом» внутри, как в Apple Music: тап — остановить.
/// В очереди — тихое пунктирное кольцо; ищется поток или размер неизвестен — бегущая дуга; дальше — доля готовности.
struct StopRing: View {
    let state: DownloadState
    let onStop: () -> Void
    var diameter: CGFloat = 24

    var body: some View {
        Button(action: onStop) {
            ZStack {
                ring
                RoundedRectangle(cornerRadius: diameter * 0.06, style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: diameter * 0.32, height: diameter * 0.32)
            }
            .frame(width: diameter, height: diameter)
            .frame(width: 40, height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Остановить")
        .accessibilityValue(Formatting.stage(state))
    }

    @ViewBuilder private var ring: some View {
        let line = StrokeStyle(lineWidth: 2.2, lineCap: .round)
        switch state {
        case .queued:
            Circle().stroke(Color.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 2.2, dash: [2.4, 3.2]))
        default:
            let fraction = AlbumProgress.fraction(state) ?? 0
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 2.2)
                if fraction <= 0.05 {
                    SpinningArc(style: line)
                } else {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(Color.accentColor, style: line)
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.25), value: fraction)
                }
            }
        }
    }
}

/// Дуга, бегущая по кругу: ждём ответа без доли. С «Уменьшением движения» — стоит.
private struct SpinningArc: View {
    let style: StrokeStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1
            Circle()
                .trim(from: 0, to: 0.28)
                .stroke(Color.accentColor, style: style)
                .rotationEffect(.degrees(reduceMotion ? -90 : turn * 360))
        }
    }
}

/// Правый край строки кандидата: ⤓ скачать, кольцо со стопом, ✓ скачано, ↻ повторить. Строка читает только
/// свою запись доски: ход загрузки одного трека не перерисовывает остальные.
struct SaveControl: View {
    let candidate: Candidate
    /// Скачан по другому признаку (тот же трек другим видео — LibraryMatch); nil — правило доски.
    var savedOverride: Bool?
    @Environment(AppModel.self) private var app
    @Environment(\.onSearchInteract) private var onSearchInteract

    var body: some View {
        let board = app.board
        let status = board.entry(for: candidate.id).status
        if savedOverride ?? board.isSaved(candidate) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
                .frame(width: 40, height: 40)
                .accessibilityLabel("Скачано")
        } else if case .active(let state) = status {
            StopRing(state: state) { board.stop(candidate) }
        } else if case .failed = status {
            iconButton("arrow.clockwise.circle", label: "Повторить", tint: .accentColor)
        } else {
            iconButton("arrow.down.circle", label: "Скачать", tint: .secondary)
        }
    }

    private func iconButton(_ symbol: String, label: String, tint: Color) -> some View {
        Button {
            onSearchInteract?(.online(candidate))
            app.board.save(candidate)
        } label: {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Подпись про сохранение под названием: причина сбоя, «Остановлено», этап загрузки. В очереди — молчит:
/// пунктирное кольцо справа говорит то же, а десяток подписей — шум.
struct SaveCaption: View {
    let candidate: Candidate
    @Environment(AppModel.self) private var app

    var body: some View {
        switch app.board.entry(for: candidate.id).status {
        case .failed(let message)?:
            Text(message).font(.caption).foregroundStyle(.red)
        case .stopped?:
            Text("Остановлено").font(.caption).foregroundStyle(.secondary)
        case .active(let state)? where state != .queued:
            Text(Formatting.stage(state)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        default:
            EmptyView()
        }
    }

    /// Есть ли что сказать про это состояние (сбой, «Остановлено», этап после очереди).
    static func speaks(_ status: SaveStatus?) -> Bool {
        switch status {
        case .failed?, .stopped?: true
        case .active(let state)?: state != .queued
        default: false
        }
    }
}

/// Квадратная обложка по ширине ячейки (сетка «Альбомы», карусели исполнителя).
struct ArtworkSquare: View {
    let artwork: Artwork?
    var variant: CoverCache.Variant = .medium
    var cornerRadius: CGFloat = 8
    @Environment(AppModel.self) private var app

    var body: some View {
        let image = artwork.flatMap {
            app.covers.image($0, variant: variant) ?? app.covers.image($0, variant: .thumbnail)
        }
        Color(white: 0.16)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                } else {
                    Image(systemName: "music.note").font(.largeTitle).foregroundStyle(.tertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .animation(.easeOut(duration: 0.25), value: image != nil)
            // Вытеснили из памяти — новый id, загрузка заново.
            .task(id: CoverRequest(artwork: artwork,
                                   evictions: artwork.map { app.covers.evictions($0, variant: variant) } ?? 0)) {
                guard let artwork else { return }
                await app.covers.load(artwork, variant: variant)
            }
            .accessibilityHidden(true)
    }
}
