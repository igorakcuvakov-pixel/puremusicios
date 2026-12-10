import AVFoundation

/// Смена выхода (`routeChangeNotification`, любая причина) и громкость (KVO `outputVolume`). На macOS — заглушка выхода.
@MainActor
public final class RouteMonitor {
    public var onRoute: ((RouteOutput) -> Void)?
    public var onVolume: ((Float) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var volumeObservation: NSKeyValueObservation?

    public init() {}

    public func start() {
        #if os(iOS)
        observers.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onRoute?(RouteMonitor.currentOutput()) }
        })
        volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] session, _ in
            let volume = session.outputVolume
            Task { @MainActor in self?.onVolume?(volume) }
        }
        #endif
    }

    public static func currentOutput() -> RouteOutput {
        #if os(iOS)
        if let port = AVAudioSession.sharedInstance().currentRoute.outputs.first {
            return RouteOutput(portType: port.portType.rawValue, portName: port.portName, uid: port.uid)
        }
        return RouteOutput(portType: RouteOutput.speaker, portName: "Динамик", uid: "none")
        #else
        return RouteOutput(portType: RouteOutput.speaker, portName: "Mac", uid: "mac")
        #endif
    }

    /// Громкость системы 0…1; KVO может молчать, пока сессия неактивна, — поэтому её перечитывают при сборке элемента.
    public static func currentVolume() -> Float {
        #if os(iOS)
        AVAudioSession.sharedInstance().outputVolume
        #else
        1
        #endif
    }
}
