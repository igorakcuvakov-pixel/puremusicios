import Foundation

enum Ogg {
    /// Страница Ogg: «OggS», версия 0, тип, гранула, serial, номер, CRC (нули — не проверяем), лейсинг, тело.
    static func page(serial: UInt32 = 1, sequence: UInt32, granule: Int64, headerType: UInt8 = 0,
                     lacing: [UInt8], body: [UInt8]) -> [UInt8] {
        Array("OggS".utf8) + [0, headerType] + le(granule) + le(serial) + le(sequence)
            + [0, 0, 0, 0] + [UInt8(lacing.count)] + lacing + body
    }

    static func lacing(for size: Int) -> [UInt8] {
        Array(repeating: 255, count: size / 255) + [UInt8(size % 255)]
    }

    /// Каждый пакет — на своей странице. Как у настоящего мукселя: BOS на первой, EOS на последней
    /// (`eos: false` — оборванный поток).
    static func stream(packets: [[UInt8]], granules: [Int64], eos: Bool = true) -> Data {
        var out: [UInt8] = []
        for (i, packet) in packets.enumerated() {
            let type: UInt8 = (i == 0 ? 0x02 : 0) | (eos && i == packets.count - 1 ? 0x04 : 0)
            out += page(sequence: UInt32(i), granule: granules[i], headerType: type,
                        lacing: lacing(for: packet.count), body: packet)
        }
        return Data(out)
    }

    /// OpusTags: магия, пустой vendor, ноль комментариев. 16 байт.
    static let tags: [UInt8] = Array("OpusTags".utf8) + [0, 0, 0, 0, 0, 0, 0, 0]
}
