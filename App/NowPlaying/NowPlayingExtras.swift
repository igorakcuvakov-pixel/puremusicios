import AVKit
import MediaPlayer
import Player
import Presentation
import SwiftUI

/// Ряд «Громкость» (план 11): системный ползунок громкости (MPVolumeView) между знаками динамика.
/// Системный — значит тот же, что кнопки телефона и Пункт управления; в симуляторе его не видно.
struct NowPlayingVolume: View {
    @Environment(\.coverScene) private var scene

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").font(.system(size: 12))
            SystemVolumeSlider(tint: UIColor(Color(scene.text)))
                .frame(height: 34)
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 12))
        }
        .foregroundStyle(Color(scene.muted))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Громкость")
    }
}

private struct SystemVolumeSlider: UIViewRepresentable {
    let tint: UIColor

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.tintColor = tint
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        view.tintColor = tint
    }
}

/// Плитка «Вывод» (план 11): выглядит как остальные плитки, а тап получает прозрачный AVRoutePickerView поверх —
/// системный выбор AirPlay, Bluetooth или динамика.
struct OutputTile: View {
    let title: String
    let systemImage: String
    @Environment(\.coverScene) private var scene

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage).font(.system(size: 18, weight: .medium)).frame(height: 22)
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(Color(scene.text))
        .frame(maxWidth: .infinity)
        .frame(height: 56)
        .background(Color(scene.surface), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoutePicker().accessibilityLabel("Вывод звука") }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView(frame: .zero)
        view.prioritizesVideoDevices = false
        // Свой знак не рисуем дважды: кнопка прозрачна, видна плитка под ней.
        view.tintColor = .clear
        view.activeTintColor = .clear
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

extension RepeatMode {
    /// Выкл → все → один → выкл (как в листе «Очередь»).
    var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .off: "Повтор выключен"
        case .all: "Повтор всех"
        case .one: "Повтор трека"
        }
    }
}
