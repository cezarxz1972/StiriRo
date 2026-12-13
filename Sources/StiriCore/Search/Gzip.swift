import Foundation

/// Minimal gzip/DEFLATE (RFC 1951/1952) decoder in pure Swift, so `.xml.gz` sitemaps can be read
/// identically on macOS and Linux without zlib bindings. Output is capped to protect memory.
public enum Gzip {
    public static func isGzip(_ data: Data) -> Bool {
        data.count >= 18 && data[data.startIndex] == 0x1f && data[data.startIndex + 1] == 0x8b
    }

    /// Decompressed payload, or nil for malformed input or output beyond `limit` bytes.
    public static func decompress(_ data: Data, limit: Int = 24 << 20) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var offset = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard offset + 2 <= bytes.count else { return nil }
            let extraLength = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
            offset += 2 + extraLength
        }
        if flags & 0x08 != 0 { // FNAME
            while offset < bytes.count && bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x10 != 0 { // FCOMMENT
            while offset < bytes.count && bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { offset += 2 } // FHCRC
        guard offset < bytes.count else { return nil }
        var inflater = Inflater(input: bytes, start: offset, limit: limit)
        guard let output = inflater.run() else { return nil }
        return Data(output)
    }
}

/// DEFLATE decoder (stored, fixed and dynamic Huffman blocks).
struct Inflater {
    private let input: [UInt8]
    private var position: Int
    private var bitBuffer: UInt32 = 0
    private var bitCount = 0
    private var output: [UInt8] = []
    private let limit: Int

    init(input: [UInt8], start: Int, limit: Int) {
        self.input = input
        self.position = start
        self.limit = limit
        output.reserveCapacity(min(limit, input.count * 4))
    }

    private struct Huffman {
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [Int] = []

        init?(lengths: [Int]) {
            for length in lengths { counts[length] += 1 }
            counts[0] = 0
            var left = 1
            for bits in 1..<16 {
                left <<= 1
                left -= counts[bits]
                if left < 0 { return nil } // over-subscribed
            }
            var offsets = [Int](repeating: 0, count: 16)
            for bits in 1..<15 { offsets[bits + 1] = offsets[bits] + counts[bits] }
            symbols = [Int](repeating: 0, count: lengths.count)
            for (symbol, length) in lengths.enumerated() where length != 0 {
                symbols[offsets[length]] = symbol
                offsets[length] += 1
            }
        }
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073,
                                   4097, 6145, 8193, 12289, 16385, 24577]
    private static let distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    mutating func run() -> [UInt8]? {
        var last = false
        while !last {
            guard let final = bits(1), let type = bits(2) else { return nil }
            last = final == 1
            switch type {
            case 0: guard stored() else { return nil }
            case 1: guard fixed() else { return nil }
            case 2: guard dynamic() else { return nil }
            default: return nil
            }
        }
        return output
    }

    private mutating func bits(_ count: Int) -> Int? {
        while bitCount < count {
            guard position < input.count else { return nil }
            bitBuffer |= UInt32(input[position]) << UInt32(bitCount)
            position += 1
            bitCount += 8
        }
        let value = Int(bitBuffer & ((1 << UInt32(count)) - 1))
        bitBuffer >>= UInt32(count)
        bitCount -= count
        return value
    }

    private mutating func stored() -> Bool {
        bitBuffer = 0
        bitCount = 0
        guard position + 4 <= input.count else { return false }
        let length = Int(input[position]) | Int(input[position + 1]) << 8
        let complement = Int(input[position + 2]) | Int(input[position + 3]) << 8
        position += 4
        guard length == (~complement & 0xffff), position + length <= input.count, output.count + length <= limit else { return false }
        output.append(contentsOf: input[position..<(position + length)])
        position += length
        return true
    }

    private mutating func decode(_ table: Huffman) -> Int? {
        var code = 0, first = 0, index = 0
        for length in 1..<16 {
            guard let bit = bits(1) else { return nil }
            code |= bit
            let count = table.counts[length]
            if code - count < first { return table.symbols[index + (code - first)] }
            index += count
            first += count
            first <<= 1
            code <<= 1
        }
        return nil
    }

    private mutating func codes(_ lengthCode: Huffman, _ distCode: Huffman) -> Bool {
        while true {
            guard let symbol = decode(lengthCode) else { return false }
            if symbol < 256 {
                guard output.count < limit else { return false }
                output.append(UInt8(symbol))
            } else if symbol == 256 {
                return true
            } else {
                let index = symbol - 257
                guard index < 29, let extra = bits(Self.lengthExtra[index]) else { return false }
                let length = Self.lengthBase[index] + extra
                guard let distSymbol = decode(distCode), distSymbol < 30,
                      let distExtra = bits(Self.distExtra[distSymbol]) else { return false }
                let distance = Self.distBase[distSymbol] + distExtra
                guard distance <= output.count, output.count + length <= limit else { return false }
                let start = output.count - distance
                for i in 0..<length { output.append(output[start + i]) }
            }
        }
    }

    private mutating func fixed() -> Bool {
        var lengths = [Int](repeating: 8, count: 288)
        for i in 144..<256 { lengths[i] = 9 }
        for i in 256..<280 { lengths[i] = 7 }
        guard let lengthCode = Huffman(lengths: lengths),
              let distCode = Huffman(lengths: [Int](repeating: 5, count: 30)) else { return false }
        return codes(lengthCode, distCode)
    }

    private mutating func dynamic() -> Bool {
        guard let hlit = bits(5), let hdist = bits(5), let hclen = bits(4) else { return false }
        let nlen = hlit + 257, ndist = hdist + 1, ncode = hclen + 4
        guard nlen <= 286, ndist <= 30 else { return false }
        var codeLengths = [Int](repeating: 0, count: 19)
        for i in 0..<ncode {
            guard let value = bits(3) else { return false }
            codeLengths[Self.codeLengthOrder[i]] = value
        }
        guard let lengthTable = Huffman(lengths: codeLengths) else { return false }
        var lengths: [Int] = []
        while lengths.count < nlen + ndist {
            guard let symbol = decode(lengthTable) else { return false }
            switch symbol {
            case 0..<16:
                lengths.append(symbol)
            case 16:
                guard let previous = lengths.last, let repeatCount = bits(2) else { return false }
                lengths += Array(repeating: previous, count: 3 + repeatCount)
            case 17:
                guard let repeatCount = bits(3) else { return false }
                lengths += Array(repeating: 0, count: 3 + repeatCount)
            default:
                guard let repeatCount = bits(7) else { return false }
                lengths += Array(repeating: 0, count: 11 + repeatCount)
            }
        }
        guard lengths.count == nlen + ndist, lengths[256] != 0,
              let lengthCode = Huffman(lengths: Array(lengths[0..<nlen])),
              let distCode = Huffman(lengths: Array(lengths[nlen...])) else { return false }
        return codes(lengthCode, distCode)
    }
}
