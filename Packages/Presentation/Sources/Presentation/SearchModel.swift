import Foundation
import Observation
import Sourcing

/// Состояние вкладки «Поиск»: «Лучшие совпадения» (подсказки-треки YouTube Music) и полный поиск «Песни» на лету.
///
/// Правила:
/// - «Лучшие совпадения» (`top`) — с 1 знака, с короткой задержкой (`defaultTopDebounce`); полный поиск — с 2
///   непробельных знаков, с задержкой `defaultDebounce`. Каждое изменение текста переносит свою задержку;
/// - тексты запросов: поиску — без пробелов по краям, подсказкам — без пробелов в начале, но с одним пробелом в
///   конце, если он есть (для YouTube это «слово закончено»: «кино» → «Кинолента», «кино » → песни «Кино»).
///   Запрос уходит, только если изменился ЕГО текст: «кино» → «кино » не повторяет поиск;
/// - ответ на устаревший текст не пишется ни в `top`, ни в `results`: билет запроса берётся при планировании,
///   и писать вправе только последний запланированный (даже если источник не слышит отмену);
/// - `results` — полный поиск без треков, уже показанных в `top.tracks` (по `Candidate.id`);
/// - текст стал короче 2 знаков — результаты и сообщение убираются сразу; пустое поле убирает и `top`;
/// - `submit()` (Return) ищет сразу при любом непустом тексте; `top` остаётся;
/// - сбой подсказок молчит (`top` пуст): честную причину покажет сам поиск;
/// - текст — ссылка YouTube (`YouTubeLink.parse`): ни поиска, ни подсказок, прежние результаты убраны; вместо них
///   `link` — трек, альбом или исполнитель по ссылке, либо честная причина. Return на ссылке открывает её заново;
/// - пре-резолв (разрешён автором 2026-12-06, спека §8): когда `top` и `results` не менялись `prefetchDelay`,
///   ссылки потока первых трёх `top.tracks` и первых трёх `results` (без повторов), не больше двух одновременно;
///   любое изменение текста или списков отменяет прежний. План 19: у пяти верхних по рангу (кроме сохранённых,
///   `isSaved`) — ещё и первый кусок 64 КБ в хранилище байтов (`StreamPrefetcher.prefetchHead`), у остальных — ссылка.
/// - «Видео» (план 06, задача 6б): обычные видео YouTube ищутся параллельно с песнями (`VideoSearching`, свой срок
///   3 с), а пишутся только после песен — список песен их не ждёт. Группа под песнями — без тех, что уже показаны
///   строками (`VideoSearch.rows`). Песни не показались (сбой, отмена) — видео тоже нет; видео не пришли — тихая
///   строка `videoNote`. Пре-резолв берёт ещё первые три строки «Видео», кроме длинных (`VideoSearch.isPrefetchable`).
@MainActor @Observable
public final class SearchModel {
    /// Что нашлось по ссылке в поле поиска.
    public enum LinkResult: Equatable, Sendable {
        /// Ищу трек или альбом по ссылке.
        case opening
        /// Трек по ссылке — единственная строка «По ссылке».
        case track(Candidate)
        /// Альбом по ссылке: страница альбома (`AlbumModel.Target.browseID`).
        case album(browseID: String)
        /// Канал исполнителя по ссылке: страница исполнителя (`ArtistModel.Target.browseID`).
        case artist(browseID: String)
        /// Причина по-русски.
        case failed(String)
    }

    public nonisolated static let defaultDebounce = Duration.milliseconds(350)
    /// Подсказки дешёвые и должны поспевать за пальцами.
    public nonisolated static let defaultTopDebounce = Duration.milliseconds(150)
    /// Сколько непробельных знаков нужно для поиска на лету.
    public nonisolated static let minimumSearchLength = 2
    /// Тишина списков перед пре-резолвом.
    public nonisolated static let defaultPrefetchDelay = Duration.milliseconds(400)
    /// Сколько треков из каждого списка и сколько ссылок одновременно.
    nonisolated static let prefetchPerList = 3
    nonisolated static let prefetchWidth = 2
    /// Потолок пре-резолва на один набор списков: до 10 вызовов player за выдачу тревожили Google (бот-проверка,
    /// 2026-12-06). Верхняя строка (холодный тап — мгновенный, план 19) остаётся первой.
    nonisolated static let prefetchTotal = 3
    /// План 19: первые куски — у стольких верхних строк выдачи (по рангу, кроме сохранённых).
    nonisolated static let headPrefetchCount = 3

    public var query = "" {
        didSet {
            guard query != oldValue else { return }
            queryDidChange()
        }
    }
    /// «Лучшие совпадения» для текущего текста.
    public private(set) var top = TrackSuggestions.empty
    /// Полный поиск «Песни» без треков, уже показанных в `top`.
    public var results: [Candidate] {
        let shown = Set(top.tracks.map(\.id))
        return found.filter { !shown.contains($0.id) }
    }
    public private(set) var isSearching = false
    public private(set) var message: String?
    /// Текст — ссылка: что по ней нашлось. nil — обычный поиск по тексту.
    public private(set) var link: LinkResult?
    /// «Видео» под песнями: обычные видео YouTube без тех, что уже показаны строками песен, не больше 10.
    public var videos: [Candidate] {
        VideoSearch.rows(foundVideos, below: top.tracks + found)
    }
    /// Почему «Видео» не пришли — тихая строка под песнями; nil — пришли, выключены или не искались.
    public private(set) var videoNote: String?

    /// Ответ полного поиска как есть.
    private var found: [Candidate] = []
    /// Ответ поиска видео как есть.
    private var foundVideos: [Candidate] = []

    @ObservationIgnored private let source: any MusicSource
    @ObservationIgnored private let suggester: (any SuggestionSource)?
    @ObservationIgnored private let links: (any LinkSource)?
    @ObservationIgnored private let prefetcher: (any StreamPrefetcher)?
    @ObservationIgnored private let videoSource: (any VideoSearching)?
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let topDebounce: Duration
    @ObservationIgnored private let prefetchDelay: Duration
    /// Ждущий тишины или идущий пре-резолв.
    @ObservationIgnored private var pendingPrefetch: Task<Void, Never>?
    /// Строка уже в библиотеке (`SaveBoard.isSaved`): её первый кусок и ссылка не нужны — играет файл.
    @ObservationIgnored public var isSaved: (@MainActor (Candidate) -> Bool)?
    /// Текст последнего запланированного поиска и подсказок.
    @ObservationIgnored private var searchText = ""
    @ObservationIgnored private var topText = ""
    /// Билет последнего запланированного поиска (подсказок): писать состояние вправе только он.
    @ObservationIgnored private(set) var searchTicket = 0
    @ObservationIgnored private var topTicket = 0
    /// Отложенные поиск и подсказки (вместе с самими запросами — отмена рвёт и их).
    @ObservationIgnored private var pendingSearch: Task<Void, Never>?
    @ObservationIgnored private var pendingTop: Task<Void, Never>?
    /// Открытая ссылка, билет её запроса и сам запрос: писать `link` вправе только последний билет.
    @ObservationIgnored private var openedLink: YouTubeLink?
    @ObservationIgnored private var linkTicket = 0
    @ObservationIgnored private var pendingLink: Task<Void, Never>?

    public init(source: any MusicSource, suggester: (any SuggestionSource)? = nil, links: (any LinkSource)? = nil,
                prefetcher: (any StreamPrefetcher)? = nil,
                videos: (any VideoSearching)? = nil,
                debounce: Duration = SearchModel.defaultDebounce,
                topDebounce: Duration = SearchModel.defaultTopDebounce,
                prefetchDelay: Duration = SearchModel.defaultPrefetchDelay) {
        self.source = source
        self.suggester = suggester
        self.links = links
        self.prefetcher = prefetcher
        self.videoSource = videos
        self.debounce = debounce
        self.topDebounce = topDebounce
        self.prefetchDelay = prefetchDelay
    }

    /// Немедленный поиск текущего текста (Return). На ссылке — открыть её заново (повтор после сбоя).
    public func submit() async {
        if let openedLink {
            open(openedLink)
            await pendingLink?.value
            return
        }
        let ticket = claimSearch(Self.searchText(query))
        guard !searchText.isEmpty else { return }
        await runSearch(searchText, ticket: ticket)
    }

    /// Тап по артисту в «Лучших совпадениях»: текст — имя артиста, полный поиск сразу (страниц артистов нет).
    public func searchArtist(_ artist: SuggestedArtist) async {
        query = artist.name
        await submit()
    }

    // MARK: - Внутреннее

    private func queryDidChange() {
        cancelPrefetch()
        if let parsed = YouTubeLink.parse(query) {
            if parsed != openedLink { open(parsed) }
            return
        }
        if openedLink != nil { closeLink() }
        let topInput = Self.suggestionText(query)
        if topInput != topText { scheduleTop(topInput) }
        let text = Self.searchText(query)
        if text != searchText { scheduleSearch(text) }
    }

    /// Новый билет поиска: отложенный отменён, ответы на прежние билеты уже не пишутся.
    private func claimSearch(_ text: String) -> Int {
        pendingSearch?.cancel()
        pendingSearch = nil
        searchTicket += 1
        searchText = text
        return searchTicket
    }

    private func scheduleSearch(_ text: String) {
        let ticket = claimSearch(text)
        guard Self.isSearchable(text) else {
            // Старые результаты к новому тексту не относятся.
            found = []
            foundVideos = []
            videoNote = nil
            message = nil
            isSearching = false
            return
        }
        let delay = debounce
        pendingSearch = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.runSearch(text, ticket: ticket)
        }
    }

    private func scheduleTop(_ input: String) {
        pendingTop?.cancel()
        pendingTop = nil
        topTicket += 1
        topText = input
        guard !input.isEmpty else {
            top = .empty
            return
        }
        guard suggester != nil else { return }
        let ticket = topTicket
        let delay = topDebounce
        pendingTop = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.loadTop(input, ticket: ticket)
        }
    }

    /// Текст стал ссылкой: поиск и подсказки отменены и убраны, ссылка открывается (сеть — только для видео
    /// и альбомного плейлиста).
    private func open(_ parsed: YouTubeLink) {
        scheduleTop("")
        scheduleSearch("")
        pendingLink?.cancel()
        pendingLink = nil
        linkTicket += 1
        openedLink = parsed
        let ticket = linkTicket
        switch parsed {
        case .album(let browseID):
            link = .album(browseID: browseID)
        case .artist(let browseID):
            link = .artist(browseID: browseID)
        case .video, .albumPlaylist:
            guard let links else {
                link = .failed("Ссылки здесь не открываются")
                return
            }
            link = .opening
            pendingLink = Task { [weak self] in
                let result = await Self.resolve(parsed, with: links)
                guard let self, ticket == self.linkTicket, !Task.isCancelled else { return }
                self.link = result
            }
        case .playlist:
            link = .failed("Плейлисты по ссылке появятся позже")
        case .invalid:
            link = .failed("В ссылке нет id видео или альбома — скопируй её целиком")
        case .unsupported:
            link = .failed("Такие ссылки YouTube пока не открываются — нужна ссылка на видео, альбом или исполнителя")
        case .foreign:
            link = .failed("Открываются только ссылки YouTube и YouTube Music")
        }
    }

    /// Текст перестал быть ссылкой: ответ на неё уже не пишется.
    private func closeLink() {
        pendingLink?.cancel()
        pendingLink = nil
        linkTicket += 1
        openedLink = nil
        link = nil
    }

    /// Трек по id видео или альбом альбомного плейлиста; сбой — причина по-русски. Отмена — .opening (не пишется).
    nonisolated static func resolve(_ parsed: YouTubeLink, with links: any LinkSource) async -> LinkResult {
        do {
            switch parsed {
            case .video(let id):
                return try await links.track(videoID: id).map { .track($0) } ?? .failed("Видео по ссылке недоступно")
            case .albumPlaylist(let id):
                return try await links.albumBrowseID(playlistID: id).map { .album(browseID: $0) }
                    ?? .failed("Альбом по ссылке не найден на YouTube Music")
            default:
                return .failed("Ссылки здесь не открываются")
            }
        } catch {
            if isCancellation(error) { return .opening }
            return .failed(describeLink(error))
        }
    }

    /// Нет сети / YouTube не отвечает — как в поиске; остальное — «Ссылка не открылась: …».
    public nonisolated static func describeLink(_ error: Error) -> String {
        ErrorText.describe(error, failed: "Ссылка не открылась")
    }

    /// Поиск по билету, взятому при планировании. Билет устарел (или задачу отменили) до старта — в сеть не идём.
    /// Видео ищутся параллельно с песнями, а пишутся после них: список песен видео не ждёт.
    func runSearch(_ text: String, ticket: Int) async {
        guard ticket == searchTicket, !Task.isCancelled else { return }
        isSearching = true
        message = nil
        let pendingVideos = videoSource.map { videos in Task { await Self.fetchVideos(videos, text) } }
        var songsShown = false
        do {
            let answer = try await source.search(text)
            guard ticket == searchTicket else {   // запланирован более новый: этот ответ устарел
                pendingVideos?.cancel()
                return
            }
            found = answer
            foundVideos = []
            videoNote = nil
            message = answer.isEmpty ? "Ничего не нашлось" : nil
            songsShown = true
            listsChanged()
        } catch {
            guard ticket == searchTicket else {
                pendingVideos?.cancel()
                return
            }
            // Отмена (уход с вкладки) не ошибка: результаты остаются, сообщения нет.
            if !Self.isCancellation(error) {
                found = []
                foundVideos = []
                videoNote = nil
                message = Self.describe(error)
            }
        }
        isSearching = false
        guard let pendingVideos else { return }
        // Песни не показались (сбой или отмена) — видео без них не показываем: причину говорит `message`.
        guard songsShown else {
            pendingVideos.cancel()
            return
        }
        let result = await withTaskCancellationHandler {
            await pendingVideos.value
        } onCancel: {
            pendingVideos.cancel()
        }
        guard ticket == searchTicket else { return }
        switch result {
        case .success(let answer):
            foundVideos = answer
            if found.isEmpty && !videos.isEmpty { message = nil }   // нашлись только видео — это не «ничего»
            listsChanged()
        case .failure(let error):
            if !Self.isCancellation(error) { videoNote = Self.describeVideos(error) }
        }
    }

    /// Видео одним результатом: ошибка — тоже ответ (тихая строка под песнями).
    nonisolated static func fetchVideos(_ source: any VideoSearching, _ text: String) async
        -> Result<[Candidate], Error> {
        do {
            return .success(try await source.videos(text))
        } catch {
            return .failure(error)
        }
    }

    private func loadTop(_ input: String, ticket: Int) async {
        guard let suggester, ticket == topTicket, !Task.isCancelled else { return }
        do {
            let answer = try await suggester.suggestions(for: input)
            guard ticket == topTicket else { return }
            top = answer
            listsChanged()
        } catch {
            guard ticket == topTicket, !Self.isCancellation(error) else { return }
            top = .empty
        }
    }

    // MARK: - Пре-резолв

    private func cancelPrefetch() {
        pendingPrefetch?.cancel()
        pendingPrefetch = nil
    }

    /// `top` или `results` сменились: прежний пре-резолв отменён, новый ждёт тишины `prefetchDelay`.
    private func listsChanged() {
        cancelPrefetch()
        guard let prefetcher, openedLink == nil else { return }
        let saved = Set((top.tracks + results + videos).filter { isSaved?($0) ?? false }.map(\.providerID))
        let plan = Self.prefetchPlan(top: top.tracks, results: results, videos: videos, saved: saved)
        let jobs = plan.heads.map { (id: $0, head: true) } + plan.links.map { (id: $0, head: false) }
        guard !jobs.isEmpty else { return }
        let delay = prefetchDelay
        pendingPrefetch = Task {
            do { try await Task.sleep(for: delay) } catch { return }
            await withTaskGroup(of: Void.self) { group in
                var pending = jobs[...]
                func addNext() {
                    guard !Task.isCancelled, let job = pending.popFirst() else { return }
                    group.addTask {
                        if job.head {
                            await prefetcher.prefetchHead(providerID: job.id)
                        } else {
                            await prefetcher.prefetchStream(providerID: job.id)
                        }
                    }
                }
                for _ in 0..<Self.prefetchWidth { addNext() }
                while await group.next() != nil { addNext() }
            }
        }
    }

    /// По рангу: «Лучшие совпадения», результаты, затем короткие строки «Видео» (длинные — альбом, концерт, микс —
    /// пропускаются, `VideoSearch.isPrefetchable`), без повторов (providerID) и без сохранённых (им сеть не нужна);
    /// не больше `prefetchTotal` (три).
    nonisolated static func prefetchIDs(top: [Candidate], results: [Candidate], videos: [Candidate] = [],
                                        saved: Set<String> = []) -> [String] {
        var seen = Set<String>()
        let shortVideos = videos.prefix(prefetchPerList).filter(VideoSearch.isPrefetchable)
        let ranked = (Array(top.prefix(prefetchPerList)) + Array(results.prefix(prefetchPerList)) + shortVideos)
            .map(\.providerID)
            .filter { !saved.contains($0) && seen.insert($0).inserted }
        return Array(ranked.prefix(prefetchTotal))
    }

    /// План 19: строки пре-резолва по рангу (`prefetchIDs`): первые `headPrefetchCount` — ссылка и первый кусок,
    /// остальные (если потолок когда-нибудь выше) — только ссылка.
    nonisolated static func prefetchPlan(top: [Candidate], results: [Candidate], videos: [Candidate] = [],
                                         saved: Set<String> = []) -> (heads: [String], links: [String]) {
        let ranked = prefetchIDs(top: top, results: results, videos: videos, saved: saved)
        return (Array(ranked.prefix(headPrefetchCount)), Array(ranked.dropFirst(headPrefetchCount)))
    }

    /// Текст поиска: без пробелов по краям, пробелы внутри схлопнуты.
    nonisolated static func searchText(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Текст подсказок: как у поиска, но пробел в конце (если был) остаётся одним пробелом.
    nonisolated static func suggestionText(_ text: String) -> String {
        let words = searchText(text)
        guard !words.isEmpty, text.last?.isWhitespace == true else { return words }
        return words + " "
    }

    nonisolated static func isSearchable(_ text: String) -> Bool {
        text.lazy.filter { !$0.isWhitespace }.count >= minimumSearchLength
    }

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Причина сетевого сбоя по-русски или nil, если сбой не сетевой.
    nonisolated static func networkReason(_ error: Error) -> String? {
        ErrorText.networkReason(error)
    }

    /// Честная причина по-русски (§6 спеки: нет сети — поиск недоступен, с подписью).
    public nonisolated static func describe(_ error: Error) -> String {
        ErrorText.describe(error, failed: "Поиск не удался")
    }

    /// Тихая строка под песнями, если «Видео» не пришли: срок вышел — «не успели», остальное — честная причина.
    public nonisolated static func describeVideos(_ error: Error) -> String {
        if (error as? URLError)?.code == .timedOut { return "Видео не успели загрузиться" }
        return ErrorText.describe(error, failed: "Видео не загрузились")
    }
}
