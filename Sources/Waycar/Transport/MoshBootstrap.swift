import Foundation

/// The UDP endpoint and session key `mosh-server new` prints at startup.
///
/// Over a plain (PTY-less) SSH exec, `mosh-server new` prints one banner
/// line — `MOSH CONNECT <udp-port> <22-char-key>` — amid its startup
/// chatter, then detaches: the server stays alive on the Host with its UDP
/// socket bound and the wrapped command running under its own PTY, while
/// the SSH channel closes. These two values are everything the mosh client
/// needs to reach that socket; the host, which the transport fills in, is the
/// numeric address the SSH connection reached when known (`moshUDPHost`),
/// else the Host name (`sshHost`).
struct MoshBootstrap: Equatable, Sendable {
    let host: String
    let udpPort: String
    let key: String

    /// Banner layout enforced byte-for-byte after the marker: digits, one
    /// space, the 22-character unpadded base64 key. Anything before the
    /// line or after it (chatter) is ignored; a line that deviates from the
    /// exact format is not the banner.
    static let marker = "MOSH CONNECT "
    static let keyLength = 22

    /// Parses the banner out of `mosh-server` output. nil when no line
    /// matches — the transport surfaces that as a failed bootstrap and the
    /// Console falls back to the SSH attach.
    static func parse(_ output: Data, host: String = "") -> MoshBootstrap? {
        guard let text = String(data: output, encoding: .utf8) else { return nil }
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            // Leading whitespace and a trailing CR (in case the output ever
            // crosses a PTY) are tolerated; everything else in the line is
            // exact.
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix(marker) else { continue }
            let rest = line.dropFirst(marker.count)
            guard let separator = rest.firstIndex(of: " ") else { continue }
            let port = rest[..<separator]
            guard !port.isEmpty, port.allSatisfy({ ("0"..."9").contains($0) }) else { continue }
            let keyAndNoise = rest[rest.index(after: separator)...]
            guard keyAndNoise.count >= keyLength else { continue }
            let key = keyAndNoise.prefix(keyLength)
            guard key.allSatisfy(isUnpaddedBase64(_:)) else { continue }
            // The banner ends after the key; anything else on the line would
            // make the format ambiguous, so refuse it.
            guard keyAndNoise.dropFirst(keyLength).allSatisfy({ $0 == " " || $0 == "\t" })
            else { continue }
            return MoshBootstrap(host: host, udpPort: String(port), key: String(key))
        }
        return nil
    }

    /// Whether one exec output line (without its newline) is the banner:
    /// the bootstrap returns on it instead of waiting for the channel's EOF
    /// (#105).
    static func isBannerLine(_ line: String) -> Bool {
        parse(Data(line.utf8)) != nil
    }

    /// Base64 alphabet without padding — exactly what mosh-server's
    /// 16-byte AES-128 key encodes to.
    private static func isUnpaddedBase64(_ character: Character) -> Bool {
        guard character.isASCII else { return false }
        return ("a"..."z").contains(character)
            || ("A"..."Z").contains(character)
            || ("0"..."9").contains(character)
            || character == "+"
            || character == "/"
    }
}

/// The pure mosh-vs-SSH decision for one interactive attach. Phase 1
/// deliberately keeps ordinary shell terminals on SSH: mosh wraps only the
/// Agent terminal (`herdr agent attach`), the surface with the round-trip
/// latency problem.
enum MoshTransportChoice: Equatable, Sendable {
    case mosh
    case ssh

    static func select(
        availability: Bool, target: TerminalAttachTarget
    ) -> MoshTransportChoice {
        guard availability else { return .ssh }
        switch target {
        case .agentPane:
            return .mosh
        case .terminal:
            return .ssh
        }
    }
}

/// Why mosh cannot carry a Host's sessions, as a probe or a session found
/// out. Fixed cases only: no Host output rides it, so it may be logged and
/// remembered on the device (`MoshAvailabilityStore`).
enum MoshUnavailableReason: String, Codable, Sendable, CaseIterable {
    /// `mosh-server` is not on the PATH the bootstrap searches.
    case notInstalled
    /// mosh-server refused to start: the Host has no UTF-8 locale it could
    /// use (`HostSSHSession.moshLocaleChoice`).
    case noUTF8Locale
    /// mosh-server started, but nothing came back over UDP.
    case udpBlocked
    /// mosh-server did not start, for another reason.
    case serverDidNotStart
    /// This Transport has no mosh path (herdr-core, the server chats, the
    /// sample and the demo).
    case unsupported

    /// What mosh-server 1.4.0 prints when no UTF-8 locale works
    /// (`src/frontend/mosh-server.cc`), before it lists `locale`'s output.
    static let localeRefusal = "mosh-server needs a UTF-8 native locale to run"
}

/// What one mosh probe found on a Host (`Transport.probeMoshServer`).
enum MoshProbeResult: Equatable, Sendable {
    case available
    /// `detail` is what mosh-server or the client said, for the Host page's
    /// own test. It may name the Host, so it never leaves the device.
    case unavailable(MoshUnavailableReason, detail: String? = nil)

    var isAvailable: Bool { self == .available }

    var unavailableReason: MoshUnavailableReason? {
        guard case .unavailable(let reason, _) = self else { return nil }
        return reason
    }

    /// A probe bootstrap that printed no `MOSH CONNECT` banner: its output
    /// says whether mosh-server refused for want of a UTF-8 locale.
    static func failedStart(output: Data) -> MoshProbeResult {
        let text = String(decoding: output, as: UTF8.self)
        guard !text.contains(MoshUnavailableReason.localeRefusal) else {
            return .unavailable(.noUTF8Locale)
        }
        return .unavailable(
            .serverDidNotStart,
            detail: "mosh-server did not print a MOSH CONNECT banner."
                + " Exec output tail: \(HostSSHSession.outputTail(output))")
    }
}
