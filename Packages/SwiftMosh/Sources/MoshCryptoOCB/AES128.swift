import CommonCrypto
import Foundation

public enum AES128Error: Error, Sendable {
    case invalidKeyLength(Int)
    case invalidBlockLength(Int)
}

public struct AES128: Sendable {
    private let storage: LockedAES128

    public init(key: Data) throws {
        guard key.count == 16 else { throw AES128Error.invalidKeyLength(key.count) }
        storage = LockedAES128(key: key)
    }

    public func encryptBlock(_ block: Data) throws -> Data {
        try Data(encryptBlockBytes(Array(block)))
    }

    public func decryptBlock(_ block: Data) throws -> Data {
        try Data(decryptBlockBytes(Array(block)))
    }

    func encryptBlockBytes(_ block: [UInt8]) throws -> [UInt8] {
        try cryptBlockBytes(block, decrypting: false)
    }

    func decryptBlockBytes(_ block: [UInt8]) throws -> [UInt8] {
        try cryptBlockBytes(block, decrypting: true)
    }

    private func cryptBlockBytes(_ block: [UInt8], decrypting: Bool) throws -> [UInt8] {
        guard block.count == 16 else { throw AES128Error.invalidBlockLength(block.count) }
        return withECB { ecb in
            let input = block.withUnsafeBytes { $0.loadUnaligned(as: AESBlock.self) }
            var result = ecb.cryptBlock(input, decrypting: decrypting)
            return withUnsafeBytes(of: &result) { Array($0) }
        }
    }

    // (Waycar patch) Lock once for the whole OCB message, not per block.
    func withECB<T>(_ body: (AES128ECB) throws -> T) rethrows -> T {
        try storage.withECB(body)
    }
}

typealias AESBlock = SIMD16<UInt8>

/// (Waycar patch) CCCryptors keep the key schedule, but are not documented
/// thread-safe. Copies share this lock, including concurrent seal/open calls.
/// NSLock supports the package's iOS 16 / macOS 13 minimums.
private final class LockedAES128: @unchecked Sendable {
    private let lock = NSLock()
    private let ecb: AES128ECB

    init(key: Data) { ecb = AES128ECB(key: key) }

    func withECB<T>(_ body: (AES128ECB) throws -> T) rethrows -> T {
        try lock.withLock { try body(ecb) }
    }
}

/// Only accessed inside LockedAES128's synchronous critical section.
final class AES128ECB {
    private let encryptor: CCCryptorRef
    private let decryptor: CCCryptorRef

    init(key: Data) {
        func create(_ operation: CCOperation) -> CCCryptorRef {
            var cryptor: CCCryptorRef?
            let status = key.withUnsafeBytes { bytes in
                CCCryptorCreate(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                                bytes.baseAddress, kCCKeySizeAES128, nil, &cryptor)
            }
            guard status == kCCSuccess, let cryptor else {
                fatalError("CCCryptorCreate failed with status \(status)")
            }
            return cryptor
        }
        encryptor = create(CCOperation(kCCEncrypt))
        decryptor = create(CCOperation(kCCDecrypt))
    }

    deinit {
        CCCryptorRelease(encryptor)
        CCCryptorRelease(decryptor)
    }

    func cryptBlock(_ block: AESBlock, decrypting: Bool = false) -> AESBlock {
        var input = block
        var output = AESBlock()
        withUnsafeBytes(of: &input) { source in
            withUnsafeMutableBytes(of: &output) { destination in
                update(source, into: destination, decrypting: decrypting)
            }
        }
        return output
    }

    /// ECB without padding; every call consumes complete blocks and retains
    /// no partial block. CommonCrypto permits identical input/output buffers.
    func update(_ input: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer,
                decrypting: Bool = false) {
        guard !input.isEmpty else { return }
        precondition(input.count.isMultiple(of: 16) && output.count >= input.count)
        var moved = 0
        let status = CCCryptorUpdate(decrypting ? decryptor : encryptor,
                                    input.baseAddress, input.count,
                                    output.baseAddress, output.count, &moved)
        guard status == kCCSuccess, moved == input.count else {
            fatalError("CCCryptorUpdate failed with status \(status), moved \(moved)")
        }
    }
}
