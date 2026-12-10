import SwiftUI
import UIKit
import Downloader
import Library
import Presentation
import Sourcing

/// Страница альбома в духе Spotify и Яндекс Музыки: крупная обложка, название, исполнитель (тап — его страница),
/// «Альбом · 1997 · 12 треков · 53 мин», «Слушать» и «Скачать альбом» / «Остановить», нумерованный треклист.
struct AlbumView: View {
    let route: Route
    let model: AlbumModel
    /// Название в навигации появляется, когда шапка уехала под неё.
    @State private var headerHidden = false

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ProgressView("Собираю альбом…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .notFound:
                ContentUnavailableView("Альбом не найден на YouTube Music", systemImage: "square.stack")
            case .failed(let message):
                ContentUnavailableView {
                    Label(message, systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Повторить") { route.retry() }
                        .buttonStyle(.bordered)
                }
            case .loaded(let details):
                AlbumPage(details: details, model: model, headerHidden: $headerHidden)
            }
        }
        .navigationTitle(headerHidden ? loadedTitle : "")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var loadedTitle: String {
        if case .loaded(let details) = model.state { return details.ref.title }
        return ""
    }
}

/// Загруженный альбом: шапка, кнопки, треклист. Ход загрузок читают кнопки и строки сами — страница целиком
/// на каждый шаг загрузки не перерисовывается.
private struct AlbumPage: View {
    let details: AlbumDetails
    let model: AlbumModel
    @Binding var headerHidden: Bool
    @Environment(AppModel.self) private var app
    /// Средний цвет обложки — подложка шапки.
    @State private var tint: Color?

    var body: some View {
        // Треки альбома, которые уже в библиотеке: тем же видео или тем же названием (скачан раньше другим видео).
        let matched = LibraryMatch.tracks(for: details, in: app.libraryTracks)
        let unavailable = details.tracks.count { $0.candidate == nil }
        ScrollView {
            VStack(spacing: 0) {
                header
                AlbumActions(details: details, matched: matched)
                    .padding(.top, 22)
                    .padding(.horizontal, 20)
                LazyVStack(spacing: 0) {
                    ForEach(details.tracks) { track in
                        AlbumTrackRow(track: track, saved: matched[track.number]) {
                            tap(track, matched: matched)
                        }
                    }
                }
                .padding(.top, 18)
                if unavailable > 0 {
                    Text(unavailable == details.tracks.count
                         ? "Ни одного трека этого альбома нет на YouTube"
                         : "Треки серым — их нет на YouTube, скачать их нельзя")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .padding(.top, 16)
                }
            }
            .padding(.bottom, 32)
            // Подложка едет вместе с шапкой; сверху с запасом — на оттяжку вниз.
            .background(alignment: .top) { backdrop }
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > 360
        } action: { _, hidden in
            headerHidden = hidden
        }
        .task(id: details.coverURL ?? details.ref.thumbnailURL) { await loadTint() }
        // План 28: «Поделиться» — ссылка на альбом, список текстом, карточка.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareToolbarButton { CollectionShareRequest(.album(details)) }
            }
        }
    }

    /// Скачанный трек — играть скачанные треки альбома с него; остальные — слушать потоком.
    private func tap(_ track: AlbumTrack, matched: [Int: LibraryTrack]) {
        if matched[track.number] != nil {
            AlbumActions.play(details, matched: matched, from: track.number, app: app)
        } else if let candidate = track.candidate {
            app.listen(candidate)
        }
    }

    // MARK: - Шапка

    private var header: some View {
        VStack(spacing: 0) {
            AlbumArtwork(cover: details.coverURL, fallback: details.ref.thumbnailURL)
                .frame(maxWidth: 290)
                .padding(.horizontal, 52)
                .padding(.top, 8)
            Text(details.ref.title)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.top, 24)
            if let artist = details.artist ?? details.ref.artist {
                Button {
                    app.openArtist(details.artistBrowseID.map { .browseID($0, name: artist) } ?? .name(artist))
                } label: {
                    HStack(spacing: 4) {
                        Text(artist).lineLimit(1)
                        Image(systemName: "chevron.right").font(.footnote.weight(.bold)).opacity(0.6)
                    }
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Открыть исполнителя")
                .padding(.top, 4)
            }
            Text(model.subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 6)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Подложка

    /// Цвет обложки сверху (и выше края — на оттяжку), к середине шапки уходит в фон.
    private var backdrop: some View {
        let base = Color(uiColor: .systemBackground)
        let color = tint ?? Color(white: 0.22)
        return LinearGradient(stops: [
            .init(color: color, location: 0),
            .init(color: color, location: 0.4),
            .init(color: color.opacity(0.45), location: 0.68),
            .init(color: base, location: 1),
        ], startPoint: .top, endPoint: .bottom)
        .frame(height: 1_050)
        .offset(y: -420)
    }

    private func loadTint() async {
        guard let url = details.coverURL ?? details.ref.thumbnailURL,
              let image = await app.covers.load(.remote(url), variant: .full) else { return }
        let color = await Task.detached(priority: .utility) { AlbumTint.color(of: image) }.value
        guard let color else { return }
        withAnimation(.easeOut(duration: 0.5)) { tint = color }
    }
}

/// «Слушать» и «Скачать альбом» / «Остановить» / «Альбом скачан», полоса хода и «Скачано N из M».
private struct AlbumActions: View {
    let details: AlbumDetails
    let matched: [Int: LibraryTrack]
    @Environment(AppModel.self) private var app

    var body: some View {
        let board = app.board
        let saved = { (track: AlbumTrack) in
            matched[track.number] != nil || (track.candidate.map(board.isSaved) ?? false)
        }
        let status = { (candidate: Candidate) in board.status(of: candidate) }
        let progress = AlbumProgress(tracks: details.tracks, saved: saved, status: status)
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    Self.play(details, matched: matched, from: nil, app: app)
                } label: {
                    Label("Слушать", systemImage: "play.fill")
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .disabled(matched.isEmpty)
                .accessibilityHint(matched.isEmpty ? "Сначала скачай альбом" : "Играть скачанные треки по порядку")

                Button {
                    switch progress.action {
                    case .download:
                        board.saveAll(AlbumProgress.missing(details.tracks, saved: saved, status: status), group: group)
                    case .stop:
                        stop()
                    case .complete:
                        break
                    }
                } label: {
                    mainLabel(progress)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .disabled(progress.action == .complete || progress.total == 0)
            }
            .controlSize(.large)
            statusLine(progress)
        }
        .animation(.default, value: progress.action)
    }

    private var group: String { "album:" + details.ref.browseID }

    /// Остановить всё, что качается из альбома: группу «Скачать альбом» и одиночные ⤓ его треков.
    private func stop() {
        let board = app.board
        board.stop(group: group)
        for candidate in details.tracks.compactMap(\.candidate) where board.isActive(candidate) {
            board.stop(candidate)
        }
    }

    @ViewBuilder private func mainLabel(_ progress: AlbumProgress) -> some View {
        switch progress.action {
        case .complete:
            Label("Альбом скачан", systemImage: "checkmark.circle.fill")
        case .stop:
            Label("Остановить", systemImage: "stop.fill")
        case .download:
            Label(progress.saved > 0 ? "Докачать" : "Скачать альбом", systemImage: "arrow.down.circle")
        }
    }

    /// Под кнопками: «Скачано N из M» с полосой хода, пока качается; что не скачалось или остановлено.
    @ViewBuilder private func statusLine(_ progress: AlbumProgress) -> some View {
        if progress.active > 0 {
            VStack(spacing: 6) {
                ProgressView(value: progress.fraction)
                    .tint(.white)
                    .animation(.linear(duration: 0.25), value: progress.fraction)
                Text("Скачано \(progress.saved) из \(progress.total)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        } else if !progress.isComplete, progress.saved > 0 {
            Text("Скачано \(progress.saved) из \(progress.total)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        if progress.active == 0, progress.failed > 0 {
            Text("Не скачалось: \(progress.failed) — нажми «Докачать»")
                .font(.footnote)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
        } else if progress.active == 0, progress.stopped > 0 {
            Text("Остановлено: \(progress.stopped) — «Докачать» продолжит")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    /// Скачанные треки альбома по порядку треклиста, с трека number (или с первого).
    static func play(_ details: AlbumDetails, matched: [Int: LibraryTrack], from number: Int?, app: AppModel) {
        var seen = Set<String>()
        let list = details.tracks.compactMap { matched[$0.number] }.filter { seen.insert($0.id).inserted }
        guard !list.isEmpty else { return }
        let start = number.flatMap { matched[$0] }.flatMap { track in list.firstIndex { $0.id == track.id } } ?? 0
        app.play(list, startAt: start)
    }
}

/// Строка треклиста: номер (играет — жёлтая точка и подложка), название, длительность, состояние сохранения.
/// Своё состояние (загрузка, поток, плеер) строка читает сама.
private struct AlbumTrackRow: View {
    let track: AlbumTrack
    /// Этот трек уже в библиотеке (LibraryMatch).
    let saved: LibraryTrack?
    let onTap: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let candidate = track.candidate
        let unavailable = candidate == nil
        let player = app.player
        let playing: Bool = {
            if let saved, player.current?.id == saved.id, player.nowPlaying?.isStream == false { return true }
            guard let candidate, let info = player.nowPlaying else { return false }
            return info.isStream ? info.id == candidate.id : player.current?.sourceKey == candidate.id
        }()
        let resolving = candidate != nil && app.listening.pending?.id == candidate?.id
        TrackListRow(leading: .number(track.number), title: track.title,
                     playback: TrackRowPlayback(current: playing, isPlaying: player.isPlaying),
                     resolving: resolving, dimmed: unavailable, action: unavailable ? nil : onTap) {
            caption(candidate)
        } trailing: {
            HStack(spacing: 0) {
                if let seconds = track.durationSeconds {
                    Text(Formatting.duration(seconds))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let candidate {
                    SaveControl(candidate: candidate, savedOverride: saved != nil ? true : nil)
                        .frame(width: TrackRowStyle.hit, height: TrackRowStyle.hit)
                } else {
                    Color.clear.frame(width: TrackRowStyle.hit, height: TrackRowStyle.hit)
                }
            }
        }
        .accessibilityHint(unavailable ? "" : (saved != nil ? "Играть альбом с этого трека" : "Слушать без сохранения"))
        .contextMenu {
            if let candidate {
                CandidateMenuItems(candidate: candidate, saved: saved)
            }
        }
    }

    @ViewBuilder private func caption(_ candidate: Candidate?) -> some View {
        if let candidate {
            if let error = app.listening.error(for: candidate) {
                Text(error).font(TrackRowStyle.subtitleFont).foregroundStyle(.red).lineLimit(2)
            } else if saved == nil, SaveCaption.speaks(app.board.entry(for: candidate.id).status) {
                SaveCaption(candidate: candidate)
            } else if let artist = track.artist {
                // Сборник: у трека свой исполнитель.
                Text(artist).font(TrackRowStyle.subtitleFont).foregroundStyle(.secondary).lineLimit(1)
            } else if track.matchedBySearch {
                // Не официальное аудио альбома, а лучшее совпадение из поиска «Песни».
                Text("найден поиском").font(TrackRowStyle.subtitleFont).foregroundStyle(.secondary)
            }
        } else {
            Text("нет на YouTube").font(TrackRowStyle.subtitleFont).foregroundStyle(.secondary)
        }
    }
}

/// Обложка альбома: 1200 px, пока она грузится — миниатюра из поиска (уже в кэше), иначе нота.
private struct AlbumArtwork: View {
    let cover: URL?
    let fallback: URL?
    @Environment(AppModel.self) private var app

    var body: some View {
        let image = cover.flatMap { app.covers.image(.remote($0), variant: .full) }
            ?? fallback.flatMap { app.covers.image(.remote($0), variant: .thumbnail) }
        Color(white: 0.18)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").font(.system(size: 56)).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.5), radius: 28, y: 14)
            .task(id: CoverRequest(artwork: cover.map { .remote($0) },
                                   evictions: cover.map { app.covers.evictions(.remote($0), variant: .full) } ?? 0)) {
                if let fallback { await app.covers.load(.remote(fallback), variant: .thumbnail) }
                if let cover { await app.covers.load(.remote(cover), variant: .full) }
            }
            .accessibilityHidden(true)
    }
}

/// Средний цвет обложки, приглушённый до тёмной подложки, на которой читается белый текст.
private enum AlbumTint {
    nonisolated static func color(of image: UIImage) -> Color? {
        guard let cgImage = image.cgImage else { return nil }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        // Яркие пиксели весят больше серых: у светлой обложки с синим пятном подложка синяя, а не серая.
        var red = 0.0, green = 0.0, blue = 0.0, total = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let (r, g, b) = (Double(pixels[index]) / 255, Double(pixels[index + 1]) / 255, Double(pixels[index + 2]) / 255)
            let (high, low) = (max(r, g, b), min(r, g, b))
            let saturation = high > 0 ? (high - low) / high : 0
            let weight = 0.05 + saturation * saturation
            red += r * weight
            green += g * weight
            blue += b * weight
            total += weight
        }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        UIColor(red: red / total, green: green / total, blue: blue / total, alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        return Color(hue: hue, saturation: min(1, saturation * 1.15), brightness: min(max(brightness, 0.38), 0.62))
    }
}
