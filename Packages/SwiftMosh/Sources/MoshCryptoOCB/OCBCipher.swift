import Foundation

public enum OCBCipherError: Error, Sendable {
    case invalidNonceLength(Int)
    case invalidTagLength(Int)
    case authenticationFailed
    case invalidPrintableKeyLength(Int)
    case invalidPrintableKeyEncoding
}

public struct OCBSealedBox: Sendable, Hashable {
    public let ciphertext: Data
    public let tag: Data

    public init(ciphertext: Data, tag: Data) {
        self.ciphertext = ciphertext
        self.tag = tag
    }
}

public enum OCBNonce {
    public static let recommendedLength = 12

    public static func random(length: Int = recommendedLength) throws -> Data {
        guard (1...15).contains(length) else {
            throw OCBCipherError.invalidNonceLength(length)
        }

        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: length)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: UInt8.min...UInt8.max, using: &generator)
        }
        return Data(bytes)
    }

    public static func from(messageID: UInt32, sequence: UInt64) -> Data {
        var out = Data(capacity: MemoryLayout<UInt32>.size + MemoryLayout<UInt64>.size)

        var messageID = messageID.bigEndian
        Swift.withUnsafeBytes(of: &messageID) { out.append(contentsOf: $0) }

        var sequence = sequence.bigEndian
        Swift.withUnsafeBytes(of: &sequence) { out.append(contentsOf: $0) }

        return out
    }

    public static func validate(_ nonce: Data) throws {
        guard (1...15).contains(nonce.count) else {
            throw OCBCipherError.invalidNonceLength(nonce.count)
        }
    }
}

public struct MoshBase64Key: Sendable, Hashable, Codable {
    public let raw: Data

    public init(raw: Data) throws {
        guard raw.count == 16 else {
            throw OCBCipherError.invalidPrintableKeyLength(raw.count)
        }
        self.raw = raw
    }

    public init(printableKey: String) throws {
        guard printableKey.count == 22 else {
            throw OCBCipherError.invalidPrintableKeyLength(printableKey.count)
        }
        guard let decoded = Data(base64Encoded: printableKey + "=="), decoded.count == 16 else {
            throw OCBCipherError.invalidPrintableKeyEncoding
        }
        self.raw = decoded
    }

    public var printable: String {
        let encoded = raw.base64EncodedString()
        return String(encoded.prefix(22))
    }
}

public struct OCBCipher: Sendable {
    private let aes: AES128
    private let tagLength: Int
    private let lStar: AESBlock
    private let lDollar: AESBlock
    private let lValues: [AESBlock]

    public init(key: Data, tagLength: Int = 16) throws {
        guard (1...16).contains(tagLength) else {
            throw OCBCipherError.invalidTagLength(tagLength)
        }
        let aes = try AES128(key: key)
        self.aes = aes
        self.tagLength = tagLength
        // (Waycar patch) Key-dependent constants are immutable and shared
        // by every message. Int.bitWidth covers every addressable block count.
        let star = aes.withECB { $0.cryptBlock(AESBlock()) }
        lStar = star
        lDollar = Self.double(star)
        var values = [Self.double(lDollar)]
        for _ in 1..<Int.bitWidth { values.append(Self.double(values[values.count - 1])) }
        lValues = values
    }

    public func seal(
        plaintext: Data,
        nonce: Data,
        associatedData: Data = Data()
    ) throws -> OCBSealedBox {
        try OCBNonce.validate(nonce)
        return aes.withECB { ecb in
            let (ciphertext, fullTag) = crypt(plaintext, nonce: nonce, associatedData: associatedData,
                                          decrypting: false, ecb: ecb)
            var tag = fullTag
            return withUnsafeBytes(of: &tag) {
                OCBSealedBox(ciphertext: ciphertext, tag: Data($0.prefix(tagLength)))
            }
        }
    }

    public func open(
        ciphertext: Data,
        nonce: Data,
        tag: Data,
        associatedData: Data = Data()
    ) throws -> Data {
        try OCBNonce.validate(nonce)
        guard tag.count == tagLength else { throw OCBCipherError.invalidTagLength(tag.count) }
        return try aes.withECB { ecb in
            let (plaintext, expected) = crypt(ciphertext, nonce: nonce, associatedData: associatedData,
                                              decrypting: true, ecb: ecb)
            // Constant-time comparison: inspect every tag byte before deciding.
            var difference: UInt8 = 0
            for (index, byte) in tag.enumerated() { difference |= byte ^ expected[index] }
            guard difference == 0 else { throw OCBCipherError.authenticationFailed }
            return plaintext
        }
    }

    /// (Waycar patch) SIMD blocks avoid per-block arrays. Pre/post whitening
    /// surrounds one in-place ECB update for all complete message blocks.
    private func crypt(_ input: Data, nonce: Data, associatedData: Data,
                       decrypting: Bool, ecb: AES128ECB) -> (Data, AESBlock) {
        let full = input.count / 16
        let remainder = input.count % 16
        var offset = initialOffset(nonce: nonce, ecb: ecb)
        var checksum = AESBlock()
        var output = Data(count: input.count)
        output.withUnsafeMutableBytes { destination in
            input.withUnsafeBytes { source in
                if full > 0 {
                    withUnsafeTemporaryAllocation(of: AESBlock.self, capacity: full) { offsets in
                        for i in 0..<full {
                            offset ^= lValues[(i + 1).trailingZeroBitCount]
                            offsets[i] = offset
                            let block = source.loadUnaligned(fromByteOffset: i * 16, as: AESBlock.self)
                            if !decrypting { checksum ^= block }
                            destination.storeBytes(of: block ^ offset, toByteOffset: i * 16, as: AESBlock.self)
                        }
                        let blocks = UnsafeMutableRawBufferPointer(rebasing: destination[..<(full * 16)])
                        ecb.update(UnsafeRawBufferPointer(blocks), into: blocks, decrypting: decrypting)
                        for i in 0..<full {
                            let block = destination.loadUnaligned(fromByteOffset: i * 16, as: AESBlock.self) ^ offsets[i]
                            if decrypting { checksum ^= block }
                            destination.storeBytes(of: block, toByteOffset: i * 16, as: AESBlock.self)
                        }
                    }
                }
                if remainder > 0 {
                    offset ^= lStar
                    let pad = ecb.cryptBlock(offset)
                    var partial = AESBlock()
                    for j in 0..<remainder {
                        let byte = source[full * 16 + j] ^ pad[j]
                        destination[full * 16 + j] = byte
                        partial[j] = decrypting ? byte : source[full * 16 + j]
                    }
                    partial[remainder] = 0x80
                    checksum ^= partial
                }
            }
        }
        let tag = ecb.cryptBlock(checksum ^ offset ^ lDollar) ^ hashAssociatedData(associatedData, ecb: ecb)
        return (output, tag)
    }

    private func initialOffset(nonce: Data, ecb: AES128ECB) -> AESBlock {
        var top = AESBlock()
        top[0] = UInt8(((tagLength * 8) % 128) << 1)
        let start = 16 - nonce.count
        top[start - 1] |= 0x01
        for (index, byte) in nonce.enumerated() { top[start + index] = byte }
        let bottom = Int(top[15] & 0x3F)
        top[15] &= 0xC0
        let kTop = ecb.cryptBlock(top)
        var stretch = SIMD32<UInt8>()
        for i in 0..<16 { stretch[i] = kTop[i] }
        for i in 0..<8 { stretch[16 + i] = kTop[i] ^ kTop[i + 1] }
        let byteShift = bottom / 8
        let bitShift = bottom % 8
        var offset = AESBlock()
        for i in 0..<16 {
            let first = stretch[byteShift + i]
            offset[i] = bitShift == 0 ? first : (first << bitShift) | (stretch[byteShift + i + 1] >> (8 - bitShift))
        }
        return offset
    }

    private func hashAssociatedData(_ data: Data, ecb: AES128ECB) -> AESBlock {
        let full = data.count / 16
        let remainder = data.count % 16
        var sum = AESBlock()
        var offset = AESBlock()
        // AD needs no post-whitening: encrypt the pre-whitened blocks in a
        // single buffer, then fold them into the authentication sum.
        if full > 0 {
            var blocks = Data(count: full * 16)
            blocks.withUnsafeMutableBytes { destination in
                data.withUnsafeBytes { source in
                    for i in 0..<full {
                        offset ^= lValues[(i + 1).trailingZeroBitCount]
                        let block = source.loadUnaligned(fromByteOffset: i * 16, as: AESBlock.self)
                        destination.storeBytes(of: block ^ offset, toByteOffset: i * 16, as: AESBlock.self)
                    }
                }
                ecb.update(UnsafeRawBufferPointer(destination), into: destination)
                for i in 0..<full {
                    sum ^= destination.loadUnaligned(fromByteOffset: i * 16, as: AESBlock.self)
                }
            }
        }
        if remainder > 0 {
            var partial = AESBlock()
            data.withUnsafeBytes { source in
                for j in 0..<remainder { partial[j] = source[full * 16 + j] }
            }
            partial[remainder] = 0x80
            sum ^= ecb.cryptBlock(partial ^ offset ^ lStar)
        }
        return sum
    }

    private static func double(_ block: AESBlock) -> AESBlock {
        var result = AESBlock()
        var carry: UInt8 = 0
        for i in stride(from: 15, through: 0, by: -1) {
            result[i] = (block[i] << 1) | carry
            carry = block[i] >> 7
        }
        if carry != 0 { result[15] ^= 0x87 }
        return result
    }
}

enum OCBTestHooks {
    static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for i in lhs.indices { difference |= lhs[i] ^ rhs[i] }
        return difference == 0
    }
}
