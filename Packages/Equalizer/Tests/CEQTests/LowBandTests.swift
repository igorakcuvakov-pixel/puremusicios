import CEQ
import Equalizer
import Foundation
import Testing

/// Огибающая баса 30–150 Гц ленты эквалайзера (bassreact): полоса, громкость трека, разрыв ленты, счёт владельцев.
struct LowBandTests {
    /// Сигнал через поток с лентой, которую держит один владелец; кадры старые первыми.
    func frames(_ x: [Float], itemGainDB: Float = 0) -> [MeterFrame] {
        let engine = makeEngine([])
        let feed = EQMeterFeed(engine: engine)
        feed.acquire()
        process(makeStream(engine, itemGainDB: itemGainDB), ChannelBuffer([x, x]))
        return feed.recent().reversed()
    }

    func steady(_ frames: [MeterFrame]) -> Float {
        let last = frames.suffix(10)
        return last.map(\.lowDB).reduce(0, +) / Float(last.count)
    }

    /// 60 Гц −12 dBFS — огибающая у пика синуса; 3 кГц −9 dBFS (громче) — ниже на 80 dB; вместе — как один бас.
    @Test func lowBandHearsTheKickNotTheHats() {
        let n = 48_000
        let low = steady(frames(sine(60, dbfs: -12, frames: n)))
        #expect(abs(low - -12.6) < 1)
        let hats = frames(sine(3_000, dbfs: -9, frames: n))
        #expect(steady(hats) < low - 80)
        let both = zip(sine(60, dbfs: -12, frames: n), sine(3_000, dbfs: -9, frames: n)).map(+)
        #expect(abs(steady(frames(both)) - low) < 0.5)
    }

    /// Бас — после громкости трека: −6 дБ трека — на 6 dB ниже.
    @Test func followsTrackGain() {
        let full = steady(frames(sine(60, dbfs: -12, frames: 48_000)))
        let quieter = steady(frames(sine(60, dbfs: -12, frames: 48_000), itemGainDB: -6))
        #expect(abs(full - quieter - 6) < 0.3)
    }

    /// Лента выключена посреди удара и включена через 2 с (или перемотка): первый кадр — с нуля, а не старый удар.
    @Test func gapStartsTheEnvelopeAfresh() throws {
        let engine = makeEngine([])
        let feed = EQMeterFeed(engine: engine)
        let stream = makeStream(engine)
        feed.acquire()
        let loud = sine(60, dbfs: -6, frames: 9_600)
        process(stream, ChannelBuffer([loud, loud]))
        feed.release()
        feed.acquire()
        let quiet = [Float](repeating: 0, count: 4_096)
        process(stream, ChannelBuffer([quiet, quiet]), start: 9_600 + 96_000)
        let after = try #require(feed.latest())
        #expect(after.itemTime >= 2)
        #expect(after.lowDB < -150)
        // Ход без разрыва (кусками, со сдвигом округления ±1) огибающую не сбрасывает: тот же звук — та же огибающая.
        let engine2 = makeEngine([])
        let feed2 = EQMeterFeed(engine: engine2)
        let stream2 = makeStream(engine2)
        feed2.acquire()
        let tone = sine(60, dbfs: -12, frames: 48_000)
        let buffer = ChannelBuffer([tone, tone])
        var offset = 0
        while offset < 48_000 {
            let n = min(480, 48_000 - offset)
            let jitter: Int64 = offset % 960 == 0 ? 1 : 0
            buffer.withPointers(offset: offset) { eq_stream_process(stream2, $0, 2, Int32(n), Int64(offset) + jitter, 0) }
            offset += n
        }
        let frames2: [MeterFrame] = feed2.recent().reversed()
        #expect(abs(steady(frames2) - -12.6) < 1)
    }

    /// Счёт владельцев: лента идёт, пока держит хоть один; уход одного не выключает другого; лишний release — не в минус.
    @Test func ownersShareTheFeed() {
        let engine = makeEngine([])
        let feed = EQMeterFeed(engine: engine)
        let stream = makeStream(engine)
        let x = sine(60, dbfs: -12, frames: 4_096)
        #expect(feed.owners == 0 && !feed.isEnabled)
        feed.acquire()
        feed.acquire()
        #expect(feed.owners == 2 && feed.isEnabled)
        feed.release()
        #expect(feed.owners == 1 && feed.isEnabled)
        process(stream, ChannelBuffer([x, x]))
        #expect(feed.recent().count == 4)
        feed.release()
        #expect(feed.owners == 0 && !feed.isEnabled)
        process(stream, ChannelBuffer([x, x]), start: 4_096)
        #expect(feed.recent().count == 4)
        feed.release()
        #expect(feed.owners == 0 && !feed.isEnabled)
        feed.acquire()
        #expect(feed.owners == 1 && feed.isEnabled)
    }

    @Test func concurrentAcquireAndReleaseBalance() async {
        let feed = EQMeterFeed(engine: makeEngine([]))
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<1_000 {
                        feed.acquire()
                        feed.release()
                    }
                }
            }
        }
        #expect(feed.owners == 0 && !feed.isEnabled)
    }
}
