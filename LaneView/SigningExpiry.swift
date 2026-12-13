import Foundation

/// Read-only, best-effort inspection of the locally installed profile.
/// This is not signature validation or a guarantee of app availability.
enum SigningExpiry {
    private struct TLV {
        let tag: UInt8
        let body: Range<Int>
    }
    private static func next(_ bytes: [UInt8], _ cursor: inout Int, _ end: Int) -> TLV? {
        guard cursor >= 0, end <= bytes.count, cursor < end else { return nil }
        let tag = bytes[cursor]; cursor += 1
        guard cursor < end, tag & 0x1f != 0x1f else { return nil }
        let first = Int(bytes[cursor]); cursor += 1
        var length = first
        if first >= 128 {
            let count = first & 127
            // Only definite-length DER; unsupported encodings fail closed.
            guard (1...4).contains(count), count <= end - cursor else { return nil }
            length = 0
            for _ in 0..<count { length = length * 256 + Int(bytes[cursor]); cursor += 1 }
        }
        guard length <= end - cursor else { return nil }
        let result = TLV(tag: tag, body: cursor..<(cursor + length))
        cursor += length
        return result
    }
    private static func children(_ bytes: [UInt8], _ parent: TLV) -> [TLV]? {
        var cursor = parent.body.lowerBound
        var result: [TLV] = []
        while cursor < parent.body.upperBound {
            guard result.count < 128, let child = next(bytes, &cursor, parent.body.upperBound) else { return nil }
            result.append(child)
        }
        return result
    }
    static func expiration(in data: Data) -> Date? {
        guard !data.isEmpty, data.count <= 4 * 1024 * 1024 else { return nil }
        let bytes = [UInt8](data)
        var cursor = 0
        // CMS ContentInfo -> SignedData -> EncapsulatedContentInfo -> data OCTET STRING.
        guard let root = next(bytes, &cursor, bytes.count), root.tag == 0x30, cursor == bytes.count,
              let outer = children(bytes, root), outer.count == 2,
              outer[0].tag == 0x06, Array(bytes[outer[0].body]) == [0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x07,0x02],
              outer[1].tag == 0xa0, let wrapper = children(bytes, outer[1]), wrapper.count == 1, wrapper[0].tag == 0x30,
              let signed = children(bytes, wrapper[0]), signed.count >= 4,
              signed[0].tag == 0x02, signed[1].tag == 0x31, signed[2].tag == 0x30,
              let content = children(bytes, signed[2]), content.count == 2,
              content[0].tag == 0x06, Array(bytes[content[0].body]) == [0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x07,0x01],
              content[1].tag == 0xa0, let payload = children(bytes, content[1]), payload.count == 1, payload[0].tag == 0x04,
              let plist = try? PropertyListSerialization.propertyList(from: Data(bytes[payload[0].body]), options: [], format: nil),
              let profile = plist as? [String: Any], let expiry = profile["ExpirationDate"] as? Date else { return nil }
        return expiry
    }
    static func installed(bundle: Bundle = .main) -> Date? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 4 * 1024 * 1024,
              let data = try? Data(contentsOf: url) else { return nil }
        return expiration(in: data)
    }
    static func remaining(until expiry: Date, now: Date) -> String {
        let seconds = expiry.timeIntervalSince(now)
        guard seconds > 0 else { return "Đã hết hạn" }
        let minutes = Int(seconds / 60)
        if minutes == 0 { return "Còn dưới 1 phút" }
        if minutes >= 1440 { return "Còn \(minutes / 1440) ngày \((minutes % 1440) / 60) giờ" }
        if minutes >= 60 { return "Còn \(minutes / 60) giờ \(minutes % 60) phút" }
        return "Còn \(minutes) phút"
    }
    static func shouldRenew(until expiry: Date, now: Date) -> Bool {
        expiry.timeIntervalSince(now) <= 48 * 3600
    }
}
