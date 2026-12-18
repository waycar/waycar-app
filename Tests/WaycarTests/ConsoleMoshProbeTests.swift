import Foundation
import Testing

@testable import Waycar

/// The Console's mosh probe: one probe per connection generation, cached
/// through reconnects, failures cached as unavailable. Kept in its own
/// suite so it can run in isolation from the store's snapshot retry
/// suites.
@MainActor
@Suite("Console mosh probe")
private struct ConsoleMoshProbeTests {
    /// Reconnect fast so the probe generation never waits on real backoff.
    private static nonisolated let fastPolicy = ReconnectPolicy(
        initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50))

    private func makeStore(
        transports: [Host.ID: ScriptedTransport]
    ) -> ConsoleStore {
        makeStore { host in
            guard let transport = transports[host.id] else {
                throw TransportError.sshUnreachable(detail: "unscripted host")
            }
            return transport
        }
    }

    private func makeStore(
        connect: @escaping @Sendable (Host) async throws -> any Transport
    ) -> ConsoleStore {
        ConsoleStore(snapshotRetryDelay: .milliseconds(10)) { host, _, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: { try await connect(host) },
                reconnectPolicy: Self.fastPolicy,
                keepalive: nil)
        }
    }

    @Test func probeRunsOncePerConnectionAndCachesAvailability() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        await transport.setMoshProbeAvailable(true)
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        let generation = store.hostConnectionGenerations[host.id]
        try await waitUntil("the probe outcome should land") {
            store.moshProbe(for: host.id)?.available == true
        }
        #expect(store.moshProbe(for: host.id)?.generation == generation)

        // Allow any duplicate probe to surface before counting.
        try await Task.sleep(for: .milliseconds(50))
        #expect(await transport.moshProbeCount == 1)

        store.setHosts([])
    }

    /// The probe's reason reaches the capsule, so the Host page can say why
    /// the Host is on SSH; the user's own SSH choice reads as theirs, and a
    /// retest asks mosh again.
    @Test func theCapsuleSaysWhyTheHostIsOnSSH() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        await transport.setMoshProbeResult(.unavailable(.noUTF8Locale))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the probe's reason should land") {
            store.moshCapsuleState(for: host.id) == .unavailable(.noUTF8Locale)
        }
        store.invalidateMosh(for: host.id, cause: .userChoseSSH)
        #expect(store.moshCapsuleState(for: host.id) == .userChoseSSH)

        await transport.setMoshProbeResult(.unavailable(.udpBlocked))
        await store.forceMoshReprobe(for: host.id)
        try await waitUntil("the retest's reason should land") {
            store.moshCapsuleState(for: host.id) == .unavailable(.udpBlocked)
        }

        store.setHosts([])
    }

    /// A Host page or Host form test that finds mosh moves the Host to
    /// mosh: the Console adopts its answer and retests over its own
    /// connection, so the badge never stays on SSH after a test said mosh
    /// works. An edited address's test, or the answer already shown,
    /// changes nothing.
    @Test func aHostTestThatFindsMoshMovesTheHostToMosh() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the connect-time probe should find no mosh-server") {
            store.moshCapsuleState(for: host.id) == .unavailable(.notInstalled)
        }
        // The user installs mosh and tests from the Host's page.
        await transport.setMoshProbeResult(.available)
        await store.adoptMoshTest(.available, for: host, startedOn: store.moshTestNetwork)
        try await waitUntil("the Console's own retest should prove mosh") {
            store.moshCapsuleState(for: host.id) == .available
        }
        #expect(await transport.moshProbeCount == 2)

        var edited = host
        edited.address = "elsewhere.example"
        await store.adoptMoshTest(.unavailable(.notInstalled), for: edited, startedOn: store.moshTestNetwork)
        await store.adoptMoshTest(.available, for: host, startedOn: store.moshTestNetwork)
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.moshCapsuleState(for: host.id) == .available)
        #expect(await transport.moshProbeCount == 2)

        store.setHosts([])
    }

    @Test func aFailedProbeCachesUnavailable() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        await transport.setMoshProbeFailure(
            TransportError.channelFailed(detail: "probe failed"))
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        let generation = store.hostConnectionGenerations[host.id]
        try await waitUntil("the failed probe outcome should land") {
            store.moshProbe(for: host.id)?.available == false
        }
        #expect(store.moshProbe(for: host.id)?.generation == generation)
        #expect(
            !store.moshAvailability(
                for: host.id, generation: store.hostConnectionGenerations[host.id] ?? 0))

        store.setHosts([])
    }

    /// `invalidateMosh` marks the current generation unavailable immediately
    /// — the runner reads SSH — and the generation's own background probe
    /// cannot re-mark it available afterwards.
    @Test func invalidationMarksTheCurrentGenerationUnavailable() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        await transport.setMoshProbeAvailable(true)
        let store = makeStore(transports: [host.id: transport])

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the probe outcome should land") {
            store.moshProbe(for: host.id)?.available == true
        }

        store.invalidateMosh(for: host.id, cause: .automaticFallback)
        let generation = store.hostConnectionGenerations[host.id] ?? 0
        #expect(!store.moshAvailability(for: host.id, generation: generation))

        // A slow probe completing after the invalidation must not flip the
        // Host back to mosh-available within the same generation.
        await transport.setMoshProbeAvailable(true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.moshProbe(for: host.id)?.available == false)
        #expect(store.moshProbe(for: host.id)?.generation == generation)

        store.setHosts([])
    }

    // MARK: host capsule

    /// Acquires one live SSH Agent terminal on the connected Host, the way
    /// the Console detail does.
    private func connectLiveAgent(
        host: Host, transport: ScriptedTransport, store: ConsoleStore
    ) async throws -> AgentTerminalCache.Entry {
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the Agent should appear") { store.agents.count == 1 }
        let agent = try #require(store.agents.first)
        let entry = store.agentTerminals.acquire(
            agent: agent, console: store,
            composer: store.composerStore(for: agent), ownerID: UUID())
        entry.attach.viewDidResize(cols: 80, rows: 24)
        try await waitUntil("the attach should open") { await transport.hasLiveAttachSession }
        #expect(await transport.emitAttachOutput(Data("\u{1B}[2J".utf8)))
        try await waitUntil("the session should paint live") {
            entry.attach.terminalStatus == .live
        }
        return entry
    }

    /// The capsule tap re-probes mosh and, because it is available,
    /// restarts the Host's live SSH session so the runner picks mosh.
    @Test func capsuleTapReprobesAndUpgradesTheHostsLiveSSHSessions() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        await transport.setMoshProbeAvailable(true)
        let store = makeStore(transports: [host.id: transport])
        let entry = try await connectLiveAgent(
            host: host, transport: transport, store: store)
        #expect(entry.attach.lastSessionFlavor == .ssh)
        #expect(await transport.attachRequests.count == 1)
        try await waitUntil("the capsule should read available") {
            store.moshCapsuleState(for: host.id) == .available
        }

        let generation = store.hostConnectionGenerations[host.id]
        store.invalidateMosh(for: host.id, cause: .automaticFallback)
        #expect(store.moshCapsuleState(for: host.id) == .unavailable(nil))
        await store.forceMoshReprobe(for: host.id)
        try await waitUntil("the live SSH session should have restarted for mosh") {
            await transport.attachRequests.count == 2
        }
        try await waitUntil("the restarted attach should open") {
            await transport.hasLiveAttachSession
        }
        #expect(await transport.emitAttachOutput(Data("\u{1B}[2J".utf8)))
        try await waitUntil("the restarted session should be live again") {
            entry.attach.terminalStatus == .live
        }
        #expect(store.moshCapsuleState(for: host.id) == .available)
        // One connect-time probe, one forced re-probe.
        #expect(await transport.moshProbeCount == 2)
        #expect(store.hostConnectionGenerations[host.id] == generation)

        store.setHosts([])
        await store.agentTerminals.suspend()
    }

    @Test func invalidationDuringCapsuleReprobeStillWins() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        await transport.setMoshProbeAvailable(true)
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the connect-time probe should land") {
            store.moshCapsuleState(for: host.id) == .available
        }
        store.invalidateMosh(for: host.id, cause: .automaticFallback)
        let gate = ScriptedTransportCallGate()
        await transport.gateNextMoshProbe(on: gate)
        await store.forceMoshReprobe(for: host.id)
        try await waitUntil("the re-probe should reach its gate") { await gate.entryCount == 1 }
        store.invalidateMosh(for: host.id, cause: .automaticFallback)
        await gate.open()
        try await waitUntil("the re-probe should finish") {
            store.moshCapsuleState(for: host.id) != .testing
        }
        #expect(store.moshCapsuleState(for: host.id) == .unavailable(nil))
        #expect(await transport.moshProbeCount == 2)
        store.setHosts([])
    }

    /// A failed forced probe records unavailable and leaves the live SSH
    /// session running — the SSH fallback is silent by design.
    @Test func failedCapsuleReprobeRecordsUnavailableWithoutUpgrading() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(
            snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        await transport.setMoshProbeAvailable(true)
        let store = makeStore(transports: [host.id: transport])
        _ = try await connectLiveAgent(host: host, transport: transport, store: store)
        try await waitUntil("the capsule should read available") {
            store.moshCapsuleState(for: host.id) == .available
        }

        await transport.setMoshProbeFailure(
            TransportError.channelFailed(detail: "probe failed"))
        await store.forceMoshReprobe(for: host.id)
        try await waitUntil("the failed re-probe should land as unavailable") {
            store.moshCapsuleState(for: host.id) == .unavailable(nil)
        }
        #expect(await transport.attachRequests.count == 1)
        #expect(store.moshProbe(for: host.id)?.available == false)

        store.setHosts([])
        await store.agentTerminals.suspend()
    }

    /// The capsule shows the in-flight re-probe, and a tap on an offline
    /// Host is a graceful no-op.
    @Test func capsuleShowsTestingInFlightAndNoOpsOffline() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        let gate = ScriptedTransportCallGate()
        await transport.gateNextMoshProbe(on: gate)
        let store = makeStore(transports: [host.id: transport])

        // Offline: no connection to probe over.
        #expect(store.moshCapsuleState(for: host.id) == .untested)
        await store.forceMoshReprobe(for: host.id)
        #expect(store.moshCapsuleState(for: host.id) == .untested)
        #expect(await transport.moshProbeCount == 0)

        store.setHosts([host])
        await store.resume()
        try await waitUntil("the connect-time probe should reach the gate") {
            await gate.entryCount >= 1
        }
        await store.forceMoshReprobe(for: host.id)
        try await waitUntil("the capsule should show the in-flight re-probe") {
            store.moshCapsuleState(for: host.id) == .testing
        }
        await gate.open()
        try await waitUntil("the re-probe outcome should land") {
            store.moshCapsuleState(for: host.id) == .unavailable(.notInstalled)
        }

        store.setHosts([])
    }

    /// A capsule re-probe cancels the connect-time probe of the same
    /// generation: the cancelled probe settling afterwards must not give
    /// the generation back, or the next reconcile probes again and cancels
    /// the re-probe in turn.
    @Test func aCancelledConnectProbeLeavesTheReprobesClaim() async throws {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture())
        await transport.setMoshProbeAvailable(true)
        let connectProbe = ScriptedTransportCallGate()
        await transport.gateNextMoshProbe(on: connectProbe)
        let store = makeStore(transports: [host.id: transport])
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the connect-time probe should reach its gate") {
            await connectProbe.entryCount >= 1
        }

        let reprobe = ScriptedTransportCallGate()
        await transport.gateNextMoshProbe(on: reprobe)
        await store.forceMoshReprobe(for: host.id)
        try await waitUntil("the re-probe should reach its gate") { await reprobe.entryCount >= 1 }
        await connectProbe.open()
        try await Task.sleep(for: .milliseconds(100))
        store.reconcileMoshAvailability()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await transport.moshProbeCount == 2, "no probe after the re-probe's")
        #expect(store.moshCapsuleState(for: host.id) == .testing)

        await reprobe.open()
        try await waitUntil("the re-probe's answer should land") {
            store.moshCapsuleState(for: host.id) == .available
        }
        store.setHosts([])
    }

    /// A Host removed and added back mid re-probe: the old re-probe, ending
    /// late, neither clears the new re-probe's testing state nor records
    /// its answer (MOSH-02).
    @Test func aStaleReprobeLeavesTheReaddedHostsReprobeAlone() async throws {
        let host = Host.fixture()
        let removed = ScriptedTransport(snapshot: .fixture())
        await removed.setMoshProbeAvailable(true)
        // The re-added Host dials a connection of its own, as a real one
        // does: the removed Host's session ends in the background, and on a
        // slow runner its events channel was still open on a shared scripted
        // transport when the new session subscribed, which refused it for
        // good (`eventsChannelAlreadyOpen`, CI run 50268091110).
        let readded = ScriptedTransport(snapshot: .fixture())
        await readded.setMoshProbeAvailable(true)
        let connections = ScriptedHostConnections([removed, readded])
        let store = makeStore { _ in try await connections.connect() }
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the connect-time probe should land") {
            store.moshCapsuleState(for: host.id) == .available
        }

        let stale = ScriptedTransportCallGate()
        await removed.gateNextMoshProbe(on: stale)
        await store.forceMoshReprobe(for: host.id)
        try await waitUntil("the first re-probe should reach its gate") { await stale.entryCount == 1 }
        #expect(store.moshCapsuleState(for: host.id) == .testing)
        store.setHosts([])
        #expect(store.moshCapsuleState(for: host.id) == .untested)

        store.setHosts([host])
        try await waitUntil("the re-added Host's connect-time probe should land") {
            await readded.moshProbeCount == 1 && store.moshCapsuleState(for: host.id) == .available
        }
        await readded.setMoshProbeAvailable(false)
        let current = ScriptedTransportCallGate()
        await readded.gateNextMoshProbe(on: current)
        await store.forceMoshReprobe(for: host.id)
        try await waitUntil("the second re-probe should reach its gate") { await current.entryCount == 1 }

        await stale.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.moshCapsuleState(for: host.id) == .testing, "the old re-probe ended someone else's")

        await current.open()
        try await waitUntil("the second re-probe's answer should land") {
            store.moshCapsuleState(for: host.id) == .unavailable(.notInstalled)
        }
        #expect(await removed.moshProbeCount == 2)
        #expect(await readded.moshProbeCount == 2)
        store.setHosts([])
    }
}
