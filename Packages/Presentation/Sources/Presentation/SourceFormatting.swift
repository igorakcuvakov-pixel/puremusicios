import Core
import Sourcing

extension Formatting {
    /// Долгое нажатие на строке поиска (решение пользователя: откуда трек — только по запросу):
    /// «Файл: Internet Archive · FLAC», «Поток: YouTube Music · AAC ≈ 129». Неоткуда — так и сказано.
    public static func sourceLines(save: SourceOffer?, stream: SourceOffer?) -> [String] {
        let file = save.flatMap { offer in offer.saveQuality.map { "Файл: \(offer.provider.displayName) · \($0.label)" } }
        let play = stream.flatMap { offer in offer.streamQuality.map { "Поток: \(offer.provider.displayName) · \($0.label)" } }
        return [file ?? "Файл: сохранить неоткуда", play ?? "Поток: слушать неоткуда"]
    }

    /// «⋯» плеера: «Источник: Internet Archive» у трека библиотеки, «Источник: Jamendo · поток» у потока.
    public static func sourceLine(provider: Provider, isStream: Bool) -> String {
        "Источник: \(provider.displayName)" + (isStream ? " · поток" : "")
    }
}
