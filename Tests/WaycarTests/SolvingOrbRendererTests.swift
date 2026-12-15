import Foundation
import Testing

@testable import Waycar

/// The solving orb behind the Working badge: a deterministic dotted
/// sphere whose bands scramble and then replay in reverse. The renderer
/// is pure, so the choreography is testable without rendering a frame.
@Suite("Solving orb renderer")
struct SolvingOrbRendererTests {
    @Test func presetFollowsTheRenderedSize() {
        #expect(SolvingOrbRenderer(size: 16).preset.speed == SolvingOrbRenderer.small.speed)
        #expect(SolvingOrbRenderer(size: 64).preset.speed == SolvingOrbRenderer.large.speed)
    }

    @Test func scrambleIsDeterministic() {
        let renderer = SolvingOrbRenderer(size: 16)
        #expect(renderer.dots(at: 3.7) == renderer.dots(at: 3.7))
        for move in SolvingOrbRenderer.moves {
            #expect((0...2).contains(move.axis))
            #expect(move.lo >= -1.0 && move.lo <= 0.5)
            #expect(abs(move.angle) == .pi / 2)
        }
    }

    @Test(arguments: [16.0, 64.0])
    func dotsStayInsideTheFrame(size: Double) {
        let renderer = SolvingOrbRenderer(size: size)
        for t in stride(from: 0.0, through: 13.0, by: 0.5) {
            let dots = renderer.dots(at: t)
            #expect(!dots.isEmpty)
            for dot in dots {
                #expect(dot.x - dot.radius >= 0 && dot.x + dot.radius <= size)
                #expect(dot.y - dot.radius >= 0 && dot.y + dot.radius <= size)
            }
        }
    }

    @Test func dotsArePaintedFarToNear() {
        let dots = SolvingOrbRenderer(size: 64).dots(at: 1.3)
        for (far, near) in zip(dots, dots.dropFirst()) {
            #expect(far.z <= near.z)
        }
    }

    /// The heartbeat is a palindrome: after `moveCount` forward slots the
    /// same moves unwind, and the rest window holds every band at zero —
    /// solved — until the next cycle.
    @Test func solveCycleScramblesThenUnwindsToSolved() {
        let count = SolvingOrbRenderer.moveCount
        let slot = SolvingOrbRenderer.slotDuration

        // Mid-scramble: earlier moves are locked in, one is mid-turn.
        let scrambling = SolvingOrbRenderer.solveCycle(at: 3.5 * slot)
        #expect(scrambling.active == 3)
        #expect(scrambling.amounts[0..<3].allSatisfy { $0 == 1 })
        #expect(scrambling.amounts[3] > 0 && scrambling.amounts[3] < 1)

        // Mid-unwind: the mirror slot turns the same move back.
        let unwinding = SolvingOrbRenderer.solveCycle(at: (2 * Double(count) - 3.5) * slot)
        #expect(unwinding.active == 3)
        #expect(unwinding.amounts[3] > 0 && unwinding.amounts[3] < 1)

        // Rest: everything has clicked back to solved.
        let resting = SolvingOrbRenderer.solveCycle(at: 2 * Double(count) * slot + 0.1)
        #expect(resting.active == -1)
        #expect(resting.amounts.allSatisfy { $0 == 0 })
    }

    /// The whole motion repeats every solve cycle, spin and sway included,
    /// so the prebuilt loop's last frame runs into its first with no seam.
    /// (The library's spin made 1.13 turns per cycle.) Written with the
    /// cycle's parts so it also runs against the old renderer.
    @Test(arguments: [10.0, 12.0, 64.0])
    func motionRepeatsEverySolveCycle(size: Double) {
        let renderer = SolvingOrbRenderer(size: size)
        let cycle = 2 * Double(SolvingOrbRenderer.moveCount) * SolvingOrbRenderer.slotDuration
            + SolvingOrbRenderer.restDuration
        // Scrambling, unwinding and resting, away from slot boundaries.
        for t in [0.0, 0.6, 3.7, 9.1, 12.5] {
            for lap in 1...3 {
                #expect(
                    Self.sameDots(renderer.dots(at: t), renderer.dots(at: t + Double(lap) * cycle)),
                    "t = \(t), lap \(lap)")
            }
        }
    }

    /// Equal up to rounding, in any order: dots at one depth may sort
    /// either way.
    private static func sameDots(
        _ lhs: [SolvingOrbRenderer.Dot], _ rhs: [SolvingOrbRenderer.Dot]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var unmatched = rhs
        for dot in lhs {
            guard let index = unmatched.firstIndex(where: { other in
                abs(other.x - dot.x) < 1e-9 && abs(other.y - dot.y) < 1e-9
                    && abs(other.z - dot.z) < 1e-9 && abs(other.radius - dot.radius) < 1e-9
                    && abs(other.white - dot.white) < 1e-9
            }) else { return false }
            unmatched.remove(at: index)
        }
        return true
    }

    /// The rest pose recurs every cycle at the same phase, so the orb
    /// returns to solved rather than accumulating twist over time.
    @Test func solvedPoseRecursEveryCycle() {
        let cycle = 2 * Double(SolvingOrbRenderer.moveCount) * SolvingOrbRenderer.slotDuration
            + SolvingOrbRenderer.restDuration
        for lap in 0..<5 {
            let resting = SolvingOrbRenderer.solveCycle(at: Double(lap) * cycle + cycle - 0.5)
            #expect(resting.active == -1)
            #expect(resting.amounts.allSatisfy { $0 == 0 })
        }
    }
}
