import Foundation
import Observation
import Core
import Downloader

/// Импорт своих файлов из «Моё»: файлы по одному, итог — одной строкой, когда разобраны все.
@MainActor @Observable
public final class ImportModel {
    public private(set) var isImporting = false
    /// «Добавлено 2 · уже были 1 · не получилось 1: …»; nil — показывать нечего.
    public private(set) var summary: String?

    @ObservationIgnored private let importer: any FileImporting
    @ObservationIgnored private var pending: [URL] = []
    @ObservationIgnored private var outcomes: [ImportOutcome] = []
    @ObservationIgnored private var runner: Task<Void, Never>?

    public init(importer: any FileImporting) {
        self.importer = importer
    }

    /// Файлы — в очередь; очередь стоит — запустить.
    public func enqueue(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        pending += urls
        guard runner == nil else { return }
        isImporting = true
        summary = nil
        runner = Task { await self.drain() }
    }

    public func clearSummary() {
        summary = nil
    }

    /// Сбой до импорта (выбор файлов не открылся) — тоже итогом.
    public func report(_ text: String) {
        summary = text
    }

    /// Для тестов: дождаться, пока очередь опустеет.
    func waitUntilIdle() async {
        await runner?.value
    }

    private func drain() async {
        while !pending.isEmpty {
            let url = pending.removeFirst()
            outcomes.append(await importer.importFile(url))
        }
        summary = Self.summarize(outcomes)
        outcomes = []
        isImporting = false
        runner = nil
    }

    /// «Добавлено 1 · уже были 1 · не получилось 1: Этот формат не поддерживается»; причины без повторов.
    public nonisolated static func summarize(_ outcomes: [ImportOutcome]) -> String {
        var added = 0
        var already = 0
        var reasons: [String] = []
        var failed = 0
        for outcome in outcomes {
            switch outcome {
            case .added: added += 1
            case .alreadyThere: already += 1
            case .failed(let failure):
                failed += 1
                let reason = failure.messageRU(provider: .fileImport)
                if !reasons.contains(reason) { reasons.append(reason) }
            }
        }
        var parts: [String] = []
        if added > 0 { parts.append("добавлено \(added)") }
        if already > 0 { parts.append("уже были \(already)") }
        if failed > 0 { parts.append("не получилось \(failed): " + reasons.joined(separator: "; ")) }
        guard !parts.isEmpty else { return "Ничего не добавлено" }
        let text = parts.joined(separator: " · ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
