import CEQ
import Foundation
import Equalizer
import Testing

struct MeterTests {
    /// Средняя мощность последних 20 кадров, dB: кадр 1024 сэмпла на 60 Hz — 1,28 периода, один кадр гуляет ±0,5 dB.
    func mean(_ frames: [MeterFrame], _ value: (MeterFrame) -> Float) -> Double {
        let last = frames.prefix(20)
        return 10 * log10(last.map { pow(10, Double(value($0)) / 10) }.reduce(0, +) / Double(last.count))
    }

    /// Секунда сигнала через поток с включённой лентой.
    func run(_ x: [Float], itemGainDB: Float = 0, sections: [Section] = [], enabled: Bool = true)
        -> (feed: EQMeterFeed, serial: UInt32) {
        let engine = makeEngine(sections)
        let feed = EQMeterFeed(engine: engine)
        if enabled { feed.acquire() }
        let stream = makeStream(engine, itemGainDB: itemGainDB)
        process(stream, ChannelBuffer([x, x]))
        return (feed, eq_stream_serial(stream))
    }

    /// §7.1: синус 60 Hz −12 dBFS → rms −15,0 ± 0,2, бас −15,0 ± 0,5, верх < −40.
    @Test func lowSine() throws {
        let frames = run(sine(60, dbfs: -12, frames: 48_000)).feed.recent()
        #expect(abs(mean(frames, \.rmsDB) - -15.0) <= 0.2)
        #expect(abs(mean(frames, \.bassDB) - -15.0) <= 0.5)
        #expect(mean(frames, \.trebleDB) < -40)
        #expect(abs(try #require(frames.first).peakDB - -12.0) <= 0.1)
    }

    /// Синус 8 kHz → верх −15,0 ± 0,5.
    @Test func highSine() {
        let frames = run(sine(8000, dbfs: -12, frames: 48_000)).feed.recent()
        #expect(abs(mean(frames, \.trebleDB) - -15.0) <= 0.5)
        #expect(mean(frames, \.bassDB) < -40)
    }

    /// В v1 никто ленту не включает: кадров нет.
    @Test func offByDefault() {
        let engine = makeEngine([])
        let feed = EQMeterFeed(engine: engine)
        #expect(!feed.isEnabled)
        process(makeStream(engine), ChannelBuffer([sine(60, dbfs: -12, frames: 48_000), sine(60, dbfs: -12, frames: 48_000)]))
        #expect(feed.latest() == nil)
        #expect(feed.recent().isEmpty)
    }

    /// Сигнал — после громкости трека и до эквалайзера: −6 дБ трека видно, +10 дБ шелфа — нет.
    @Test func afterTrackGainBeforeEQ() {
        let frames = run(sine(60, dbfs: -12, frames: 48_000), itemGainDB: -6,
                         sections: [Section(.lowShelf, 105, 10, q: 0.7)]).feed.recent()
        #expect(abs(mean(frames, \.rmsDB) - -21.0) <= 0.2)
    }

    /// Время кадра — по timeRange; история — новые первыми; поиск по времени.
    @Test func itemTimeAndHistory() throws {
        let (feed, serial) = run(sine(440, dbfs: -12, frames: 48_000))
        let frames = feed.recent()
        #expect(frames.count == 46)                                   // 48 000 / 1024
        #expect(frames.first?.itemTime == 45 * 1024 / 48_000.0)
        #expect(frames.last?.itemTime == 0)
        #expect(frames.allSatisfy { $0.itemSerial == serial })
        let near = try #require(feed.frame(nearItemTime: 0.5))
        #expect(abs(near.itemTime - 0.5) <= 1024 / 48_000.0 / 2)
        #expect(feed.recent(max: 3).count == 3)
    }
}
