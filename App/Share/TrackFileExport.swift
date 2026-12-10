import SwiftUI
import Core
import Library
import Packer
import Presentation

/// «Поделиться» → «Файл M4A» (план 28): сборка M4A из файла сохранённого трека — ход, «Отменить», честная ошибка.
/// Готовый файл лежит в `Caches/Share/<uuid>/` и уходит в системный лист; закрыли лист — его убирают.
@MainActor @Observable
final class TrackFileExport {
    enum Phase: Equatable {
        case idle
        case running(Double)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = phase { true } else { false }
    }

    /// Собрать M4A; готово — `ready` с путём файла (дальше им владеет системный лист).
    func start(_ track: LibraryTrack, paths: StoragePaths, files: ShareFiles, fileName: String,
               ready: @escaping @MainActor (URL) -> Void) {
        guard !isRunning else { return }
        let source = paths.url(forRelativePath: track.fileRelativePath)
        guard FileManager.default.fileExists(atPath: source.path(percentEncoded: false)) else {
            phase = .failed("Файл не собрался: файла трека нет на iPhone")
            return
        }
        let metadata = M4AMetadata(title: track.title, artist: track.artistName, album: track.albumTitle,
                                   artwork: track.coverSHA256.map { paths.coverURL(sha256: $0) })
        phase = .running(0)
        task = Task { [weak self] in
            var target: URL?
            do {
                let url = try files.prepare(fileName: fileName + ".m4a")
                target = url
                try await M4AExporter.export(source: source, to: url, metadata: metadata) { [weak self] value in
                    Task { @MainActor [weak self] in self?.advance(value) }
                }
                self?.phase = .idle
                ready(url)
            } catch {
                if let target { files.discard(target) }
                if error is CancellationError {
                    self?.phase = .idle
                } else {
                    let reason = (error as? M4AExportError)?.messageRU ?? ErrorText.reason(error)
                    self?.phase = .failed("Файл не собрался: \(reason)")
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if isRunning { phase = .idle }
    }

    private func advance(_ value: Double) {
        if case .running(let old) = phase, value > old { phase = .running(value) }
    }

    /// ≈ размер M4A: 256 кбит/с × длительность.
    static func estimatedBytes(durationMs: Int) -> Int64 {
        Int64(durationMs) * Int64(M4AExporter.bitRate) / 8 / 1_000
    }
}

/// Строка «Файл M4A»: кнопка, ход с «Отменить» или ошибка с повтором.
struct TrackFileRow: View {
    let export: TrackFileExport
    let durationMs: Int
    let start: () -> Void

    var body: some View {
        switch export.phase {
        case .running(let value):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Собираю файл… \(Int((value * 100).rounded())) %")
                        .monospacedDigit()
                    Spacer()
                    Button("Отменить") { export.cancel() }
                        .buttonStyle(.borderless)
                }
                ProgressView(value: value)
            }
            .padding(.vertical, 4)
        case .idle, .failed:
            Button(action: start) {
                ShareOptionLabel(title: "Файл M4A",
                                 subtitle: "AAC 256 кбит/с · ≈ \(Formatting.storage(bytes: TrackFileExport.estimatedBytes(durationMs: durationMs))) · с обложкой и тегами",
                                 systemImage: "doc.richtext")
            }
            if case .failed(let message) = export.phase {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }
}
