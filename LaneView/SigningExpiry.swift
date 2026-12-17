import Foundation

/// Read-only, best-effort inspection of the locally installed provisioning profile.
/// Supports definite-length DER and indefinite-length BER CMS envelopes used by Apple and Sideloadly.
/// This is not signature validation or a guarantee of app availability.
enum SigningExpiry {
    private struct Node {
        let tag: UInt8
        let body: Range<Int>
        let children: [Node]?
    }

    private static let maxSize = 4 * 1024 * 1024
    private static let maxDepth = 16
    private static let maxChildren = 128

    private static func parse(_ bytes: [UInt8], _ cursor: inout Int, _ end: Int, depth: Int = 0) -> Node? {
        guard depth <= maxDepth, cursor >= 0, end <= bytes.count, cursor < end else { return nil }
        let tag = bytes[cursor]; cursor += 1
        guard cursor < end, tag & 0x1f != 0x1f else { return nil }
        let isConstructed = (tag & 0x20) != 0
        let first = Int(bytes[cursor]); cursor += 1

        if first == 0x80 {
            // Indefinite-length BER: valid only for constructed encodings, terminated by EOC (0x00 0x00).
            guard isConstructed else { return nil }
            let bodyStart = cursor
            var kids: [Node] = []
            while cursor + 1 < end {
                if bytes[cursor] == 0x00 && bytes[cursor + 1] == 0x00 {
                    let bodyEnd = cursor
                    cursor += 2
                    return Node(tag: tag, body: bodyStart..<bodyEnd, children: kids)
                }
                guard kids.count < maxChildren, let child = parse(bytes, &cursor, end, depth: depth + 1) else { return nil }
                kids.append(child)
            }
            return nil
        }

        var length = first
        if first > 0x80 {
            let count = first & 0x7f
            guard (1...4).contains(count), count <= end - cursor else { return nil }
            length = 0
            for _ in 0..<count {
                length = length * 256 + Int(bytes[cursor])
                cursor += 1
            }
        }
        guard length >= 0, length <= end - cursor else { return nil }
        let result = Node(tag: tag, body: cursor..<(cursor + length), children: nil)
        cursor += length
        return result
    }

    private static func children(_ bytes: [UInt8], _ parent: Node, depth: Int = 0) -> [Node]? {
        if let kids = parent.children { return kids }
        var cursor = parent.body.lowerBound
        var result: [Node] = []
        while cursor < parent.body.upperBound {
            guard result.count < maxChildren, let child = parse(bytes, &cursor, parent.body.upperBound, depth: depth + 1) else { return nil }
            result.append(child)
        }
        return result
    }

    private static func octetBytes(_ bytes: [UInt8], _ node: Node, depth: Int = 0) -> Data? {
        guard depth <= maxDepth else { return nil }
        if node.tag == 0x04 {
            return Data(bytes[node.body])
        }
        if node.tag == 0x24 {
            guard let parts = children(bytes, node, depth: depth + 1), !parts.isEmpty else { return nil }
            var combined = Data()
            for part in parts {
                guard let chunk = octetBytes(bytes, part, depth: depth + 1) else { return nil }
                combined.append(chunk)
            }
            return combined
        }
        return nil
    }

    static func expiration(in data: Data) -> Date? {
        guard !data.isEmpty, data.count <= maxSize else { return nil }
        let bytes = [UInt8](data)
        var cursor = 0
        // CMS ContentInfo -> SignedData -> EncapsulatedContentInfo -> data OCTET STRING (DER or BER).
        guard let root = parse(bytes, &cursor, bytes.count), root.tag == 0x30, cursor == bytes.count,
              let outer = children(bytes, root), outer.count == 2,
              outer[0].tag == 0x06, Array(bytes[outer[0].body]) == [0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x07,0x02],
              outer[1].tag == 0xa0, let wrapper = children(bytes, outer[1]), wrapper.count == 1, wrapper[0].tag == 0x30,
              let signed = children(bytes, wrapper[0]), signed.count >= 4,
              signed[0].tag == 0x02, signed[1].tag == 0x31, signed[2].tag == 0x30,
              let content = children(bytes, signed[2]), content.count == 2,
              content[0].tag == 0x06, Array(bytes[content[0].body]) == [0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x07,0x01],
              content[1].tag == 0xa0, let payloadNodes = children(bytes, content[1]), payloadNodes.count == 1,
              let payloadData = octetBytes(bytes, payloadNodes[0]),
              let plist = try? PropertyListSerialization.propertyList(from: payloadData, options: [], format: nil),
              let profile = plist as? [String: Any], let expiry = profile["ExpirationDate"] as? Date else { return nil }
        return expiry
    }

    static func installed(bundle: Bundle = .main) -> Date? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= maxSize,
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

    static func remainingDays(until expiry: Date, now: Date) -> String {
        let seconds = expiry.timeIntervalSince(now)
        guard seconds > 0 else { return "Đã hết hạn" }
        let minutes = Int(seconds / 60)
        if minutes == 0 { return "Còn dưới 1 phút" }
        if minutes >= 1440 { return "Còn \(minutes / 1440) ngày" }
        if minutes >= 60 { return "Còn \(minutes / 60) giờ" }
        return "Còn \(minutes) phút"
    }

    static func shouldRenew(until expiry: Date, now: Date) -> Bool {
        expiry.timeIntervalSince(now) <= 48 * 3600
    }
}
