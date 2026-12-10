/// Каналы float32 с постоянными адресами — для вызовов C (`float *const *`).
public final class ChannelBuffer {
    public let channels: Int
    public let frames: Int
    private let storage: [UnsafeMutablePointer<Float>]

    public init(channels: Int, frames: Int) {
        self.channels = channels
        self.frames = frames
        storage = (0..<channels).map { _ in
            let p = UnsafeMutablePointer<Float>.allocate(capacity: max(frames, 1))
            p.initialize(repeating: 0, count: max(frames, 1))
            return p
        }
    }

    public convenience init(_ data: [[Float]]) {
        self.init(channels: data.count, frames: data.first?.count ?? 0)
        for (c, samples) in data.enumerated() {
            precondition(samples.count == frames, "каналы разной длины")
            samples.withUnsafeBufferPointer { storage[c].update(from: $0.baseAddress!, count: frames) }
        }
    }

    deinit {
        for p in storage { p.deallocate() }
    }

    public subscript(channel: Int) -> UnsafeMutableBufferPointer<Float> {
        UnsafeMutableBufferPointer(start: storage[channel], count: frames)
    }

    public var arrays: [[Float]] { (0..<channels).map { Array(self[$0]) } }

    /// `float *const *` со сдвигом offset кадров.
    public func withPointers<R>(offset: Int = 0, _ body: (UnsafePointer<UnsafeMutablePointer<Float>?>) -> R) -> R {
        let pointers: [UnsafeMutablePointer<Float>?] = storage.map { $0 + offset }
        return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
    }

    /// `const float *const *` со сдвигом offset кадров.
    public func withConstPointers<R>(offset: Int = 0, _ body: (UnsafePointer<UnsafePointer<Float>?>) -> R) -> R {
        let pointers: [UnsafePointer<Float>?] = storage.map { UnsafePointer($0 + offset) }
        return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
    }
}
