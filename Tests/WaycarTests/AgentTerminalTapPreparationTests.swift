import Foundation
import SwiftUI
import Testing
import UIKit

@testable import Waycar

/// A tap on an Agent row starts its attach before SwiftUI builds the detail
/// (#314424): the detail used to start it from its first appearance, then
/// rebuild its screen around the cached Attach, so every open built a
/// Ghostty surface it threw away and the attach waited for the main thread
/// behind both builds.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct AgentTerminalTapPreparationTests {
    private let layout = TerminalGridSizeMemory.Layout(
        horizontalSizeClass: 1, verticalSizeClass: 2, width: 402, height: 874, fontSize: 13)

    @MainActor
    private struct Fixture {
        let console: ConsoleStore
        let transport: ScriptedTransport
        let agent: ConsoleAgent
        let host: Host
        let grid: TerminalGridSizeMemory
        let suite: String

        func tearDown() async {
            await console.agentTerminals.suspend()
            console.setHosts([])
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }

    private func makeFixture() async throws -> Fixture {
        let host = Host.fixture()
        let transport = ScriptedTransport(snapshot: .fixture(agents: [.fixture(paneID: "w1:p1")]))
        let console = ConsoleStore { _, _, subscriptions in
            EventsSession(subscriptions: subscriptions, connect: { transport }, keepalive: nil)
        }
        let suite = "tap-preparation-\(UUID().uuidString)"
        let grid = TerminalGridSizeMemory(defaults: UserDefaults(suiteName: suite) ?? .standard)
        console.agentTerminals.gridSizes = grid
        console.setHosts([host])
        await console.resume()
        try await waitUntil("the Agent should be listed") { console.agents.count == 1 }
        let agent = try #require(console.agents.first)
        return Fixture(
            console: console, transport: transport, agent: agent, host: host, grid: grid, suite: suite)
    }

    @Test func aTapStartsTheAttachBeforeAnyDetailExists() async throws {
        let fixture = try await makeFixture()
        let layout = layout
        fixture.grid.record(cols: 80, rows: 24, for: layout)

        fixture.console.prepareAgentTerminal(fixture.agent.id, windowLayout: { layout })

        try await waitUntil("the tap should open the attach") {
            await fixture.transport.attachRequests.count == 1
        }
        let requests = await fixture.transport.attachRequests
        let request = try #require(requests.first)
        #expect((request.cols, request.rows) == (80, 24), "on the grid this layout last had")
        #expect(
            fixture.console.agentTerminals.idleEntry(for: fixture.agent) != nil,
            "held idle until a screen claims it, so an unclaimed one expires like a left one")
        await fixture.tearDown()
    }

    /// The tap builds the screen once the first request is out, not once
    /// the attach is open: the Host answers while SwiftUI draws.
    @Test func theTapsWaitEndsWhenTheFirstRequestLeaves() async throws {
        let fixture = try await makeFixture()
        let layout = layout
        fixture.grid.record(cols: 80, rows: 24, for: layout)
        let opening = ScriptedTransportCallGate()
        await fixture.transport.gateNextAttach(using: opening)

        let prepared = fixture.console.prepareAgentTerminal(fixture.agent.id, windowLayout: { layout })
        let attach = try #require(prepared)
        let started = ContinuousClock.now
        await attach.awaitTransportRequest(within: .waitCeiling)

        #expect(ContinuousClock.now - started < .waitCeiling, "the request ended the wait, not its bound")
        #expect(attach.terminalStatus == .connecting, "and the attach is not open yet")
        #expect(!(await fixture.transport.hasLiveAttachSession))
        try await waitUntil("the attach should reach the Host") { await opening.entryCount == 1 }
        await opening.open()
        await fixture.tearDown()
    }

    @Test func aHeldLiveTerminalNeedsNoWait() async throws {
        let fixture = try await makeFixture()
        let layout = layout
        fixture.grid.record(cols: 80, rows: 24, for: layout)
        let prepared = fixture.console.prepareAgentTerminal(fixture.agent.id, windowLayout: { layout })
        let attach = try #require(prepared)
        try await waitUntil("the attach should be open") { await fixture.transport.hasLiveAttachSession }
        #expect(await fixture.transport.emitAttachOutput(Data("frame".utf8)))
        try await waitUntil("the terminal should go live") { attach.terminalStatus == .live }

        let preparedAgain = fixture.console.prepareAgentTerminal(fixture.agent.id, windowLayout: { layout })
        let again = try #require(preparedAgain)
        let started = ContinuousClock.now
        await again.awaitTransportRequest(within: .waitCeiling)

        #expect(again === attach, "the held Attach, not a new one")
        #expect(ContinuousClock.now - started < .waitCeiling, "no request to wait for")
        #expect(await fixture.transport.attachRequests.count == 1)
        await fixture.tearDown()
    }

    /// A Host that never answers costs the tap no more than its bound.
    @Test func theWaitIsBounded() async {
        let signal = TransportRequestSignal()
        let started = ContinuousClock.now
        await signal.wait(within: .milliseconds(20))
        #expect(ContinuousClock.now - started >= .milliseconds(20), "returned on its bound, unfired")
    }

    @Test func aFiredSignalReleasesARegisteredWaiterAndLaterOnes() async throws {
        let signal = TransportRequestSignal()
        let waiting = Task.detached { await signal.wait(within: .waitCeiling) }
        try await waitUntil("the wait should register its waiter") { signal.waiterCount == 1 }
        let started = ContinuousClock.now

        signal.fire()
        await waiting.value

        #expect(signal.waiterCount == 0)
        await signal.wait(within: .waitCeiling)
        #expect(
            ContinuousClock.now - started < .waitCeiling,
            "the fire released the registered waiter, and a wait after it returns at once")
    }

    @Test func cancellingARegisteredWaitRemovesItsWaiter() async throws {
        let signal = TransportRequestSignal()
        let waiting = Task.detached { await signal.wait(within: .waitCeiling) }
        try await waitUntil("the wait should register its waiter") { signal.waiterCount == 1 }
        let started = ContinuousClock.now

        waiting.cancel()
        await waiting.value

        #expect(ContinuousClock.now - started < .waitCeiling, "cancelling a registered wait ends it")
        #expect(signal.waiterCount == 0, "and takes its waiter out")
        signal.fire()
        await signal.wait(within: .waitCeiling)
    }

    @Test func theDetailShowsTheTappedAttachBuiltOnce() async throws {
        let fixture = try await makeFixture()
        let window = try await makeTestWindow(
            frame: CGRect(x: 0, y: 0, width: 402, height: 874), rootViewController: UIViewController())
        let reference = WindowReference()
        reference.attach(window)
        let layout = TerminalGridSizeMemory.layout(of: window)
        fixture.grid.record(cols: 80, rows: 24, for: layout)
        func tearDown() async {
            window.isHidden = true
            window.rootViewController = nil
            await fixture.tearDown()
        }
        do {
            fixture.console.prepareAgentTerminal(fixture.agent.id, windowLayout: { layout })
            let idle = fixture.console.agentTerminals.idleEntry(for: fixture.agent)
            let held = try #require(idle)

            let controller = UIHostingController(rootView: detail(for: fixture, in: reference))
            window.rootViewController = controller
            controller.view.layoutIfNeeded()
            let first = AgentSurfaceReplacementTests.terminals(in: controller.view)
            #expect(first.count == 1, "the first build is around the tapped Attach")

            try await waitUntil("the detail should claim the held entry") {
                fixture.console.agentTerminals.idleEntry(for: fixture.agent) == nil
            }
            #expect(fixture.console.agentTerminals.entries[fixture.agent.id] === held)
            try await waitUntil("the attach should be open") {
                await fixture.transport.hasLiveAttachSession
            }
            #expect(await fixture.transport.emitAttachOutput(Data("frame".utf8)))
            try await waitUntil("the terminal should go live") {
                held.attach.terminalStatus == .live
            }
            controller.view.layoutIfNeeded()
            let shown = AgentSurfaceReplacementTests.terminals(in: controller.view)
            #expect(shown.count == 1)
            #expect(
                shown.first.map(ObjectIdentifier.init) == first.first.map(ObjectIdentifier.init),
                "no placeholder surface was built and thrown away")
            #expect(await fixture.transport.attachRequests.count == 1, "the detail opened no second attach")
        } catch {
            await tearDown()
            throw error
        }
        await tearDown()
    }

    @Test func aTapLeavesATerminalAnotherScreenShowsAlone() async throws {
        let fixture = try await makeFixture()
        let layout = layout
        fixture.grid.record(cols: 80, rows: 24, for: layout)
        let shown = fixture.console.agentTerminals.acquire(
            agent: fixture.agent, console: fixture.console,
            composer: fixture.console.composerStore(for: fixture.agent), ownerID: UUID(),
            windowLayout: { layout })
        try await waitUntil("the shown terminal should attach") {
            await fixture.transport.attachRequests.count == 1
        }

        fixture.console.prepareAgentTerminal(fixture.agent.id, windowLayout: { layout })

        #expect(fixture.console.agentTerminals.entries[fixture.agent.id] === shown)
        #expect(fixture.console.agentTerminals.idleEntry(for: fixture.agent) == nil, "still shown")
        try await Task.sleep(for: .milliseconds(100))
        #expect(await fixture.transport.attachRequests.count == 1)
        await fixture.tearDown()
    }

    private func detail(for fixture: Fixture, in reference: WindowReference) -> AnyView {
        let defaults = UserDefaults(suiteName: "\(fixture.suite)-detail") ?? .standard
        return AnyView(
            AgentDetailView(
                agent: fixture.agent, console: fixture.console,
                terminal: TerminalSettings(
                    themes: TerminalThemeSettings(defaults: defaults),
                    zoom: TerminalZoomSettings(defaults: defaults),
                    fonts: TerminalFontSettings(defaults: defaults),
                    snippets: SnippetStore(defaults: defaults),
                    toolbars: AgentToolbarLayoutStore(defaults: defaults, idiom: .phone)),
                hosts: [fixture.host], activity: AppActivityCoordinator(),
                keyboardHandoff: TerminalKeyboardHandoff(), keyboardInset: TerminalKeyboardInset(),
                stage: AgentDetailStage(isVisible: { true }, terminalAccess: { .holds }),
                onSwitch: { _ in }, onClosed: {}
            )
            .environment(\.sceneWindow, reference))
    }
}
