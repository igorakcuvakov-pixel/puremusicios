import Synchronization

/// Предложения строк последних поисков по `display.id`: по ним выбирают, откуда сохранять и слушать.
/// Не больше `capacity` строк; старые забываются первыми.
public final class OfferBook: Sendable {
    public static let defaultCapacity = 400

    private struct State {
        var offers: [String: [SourceOffer]] = [:]
        var order: [String] = []
    }

    private let capacity: Int
    private let state = Mutex(State())

    public init(capacity: Int = OfferBook.defaultCapacity) {
        self.capacity = capacity
    }

    public func record(_ tracks: [MergedTrack]) {
        let capacity = self.capacity
        state.withLock { s in
            for track in tracks {
                let id = track.display.id
                if s.offers.updateValue(track.offers, forKey: id) == nil { s.order.append(id) }
            }
            while s.order.count > capacity {
                s.offers[s.order.removeFirst()] = nil
            }
        }
    }

    /// nil — строки не было в поиске (подсказка, альбом, ссылка) или её уже забыли.
    public func offers(for candidateID: String) -> [SourceOffer]? {
        state.withLock { $0.offers[candidateID] }
    }
}
