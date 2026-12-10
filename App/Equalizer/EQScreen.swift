import Equalizer
import SwiftUI

/// Экран эквалайзера (§3.9 спеки, стиль B): выход и профиль, график, вкус, ручные полосы, коррекция, тонкомпенсация,
/// кроссфид, «Громче», «Сравнить» и лимитер, тест, устройства. Открывается из «Настроек» и из «⋯» на «Сейчас играет».
struct EQScreen: View {
    @Environment(EQController.self) private var eq
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsImport = false
    @State private var showsModels = false
    @State private var showsTest = false
    @State private var showsLineTest = false
    @State private var correctionError: String?
    @State private var showsNewProfile = false
    @State private var renaming: EQProfile?
    @State private var renameText = ""
    @State private var deleting: EQProfile?
    @State private var resetting: EQProfile?

    var body: some View {
        List {
            outputSection
            Section {
                EQGraph(points: eq.chain.curve, showsManual: !eq.manual.isFlat)
                    .frame(height: 220)
                Text(eq.caption)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if eq.showsOffNote {
                    HStack {
                        Text(EQController.offNote).font(.footnote).foregroundStyle(.orange)
                        Spacer()
                        Button("Включить") { eq.setEnabled(true) }.buttonStyle(.bordered)
                    }
                }
            }
            tasteSection
            EQManualSection()
            correctionSection
            loudnessSection
            crossfeedSection
            EQLouderSection()
            compareSection
            devicesSection
        }
        .navigationTitle("Эквалайзер")
        .onAppear { eq.startLimiterPolling() }
        .onDisappear {
            eq.setComparing(false)       // ушли с зажатым «Сравнить» — жест не закончится, обход не залипает
            eq.stopLimiterPolling()
            eq.flush()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else { return }
            eq.setComparing(false)
            eq.flush()
        }
        .sheet(isPresented: $showsImport) { EQImportSheet() }
        .sheet(isPresented: $showsModels) {
            EQHeadphonePicker { id in try eq.applyBuiltinCorrection(id); correctionError = nil }
        }
        .sheet(isPresented: $showsNewProfile) { EQNewProfileSheet() }
        .alert("Переименовать профиль", isPresented: presence($renaming), presenting: renaming) { profile in
            TextField("Название", text: $renameText)
            Button("Готово") { eq.renameProfile(profile.id, to: renameText) }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog(deleting.map { "Удалить профиль «\($0.name)»?" } ?? "", isPresented: presence($deleting),
                            titleVisibility: .visible, presenting: deleting) { profile in
            Button("Удалить «\(profile.name)»", role: .destructive) { eq.deleteProfile(profile.id) }
        } message: { _ in
            Text("Выходы с этим профилем вернутся к встроенному")
        }
        .confirmationDialog(resetting.map { "Сбросить профиль «\($0.name)»?" } ?? "", isPresented: presence($resetting),
                            titleVisibility: .visible, presenting: resetting) { profile in
            Button("Сбросить «\(profile.name)»", role: .destructive) { eq.resetProfile(profile.id) }
        } message: { _ in
            Text("Вкус, ручные полосы, коррекция и тонкомпенсация вернутся к исходным")
        }
        .fullScreenCover(isPresented: $showsTest) { EQTestFlow() }
        .fullScreenCover(isPresented: $showsLineTest) { EQLineTestFlow() }
    }

    // MARK: - Выход и профиль

    private var outputSection: some View {
        Section {
            LabeledContent("Сейчас", value: eq.outputTitle)
            Picker("Профиль", selection: Binding(
                get: { eq.activeProfileID },
                set: { eq.selectProfile($0, onlyUntilDisconnect: eq.isPinned) }
            )) {
                ForEach(eq.document.profiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            Toggle("Только до отключения", isOn: Binding(
                get: { eq.isPinned },
                set: { eq.selectProfile(eq.activeProfileID, onlyUntilDisconnect: $0) }
            ))
            Toggle("Эквалайзер", isOn: Binding(get: { eq.isEnabled }, set: { eq.setEnabled($0) }))
            if let status = eq.statusText(nowPlayingID: app.player.nowPlaying?.id,
                                          isStream: app.player.nowPlaying?.isStream == true) {
                Text(status).font(.footnote).foregroundStyle(.orange)
            }
            profileActions
        }
    }

    // MARK: - Свои профили

    /// «Новый профиль…», а для активного: свой — переименовать, дублировать, удалить; встроенный — дублировать, сбросить.
    @ViewBuilder private var profileActions: some View {
        let profile = eq.activeProfile
        Button("Новый профиль…") { showsNewProfile = true }
        Menu("Из пресета") {
            ForEach(EQPreset.groups, id: \.self) { group in
                Section(group) {
                    ForEach(EQPreset.presets(in: group)) { preset in
                        Button(preset.name) { eq.createProfile(from: preset) }
                    }
                }
            }
            Section {
                Text("Пресеты — отправная точка, подстройте под себя")
            }
        }
        if !profile.builtin {
            Button("Переименовать «\(profile.name)»…") {
                renameText = profile.name
                renaming = profile
            }
        }
        if profile.kind != .flat {
            Button("Дублировать «\(profile.name)»") { eq.duplicateProfile(profile.id) }
        }
        if profile.builtin, profile.kind != .flat {
            Button("Сбросить «\(profile.name)»", role: .destructive) { resetting = profile }
        }
        if !profile.builtin {
            Button("Удалить профиль «\(profile.name)»", role: .destructive) { deleting = profile }
        }
    }

    /// Показ диалога, пока выбран его профиль; закрытие сбрасывает выбор.
    private func presence(_ item: Binding<EQProfile?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    // MARK: - Вкус

    private var tasteSection: some View {
        let profile = eq.activeProfile
        let taste = profile.taste
        return Section("Вкус") {
            if taste.scheme == .five {
                // Схема five (спека 2026-12-07, §3.4): пять осей подбора, диапазоны §4.2.
                ForEach(EQConstants.lineAxes.indices, id: \.self) { i in
                    let axis = EQConstants.lineAxes[i]
                    slider(axis.title, value: taste.lineDB[i], range: axis.range) {
                        eq.setTaste(Self.taste(taste, axis: i, db: $0))
                    }
                }
                if let lastTest = profile.lastTest, let caption = EQFormat.lineTestCaption(lastTest) {
                    Text(caption).font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                slider("Бас", value: taste.bassDB, range: eq.bassRange) { eq.setTaste(bass: $0, treble: taste.trebleDB) }
                slider("Верх", value: taste.trebleDB, range: eq.trebleRange) { eq.setTaste(bass: taste.bassDB, treble: $0) }
            }
            if profile.previousTaste != nil {
                Button("Вернуть вкус до подбора") { eq.rollbackTaste() }
                    .disabled(!eq.isEditable)
            }
            if !eq.isEditable {
                Text("«Без обработки» не меняется — выбери другой профиль")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            // Наушники — подбор поиском по линии; машина — прежний тест «бас + верх».
            Button("Подобрать по слуху") {
                if eq.outputIsCar { showsTest = true } else { showsLineTest = true }
            }
            .disabled(!eq.isEditable || !(eq.output.kind == .headphones || eq.output.kind == .car))
        }
    }

    /// Вкус схемы five с осью i = db, остальные оси — как были.
    static func taste(_ taste: Taste, axis i: Int, db: Double) -> Taste {
        var gains = taste.lineDB
        gains[i] = db
        return Taste(lineDB: gains)
    }

    private func slider(_ title: String, value: Double, range: ClosedRange<Double>,
                        set: @escaping @MainActor (Double) -> Void) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: EQFormat.db(value))
            Slider(value: Binding(get: { value }, set: set), in: range, step: EQConstants.sliderStep)
                .accessibilityLabel(title)
        }
        .disabled(!eq.isEditable)
    }

    // MARK: - Коррекция

    private var correctionSection: some View {
        let correction = eq.activeProfile.correction
        return Section("Коррекция") {
            Menu {
                if let hint = eq.binding?.modelHint {
                    Button("Похоже на \(AutoEQ.modelName(hint))") { applyBuiltin(hint) }
                }
                ForEach(AutoEQ.builtinIDs, id: \.self) { id in
                    Button(AutoEQ.caption(.builtin(id: id))) { applyBuiltin(id) }
                }
                Button("Все модели наушников (Rtings)…") { showsModels = true }
                Button("Вставить текст или файл…") { showsImport = true }
                Button("Без коррекции") { eq.setCorrection(nil) }
            } label: {
                LabeledContent("Коррекция", value: correction.map { AutoEQ.caption($0.source) } ?? "Без коррекции")
            }
            .disabled(!eq.isEditable)
            if let declared = correction?.declaredPreampDB {
                Text("Preamp в файле: \(EQFormat.db(declared)) — только для сведения, преамп считается сам")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(correction?.clampNotes ?? [], id: \.self) { note in
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            Text(RtingsCatalog.attributionText).font(.footnote).foregroundStyle(.secondary)
            if let correctionError {
                Text(correctionError).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    private func applyBuiltin(_ id: String) {
        do {
            try eq.applyBuiltinCorrection(id)
            correctionError = nil
        } catch {
            correctionError = EQErrorText.describe(error, failed: "Коррекция не применилась")
        }
    }

    // MARK: - Тонкомпенсация

    private var loudnessSection: some View {
        Section("Тонкомпенсация") {
            Toggle("Тонкомпенсация", isOn: Binding(get: { eq.activeProfile.loudness }, set: { eq.setLoudness($0) }))
                .disabled(!eq.isEditable || (eq.loudnessBlocker != nil && !eq.activeProfile.loudness))
            if let blocker = eq.loudnessBlocker {
                Text(blocker).font(.footnote).foregroundStyle(.secondary)
            }
            if eq.output.kind == .headphones {
                HStack {
                    Text(eq.referenceText ?? "Эталон не задан")
                    Spacer()
                    Button("Задать сейчас") { eq.setReferenceVolumeNow() }
                }
            }
        }
    }

    // MARK: - Кроссфид

    private var crossfeedSection: some View {
        Section {
            Toggle("Кроссфид", isOn: Binding(get: { eq.crossfeedOn }, set: { eq.setCrossfeed($0) }))
                .disabled(!eq.isEnabled)
        } footer: {
            Text("Немного каждого канала в соседний, как от колонок: звук не «внутри головы». Запоминается для этого "
                 + "профиля; пока не трогали — включён только в наушниках.")
        }
    }

    // MARK: - «Сравнить» и лимитер

    private var compareSection: some View {
        Section {
            HStack {
                Text(eq.isComparing ? "Без эквалайзера" : "Сравнить (удерживать)")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(eq.isComparing ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.15),
                                in: RoundedRectangle(cornerRadius: 10))
                    .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 50, perform: {}) { pressing in
                        eq.setComparing(pressing)
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Сравнить")
                HStack(spacing: 6) {
                    Circle()
                        .fill(eq.limiterLit ? Color.red : Color.secondary.opacity(0.3))
                        .frame(width: 10, height: 10)
                    Text("Лимитер").font(.footnote)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(eq.limiterLit ? "срабатывает" : "спокоен")
            }
        }
    }

    // MARK: - Устройства

    private var devicesSection: some View {
        Section("Устройства") {
            ForEach(eq.document.bindings, id: \.key) { binding in
                HStack {
                    VStack(alignment: .leading) {
                        Text(binding.label)
                        Text("\(eq.document.profile(binding.profileID)?.name ?? "—") · \(Self.kindName(binding.kind))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if binding.kind == .headphones || binding.kind == .car {
                        Toggle("Это машина", isOn: Binding(
                            get: { binding.kind == .car },
                            set: { eq.markCar(binding.key, isCar: $0) }
                        ))
                        .labelsHidden()
                        .accessibilityLabel("Это машина")
                    }
                }
                .swipeActions {
                    Button("Удалить", role: .destructive) { eq.removeBinding(binding.key) }
                }
            }
        }
    }

    static func kindName(_ kind: RouteKind) -> String {
        switch kind {
        case .headphones: "наушники"
        case .car: "машина"
        case .speaker: "динамик"
        case .other: "колонка"
        }
    }
}
