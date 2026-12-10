import Foundation

/// Константы миксапов (спека §4.6). Пределы растяжения и тона — из §3.7.
public enum MashupConstants {
    /// Внутренняя частота: клипы, сведение и рендер — 48 кГц стерео float32.
    public static let sampleRate = 48_000.0
    /// Авто-темп подгоняет клип не дальше ±8 %.
    public static let autoTempoLimit = 0.08
    /// Вручную — до ±16 % с предупреждением; дальше клип играет в родном темпе.
    public static let manualTempoLimit = 0.16
    /// Авто-сдвиг тона — до ±3 полутонов; вручную до ±12.
    public static let autoPitchLimit = 3
    public static let manualPitchLimit = 12
    /// Анти-щелчок на всех краях клипа.
    public static let edgeRampSeconds = 0.02
    /// Свип перехода «фильтр»: уходящий ФНЧ 20 кГц → 300 Гц, входящий ФВЧ 300 → 20 Гц.
    public static let sweepHighHz = 20_000.0
    public static let sweepLowHz = 300.0
    public static let sweepFloorHz = 20.0
    /// Обмен баса (G6, [riff]): разделение LR4 на 150 Гц, низы передаются за 1 долю.
    public static let bassSwapCrossoverHz = 150.0
    public static let bassSwapBeats = 1.0
    /// Эхо (G6, Example D): задержка 1 доля, обратная связь 0,55 (−5,19 дБ на повтор), ФВЧ 200 Гц в петле;
    /// хвост — окно перехода (совет — 8 долей: восьмой повтор −41,5 дБ).
    public static let echoDelayBeats = 1.0
    public static let echoFeedback: Float = 0.55
    public static let echoLoopHighPassHz = 200.0
    public static let echoTailBeats = 8.0
    /// Мастер-лимитер: потолок −1 dBFS, отпускание 150 мс.
    public static let limiterCeilingDB = -1.0
    public static let limiterReleaseSeconds = 0.15
    /// Превью: буферы по 4096 кадров, 4 в очереди (341 мс).
    public static let previewBufferFrames = 4_096
    public static let previewQueuedBuffers = 4
    /// `AVAudioUnitTimePitch.overlap`: превью и рендер одинаковые, чтобы превью = файл.
    public static let timePitchOverlap: Float = 8
    /// Кэш подготовленных клипов не больше (старые удаляются первыми).
    public static let clipCacheCapBytes: Int64 = 1_000_000_000
    /// Стемы: Opus 128 в CAF (§4.4); кэш стемов — LRU не больше 2 ГБ, стемы клипов проектов закреплены.
    public static let stemKbps = 128
    public static let stemCapBytes: Int64 = 2_000_000_000
    public static let maxLanes = 6

    /// Веса оценки «что дальше» (§3.7): тон, темп, энергия, граница секции.
    public static let weightKey = 0.40
    public static let weightTempo = 0.30
    public static let weightEnergy = 0.15
    public static let weightBoundary = 0.15

    /// Исполнитель и плейлист рендеров (§10.1, решение 6).
    public static let artistName = "Миксап"
    public static let playlistName = "Мои миксапы"
}
