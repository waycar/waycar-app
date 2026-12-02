import Foundation

/// The bounded read behind previewing a file a terminal line named.
///
/// The path comes from remote terminal output, so it is untrusted. It never
/// reaches a shell: the read is SFTP alone, where a path is data. Only a
/// regular file is read, from one open handle whose type and size were
/// checked with `fstat`, and never more than ``maximumBytes``.
enum RemoteFilePreview {
    /// Large enough for screenshots, PDFs, and logs; small enough that a
    /// mistaken tap on a build artifact cannot pull a disk image over a
    /// phone connection.
    static let maximumBytes = 25 * 1024 * 1024
}

enum RemoteFilePreviewError: Error, Equatable, Sendable, LocalizedError {
    /// The path is not absolute once `~` and the working directory are
    /// applied, or its home or working directory is unknown.
    case unresolvablePath
    case missing
    case directory
    case notRegularFile
    case unreadable
    case tooLarge(size: UInt64, limit: Int)
    case hostNotSaved(name: String)
    case hostDisabled(name: String)
    case hostAmbiguous(name: String)
    case hostNotConnected(name: String)

    var errorDescription: String? {
        switch self {
        case .unresolvablePath:
            "Waycar couldn't tell which folder this path is in."
        case .missing:
            "There is no file at this path on the Host."
        case .directory:
            "This path is a folder, not a file."
        case .notRegularFile:
            "This path is a device, pipe, or socket, not a file."
        case .unreadable:
            "You don't have permission to read this file on the Host."
        case .tooLarge(let size, let limit):
            "This file is \(Self.bytes(size)), larger than the \(Self.bytes(UInt64(limit))) preview limit."
        case .hostNotSaved(let name):
            "This file is on “\(name)”, which isn't one of your Hosts."
        case .hostDisabled(let name):
            "This file is on “\(name)”, which is disabled in Waycar."
        case .hostAmbiguous(let name):
            "More than one of your Hosts matches “\(name)”, so Waycar can't tell which one has this file."
        case .hostNotConnected(let name):
            "“\(name)” isn't connected right now. Try again when it is."
        }
    }

    /// Whether another reading of the same tapped text is still worth a
    /// read: this one could not be placed, or named nothing or a folder.
    /// Any other refusal is about a file that is there.
    var leavesAnotherReadingToTry: Bool {
        switch self {
        case .unresolvablePath, .missing, .directory: true
        case .notRegularFile, .unreadable, .tooLarge,
             .hostNotSaved, .hostDisabled, .hostAmbiguous, .hostNotConnected: false
        }
    }

    private static func bytes(_ count: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .file)
    }
}

/// Resolves printed machine coordinates against saved Hosts, without dialing,
/// looking up DNS, or learning names. Unknown machine names remain unknown.
enum RemoteFileHostMatch {
    struct Candidate: Equatable, Sendable {
        let id: Host.ID
        let name: String
        let address: String
        let port: Int
        let username: String
        let isEnabled: Bool
        let isConnected: Bool
        let machineName: String?
    }

    static func resolve(
        _ link: RemoteFileHost, ownHostID: Host.ID, among candidates: [Candidate]
    ) -> Result<Host.ID, RemoteFilePreviewError> {
        let name = normalized(link.name)
        let loopback = ["localhost", "127.0.0.1", "::1"].contains(name)
        let matching = candidates.filter { candidate in
            guard link.user == nil || link.user == candidate.username else { return false }
            if loopback { return candidate.id == ownHostID }
            return names(of: candidate).contains(name)
        }
        if let own = matching.first(where: { $0.id == ownHostID }) {
            // A disabled Host is never read, even the Agent's own.
            guard own.isEnabled else { return .failure(.hostDisabled(name: link.name)) }
            return connected(own, link: link)
        }
        var enabled = matching.filter(\.isEnabled)
        if enabled.count > 1, let port = link.port {
            let atPort = enabled.filter { $0.port == port }
            if !atPort.isEmpty { enabled = atPort }
        }
        guard let first = enabled.first else {
            return .failure(matching.isEmpty
                ? .hostNotSaved(name: link.name) : .hostDisabled(name: link.name))
        }
        if enabled.count == 1 { return connected(first, link: link) }
        if let machine = first.machineName.map(normalized), !machine.isEmpty,
           enabled.allSatisfy({ $0.machineName.map(normalized) == machine })
        {
            return connected(enabled.first(where: \.isConnected) ?? first, link: link)
        }
        return .failure(.hostAmbiguous(name: link.name))
    }

    private static func connected(
        _ candidate: Candidate, link: RemoteFileHost
    ) -> Result<Host.ID, RemoteFilePreviewError> {
        candidate.isConnected ? .success(candidate.id) : .failure(.hostNotConnected(name: link.name))
    }

    private static func names(of candidate: Candidate) -> Set<String> {
        var names: Set<String> = []
        let label = normalized(candidate.name)
        if !label.isEmpty { names.insert(label) }
        for value in [candidate.address, candidate.machineName].compactMap({ $0 }) {
            let name = normalized(value)
            guard !name.isEmpty else { continue }
            names.insert(name)
            if name.contains(where: { $0.isLetter }), !name.contains(":"),
               let first = name.split(separator: ".").first
            {
                names.insert(String(first))
            }
        }
        return names
    }

    private static func normalized(_ text: String) -> String {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        return name
    }
}
