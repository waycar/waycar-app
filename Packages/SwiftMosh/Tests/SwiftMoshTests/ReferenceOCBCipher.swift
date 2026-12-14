// Straightforward pre-patch OCB retained as an independent equivalence oracle.
import CommonCrypto
import Foundation
@testable import MoshCryptoOCB

struct ReferenceOCBCipher: Sendable {
    private let aes: ReferenceAES128
    private let tagLength: Int

    init(key: Data, tagLength: Int = 16) throws {
        guard (1...16).contains(tagLength) else {
            throw OCBCipherError.invalidTagLength(tagLength)
        }
        self.aes = try ReferenceAES128(key: key)
        self.tagLength = tagLength
    }

    func seal(
        plaintext: Data,
        nonce: Data,
        associatedData: Data = Data()
    ) throws -> OCBSealedBox {
        try OCBNonce.validate(nonce)

        let lStar = try aes.encryptBlockBytes(ReferenceOCBBlockOps.zero)
        let lDollar = ReferenceOCBBlockOps.double(lStar)
        var lValues = [ReferenceOCBBlockOps.double(lDollar)] // L_0, L_1, ...

        let offset0 = try initialOffset(nonce: Array(nonce))
        let adHash = try hashAssociatedData(
            Array(associatedData),
            lStar: lStar,
            lValues: &lValues
        )

        let plaintextBytes = Array(plaintext)
        var offset = offset0
        var checksum = ReferenceOCBBlockOps.zero
        var ciphertext = [UInt8]()
        ciphertext.reserveCapacity(plaintextBytes.count)

        let fullBlocks = plaintextBytes.count / 16
        if fullBlocks > 0 {
            for blockNumber in 1...fullBlocks {
                let blockStart = (blockNumber - 1) * 16
                let plainBlock = Array(plaintextBytes[blockStart..<blockStart + 16])
                offset = ReferenceOCBBlockOps.xor(
                    offset,
                    lValue(forNTZ: blockNumber.trailingZeroBitCount, lValues: &lValues)
                )

                let encrypted = try aes.encryptBlockBytes(ReferenceOCBBlockOps.xor(plainBlock, offset))
                let cipherBlock = ReferenceOCBBlockOps.xor(encrypted, offset)

                ciphertext.append(contentsOf: cipherBlock)
                checksum = ReferenceOCBBlockOps.xor(checksum, plainBlock)
            }
        }

        let remainder = plaintextBytes.count % 16
        if remainder > 0 {
            offset = ReferenceOCBBlockOps.xor(offset, lStar)
            let pad = try aes.encryptBlockBytes(offset)

            let partialStart = fullBlocks * 16
            let partialPlaintext = Array(plaintextBytes[partialStart..<partialStart + remainder])
            ciphertext.append(contentsOf: ReferenceOCBBlockOps.xorPrefix(partialPlaintext, with: pad))
            checksum = ReferenceOCBBlockOps.xor(checksum, ReferenceOCBBlockOps.pad(partialPlaintext))
        }

        let tagInput = ReferenceOCBBlockOps.xor(ReferenceOCBBlockOps.xor(checksum, offset), lDollar)
        let encryptedTagInput = try aes.encryptBlockBytes(tagInput)
        let fullTag = ReferenceOCBBlockOps.xor(encryptedTagInput, adHash)

        return OCBSealedBox(
            ciphertext: Data(ciphertext),
            tag: Data(fullTag.prefix(tagLength))
        )
    }

    func open(
        ciphertext: Data,
        nonce: Data,
        tag: Data,
        associatedData: Data = Data()
    ) throws -> Data {
        try OCBNonce.validate(nonce)
        guard tag.count == tagLength else {
            throw OCBCipherError.invalidTagLength(tag.count)
        }

        let lStar = try aes.encryptBlockBytes(ReferenceOCBBlockOps.zero)
        let lDollar = ReferenceOCBBlockOps.double(lStar)
        var lValues = [ReferenceOCBBlockOps.double(lDollar)] // L_0, L_1, ...

        let offset0 = try initialOffset(nonce: Array(nonce))
        let adHash = try hashAssociatedData(
            Array(associatedData),
            lStar: lStar,
            lValues: &lValues
        )

        let ciphertextBytes = Array(ciphertext)
        var offset = offset0
        var checksum = ReferenceOCBBlockOps.zero
        var plaintext = [UInt8]()
        plaintext.reserveCapacity(ciphertextBytes.count)

        let fullBlocks = ciphertextBytes.count / 16
        if fullBlocks > 0 {
            for blockNumber in 1...fullBlocks {
                let blockStart = (blockNumber - 1) * 16
                let cipherBlock = Array(ciphertextBytes[blockStart..<blockStart + 16])
                offset = ReferenceOCBBlockOps.xor(
                    offset,
                    lValue(forNTZ: blockNumber.trailingZeroBitCount, lValues: &lValues)
                )

                let decrypted = try aes.decryptBlockBytes(ReferenceOCBBlockOps.xor(cipherBlock, offset))
                let plainBlock = ReferenceOCBBlockOps.xor(decrypted, offset)

                plaintext.append(contentsOf: plainBlock)
                checksum = ReferenceOCBBlockOps.xor(checksum, plainBlock)
            }
        }

        let remainder = ciphertextBytes.count % 16
        if remainder > 0 {
            offset = ReferenceOCBBlockOps.xor(offset, lStar)
            let pad = try aes.encryptBlockBytes(offset)

            let partialStart = fullBlocks * 16
            let partialCiphertext = Array(ciphertextBytes[partialStart..<partialStart + remainder])
            let partialPlaintext = ReferenceOCBBlockOps.xorPrefix(partialCiphertext, with: pad)

            plaintext.append(contentsOf: partialPlaintext)
            checksum = ReferenceOCBBlockOps.xor(checksum, ReferenceOCBBlockOps.pad(partialPlaintext))
        }

        let tagInput = ReferenceOCBBlockOps.xor(ReferenceOCBBlockOps.xor(checksum, offset), lDollar)
        let encryptedTagInput = try aes.encryptBlockBytes(tagInput)
        let fullTag = ReferenceOCBBlockOps.xor(encryptedTagInput, adHash)

        guard ReferenceOCBBlockOps.constantTimeEqual(Array(tag), Array(fullTag.prefix(tag.count))) else {
            throw OCBCipherError.authenticationFailed
        }

        return Data(plaintext)
    }

    private func initialOffset(nonce: [UInt8]) throws -> [UInt8] {
        var nonceBlock = ReferenceOCBBlockOps.zero
        nonceBlock[0] = UInt8(((tagLength * 8) % 128) << 1)

        let start = 16 - nonce.count
        nonceBlock[start - 1] |= 0x01
        for index in 0..<nonce.count {
            nonceBlock[start + index] = nonce[index]
        }

        let bottom = Int(nonceBlock[15] & 0x3F)
        nonceBlock[15] &= 0xC0

        let kTop = try aes.encryptBlockBytes(nonceBlock)
        var stretch = kTop
        for index in 0..<8 {
            stretch.append(kTop[index] ^ kTop[index + 1])
        }

        let byteShift = bottom / 8
        let bitShift = bottom % 8

        var offset = ReferenceOCBBlockOps.zero
        for index in 0..<16 {
            let first = stretch[byteShift + index]
            if bitShift == 0 {
                offset[index] = first
            } else {
                let second = stretch[byteShift + index + 1]
                offset[index] = (first << bitShift) | (second >> (8 - bitShift))
            }
        }

        return offset
    }

    private func hashAssociatedData(
        _ associatedData: [UInt8],
        lStar: [UInt8],
        lValues: inout [[UInt8]]
    ) throws -> [UInt8] {
        var sum = ReferenceOCBBlockOps.zero
        var offset = ReferenceOCBBlockOps.zero

        let fullBlocks = associatedData.count / 16
        if fullBlocks > 0 {
            for blockNumber in 1...fullBlocks {
                let blockStart = (blockNumber - 1) * 16
                let block = Array(associatedData[blockStart..<blockStart + 16])
                offset = ReferenceOCBBlockOps.xor(
                    offset,
                    lValue(forNTZ: blockNumber.trailingZeroBitCount, lValues: &lValues)
                )

                let encrypted = try aes.encryptBlockBytes(ReferenceOCBBlockOps.xor(block, offset))
                sum = ReferenceOCBBlockOps.xor(sum, encrypted)
            }
        }

        let remainder = associatedData.count % 16
        if remainder > 0 {
            let partialStart = fullBlocks * 16
            let partialBlock = Array(associatedData[partialStart..<partialStart + remainder])

            offset = ReferenceOCBBlockOps.xor(offset, lStar)
            let encrypted = try aes.encryptBlockBytes(
                ReferenceOCBBlockOps.xor(ReferenceOCBBlockOps.pad(partialBlock), offset)
            )
            sum = ReferenceOCBBlockOps.xor(sum, encrypted)
        }

        return sum
    }

    private func lValue(forNTZ ntz: Int, lValues: inout [[UInt8]]) -> [UInt8] {
        while lValues.count <= ntz {
            lValues.append(ReferenceOCBBlockOps.double(lValues[lValues.count - 1]))
        }
        return lValues[ntz]
    }
}

private enum ReferenceOCBBlockOps {
    static let zero = [UInt8](repeating: 0, count: 16)

    static func xor(_ lhs: [UInt8], _ rhs: [UInt8]) -> [UInt8] {
        var output = zero
        for index in 0..<16 {
            output[index] = lhs[index] ^ rhs[index]
        }
        return output
    }

    static func xorPrefix(_ lhs: [UInt8], with rhs: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: lhs.count)
        for index in lhs.indices {
            output[index] = lhs[index] ^ rhs[index]
        }
        return output
    }

    static func double(_ block: [UInt8]) -> [UInt8] {
        var output = zero
        var carry: UInt8 = 0

        for index in stride(from: 15, through: 0, by: -1) {
            let value = block[index]
            output[index] = (value << 1) | carry
            carry = (value & 0x80) >> 7
        }

        if carry != 0 {
            output[15] ^= 0x87
        }

        return output
    }

    static func pad(_ bytes: [UInt8]) -> [UInt8] {
        var output = zero
        for index in bytes.indices {
            output[index] = bytes[index]
        }
        if bytes.count < 16 {
            output[bytes.count] = 0x80
        }
        return output
    }

    static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else {
            return false
        }

        var diff: UInt8 = 0
        for index in lhs.indices {
            diff |= lhs[index] ^ rhs[index]
        }
        return diff == 0
    }
}


private struct ReferenceAES128: Sendable {
    private let key: Data

    init(key: Data) throws {
        guard key.count == 16 else { throw AES128Error.invalidKeyLength(key.count) }
        self.key = key
    }

    func encryptBlock(_ block: Data) throws -> Data {
        try Data(encryptBlockBytes(Array(block)))
    }

    func decryptBlock(_ block: Data) throws -> Data {
        try Data(decryptBlockBytes(Array(block)))
    }

    func encryptBlockBytes(_ block: [UInt8]) throws -> [UInt8] {
        guard block.count == 16 else { throw AES128Error.invalidBlockLength(block.count) }
        return try ccCrypt(operation: CCOperation(kCCEncrypt), input: block)
    }

    func decryptBlockBytes(_ block: [UInt8]) throws -> [UInt8] {
        guard block.count == 16 else { throw AES128Error.invalidBlockLength(block.count) }
        return try ccCrypt(operation: CCOperation(kCCDecrypt), input: block)
    }

    private func ccCrypt(operation: CCOperation, input: [UInt8]) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: 16)
        var outputLength: Int = 0
        let status = key.withUnsafeBytes { keyPtr in
            input.withUnsafeBytes { inputPtr in
                output.withUnsafeMutableBytes { outputPtr in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES128),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress, kCCKeySizeAES128,
                        nil,
                        inputPtr.baseAddress, 16,
                        outputPtr.baseAddress, 16,
                        &outputLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            fatalError("CCCrypt failed with status \(status)")
        }
        return output
    }
}
