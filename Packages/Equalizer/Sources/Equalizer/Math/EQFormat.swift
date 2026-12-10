import Foundation

/// Числа для подписей: запятая и знак «−» (U+2212).
public enum EQFormat {
    public static let minus = "\u{2212}"

    /// "−10,6", "+6,2" (plus), "0".
    public static func number(_ x: Double, digits: Int = 1, plus: Bool = false) -> String {
        let scale = pow(10, Double(digits))
        let rounded = (x * scale).rounded() / scale
        if rounded == 0 { return "0" }
        let body = String(format: "%.\(digits)f", abs(rounded)).replacingOccurrences(of: ".", with: ",")
        return (rounded < 0 ? minus : (plus ? "+" : "")) + body
    }

    /// "−10,6 дБ", "+6,2 дБ".
    public static func db(_ x: Double, digits: Int = 1) -> String { number(x, digits: digits, plus: true) + " дБ" }

    /// Шаг громкости из 16: 0,375 → 6.
    public static func volumeStep(_ volume: Float) -> Int { Int((Double(volume) * 16).rounded()) }

    /// "Громкость как без эквалайзера · тонкомпенсация +6,2 дБ (громкость 6/16)": преамп считает tap по треку
    /// (авто-громкость), постоянного числа у него нет.
    public static func caption(loudnessDB: Double, volume: Float) -> String {
        var text = "Громкость как без эквалайзера"
        if number(loudnessDB) != "0" {
            text += " · тонкомпенсация \(db(loudnessDB)) (громкость \(volumeStep(volume))/16)"
        }
        return text
    }

    /// До двух знаков без хвостовых нулей: 0,05; 0,2; 8.
    public static func compact(_ x: Double) -> String {
        var text = number(x, digits: 2)
        while text.contains(","), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(",") { text.removeLast() }
        return text
    }

    /// Значение полосы: "+3", "−2,5", "0".
    public static func gain(_ x: Double) -> String {
        var text = number(x, digits: 1, plus: true)
        if text.hasSuffix(",0") { text.removeLast(2) }
        return text
    }

    /// "Q 1,41", "Q 8".
    public static func q(_ x: Double) -> String { "Q " + compact(x) }

    /// VoiceOver полосы: "125 герц, плюс 3 децибела".
    public static func spokenBand(hz: Double, gainDB: Double) -> String { spokenHz(hz) + ", " + spokenDB(gainDB) }

    /// "125 герц", "31,5 герца", "1 килогерц", "11,3 килогерца".
    public static func spokenHz(_ f: Double) -> String {
        f >= 1000 ? counted(f / 1000, "килогерц", "килогерца", "килогерц")
            : counted(f, "герц", "герца", "герц")
    }

    /// "плюс 3 децибела", "минус 2,5 децибела", "0 децибел".
    public static func spokenDB(_ x: Double) -> String {
        let rounded = (x * 10).rounded() / 10
        let body = counted(abs(rounded), "децибел", "децибела", "децибел")
        return rounded > 0 ? "плюс " + body : rounded < 0 ? "минус " + body : body
    }

    /// Число до десятых и слово в нужной форме: 1 децибел, 3 децибела, 12 децибел, 2,5 децибела.
    private static func counted(_ x: Double, _ one: String, _ few: String, _ many: String) -> String {
        let tenths = (x * 10).rounded()
        guard tenths.truncatingRemainder(dividingBy: 10) == 0 else {
            return number(tenths / 10, digits: 1) + " " + few                   // дробное — родительный единственного
        }
        let n = Int(tenths / 10)
        let word = n % 10 == 1 && n % 100 != 11 ? one
            : (2...4).contains(n % 10) && !(12...14).contains(n % 100) ? few : many
        return "\(n) \(word)"
    }

    /// "105 Гц", "2,4 кГц".
    public static func hz(_ f: Double) -> String {
        f >= 1000 ? number(f / 1000, digits: f.truncatingRemainder(dividingBy: 1000) == 0 ? 0 : 1) + " кГц"
            : number(f, digits: 0) + " Гц"
    }

    /// Подпись под ползунками схемы five: «Подобрано 7 дек: выбран в 3 из 3»; без проверки — «Подобрано 7 дек».
    /// Не подбор поиском по линии — nil.
    public static func lineTestCaption(_ record: TestRecord, timeZone: TimeZone = .current) -> String? {
        guard record.axes == "line5", record.applied != false else { return nil }   // откатили — на ползунках прежний вкус
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let months = ["янв", "фев", "мар", "апр", "мая", "июн", "июл", "авг", "сен", "окт", "ноя", "дек"]
        let date = calendar.dateComponents([.day, .month], from: record.at)
        var text = "Подобрано \(date.day ?? 1) \(months[(date.month ?? 1) - 1])"
        if let validation = record.validation, !validation.isEmpty {
            text += ": выбран в \(validation.filter(\.pickedNew).count) из \(validation.count)"
        }
        return text
    }
}
