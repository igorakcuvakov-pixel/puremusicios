import AVFoundation
import SwiftUI
import Downloader
import Library
import Player
import Presentation
import Sourcing

/// «Скачать из другого источника…» из меню трека (решение пользователя 2026-12-08: заменить цензурную версию из Яндекса):
/// строка «Сейчас», ручной запрос, кандидаты всех источников лучшим вперёд с пометками «без цензуры» / «цензура?»,
/// отрывок 15 с из середины (тап — играет, второй тап — молчит), «Скачать этот» — звук трека заменяется, ход в «Загрузках».
struct AltSourceSheet: View {
    let subject: AltSubject
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: AltSourceModel?
    @State private var preview: AltPreviewPlayer?

    var body: some View {
        NavigationStack {
            Group {
                if let model, let preview {
                    AltSourceList(model: model, preview: preview)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Другой источник")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .onAppear {
            guard model == nil else { return }
            let made = app.altSourceModel(for: subject)
            model = made
            preview = app.altPreview()
            made.search()
        }
        .onDisappear { preview?.close() }
    }
}

private struct AltSourceList: View {
    @Bindable var model: AltSourceModel
    let preview: AltPreviewPlayer

    var body: some View {
        List {
            currentSection
            querySection
            if let message = model.refusal {
                Section { Text(message).foregroundStyle(.red) }
            } else if let message = model.outcome {
                Section { Text(message).foregroundStyle(model.succeeded ? Color.green : Color.red) }
            }
            resultsSection
        }
        .scrollDismissesKeyboard(.immediately)
    }

    // MARK: - Сейчас

    private var currentSection: some View {
        Section("Сейчас") {
            HStack(spacing: 12) {
                if case .saved(let track) = model.subject {
                    CoverImage(sha256: track.coverSHA256, size: 52)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.subject.title).font(.headline).lineLimit(2)
                    Text(model.subject.artist ?? "Неизвестный исполнитель")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Text(model.currentDetails)
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    HStack(spacing: 6) {
                        AltBadgeChip(text: "сейчас", tint: .accentColor)
                        if let badge = model.currentBadge {
                            AltBadgeChip(badge: badge)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Запрос

    private var querySection: some View {
        Section {
            HStack {
                TextField("Исполнитель и название", text: $model.query)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .onSubmit { model.search() }
                Button {
                    model.search()
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .disabled(model.query.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityLabel("Искать")
            }
        } footer: {
            Text("Ищу у всех включённых источников. Можно уточнить: другое написание, «explicit», альбом.")
        }
    }

    // MARK: - Варианты

    @ViewBuilder private var resultsSection: some View {
        Section {
            switch model.phase {
            case .idle, .searching:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Ищу…").foregroundStyle(.secondary)
                }
            case .failed(let message):
                Text(message).foregroundStyle(.red)
            case .done:
                if model.rows.isEmpty {
                    Text("Других версий не нашлось — попробуй поменять запрос").foregroundStyle(.secondary)
                }
                ForEach(model.rows, id: \.id) { row in
                    AltCandidateRow(row: row, model: model, preview: preview)
                }
            }
        } header: {
            Text("Варианты")
        } footer: {
            if model.phase == .done, !model.failures.isEmpty || model.skippedNote != nil {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.failures, id: \.self) { Text($0) }
                    if let note = model.skippedNote { Text(note) }
                }
            }
        }
    }
}

/// Строка кандидата: ▶ отрывок, название, исполнитель, «источник · качество · длительность (+0:03)», пометки,
/// ход загрузки и «Скачать этот».
private struct AltCandidateRow: View {
    let row: AltCandidate
    let model: AltSourceModel
    let preview: AltPreviewPlayer

    var body: some View {
        let status = model.status(of: row)
        HStack(alignment: .center, spacing: 10) {
            previewButton
            VStack(alignment: .leading, spacing: 3) {
                Text(row.candidate.title).lineLimit(2)
                Text(AltSourceModel.artist(row))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Text(AltSourceModel.details(row))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(2)
                if let badge = row.badge {
                    AltBadgeChip(badge: badge)
                }
                if let message = preview.failure(for: row.id) {
                    Text(message).font(.caption).foregroundStyle(.red)
                }
                caption(status)
            }
            Spacer(minLength: 0)
            trailing(status)
        }
        .padding(.vertical, 2)
    }

    private var previewButton: some View {
        Button {
            preview.toggle(row)
        } label: {
            ZStack {
                if preview.loadingID == row.id {
                    ProgressView()
                } else {
                    Image(systemName: preview.playingID == row.id ? "stop.circle.fill" : "play.circle")
                        .font(.title2)
                }
            }
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(preview.playingID == row.id || preview.loadingID == row.id
                            ? "Остановить отрывок" : "Слушать отрывок")
    }

    @ViewBuilder private func caption(_ status: SaveStatus?) -> some View {
        switch status {
        case .active(let state)?:
            Text(Formatting.stage(state)).font(.caption).foregroundStyle(.secondary)
        case .failed(let message)?:
            Text(message).font(.caption).foregroundStyle(.red)
        case .stopped?:
            Text("Остановлено").font(.caption).foregroundStyle(.secondary)
        case .done?, nil:
            EmptyView()
        }
    }

    @ViewBuilder private func trailing(_ status: SaveStatus?) -> some View {
        switch status {
        case .active(let state)?:
            StopRing(state: state) { model.stop(row) }
        case .done?:
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
                .frame(width: 40, height: 40)
                .accessibilityLabel("Скачано")
        default:
            if row.canSave {
                Button("Скачать этот") {
                    Task { await model.download(row) }
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.canDownload(row))
            }
        }
    }
}

/// Пометка строки: «без цензуры» — зелёным, «цензура?» — оранжевым, «сейчас» — акцентом.
private struct AltBadgeChip: View {
    let text: String
    let tint: Color

    init(text: String, tint: Color) {
        self.text = text
        self.tint = tint
    }

    init(badge: CensorBadge) {
        self.init(text: badge.label, tint: badge == .uncensored ? .green : .orange)
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.15), in: Capsule())
    }
}

/// Отрывок кандидата: ≈ 15 с из середины (`PreviewWindow`) своим AVPlayer'ом по ссылке, которую дал источник строки
/// (тот же путь, что прослушка; cookie не отправляются). Плеер библиотеки на паузе, пока лист открыт и отрывок
/// звучал; лист закрылся — играет дальше. Второй тап по той же строке — тишина; тап по другой — её отрывок.
@MainActor @Observable
final class AltPreviewPlayer {
    private(set) var loadingID: String?
    private(set) var playingID: String?
    private var failed: (id: String, message: String)?

    @ObservationIgnored private let player: PlayerEngine
    @ObservationIgnored private let resolve: @Sendable (Candidate) async throws -> PlayableStream
    @ObservationIgnored private var avPlayer: AVPlayer?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pausedLibrary = false

    init(player: PlayerEngine, resolve: @escaping @Sendable (Candidate) async throws -> PlayableStream) {
        self.player = player
        self.resolve = resolve
    }

    /// Причина, по которой отрывок строки не заиграл.
    func failure(for id: String) -> String? {
        failed?.id == id ? failed?.message : nil
    }

    func toggle(_ row: AltCandidate) {
        if loadingID == row.id || playingID == row.id {
            stop()
        } else {
            start(row)
        }
    }

    /// Отрывок молчит; плеер библиотеки — нет (его вернёт `close`).
    func stop() {
        task?.cancel()
        task = nil
        avPlayer?.pause()
        avPlayer = nil
        loadingID = nil
        playingID = nil
    }

    /// Лист закрылся: отрывок молчит, плеер библиотеки играет дальше, если его остановил отрывок.
    func close() {
        stop()
        if pausedLibrary {
            pausedLibrary = false
            player.resume()
        }
    }

    private func start(_ row: AltCandidate) {
        stop()
        failed = nil
        if player.isPlaying {
            player.pause()
            pausedLibrary = true
        }
        let id = row.id
        let candidate = row.candidate
        let resolve = self.resolve
        loadingID = id
        task = Task { [weak self] in
            do {
                let stream = try await resolve(candidate)
                try Task.checkCancellation()
                // Cookie не отправляем: пустой список вместо общего хранилища приложения (как у плеера).
                let asset = AVURLAsset(url: stream.url, options: [AVURLAssetHTTPCookiesKey: [HTTPCookie]()])
                guard try await asset.load(.isPlayable) else { throw PreviewProblem.notPlayable }
                try Task.checkCancellation()
                guard let self else { return }
                let from = PreviewWindow.start(duration: stream.durationSeconds
                                                   ?? candidate.durationSeconds.map(Double.init))
                let item = AVPlayerItem(asset: asset)
                item.forwardPlaybackEndTime = CMTime(seconds: from + PreviewWindow.seconds, preferredTimescale: 600)
                let avPlayer = AVPlayer(playerItem: item)
                if from > 0 {
                    // Перемотка до игры: AVPlayer заиграет, когда она дойдёт (ответ не нужен).
                    avPlayer.seek(to: CMTime(seconds: from, preferredTimescale: 600), toleranceBefore: .zero,
                                  toleranceAfter: .zero, completionHandler: { _ in })
                }
                avPlayer.play()
                self.avPlayer = avPlayer
                loadingID = nil
                playingID = id
                try await Self.waitForEnd(item, from: from)
                if playingID == id { stop() }
            } catch is CancellationError {
            } catch {
                guard let self, loadingID == id || playingID == id else { return }
                stop()
                failed = (id, (error as? PreviewProblem)?.errorDescription ?? ErrorText.stream(error))
            }
        }
    }

    /// Ждать, пока отрывок доиграет (или не заиграет совсем): сбой элемента — ошибкой, не дождались — молча.
    private static func waitForEnd(_ item: AVPlayerItem, from: Double) async throws {
        let deadline = ContinuousClock.now + .seconds(PreviewWindow.seconds + 30)   // запас на подгрузку
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(400))
            if item.status == .failed { throw item.error ?? PreviewProblem.notPlayable }
            if item.currentTime().seconds >= from + PreviewWindow.seconds - 0.3 { return }
        }
    }
}

private enum PreviewProblem: LocalizedError {
    case notPlayable

    var errorDescription: String? { "Отрывок не играет — источник не отдал звук" }
}
