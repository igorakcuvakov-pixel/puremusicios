import Core

/// Строка единого списка: что показать и предложения всех источников, у которых этот трек есть.
public struct MergedTrack: Equatable, Sendable {
    public var display: Candidate
    /// Лучшее для сохранения — первым (`SourceRanking.forSaving`).
    public var offers: [SourceOffer]

    public init(display: Candidate, offers: [SourceOffer]) {
        self.display = display
        self.offers = offers
    }
}

/// Склейка ответов источников в строки (решение пользователя 2026-12-06: один список, источник выбирается тихо).
public enum SourceMerge {
    /// Строк, которых нет у основного источника (концерт на Archive), — не больше.
    public static let extraOnlyLimit = 5

    /// `lists[0]` — основной источник: его строки (без повторов id) и есть основа, между собой они не склеиваются.
    /// Предложение дополнительного источника приклеивается к первой строке, где тот же трек
    /// (`TrackMatcher.isSameTrack`; у SoundCloud — строгое правило плана 30) и этого источника ещё нет; не приклеилось — своя строка, пока их не больше
    /// `extraOnlyLimit`. Своя строка дополнительного источника показывается, только если каждое значимое слово запроса
    /// есть в её собственных названии, артисте и альбоме (`TrackMatcher.coversQuery`): элемент Archive «Radiohead &
    /// Arctic Monkeys» с песнями Arctic Monkeys по «radiohead true love waits» строк не даёт. Отброшенные место не
    /// занимают; приклеенные к строке основного источника предложения правило не трогает.
    /// Порядок: релевантность запросу (`TrackMatcher.relevance`) по убыванию, при равной — как шли.
    public static func merge(query: String, lists: [[SourceOffer]]) -> [MergedTrack] {
        var groups: [MergedTrack] = []
        var extraRows = 0
        for (listIndex, list) in lists.enumerated() {
            for offer in list {
                let id = offer.candidate.id
                if groups.contains(where: { $0.offers.contains { $0.candidate.id == id } }) { continue }
                if listIndex > 0, let index = groups.firstIndex(where: { group in
                    !group.offers.contains { $0.provider == offer.provider }
                        && TrackMatcher.isSameTrack(group.display, offer)
                }) {
                    groups[index].offers.append(offer)
                    continue
                }
                if listIndex > 0 {
                    guard TrackMatcher.coversQuery(query, offer.candidate), extraRows < extraOnlyLimit else { continue }
                    extraRows += 1
                }
                groups.append(MergedTrack(display: offer.candidate, offers: [offer]))
            }
        }
        let relevance = groups.map { TrackMatcher.relevance(query: query, $0.display) }
        return groups.indices
            .sorted { relevance[$0] != relevance[$1] ? relevance[$0] > relevance[$1] : $0 < $1 }
            .map { MergedTrack(display: groups[$0].display, offers: SourceRanking.forSaving(groups[$0].offers)) }
    }
}
