import SwiftUI
import Library
import Presentation

/// «Итоги» (план 21): неделя, месяц, год, всё время; ‹ › — соседние периоды (будущих нет). Только настоящие числа:
/// мало данных — так и сказано, блок без данных не показывается. «Поделиться» — картинка-карточка периода.
/// Год — «Твой год»: те же блоки, топы по 10 и столбики по месяцам.
struct StatsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var period: StatsPeriod
    @State private var shared: SharedImage?
    @State private var rendering = false

    init(period: StatsPeriod? = nil) {
        _period = State(initialValue: period ?? StatsPeriod.containing(.now, kind: .week, calendar: .autoupdatingCurrent))
    }

    var body: some View {
        let stats = app.stats
        let report = stats.cachedReport(period)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                kindPicker
                if period.kind != .all { navigator }
                content(report)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .navigationTitle("Итоги")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    guard let report else { return }
                    share(report)
                } label: {
                    if rendering {
                        ProgressView()
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .disabled(report?.isEmpty ?? true || rendering)
                .accessibilityLabel("Поделиться")
            }
        }
        .refreshable { await stats.refresh(force: true) }
        .task { await stats.refresh() }
        .task(id: ReportKey(period: period, revision: stats.revision)) { await stats.report(for: period) }
        .sheet(item: $shared) { ShareSheet(items: [$0.image]) }
    }

    private struct ReportKey: Hashable {
        let period: StatsPeriod
        let revision: Int
    }

    // MARK: - Период

    private var kindPicker: some View {
        Picker("Период", selection: Binding(get: { period.kind }, set: { switchKind(to: $0) })) {
            ForEach(StatsPeriodKind.allCases) { kind in
                Text(kind.title).tag(kind)
            }
        }
        .pickerStyle(.segmented)
    }

    /// Другой вид — период, в котором лежит начало прежнего (смотрел прошлый месяц — его год).
    private func switchKind(to kind: StatsPeriodKind) {
        let now = Date.now
        let anchor = min(period.start ?? now, now)
        period = StatsPeriod.containing(anchor, kind: kind, calendar: app.stats.calendar)
    }

    private var navigator: some View {
        let calendar = app.stats.calendar
        let previous = period.previous(calendar: calendar)
        let next = period.next(calendar: calendar, now: .now)
        return HStack {
            Button {
                if let previous { period = previous }
            } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }
            .disabled(previous == nil)
            .accessibilityLabel("Предыдущий период")
            Spacer()
            Text(StatsText.title(period, calendar: calendar, now: .now))
                .font(.headline)
            Spacer()
            Button {
                if let next { period = next }
            } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }
            .disabled(next == nil)
            .accessibilityLabel("Следующий период")
        }
    }

    // MARK: - Содержимое

    @ViewBuilder private func content(_ report: StatsReport?) -> some View {
        if let report {
            if report.isEmpty {
                StatsEmptyView(period: period)
                if report.podcastSeconds > 0 {
                    StatsPodcastsLine(seconds: report.podcastSeconds)  // план 26: музыки не было, подкасты — были
                }
            } else {
                StatsReportView(report: report)
            }
        } else if let error = app.stats.loadError {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.red)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
        }
    }

    // MARK: - Поделиться

    /// Обложки топа — в кэш, потом картинка карточки (ImageRenderer, 3x) — в лист «Поделиться».
    private func share(_ report: StatsReport) {
        rendering = true
        Task {
            defer { rendering = false }
            let covers = app.covers
            var images: [UIImage] = []
            for rank in StatsShareCard.coverRanks(report) {
                guard let artwork = rank.artwork else { continue }
                if let image = await covers.load(artwork, variant: .medium) { images.append(image) }
            }
            let title = StatsText.title(report.period, calendar: app.stats.calendar, now: .now)
            let card = StatsShareCard(report: report, periodTitle: title, covers: images)
            let renderer = ImageRenderer(content: card)
            renderer.scale = 3
            if let image = renderer.uiImage { shared = SharedImage(image: image) }
        }
    }
}

/// Картинка для листа «Поделиться».
struct SharedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// Системный лист «Поделиться».
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Мало данных: честно, без нулей-заглушек.
private struct StatsEmptyView: View {
    let period: StatsPeriod

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "chart.bar")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("Пока мало данных — послушай ещё")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(period.kind == .all ? "Итоги считаются по журналу прослушиваний."
                 : "За этот период прослушиваний нет — загляни в другой.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }
}

extension StatsRank {
    /// Обложка: файл библиотеки или картинка потока.
    var artwork: Artwork? {
        coverSHA256.map { .library(sha256: $0) } ?? artworkURL.map { .remote($0) }
    }
}
