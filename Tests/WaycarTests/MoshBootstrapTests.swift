import Foundation
import Testing

@testable import Waycar

@Suite("Mosh bootstrap")
struct MoshBootstrapTests {
    /// mosh-server's real banner shape, verified live: the CONNECT line
    /// among startup chatter.
    private static let connectLine = "MOSH CONNECT 60001 MDEyMzQ1Njc4OWFiY2RlZg"
    // 22-char key: "MDEyMzQ1Njc4OWFiY2RlZg"

    @Test func parsesTheConnectBanner() {
        let bootstrap = MoshBootstrap.parse(
            Data("\(Self.connectLine)\n".utf8), host: "host.example")
        #expect(bootstrap == MoshBootstrap(
            host: "host.example", udpPort: "60001",
            key: "MDEyMzQ1Njc4OWFiY2RlZg"))
    }

    @Test func toleratesChatterBeforeAndAfterTheBanner() {
        let output = """
            mosh-server (mosh 1.4.0) [build mosh 1.4.0]
            Copyright 2012 Keith Winstein
            mosh-server: creating PTY...
            \(Self.connectLine)
            mosh-server: started
            """
        let bootstrap = MoshBootstrap.parse(Data(output.utf8))
        #expect(bootstrap?.udpPort == "60001")
        #expect(bootstrap?.key == "MDEyMzQ1Njc4OWFiY2RlZg")
    }

    @Test func toleratesLeadingWhitespaceOnTheBannerLine() {
        let bootstrap = MoshBootstrap.parse(
            Data("\r\n  \(Self.connectLine)\r\n".utf8))
        #expect(bootstrap?.udpPort == "60001")
    }

    @Test func rejectsAMalformedKeyLength() {
        #expect(MoshBootstrap.parse(
            Data("MOSH CONNECT 60001 MDEyMzQ1Njc4OWFiY2RlZ".utf8)) == nil)
        #expect(MoshBootstrap.parse(
            Data("MOSH CONNECT 60001 MDEyMzQ1Njc4OWFiY2RlZg=".utf8)) == nil)
    }

    @Test func rejectsAMissingPort() {
        #expect(MoshBootstrap.parse(
            Data("MOSH CONNECT  MDEyMzQ1Njc4OWFiY2RlZg".utf8)) == nil)
        #expect(MoshBootstrap.parse(
            Data("MOSH CONNECT 60001X MDEyMzQ1Njc4OWFiY2RlZg".utf8)) == nil)
    }

    @Test func rejectsOutputWithoutABanner() {
        #expect(MoshBootstrap.parse(Data("mosh-server: not found\n".utf8)) == nil)
        #expect(MoshBootstrap.parse(Data()) == nil)
    }

    /// The bootstrap returns on this line instead of the exec's EOF (#105):
    /// only the banner matches, never the chatter around it.
    @Test func onlyTheBannerLineEndsTheBootstrapWait() {
        #expect(MoshBootstrap.isBannerLine(Self.connectLine))
        #expect(MoshBootstrap.isBannerLine("  \(Self.connectLine)\r"))
        #expect(!MoshBootstrap.isBannerLine("mosh-server (mosh 1.4.0) [build mosh 1.4.0]"))
        #expect(!MoshBootstrap.isBannerLine("MOSH CONNECT 60001"))
        #expect(!MoshBootstrap.isBannerLine(""))
    }

    // MARK: transport choice

    @Test func agentTargetsChooseMoshWhenProbedAvailable() {
        #expect(
            MoshTransportChoice.select(availability: true, target: .agentPane("w1:p1"))
                == .mosh)
    }

    @Test func shellTargetsKeepSSH() {
        #expect(
            MoshTransportChoice.select(availability: true, target: .terminal("t1"))
                == .ssh)
    }

    @Test func anUnavailableOrMissingProbeKeepsSSH() {
        #expect(
            MoshTransportChoice.select(availability: false, target: .agentPane("w1:p1"))
                == .ssh)
        #expect(
            MoshTransportChoice.select(availability: false, target: .terminal("t1"))
                == .ssh)
    }

    // MARK: bootstrap command

    @Test func bootstrapCommandWrapsTheAttachWithMoshServer() throws {
        let command = try WaycarSSHTransport.moshBootstrapCommand(
            agentAttachCommand: "herdr agent attach",
            terminalAttachCommand: "herdr terminal attach",
            request: TerminalAttachRequest(
                target: .agentPane("w1:p1"), takeover: true, cols: 100, rows: 40),
            socketPath: "/home/user/.herdr/herdr.sock",
            bindsToPeer: false)

        // The herdr attach runs under mosh-server's PTY with the UTF-8
        // locale and a 256-color TERM (`-c` is a color count, never the
        // request's columns); the socket path reaches it through
        // HERDR_SOCKET_PATH.
        #expect(
            command
                .contains(
                    "exec mosh-server new -c 256 -l LANG=$mosh_lang -- herdr agent attach \"$1\" --takeover"))
        #expect(command.contains("HERDR_SOCKET_PATH=\"$2\""))
        #expect(command.contains("'/home/user/.herdr/herdr.sock'"))
        #expect(command.contains("attach \"$1\" --takeover' mosh 'w1:p1'"))
        // A server whose client vanished exits after 60 s instead of holding
        // the pane at this device's size: the variable must be exported to
        // mosh-server itself, so before its exec.
        let timeout = try #require(command.range(of: "export MOSH_SERVER_NETWORK_TMOUT=60; "))
        let exec = try #require(command.range(of: "exec mosh-server new"))
        #expect(timeout.upperBound <= exec.lowerBound)
    }

    @Test func bootstrapCommandOmitsTakeoverWhenNotRequested() throws {
        let command = try WaycarSSHTransport.moshBootstrapCommand(
            agentAttachCommand: "herdr agent attach",
            terminalAttachCommand: "herdr terminal attach",
            request: TerminalAttachRequest(
                target: .agentPane("w1:p1"), takeover: false, cols: 80, rows: 24),
            socketPath: "/home/user/.herdr/herdr.sock",
            bindsToPeer: false)
        #expect(!command.contains("--takeover"))
    }

    @Test func bootstrapCommandRefusesAnUnquotableTarget() {
        #expect(throws: TransportError.self) {
            try WaycarSSHTransport.moshBootstrapCommand(
                agentAttachCommand: "herdr agent attach",
                terminalAttachCommand: "herdr terminal attach",
                request: TerminalAttachRequest(
                    target: .agentPane("w1:p'1"), takeover: false, cols: 80, rows: 24),
                socketPath: "/home/user/.herdr/herdr.sock",
                bindsToPeer: false)
        }
    }

    /// Unbound, the invocation is the one before #122 with the locale the
    /// Host has, so every builder's command differs only in that.
    @Test func unboundServerInvocationIsUnchanged() {
        #expect(
            HostSSHSession.moshServerInvocation(bindsToPeer: false)
                == HostSSHSession.moshLocaleChoice
                + "exec mosh-server new -c 256 -l LANG=$mosh_lang ")
    }

    /// mosh-server refuses to start without a UTF-8 locale, and many minimal
    /// Linux images have only `C.UTF-8` (an Ubuntu 26.04 container did): the
    /// exec picks `en_US.UTF-8` when the Host has it, else `C.UTF-8`, by
    /// mosh-server's own test, the codeset under that locale.
    @Test("the bootstrap picks a UTF-8 locale the Host has")
    func localeChoiceTriesEnglishThenTheCLocale() {
        #expect(
            HostSSHSession.moshLocaleChoice
                == "mosh_lang=en_US.UTF-8; for mosh_l in en_US.UTF-8 C.UTF-8; do "
                + "if [ \"$(LC_ALL=$mosh_l locale charmap 2>/dev/null)\" = UTF-8 ]; then "
                + "mosh_lang=$mosh_l; break; fi; done; ")
        // It rides inside every builder's `/bin/sh -c '…'` and reads no
        // positional argument.
        #expect(!HostSSHSession.moshLocaleChoice.contains("'"))
        #expect(!HostSSHSession.moshLocaleChoice.contains("$1"))
        #expect(!HostSSHSession.moshLocaleChoice.contains("$2"))
    }

    /// What mosh-server 1.4.0 printed on an Ubuntu 26.04 container whose
    /// only UTF-8 locale is `C.utf8`, asked for `en_US.UTF-8` (2026-12-18,
    /// trimmed to the lines around the reason and the end of its `locale`
    /// listing). The reason is far from the last lines.
    static let localeRefusalOutput = """
        The locale requested by LANG=en_US.UTF-8 isn't available here.
        Running `locale-gen en_US.UTF-8' may be necessary.

        mosh-server needs a UTF-8 native locale to run.

        Unfortunately, the local environment (LC_ALL=C) specifies
        the character set "US-ASCII",

        The client-supplied environment (LANG=en_US.UTF-8) specifies
        the character set "US-ASCII".

        locale: Cannot set LC_CTYPE to default locale: No such file or directory
        LANG=en_US.UTF-8
        LC_IDENTIFICATION="en_US.UTF-8"
        LC_ALL=
        """

    /// A probe bootstrap with no banner names why: a locale refusal reads as
    /// no UTF-8 locale, anything else as mosh-server not starting, with its
    /// output's last lines.
    @Test func aBootstrapWithoutABannerSaysWhyMoshServerDidNotStart() {
        #expect(
            MoshProbeResult.failedStart(output: Data(Self.localeRefusalOutput.utf8))
                == .unavailable(.noUTF8Locale))
        #expect(
            MoshProbeResult.failedStart(output: Data("bind: Address in use\nmosh-server: failed\n".utf8))
                == .unavailable(
                    .serverDidNotStart,
                    detail: "mosh-server did not print a MOSH CONNECT banner."
                        + " Exec output tail: bind: Address in use | mosh-server: failed"))
    }

    /// The probe looks for mosh-server on the PATH the bootstrap runs it
    /// with, so a Mac's Homebrew mosh is found; fixtures leave the
    /// machine-wide prefixes out, as detection does.
    @Test func theProbeSearchesTheBootstrapsPath() {
        #expect(
            HostSSHSession.moshProbeCommand(searchesSystemDirectories: true)
                == "/bin/sh -c 'export PATH=\"$PATH:\(HerdrHostPath.extraPATH)\"; command -v mosh-server'")
        #expect(HostSSHSession.moshProbeCommand(searchesSystemDirectories: true).contains("/opt/homebrew/bin"))
        let fixture = HostSSHSession.moshProbeCommand(searchesSystemDirectories: false)
        #expect(fixture.contains(HerdrHostPath.homeExtraPATH))
        #expect(!fixture.contains("/opt/homebrew/bin"))
        #expect(HerdrHostPath.pathExport.contains(HerdrHostPath.extraPATH))
    }

    /// Bound, mosh-server takes `-s` (the address the SSH connection arrived
    /// on, #122) unless that address is loopback: sshd behind a TCP proxy
    /// on the Host would bind mosh to loopback, so it stays unbound there.
    @Test("the bound server invocation pins the loopback guard text")
    func boundServerInvocationIsTheLoopbackGuardText() {
        #expect(
            HostSSHSession.moshServerInvocation(bindsToPeer: true)
                == HostSSHSession.moshLocaleChoice
                + "mosh_addr=${SSH_CONNECTION% *}; case ${mosh_addr##* } in "
                + "\"\"|127.*|::1|::ffff:127.*) mosh_bind= ;; *) mosh_bind=-s ;; esac; "
                + "exec mosh-server new $mosh_bind -c 256 -l LANG=$mosh_lang ")
    }

    @Test("a numeric Host literal pins mosh to itself, a name does not", arguments: [
        ("192.0.2.7", "192.0.2.7"),
        ("[2001:db8::1]", "2001:db8::1"),
        ("fe80::1%en0", "fe80::1%en0"),
        ("[fe80::1%en0]", "fe80::1%en0"),
        ("fe80::1%", nil),
        ("localhost", nil),
        ("cafe", nil),
        ("1", nil),
        ("shopify-mbp.brooklyn.arpa", nil),
    ] as [(String, String?)])
    func numericHostLiteralPinsMosh(host: String, expected: String?) {
        #expect(HostSSHSession.numericAddressLiteral(host) == expected)
    }

    /// herdr's attach: the unbound command is the pre-#122 one, and the
    /// bound command differs only in the server invocation.
    @Test func bootstrapCommandBindsToThePeerOnlyWhenAsked() throws {
        func command(bindsToPeer: Bool) throws -> String {
            try WaycarSSHTransport.moshBootstrapCommand(
                agentAttachCommand: "herdr agent attach",
                terminalAttachCommand: "herdr terminal attach",
                request: TerminalAttachRequest(
                    target: .agentPane("w1:p1"), takeover: true, cols: 100, rows: 40),
                socketPath: "/home/user/.herdr/herdr.sock",
                bindsToPeer: bindsToPeer)
        }
        let unbound = try command(bindsToPeer: false)
        #expect(
            unbound
                == "/bin/sh -c '\(HerdrHostPath.pathExport); "
                + "export HERDR_SOCKET_PATH=\"$2\"; export TERM=xterm-256color; "
                + "export MOSH_SERVER_NETWORK_TMOUT=60; "
                + HostSSHSession.moshLocaleChoice
                + "exec mosh-server new -c 256 -l LANG=$mosh_lang "
                + "-- herdr agent attach \"$1\" --takeover' mosh 'w1:p1' "
                + "'/home/user/.herdr/herdr.sock'")
        #expect(try command(bindsToPeer: true) == Self.boundToPeer(unbound))
    }

    /// tmux's live mosh path, built from the real attach chain.
    @Test func tmuxExecCommandBindsToThePeerOnlyWhenAsked() throws {
        let attach = try TmuxTransport.moshAttachCommand(
            target: TmuxAttachCommand.Target(sessionID: "$3", windowID: "@7", paneID: "%12"),
            attachSessionName: "waycar-0a1b2c3d")
        let unbound = try HostSSHSession.moshBootstrapExecCommand(
            attachCommand: attach, bindsToPeer: false)
        let bound = try HostSSHSession.moshBootstrapExecCommand(
            attachCommand: attach, bindsToPeer: true)
        #expect(
            unbound
                == "/bin/sh -c '\(HerdrHostPath.pathExport); export TERM=xterm-256color; "
                + "export MOSH_SERVER_NETWORK_TMOUT=60; "
                + HostSSHSession.moshLocaleChoice
                + "exec mosh-server new -c 256 -l LANG=$mosh_lang -- \(attach)' mosh")
        #expect(bound == Self.boundToPeer(unbound))
    }

    @Test func tmuxExecCommandRefusesAnUnquotableAttach() {
        for bindsToPeer in [false, true] {
            #expect(throws: TransportError.self) {
                try HostSSHSession.moshBootstrapExecCommand(
                    attachCommand: "tmux attach -t 'main'", bindsToPeer: bindsToPeer)
            }
        }
    }

    /// `command` with its unbound server invocation, which must occur
    /// exactly once, replaced by the bound one.
    private static func boundToPeer(_ command: String) -> String {
        let unbound = HostSSHSession.moshServerInvocation(bindsToPeer: false)
        #expect(command.components(separatedBy: unbound).count == 2)
        return command.replacingOccurrences(
            of: unbound, with: HostSSHSession.moshServerInvocation(bindsToPeer: true))
    }

    // MARK: typed mosh failure and transport choice

    @Test func moshSessionFailedCarriesItsDetailAndIsRetryable() {
        let error = TransportError.moshSessionFailed(
            detail: "mosh session failed (exit status 1)")
        #expect(error == .moshSessionFailed(detail: "mosh session failed (exit status 1)"))
        #expect(error.isRetryable)
        #expect(error.presentation.summary == "The mosh session failed")
        #expect(!error.isHostKeySecurityFailure)
    }

    @Test func probeBootstrapCommandEchoesAMarkerNotAHerdrAttach() throws {
        let command = try WaycarSSHTransport.moshProbeBootstrapCommand(
            socketPath: "/home/user/.herdr/herdr.sock", bindsToPeer: false)
        // A bare command: mosh-server flattens inner quoting when it joins
        // its arguments through the login shell, so anything that needs
        // quotes dies on connect. `echo MOSH_HANDSHAKE_OK` survives the
        // join verbatim and its marker rides the UDP session back.
        #expect(command.contains("-- echo MOSH_HANDSHAKE_OK"))
        // The probe passes appendsTarget: false — the script must not
        // reference the pane id at all. `echo MOSH_HANDSHAKE_OK mosh-probe`
        // would echo the pane id back and corrupt the marker.
        #expect(!command.contains("$1"))
        // The keep-alive must be a bare command, but the OUTER wrapper is
        // itself a `/bin/sh -c '…'` — that occurrence is the wrapper, not
        // the keep-alive.
        #expect(!command.contains("-- sh -c"))
    }

    @Test func probeBootstrapCommandBindsToThePeerOnlyWhenAsked() throws {
        let unbound = try WaycarSSHTransport.moshProbeBootstrapCommand(
            socketPath: "/home/user/.herdr/herdr.sock", bindsToPeer: false)
        let bound = try WaycarSSHTransport.moshProbeBootstrapCommand(
            socketPath: "/home/user/.herdr/herdr.sock", bindsToPeer: true)
        #expect(
            unbound
                == "/bin/sh -c '\(HerdrHostPath.pathExport); "
                + "export HERDR_SOCKET_PATH=\"$2\"; export TERM=xterm-256color; "
                + "export MOSH_SERVER_NETWORK_TMOUT=60; "
                + HostSSHSession.moshLocaleChoice
                + "exec mosh-server new -c 256 -l LANG=$mosh_lang "
                + "-- echo MOSH_HANDSHAKE_OK' mosh 'mosh-probe' '/home/user/.herdr/herdr.sock'")
        #expect(bound == Self.boundToPeer(unbound))
    }

    @Test func invalidationMakesTheTransportChoiceReadSSH() {
        // The runner consults MoshTransportChoice with the Console's
        // availability read; an invalidated probe must read unavailable even
        // though mosh-server exists on the Host.
        #expect(
            MoshTransportChoice.select(availability: true, target: .agentPane("w1:p1"))
                == .mosh)
        #expect(
            MoshTransportChoice.select(availability: false, target: .agentPane("w1:p1"))
                == .ssh)
        #expect(
            MoshTransportChoice.select(availability: true, target: .terminal("t1"))
                == .ssh)
    }
}
