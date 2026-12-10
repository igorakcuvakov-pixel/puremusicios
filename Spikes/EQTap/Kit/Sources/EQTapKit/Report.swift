import Foundation

/// Строка результата: «S10.1 M1_framesA=144123 PASS». verdict nil — только информация.
public struct S10Line: Codable, Sendable, CustomStringConvertible {
    public let id: String
    public let metric: String
    public let value: String
    public let verdict: String?

    public init(_ id: String, _ metric: String, _ value: String, _ pass: Bool?) {
        self.id = id
        self.metric = metric
        self.value = value
        self.verdict = pass.map { $0 ? "PASS" : "FAIL" }
    }

    public var description: String { "\(id) \(metric)=\(value)" + (verdict.map { " \($0)" } ?? "") }
}

public enum S10Report {
    public static func emit(_ lines: [S10Line]) {
        for line in lines { print("S10RESULT \(line)") }
    }

    struct File: Codable {
        let platform: String
        let date: String
        let lines: [S10Line]
        let done: Bool
    }

    public static func write(_ lines: [S10Line], platform: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = File(platform: platform, date: Date().formatted(.iso8601), lines: lines, done: true)
        try encoder.encode(file).write(to: url, options: .atomic)
    }
}

func f(_ x: Double, _ digits: Int = 2) -> String { String(format: "%.\(digits)f", x) }
