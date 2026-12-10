#if DEBUG
import SwiftUI

struct LabView: View {
    @State private var model = LabModel()

    var body: some View {
        List {
            Section("Шлюзы") {
                Button("S2 · WebM → CAF без перекодирования") { model.run("S2") { try LabRuns.s2() } }
                Button("S2+ · моно, кадры 2,5/10/60 мс, cookie .apple/.none") { model.run("S2+") { try LabRuns.s2Variants() } }
                Button("S1 · лестница битрейтов Opus") { model.run("S1") { try LabRuns.s1() } }
                Button("Склейка без паузы") { model.run("Склейка") { try LabRuns.gapless() } }
                Button("S4 · YouTube → CAF") { model.runS4() }
                Button("▶︎ Играть результат") { model.playAll() }
                    .disabled(model.playable.isEmpty)
            }
            .disabled(model.busy)
            Section("Журнал") {
                ForEach(Array(model.log.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption.monospaced())
                }
            }
        }
        .navigationTitle("Лаборатория")
        .task {
            // Прогон без человека: `xcrun simctl launch … -runS4` / `devicectl … process launch … -runS4`.
            if ProcessInfo.processInfo.arguments.contains("-runS4") { model.runS4() }
        }
    }
}
#endif
