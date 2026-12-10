import Foundation

/// Проба слепой проверки (спека 2026-12-07, §4.8): соперник, отрывок, сторона x̂ на экране (0 — «1», 1 — «2»).
public struct ValidationProbe: Sendable, Equatable {
    public enum Rival: String, Sendable { case neutral, previous }

    public let rival: Rival
    public let excerpt: Int
    public let newOnSide: Int

    public init(rival: Rival, excerpt: Int, newOnSide: Int) {
        self.rival = rival
        self.excerpt = excerpt
        self.newOnSide = newOnSide
    }
}

/// Итог подбора для экрана `.done` (§3.4).
public enum LineOutcome: Sendable, Equatable {
    /// Выбран во всех N пробах — поставлен в профиль.
    case passed(of: Int)
    /// Проверки нет (N = 0): итог ≈ нейтраль — поставлен без проверки.
    case nothingNeeded
    /// Выбран в score из N; lostToPrevious — хотя бы одна проба проиграна прежнему вкусу.
    case failed(score: Int, of: Int, lostToPrevious: Bool)

    /// Текст под итогом; profileName — имя профиля выхода.
    public func message(profileName: String) -> String {
        switch self {
        case .passed(let n):
            "Новый вкус выбран в \(n) из \(n) слепых сравнений — поставлен в профиль «\(profileName)»."
        case .nothingNeeded:
            "Добавки не нужны: лучше всего звучит коррекция как есть."
        case .failed(let score, let n, true):
            "Новый вкус выбран в \(score) из \(n) — проиграл прежнему подбору. Оставлен прежний."
        case .failed(let score, let n, false):
            "Новый вкус выбран в \(score) из \(n) — разница не слышна стабильно. Оставлено как было."
        }
    }
}

extension LineSession {
    /// Итог x̂ как вкус схемы five.
    public var result: Taste { Taste(lineDB: resultDB) }

    /// Запись для `EQProfile.lastTest` (axes "line5").
    public func record(at date: Date, validation: [ValidationTrial], applied: Bool) -> TestRecord {
        let steps = answers.map { answer in
            LineStep(kind: answer.line.axis == nil ? "line" : "axis", from: LineCube.db(answer.line.from),
                     to: LineCube.db(answer.line.to), reversed: answer.line.reversed, start: answer.line.start,
                     chosen: answer.chosen, excerpts: answer.excerpts, seconds: answer.seconds, ei: answer.line.ei)
        }
        return TestRecord(at: date, axes: "line5", trials: [], controlsInconsistent: 0, confirmScore: nil, result: result,
                          lineSteps: steps, validation: validation, applied: applied)
    }

    /// Кривая вкуса в dB на 121 частоте графика (`Curve.frequencies`).
    static func curve(_ taste: Taste) -> [Double] {
        let sections = taste.sections(car: false)
        return Curve.frequencies.map { Section.responseDB(sections, at: $0) }
    }

    /// План проверки (§4.8): соперник «только коррекция», если max|T_x̂| > 0,5 dB; прежний вкус P — если P не нейтраль
    /// и max|T_x̂ − T_P| > 0,5 dB. Два соперника: против коррекции (отрывок 1), против P (2), повтор первого (3) со
    /// сменой сторон; один: он же и повтор на отрывке 2; нет — проверки нет. Сторона x̂ в пробе 1 (и против P) — случайная.
    public static func validationPlan(result: Taste, previous: Taste,
                                      using rng: inout some RandomNumberGenerator) -> [ValidationProbe] {
        let new = curve(result), old = curve(previous)
        let distinct = EQConstants.validationDistinctDB
        var rivals: [ValidationProbe.Rival] = []
        if new.map(abs).max()! > distinct { rivals.append(.neutral) }
        if old.map(abs).max()! > 1e-9, zip(new, old).map({ abs($0 - $1) }).max()! > distinct { rivals.append(.previous) }
        guard let first = rivals.first else { return [] }
        let side = Bool.random(using: &rng) ? 1 : 0
        let v1 = ValidationProbe(rival: first, excerpt: 0, newOnSide: side)
        guard rivals.count == 2 else { return [v1, ValidationProbe(rival: first, excerpt: 1, newOnSide: 1 - side)] }
        let v2 = ValidationProbe(rival: .previous, excerpt: 1, newOnSide: Bool.random(using: &rng) ? 1 : 0)
        return [v1, v2, ValidationProbe(rival: first, excerpt: 2, newOnSide: 1 - side)]
    }

    /// Заметки «у края» (§3.4): для каждой оси, где |x̂ − граница| ≤ 0,25 dB.
    public static func edgeNotes(_ db: [Double]) -> [String] {
        zip(EQConstants.lineAxes, db).compactMap { axis, x in
            if axis.range.upperBound - x <= EQConstants.lineEdgeNoteDB {
                return "\(axis.title) у края диапазона (\(EQFormat.gain(axis.range.upperBound)) дБ): "
                    + "больше в этом подборе не прибавить"
            }
            if x - axis.range.lowerBound <= EQConstants.lineEdgeNoteDB {
                return "\(axis.title) у края диапазона (\(EQFormat.gain(axis.range.lowerBound)) дБ): "
                    + "больше в этом подборе не убавить"
            }
            return nil
        }
    }

    /// «Бас +2,7 дБ · Тепло −1,2 · Присутствие +0,6 · Верх −1,2 · Воздух +0,1».
    public static func summary(_ db: [Double]) -> String {
        zip(EQConstants.lineAxes, db).enumerated().map { i, pair in
            "\(pair.0.title) " + (i == 0 ? EQFormat.db(pair.1) : EQFormat.number(pair.1, digits: 1, plus: true))
        }.joined(separator: " · ")
    }
}
