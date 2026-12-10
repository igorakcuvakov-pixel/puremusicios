import Foundation

/// Opus-пакеты одного трека и то, что нужно для точной длительности.
public struct OpusStream: Sendable {
    public var head: OpusHead
    public var packets: [Data]
    public var samplesPerPacket: [Int]
    /// Лишние сэмплы в конце последнего пакета (DiscardPadding в WebM, гранула в Ogg).
    public var remainderSamples: Int

    public init(head: OpusHead, packets: [Data], samplesPerPacket: [Int], remainderSamples: Int) {
        self.head = head
        self.packets = packets
        self.samplesPerPacket = samplesPerPacket
        self.remainderSamples = remainderSamples
    }

    public var totalSamples: Int { samplesPerPacket.reduce(0, +) }
    public var validSamples: Int { totalSamples - head.preSkip - remainderSamples }
    public var durationSeconds: Double { Double(validSamples) / 48_000 }
}
