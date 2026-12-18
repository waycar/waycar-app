import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import Waycar

/// Network path readings a test hands a `NetworkPathMonitor` (#105).
final class ScriptedNetworkPathSource: NetworkPathSource {
    private let handler = Mutex<(@Sendable (NetworkPathSnapshot) -> Void)?>(nil)

    func start(_ handler: @escaping @Sendable (NetworkPathSnapshot) -> Void) {
        self.handler.withLock { $0 = handler }
    }

    func cancel() {}

    func read(_ snapshot: NetworkPathSnapshot) {
        handler.withLock { $0 }?(snapshot)
    }

    static let home = NetworkPathSnapshot(
        isSatisfied: true, interface: .wifi, interfaceName: "en0", localAddress: "192.168.1.20")
    static let cafe = NetworkPathSnapshot(
        isSatisfied: true, interface: .wifi, interfaceName: "en0", localAddress: "10.0.7.33")

    /// A monitor over this source that settles every change at once.
    func monitor() -> NetworkPathMonitor {
        NetworkPathMonitor(source: self, debounce: .zero, sleep: { _ in })
    }

    /// A monitor whose readings never settle within a test: `currentKey`
    /// follows each one, but `changes()` reports nothing, as with a blip
    /// shorter than the debounce.
    func unsettledMonitor() -> NetworkPathMonitor {
        NetworkPathMonitor(
            source: self, debounce: .milliseconds(300),
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
    }
}

/// Background time the test grants, reclaims and reports (#105).
@MainActor
final class ScriptedBackgroundGranter: BackgroundExecutionGranting {
    var timeRemaining: Duration = .seconds(10)
    private var live: [BackgroundExecutionToken: @MainActor @Sendable () -> Void] = [:]
    private var nextRawValue = 1

    var backgroundTimeRemaining: Duration { timeRemaining }

    func begin(
        onExpiration: @escaping @MainActor @Sendable () -> Void
    ) -> BackgroundExecutionToken? {
        let token = BackgroundExecutionToken(rawValue: nextRawValue)
        nextRawValue += 1
        live[token] = onExpiration
        return token
    }

    func end(_ token: BackgroundExecutionToken) {
        live[token] = nil
    }

    /// The system reclaiming its background time.
    func expireAll() {
        for handler in live.values { handler() }
    }
}

/// The connections a Host makes, in order (the last one serves every later
/// attempt); a gated attempt waits for its gate first.
actor ScriptedHostConnections {
    private var transports: [ScriptedTransport]
    private let gates: [Int: ScriptedTransportCallGate]
    private(set) var attempts = 0
    private var unreachable = false

    init(_ transports: [ScriptedTransport], gating gates: [Int: ScriptedTransportCallGate] = [:]) {
        self.transports = transports
        self.gates = gates
    }

    /// Whether every later attempt finds no route to the Host.
    func setUnreachable(_ unreachable: Bool) {
        self.unreachable = unreachable
    }

    func connect() async throws -> any Transport {
        attempts += 1
        if let gate = gates[attempts] { await gate.waitUntilOpen() }
        if unreachable { throw TransportError.sshUnreachable(detail: "no route to host") }
        guard let first = transports.first else {
            throw TransportError.sshUnreachable(detail: "no scripted connection")
        }
        if transports.count > 1 { transports.removeFirst() }
        return first
    }
}

/// A mutable clock for `StandbyMoshStore` ages.
@MainActor
final class StandbyClock {
    var now = ContinuousClock.now

    func advance(by duration: Duration) {
        now = now.advanced(by: duration)
    }
}

/// One Host's Console wired to scripted connections and scripted mosh
/// sessions through a test `MoshFastPath` (#105): the attach path runs for
/// real down to `MoshSessionFactory`, with no UDP and no SSH.
@MainActor
final class MoshFlowFixture {
    nonisolated static let fastPolicy = ReconnectPolicy(
        initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(50))
    nonisolated static let attachBootstrap = MoshBootstrap(
        host: "203.0.113.7", udpPort: "60001", key: "MDEyMzQ1Njc4OWFiY2RlZg")
    nonisolated static let standbyBootstrap = MoshBootstrap(
        host: "203.0.113.7", udpPort: "60002", key: "QUJDREVGR0hJSktMTU5PUA")
    nonisolated static let laterBootstrap = MoshBootstrap(
        host: "203.0.113.7", udpPort: "60003", key: "cXJzdHV2d3h5ejAxMjM0NQ")

    let host: Host
    let connections: ScriptedHostConnections
    let mosh = ScriptedMoshSessions()
    let path = ScriptedNetworkPathSource()
    let fastPath: MoshFastPath
    let console: ConsoleStore

    init(
        host: Host = .fixture(),
        transports: [ScriptedTransport],
        gating gates: [Int: ScriptedTransportCallGate] = [:],
        availability: MoshAvailabilityStore = MoshAvailabilityStore(),
        standbys: StandbyMoshStore = StandbyMoshStore(),
        gridSizes: TerminalGridSizeMemory? = nil,
        speculativeStandbyRefresh: Duration = .seconds(40),
        presence: HostBackendPresence = .herdrOnly,
        pathSettles: Bool = true,
        reconnectPolicy: ReconnectPolicy = MoshFlowFixture.fastPolicy
    ) {
        self.host = host
        let connections = ScriptedHostConnections(transports, gating: gates)
        self.connections = connections
        fastPath = MoshFastPath(
            availability: availability, standbys: standbys,
            networkPath: pathSettles ? path.monitor() : path.unsettledMonitor(),
            speculativeStandbyRefresh: speculativeStandbyRefresh,
            makeSession: mosh.factory)
        let defaults = UserDefaults(suiteName: "mosh-flow-\(UUID().uuidString)") ?? .standard
        let makeSession: @Sendable (Host, HostBackend, [EventSubscription]) -> EventsSession = {
            _, _, subscriptions in
            EventsSession(
                subscriptions: subscriptions,
                connect: { try await connections.connect() },
                reconnectPolicy: reconnectPolicy,
                keepalive: nil)
        }
        console = ConsoleStore(
            snapshotRetryDelay: .milliseconds(10),
            pins: PinnedAgentsStore(defaults: defaults),
            unread: UnreadAgentsStore(defaults: defaults),
            chatMode: ChatModeStore(defaults: defaults),
            rowLayouts: AgentRowLayoutStore(defaults: defaults),
            backendPreferences: HostBackendPreferences(defaults: defaults),
            makeSession: makeSession,
            detectBackends: { _ in presence })
        console.agentTerminals.gridSizes = gridSizes
        console.installMoshFastPath(fastPath)
    }

    /// Connects the Host and waits for its rows.
    func start(expectingAgents count: Int = 1) async throws {
        console.setHosts([host])
        await console.resume()
        try await pollUntil("the Host's Agents should arrive") { console.agents.count == count }
    }

    /// Connects the Host and waits for its connect-time probe to prove mosh.
    func startOnMosh(expectingAgents count: Int = 1) async throws {
        try await start(expectingAgents: count)
        try await pollUntil("the probe should prove mosh") {
            console.moshProbe(for: host.id)?.available == true
        }
    }

    func agent(_ paneID: String = "w1:p1") throws -> ConsoleAgent {
        try #require(console.agents.first { $0.agent.paneID == paneID })
    }

    func key(_ paneID: String = "w1:p1", backend: HostBackend = .herdr) -> StandbyMoshStore.Key {
        StandbyMoshStore.Key(hostID: host.id, backend: backend, target: .agentPane(paneID))
    }

    /// Opens the Agent's detail the way the Console does, in a window of
    /// `windowLayout`, with the view's first size report unless
    /// `reportingSize` is false.
    func open(
        _ agent: ConsoleAgent, reportingSize: Bool = true,
        windowLayout: TerminalGridSizeMemory.Layout? = nil
    ) -> AgentTerminalCache.Entry {
        let entry = console.agentTerminals.acquire(
            agent: agent, console: console, composer: console.composerStore(for: agent),
            ownerID: UUID(), windowLayout: { windowLayout })
        if reportingSize { entry.attach.viewDidResize(cols: 80, rows: 24) }
        return entry
    }

    /// Opens the Agent and paints its first mosh frame: a live mosh terminal.
    func openLiveMosh(_ paneID: String = "w1:p1") async throws -> AgentTerminalCache.Entry {
        let made = mosh.sessions.count
        let entry = open(try agent(paneID))
        try await pollUntil("the mosh session should start") { mosh.sessions.count == made + 1 }
        try #require(mosh.sessions.count > made)
        mosh.sessions[made].emit("\u{1B}[H$ ready")
        try await pollUntil("the mosh terminal should go live") {
            entry.attach.terminalStatus == .live && entry.attach.terminalRunsLiveMosh
        }
        return entry
    }

    func tearDown() async {
        console.setHosts([])
        await console.agentTerminals.suspend()
    }
}

/// Polls until `condition` holds, yielding so the stores' tasks progress.
@MainActor
func pollUntil(
    _ comment: Comment, timeout: Duration = .waitCeiling,
    sourceLocation: SourceLocation = #_sourceLocation,
    condition: () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await condition(), comment, sourceLocation: sourceLocation)
}

/// One Console for the fixture Host, built as the app builds it: the
/// production SSH session factory over a real connector, and a mosh fast
/// path whose sessions are SwiftMosh's own.
@MainActor
final class MoshAttachConsole {
    let host: Host
    let fastPath: MoshFastPath
    let store: ConsoleStore
    private let defaultsSuite: String
    private let defaults: UserDefaults

    init(_ fixture: MoshAttachE2EEnvironment, port: Int? = nil) {
        let host = Host(
            name: "Mosh fixture", address: fixture.host, port: port ?? fixture.port,
            username: fixture.username, authMethod: .password)
        self.host = host
        // The Host's password unlocks nothing: the connector signs in with
        // the fixture's Device Key, so no test touches the Keychain.
        let secrets = InMemorySecretStore()
        try? secrets.write(Data("unused".utf8), account: HostStore.passwordAccount(for: host.id))
        let suite = "mosh-attach-e2e-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaultsSuite = suite
        self.defaults = defaults
        let path = ScriptedNetworkPathSource()
        let fastPath = MoshFastPath(networkPath: path.monitor())
        self.fastPath = fastPath
        let store = ConsoleStore(
            pins: PinnedAgentsStore(defaults: defaults),
            unread: UnreadAgentsStore(defaults: defaults),
            chatMode: ChatModeStore(defaults: defaults),
            rowLayouts: AgentRowLayoutStore(defaults: defaults),
            backendPreferences: HostBackendPreferences(defaults: defaults),
            makeSession: ConsoleStore.sshSessionFactory(
                connector: MoshFixtureConnector(fixture: fixture),
                knownHosts: InMemoryKnownHostsStore(),
                credentials: HostCredentialsProvider(secrets: secrets)),
            detectBackends: { _ in .herdrOnly })
        self.store = store
        store.installMoshFastPath(fastPath)
        path.read(ScriptedNetworkPathSource.home)
    }

    /// Connects the Host and waits for its one Agent.
    func start() async throws {
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the fixture's Agent should arrive") { store.agents.count == 1 }
    }

    /// Opens the Agent's terminal as its detail does.
    func openAgent() throws -> AgentTerminalCache.Entry {
        let agent = try #require(store.agents.first)
        let entry = store.agentTerminals.acquire(
            agent: agent, console: store, composer: store.composerStore(for: agent),
            ownerID: UUID(), windowLayout: { nil })
        entry.attach.viewDidResize(cols: 80, rows: 24)
        return entry
    }

    /// Ends the Agent's terminal, so its mosh-server gets the shutdown
    /// handshake instead of waiting out its network timeout, then the
    /// Host's projections.
    func end() async {
        await store.agentTerminals.suspend()
        store.setHosts([])
        defaults.removePersistentDomain(forName: defaultsSuite)
    }
}

/// `SSHTransportConnector` aimed at the fixture: its Device Key, its
/// one-Agent herdr socket and `fake-attach`, and no host key prompt.
struct MoshFixtureConnector: TransportConnector {
    let fixture: MoshAttachE2EEnvironment
    let connector = SSHTransportConnector(
        pool: HostSSHSessionPool(dialer: { try await HostSSHSession.dial(settings: $0) }))

    func connect(settings: SSHTransportSettings) async throws -> any Transport {
        try await connector.connect(settings: fixture.adapting(settings))
    }

    func connect(
        settings: SSHTransportSettings, backend: HostBackend, replacing: PooledConnectionID?
    ) async throws -> SharedTransport {
        try await connector.connect(
            settings: fixture.adapting(settings), backend: backend, replacing: replacing)
    }

    func keepConnection(_ connection: PooledConnectionID) async -> Bool {
        await connector.keepConnection(connection)
    }

    func releaseKeptConnection(_ connection: PooledConnectionID) async {
        await connector.releaseKeptConnection(connection)
    }

    func retireConnection(_ connection: PooledConnectionID) async {
        await connector.retireConnection(connection)
    }

    func abandonDial(poolKey: String) async {
        await connector.abandonDial(poolKey: poolKey)
    }
}

/// `WAYCAR_MOSH_E2E_CONFIG`: the direct fixture sshd, the one-Agent herdr
/// socket and the pane its Agent is in.
struct MoshAttachE2EEnvironment: Sendable {
    let host: String
    let port: Int
    let cUTF8Port: Int
    let username: String
    let deviceKey: Curve25519.Signing.PrivateKey
    let homePath: String
    let socketPath: String
    let paneID: String

    static let current: MoshAttachE2EEnvironment? = {
        guard
            let encoded = ProcessInfo.processInfo.environment["WAYCAR_MOSH_E2E_CONFIG"],
            let data = Data(base64Encoded: encoded),
            let fixture = try? JSONDecoder().decode(Fixture.self, from: data),
            let deviceKey = try? RealSSHFixture.deviceKey(seed: fixture.deviceKeySeed)
        else { return nil }
        return MoshAttachE2EEnvironment(
            host: fixture.host, port: fixture.port, cUTF8Port: fixture.cUTF8Port,
            username: fixture.username, deviceKey: deviceKey,
            homePath: fixture.homePath, socketPath: fixture.socketPath,
            paneID: fixture.paneID)
    }()

    /// Settings for a Transport of its own.
    func settings() -> SSHTransportSettings {
        adapting(
            SSHTransportSettings(
                host: host, port: port, username: username, credentials: .ed25519(deviceKey),
                hostKeyPolicy: HostKeyPolicy(knownHosts: InMemoryKnownHostsStore()) { _ in true },
                socket: .absolutePath(socketPath)))
    }

    /// `settings` pointed at the fixture: what the Console's factory built
    /// from the Host, signed in with the fixture's key.
    func adapting(_ settings: SSHTransportSettings) -> SSHTransportSettings {
        var settings = settings
        settings.credentials = .ed25519(deviceKey)
        settings.hostKeyPolicy = HostKeyPolicy(knownHosts: InMemoryKnownHostsStore()) { _ in true }
        settings.socket = .absolutePath(socketPath)
        settings.attachCommand = "\(homePath)/.waycar-ci/fake-attach"
        settings.terminalAttachCommand = "\(homePath)/.waycar-ci/fake-attach"
        settings.wakesInLoginSession = false
        settings.detectionSearchesSystemDirectories = false
        return settings
    }

    private struct Fixture: Decodable {
        let host: String
        let port: Int
        let cUTF8Port: Int
        let username: String
        let deviceKeySeed: String
        let homePath: String
        let socketPath: String
        let paneID: String
    }
}
