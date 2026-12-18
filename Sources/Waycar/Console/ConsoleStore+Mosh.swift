import Foundation

/// mosh availability per Host and network, and the standbys kept ahead of
/// attaches (#105).
extension ConsoleStore {
enum MoshHostCapsuleState: Equatable, Sendable {
    case untested
    case testing
    case available
    /// SSH because mosh did not work: why, when a probe or a session found
    /// out (the Host page says so).
    case unavailable(MoshUnavailableReason?)
    /// SSH because the user chose it ("Use SSH Instead").
    case userChoseSSH

    /// The transport word for menus: MOSH once a probe proved it, SSH
    /// otherwise, and a testing note while a forced probe runs.
    var transportLabel: String {
        switch self {
        case .available: "MOSH"
        case .testing: "Testing mosh…"
        case .untested, .unavailable, .userChoseSSH: "SSH"
        }
    }
}

struct MoshProbeOutcome: Equatable {
        let generation: UInt64
        let available: Bool
        var reason: MoshUnavailableReason? = nil
        /// The user's "Use SSH Instead" stands for the Host.
        var userChoseSSH = false
    }

    /// Feeds the Host's mosh eligibility (`MoshEligibilityMachine`), keeps
    /// the observed capsule inputs in step, and performs what it asks that
    /// needs nothing from the caller. A `startProbe` comes back to the
    /// caller, which holds the projection the probe runs over.
    @discardableResult
    func sendMosh(_ event: MoshEligibilityMachine.Event) -> [MoshEligibilityMachine.Effect] {
        let effects = moshEligibility.handle(event)
        let outcomes = moshEligibility.state.compactMapValues { entry in
            entry.outcome.map {
                MoshProbeOutcome(
                    generation: $0.generation, available: $0.available, reason: $0.reason,
                    userChoseSSH: entry.invalidation?.cause == .userChoseSSH)
            }
        }
        if moshStates != outcomes { moshStates = outcomes }
        let reprobing = moshEligibility.reprobingHosts
        if moshReprobingHosts != reprobing { moshReprobingHosts = reprobing }
        var startProbes: [MoshEligibilityMachine.Effect] = []
        for effect in effects {
            switch effect {
            case .startProbe:
                startProbes.append(effect)
            case .upgrade(let hostID, let connectingOnly):
                agentTerminals.upgradeSSHAttachToMosh(for: hostID, connectingOnly: connectingOnly)
            case .cancelProbe(let hostID):
                moshProbeTasks.removeValue(forKey: hostID)?.cancel()
            case .cancelAllProbes:
                for probe in moshProbeTasks.values { probe.cancel() }
                moshProbeTasks = [:]
            case .reconcileAll:
                reconcileMoshAvailability()
            }
        }
        return startProbes
    }

    /// The automatic fallback or the user's SSH choice standing for each
    /// Host (test surface).
    var moshInvalidations: [Host.ID: MoshInvalidationRecord] {
        moshEligibility.state.compactMapValues { entry in
            entry.invalidation.map { MoshInvalidationRecord(generation: $0.generation, cause: $0.cause) }
        }
    }

    /// The mosh runner's availability input: what is known now — this
    /// connection's probe or a mosh session's proof, else the outcome
    /// remembered for the network the device is on (#105), which is what a
    /// cold-restored Agent's first attach goes by. Unknown reads
    /// unavailable — SSH stays the backbone.
    func moshAvailability(for hostID: Host.ID, generation: UInt64) -> Bool {
        guard !SampleHost.isSample(hostID) else { return false }
        // Mosh compatibility is a Host property, not a per-tab or
        // per-generation one: the last proven outcome stands for every
        // attach until a newer probe (fresh connection generation, manual
        // test, network change, or a runtime mosh failure) replaces it.
        if let known = moshEligibility.knownAvailability(of: hostID) { return known }
        return rememberedMoshOutcome(for: hostID)?.outcome == .available
    }

    /// What this device learned about the Host's mosh on the network it is
    /// on now, within the last day (#105), and why it was unavailable.
    private func rememberedMoshOutcome(
        for hostID: Host.ID
    ) -> (outcome: MoshAvailabilityStore.Outcome, reason: MoshUnavailableReason?)? {
        guard let host = catalog[hostID] else { return nil }
        let availability = moshFastPath.availability
        let network = moshFastPath.currentNetwork
        guard let outcome = availability.outcome(for: host, network: network) else { return nil }
        return (outcome, availability.unavailableReason(for: host, network: network))
    }

    /// Marks mosh unavailable for the Host's current connection generation:
    /// the terminal runner reads SSH immediately, and the per-generation
    /// background probe may re-probe only on the next connection
    /// generation. The automatic fallback after a mosh failure and the
    /// connection dot's "Use SSH Instead" both route here; `cause`
    /// tells them apart. A user's SSH choice is never downgraded to an
    /// automatic fallback: a mosh run that began before it may still fail.
    func invalidateMosh(for hostID: Host.ID, cause: MoshInvalidationCause) {
        let generation = hostConnectionGenerations[hostID] ?? 0
        sendMosh(.invalidate(hostID, generation: generation, cause: cause))
    }

    /// What a mosh session's first contact proved (#105): an answer means
    /// mosh works on this network, a fresh server's silence that UDP does
    /// not get through. Remembered for `network`, the one the session
    /// started on, and the Host's state for this connection — unless a
    /// failure already invalidated it, or the device has moved to another
    /// network since: what was measured there says nothing about this one.
    func recordMoshOutcome(
        _ outcome: MoshAvailabilityStore.Outcome, for hostID: Host.ID, on network: NetworkPathKey?
    ) {
        guard let host = catalog[hostID], network == moshFastPath.currentNetwork else { return }
        let reason: MoshUnavailableReason? = outcome == .available ? nil : .udpBlocked
        moshFastPath.availability.record(outcome, reason: reason, for: host, network: network)
        let generation = hostConnectionGenerations[hostID] ?? 0
        sendMosh(.recordOutcome(
            hostID, generation: generation, available: outcome == .available, reason: reason))
    }

    /// Test surface: the cached probe outcome, proving the probe ran (once)
    /// and how it was cached.
    func moshProbe(for hostID: Host.ID) -> (generation: UInt64, available: Bool)? {
        guard let probe = moshStates[hostID] else { return nil }
        return (probe.generation, probe.available)
    }

    /// The Console index's per-Host mosh capsule. Compatibility is a Host
    /// property, so the capsule state lives here rather than on any one
    /// terminal tab — every session on the Host shares it.

    /// What the Host's mosh capsule renders. A Host whose Backends have no
    /// mosh path (herdr-core, the server chats) says so, since nothing can
    /// test it; a forced re-probe in flight shows testing; otherwise the
    /// last proven outcome, with why it is SSH, or untested before any
    /// probe has landed for the Host.
    func moshCapsuleState(for hostID: Host.ID) -> MoshHostCapsuleState {
        let backends = presentBackends(on: hostID)
        if !backends.isEmpty, !backends.contains(where: { Self.moshBackends.contains($0) }) {
            return .unavailable(.unsupported)
        }
        if moshReprobingHosts.contains(hostID) { return .testing }
        guard let outcome = moshStates[hostID] else { return .untested }
        if outcome.userChoseSSH { return .userChoseSSH }
        return outcome.available ? .available : .unavailable(outcome.reason)
    }

    /// The capsule's tap: re-probes mosh over the Host's live connection
    /// and, when mosh is there, upgrades the Host's SSH terminals to it. A
    /// failed probe just records unavailable — the SSH fallback is silent
    /// by design, and the Host's sessions keep running over SSH. The tap
    /// asks mosh again: it supersedes an earlier fallback or "Use SSH
    /// Instead". An invalidation during this probe still wins.
    func forceMoshReprobe(for hostID: Host.ID) async {
        guard !SampleHost.isSample(hostID) else { return }
        guard !moshEligibility.isReprobing(hostID),
            let projection = moshProjection(on: hostID),
            projection.status == .connected
        else { return }
        let generation = projection.transportGeneration
        // One probe per connection generation, whichever kicks first: a
        // capsule tap claims the generation so the connect-time probe
        // does not duplicate it.
        for case .startProbe(_, .reprobe(let token, _)) in sendMosh(.reprobe(hostID, generation: generation)) {
            startMoshProbe(on: hostID) { [weak self, weak projection] in
                guard let self else { return }
                var answer: MoshProbeAnswer?
                if let projection, moshProjection(on: hostID) === projection,
                    projection.transportGeneration == generation,
                    projection.status == .connected
                {
                    answer = await probeMosh(over: projection)
                }
                sendMosh(.reprobeEnded(
                    hostID, token: token, generation: generation, available: answer?.available,
                    reason: answer?.reason))
            }
        }
    }

    /// The network a Host page or Host form mosh test starts on, which
    /// `adoptMoshTest` checks its answer against.
    var moshTestNetwork: NetworkPathKey? { moshFastPath.currentNetwork }

    /// A mosh test the Host page or the Host form ran over a connection of
    /// its own. For the Host as saved, its answer counts like the Console's
    /// own probe: remembered for the network it began on, unless the device
    /// has moved since. Where the Host's live state says otherwise, the
    /// Console retests over its own connection, as the capsule's tap does,
    /// so the badge, the reason and the sessions follow the test.
    func adoptMoshTest(
        _ result: MoshProbeResult, for tested: Host, startedOn network: NetworkPathKey?
    ) async {
        guard !SampleHost.isSample(tested.id), let host = catalog[tested.id],
            ConsoleInventoryCache.Target(host) == ConsoleInventoryCache.Target(tested),
            network == moshFastPath.currentNetwork
        else { return }
        moshFastPath.availability.record(
            result.isAvailable ? .available : .unavailable, reason: result.unavailableReason,
            for: host, network: network)
        let shown: MoshHostCapsuleState =
            result.isAvailable ? .available : .unavailable(result.unavailableReason)
        guard moshCapsuleState(for: host.id) != shown else { return }
        await forceMoshReprobe(for: host.id)
    }

    private func startMoshProbe(
        on hostID: Host.ID, _ probe: @escaping @MainActor () async -> Void
    ) {
        moshProbeTasks[hostID]?.cancel()
        moshProbeTasks[hostID] = Task { await probe() }
    }

    /// A probe's answer for the eligibility machine: nil `reason` on an
    /// unavailable one means the probe could not finish.
    struct MoshProbeAnswer {
        let available: Bool
        let reason: MoshUnavailableReason?
    }

    /// Runs the mosh handshake probe over `projection`'s connection. A
    /// definite answer — a handshake, or why there is none — is remembered
    /// for the network the probe began on (#105); a probe the link cut short
    /// is only this connection's unavailable. nil when the answer no longer
    /// counts: the probe was cancelled, or the device moved to another
    /// network meanwhile.
    private func probeMosh(over projection: HostConsoleProjection) async -> MoshProbeAnswer? {
        let network = moshFastPath.currentNetwork
        let result: MoshProbeResult?
        do {
            result = try await projection.session.withTransport { transport in
                try await transport.probeMoshServer()
            }
        } catch {
            result = nil
        }
        guard !Task.isCancelled, network == moshFastPath.currentNetwork else { return nil }
        guard let result else { return MoshProbeAnswer(available: false, reason: nil) }
        let reason = result.unavailableReason
        // A fixed word only: the reason never carries Host output.
        NetworkLog.logger.notice(
            "mosh probe: \(reason?.rawValue ?? "available", privacy: .public)")
        if let host = catalog[projection.host.id] {
            moshFastPath.availability.record(
                result.isAvailable ? .available : .unavailable, reason: reason,
                for: host, network: network)
        }
        return MoshProbeAnswer(available: result.isAvailable, reason: reason)
    }

    /// The connect-time half of the Host's mosh availability, once per
    /// connection generation on a mosh-capable projection (#105). What is
    /// remembered for this network answers at once — before the Host has
    /// even connected, so a cold-restored Agent attaches over mosh. With
    /// nothing fresh remembered the probe runs, but off the attach's path:
    /// after this connection's first snapshot, never while an attach
    /// bootstraps mosh on the Host. A probe proving mosh upgrades an SSH
    /// attach still connecting.
    func reconcileMoshAvailability(_ projection: HostConsoleProjection) {
        let hostID = projection.host.id
        guard !SampleHost.isSample(hostID) else { return }
        let generation = projection.transportGeneration
        guard projection === moshProjection(on: hostID),
            !moshEligibility.isSettled(hostID, generation: generation)
        else { return }
        let remembered = rememberedMoshOutcome(for: hostID)
        let canProbe = projection.status == .connected && !projection.isAwaitingSnapshot
            && !moshFastPath.standbys.hasAttachBootstrap(on: hostID)
        let event = MoshEligibilityMachine.Event.reconcile(
            hostID, generation: generation,
            remembered: remembered.map { $0.outcome == .available }, canProbe: canProbe,
            rememberedReason: remembered?.reason)
        for case .startProbe(_, .connect) in sendMosh(event) {
            startMoshProbe(on: hostID) { [weak self, weak projection] in
                guard let self, let projection, moshProjection(on: hostID) === projection,
                    projection.transportGeneration == generation
                else { return }
                let answer = await probeMosh(over: projection)
                // A nil answer no longer counts because the network changed
                // (and maybe changed back inside the debounce): the machine
                // gives the generation back so the next reconcile probes
                // again. A cancelled probe gives nothing back: whatever
                // cancelled it — a capsule re-probe, a new network — holds
                // the claim now.
                sendMosh(.connectProbeFinished(
                    hostID, generation: generation, available: answer?.available,
                    cancelled: Task.isCancelled, reason: answer?.reason))
            }
        }
    }

    func reconcileMoshAvailability() {
        for projection in projections.values {
            reconcileMoshAvailability(projection)
        }
    }

    /// Puts in the app's fast path (#105) — remembered outcomes on disk,
    /// the app's network path — and starts it with the Console. Projections
    /// already running take it up at once.
    func installMoshFastPath(_ fastPath: MoshFastPath) {
        moshFastPath = fastPath
        fastPath.networkDidChange = { [weak self] key in self?.moshNetworkDidChange(to: key) }
        fastPath.standbys.attachBootstrapsDidSettle = { [weak self] _ in
            self?.reconcileMoshAvailability()
        }
        for projection in projections.values {
            projection.moshAttach = makeMoshAttach(for: projection)
        }
        fastPath.start()
        rebuild()
    }

    func makeMoshAttach(for projection: HostConsoleProjection) -> MoshAttachCoordinator {
        let hostID = projection.host.id
        return MoshAttachCoordinator(
            hostID: hostID, backend: projection.backend, fastPath: moshFastPath,
            available: { [weak self, weak projection] in
                guard let self, let projection else { return false }
                return moshAvailability(for: hostID, generation: projection.transportGeneration)
            },
            currentNetwork: { [weak self] in self?.moshFastPath.currentNetwork },
            recordOutcome: { [weak self] outcome, network in
                self?.recordMoshOutcome(outcome, for: hostID, on: network)
            },
            serverHeardAgain: { [weak self] in
                self?.moshServerAnsweredAfterStall(on: hostID)
            })
    }

    /// A mosh session's server answered again after a stall (#105): the
    /// link is back, often seconds before the Host's SSH would try again —
    /// a silent outage moves no network path, and a reconnect may be
    /// sleeping out its backoff or stuck on a dial that timed out. Every
    /// backend of the Host that is not connected redials at once
    /// (`EventsSession.redialNow(trigger:)`). At most once per
    /// `moshRecoveryRedialInterval` per Host, and never while suspended.
    func moshServerAnsweredAfterStall(on hostID: Host.ID) {
        guard isActive else { return }
        let stale = projections.values.filter { $0.host.id == hostID && $0.status != .connected }
        guard !stale.isEmpty else { return }
        let now = ContinuousClock.now
        if let last = moshRecoveryRedials[hostID], now - last < moshRecoveryRedialInterval {
            return
        }
        moshRecoveryRedials[hostID] = now
        NetworkLog.logger.notice("mosh answered after a stall: redialling its Host")
        for projection in stale {
            let session = projection.session
            Task { await session.redialNow(trigger: .moshRecovery) }
        }
    }

    /// A new network (#105): what was known about mosh held for the old one,
    /// so each Host answers again from what is remembered for this one, or
    /// probes; a probe still running on the old one is dropped. Running
    /// sessions were already asked to rebind. A Host the user moved to SSH
    /// stays there: only automatic invalidations held for the old network
    /// alone. Losing the path (`nil`) is no new network: nothing is known
    /// there and nothing can be probed, so what is known stays for the
    /// path's return.
    private func moshNetworkDidChange(to network: NetworkPathKey?) {
        sendMosh(.networkChanged(hasPath: network != nil))
    }

    // MARK: Standby mosh (#105)

    struct SpeculativeStandby {
        let agentID: ConsoleAgent.ID
        let key: StandbyMoshStore.Key
        let task: Task<Void, Never>
    }

    /// At Background Grace expiry, before suspension tears the attaches
    /// down: every live mosh Agent attach gets a standby for its target over
    /// its Host's still-open SSH connection, all within `budget`; the
    /// teardown then goes ahead as before. A return within
    /// `StandbyMoshStore.maxAge` starts the shown Agent's client straight
    /// at its standby.
    func prepareMoshStandbys(within budget: Duration) async {
        var preparations: [Task<Void, Never>] = []
        for entry in agentTerminals.entries.values where entry.attach.terminalRunsLiveMosh {
            guard case .agentPane = entry.target,
                let projection = projection(on: entry.agentID.hostID, backend: entry.backend),
                projection.status == .connected
            else { continue }
            let size = entry.attach.terminalGridSize
            let request = TerminalAttachRequest(
                target: entry.target, takeover: true,
                cols: size?.cols ?? 80, rows: size?.rows ?? 24)
            let key = StandbyMoshStore.Key(
                hostID: entry.agentID.hostID, backend: entry.backend, target: entry.target)
            if let preparation = moshFastPath.standbys.prepare(
                key, origin: .graceExpiry, budget: budget,
                bootstrap: MoshFastPath.standbyBootstrap(
                    over: projection.session, priority: .interactive, request))
            {
                preparations.append(preparation)
            }
        }
        guard !preparations.isEmpty else { return }
        // A speculative preparation already running keeps its own budget;
        // the teardown waits for none past this one.
        _ = try? await AsyncDeadline.run(for: budget) { [preparations] in
            for preparation in preparations {
                await preparation.value
            }
        }
    }

    /// The Agent whose screen was just opened, from the terminal cache: its
    /// Host's speculative standby follows it, at the grid of the window it
    /// was opened in.
    func noteAgentViewed(
        _ id: ConsoleAgent.ID,
        windowLayout: @escaping @MainActor () -> TerminalGridSizeMemory.Layout? = { nil }
    ) {
        standbyLayouts[id.hostID] = windowLayout
        guard standbyAgents[id.hostID] != id else { return }
        standbyAgents[id.hostID] = id
        reconcileSpeculativeStandbys()
    }

    /// A notification, Live Activity or link named this Agent: its Host's
    /// standby is made for it now, so the attach that follows finds it.
    /// Someone is about to wait on that first preparation, so it runs
    /// `.interactive`; its timed renewals stay `.normal`.
    func noteAgentIntent(_ id: ConsoleAgent.ID) {
        guard !SampleHost.isSample(id.hostID) else { return }
        if standbyAgents[id.hostID] != id { standbyLayouts[id.hostID] = nil }
        standbyAgents[id.hostID] = id
        // The same Agent's renewal may be asleep: it looks again now.
        if speculativeStandbys[id.hostID]?.agentID == id {
            speculativeStandbys.removeValue(forKey: id.hostID)?.task.cancel()
        }
        reconcileSpeculativeStandbys(namedByIntent: id)
    }

    /// Keeps one standby per Host for its last-viewed Agent while the
    /// Console is in front and the Host connected, renewed before it ages
    /// out (#105). An Agent whose own terminal is still held needs none: a
    /// tap shows that terminal. Another Agent taking the Host's place drops
    /// the standby kept for the one before; one whose renewal merely stops
    /// (its terminal opened, the Console left) stays for an attach to take.
    func reconcileSpeculativeStandbys(namedByIntent intent: ConsoleAgent.ID? = nil) {
        let hostIDs = projectedHostIDs
        for (hostID, standby) in speculativeStandbys {
            let wanted = hostIDs.contains(hostID) ? speculativeStandbyAgent(on: hostID) : nil
            guard wanted != standby.agentID else { continue }
            standby.task.cancel()
            speculativeStandbys[hostID] = nil
            if wanted != nil {
                moshFastPath.standbys.discard(standby.key)
            }
        }
        for hostID in hostIDs where speculativeStandbys[hostID] == nil {
            guard let agentID = speculativeStandbyAgent(on: hostID),
                let agent = agents.first(where: { $0.id == agentID })
            else { continue }
            speculativeStandbys[hostID] = SpeculativeStandby(
                agentID: agentID,
                key: StandbyMoshStore.Key(
                    hostID: hostID, backend: agent.backend, target: agent.attachTarget),
                task: Task { [weak self] in
                    await self?.keepSpeculativeStandby(
                        for: agentID, firstAwaited: agentID == intent)
                })
        }
    }

    private func speculativeStandbyAgent(on hostID: Host.ID) -> ConsoleAgent.ID? {
        guard isActive, let agentID = standbyAgents[hostID],
            let agent = agents.first(where: { $0.id == agentID }),
            case .agentPane = agent.attachTarget,
            let projection = projection(on: hostID, backend: agent.backend),
            projection.status == .connected,
            moshAvailability(for: hostID, generation: projection.transportGeneration),
            agentTerminals.entries[agentID]?.isRetained != true
        else { return nil }
        return agentID
    }

    private func keepSpeculativeStandby(
        for agentID: ConsoleAgent.ID, firstAwaited: Bool
    ) async {
        let standbys = moshFastPath.standbys
        var priority: TransportPriority = firstAwaited ? .interactive : .normal
        while !Task.isCancelled {
            guard speculativeStandbyAgent(on: agentID.hostID) == agentID,
                let agent = agents.first(where: { $0.id == agentID }),
                let projection = projection(on: agentID.hostID, backend: agent.backend)
            else { return }
            let key = StandbyMoshStore.Key(
                hostID: agentID.hostID, backend: agent.backend, target: agent.attachTarget)
            let refresh = moshFastPath.speculativeStandbyRefresh
            if standbys.standby(for: key).map({ standbys.age(of: $0) >= refresh }) ?? true {
                let size = speculativeStandbySize(on: agentID.hostID)
                let request = TerminalAttachRequest(
                    target: agent.attachTarget, takeover: true,
                    cols: size?.cols ?? 80, rows: size?.rows ?? 24)
                await standbys.prepare(
                    key, origin: .speculative,
                    // An intent's first preparation is about to be waited
                    // on; a renewal nobody waits on queues behind other work.
                    bootstrap: MoshFastPath.standbyBootstrap(
                        over: projection.session, priority: priority, request)
                )?.value
                priority = .normal
            }
            let wait = standbys.standby(for: key).map { refresh - standbys.age(of: $0) } ?? refresh
            do { try await Task.sleep(for: max(wait, .milliseconds(100))) } catch { return }
        }
    }

    /// The grid the Host's speculative standby starts at: what the window
    /// its Agent was last opened in had, else the grid reported last.
    private func speculativeStandbySize(on hostID: Host.ID) -> TerminalGridSizeMemory.GridSize? {
        guard let gridSizes = agentTerminals.gridSizes else { return nil }
        return gridSizes.size(for: standbyLayouts[hostID]?()) ?? gridSizes.lastRecordedSize
    }

    /// Drops everything kept for standbys on the Host: it left, or its
    /// connection target or backends changed.
    func forgetMoshStandbys(on hostID: Host.ID) {
        speculativeStandbys.removeValue(forKey: hostID)?.task.cancel()
        standbyAgents[hostID] = nil
        standbyLayouts[hostID] = nil
        moshFastPath.standbys.discard(hostID: hostID)
    }
}
