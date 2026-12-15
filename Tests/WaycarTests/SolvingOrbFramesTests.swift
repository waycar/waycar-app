import CoreGraphics
import Foundation
import QuartzCore
import Synchronization
import SwiftUI
import Testing
import UIKit

@testable import Waycar

/// The Working orb's prebuilt loop: frames drawn once per size, scale and
/// appearance, played by Core Animation in phase with every other orb.
@MainActor
@Suite("Solving orb frames")
struct SolvingOrbFramesTests {
    private static let cardKey = SolvingOrbFrames.Key(size: 12, scale: 3, dark: false)

    /// One solve cycle at 30 fps: the frames' times step evenly through it,
    /// so the frame after the last is the first one again.
    @Test func loopSpansOneSolveCycle() throws {
        let loop = try #require(SolvingOrbFrames.loop(Self.cardKey))
        let duration = SolvingOrbRenderer.cycle / SolvingOrbRenderer.small.speed
        #expect(abs(loop.duration - duration) < 1e-9)
        #expect(loop.frames.count == Int((duration * SolvingOrbFrames.framesPerSecond).rounded()))

        // Every frame is the orb's 36 px square, apart from the others.
        let sheet = loop.sheet
        let pixelRects = loop.frames.map { rect in
            CGRect(
                x: rect.minX * Double(sheet.width), y: rect.minY * Double(sheet.height),
                width: rect.width * Double(sheet.width), height: rect.height * Double(sheet.height))
        }
        for rect in pixelRects {
            #expect(abs(rect.width - 36) < 1e-6 && abs(rect.height - 36) < 1e-6)
            #expect(rect.minX > 0.999 && rect.minY > 0.999)
            #expect(rect.maxX < Double(sheet.width) - 0.999 && rect.maxY < Double(sheet.height) - 0.999)
        }
        var overlapping = 0
        for (index, rect) in pixelRects.enumerated() {
            for other in pixelRects[(index + 1)...] where rect.insetBy(dx: -0.5, dy: -0.5).intersects(other) {
                overlapping += 1
            }
        }
        #expect(overlapping == 0, "a gutter keeps every frame clear of the next")
        // Small: a texture any device takes, a little over a megabyte.
        #expect(max(sheet.width, sheet.height) <= 4096)
        #expect(sheet.bytesPerRow * sheet.height < 1_400_000)
    }

    /// Dark appearance mirrors the ink: the same coverage, 1 − gray.
    @Test func darkFramesMirrorTheInk() throws {
        let light = try Self.pixels(try #require(SolvingOrbFrames.still(Self.cardKey)))
        let dark = try Self.pixels(try #require(SolvingOrbFrames.still(
            .init(size: 12, scale: 3, dark: true))))
        #expect(light.count == dark.count)
        var drawn = 0
        var opaque = 0
        var coverageDiffers = 0
        var inkNotMirrored = 0
        for (lightPixel, darkPixel) in zip(light, dark) {
            if lightPixel.alpha != darkPixel.alpha { coverageDiffers += 1 }
            if lightPixel.alpha > 0 { drawn += 1 }
            guard lightPixel.alpha == 255 else { continue }
            opaque += 1
            // Rounding at each blended edge may differ by a step or two.
            if abs(Int(darkPixel.gray) - (255 - Int(lightPixel.gray))) > 4 { inkNotMirrored += 1 }
        }
        #expect(coverageDiffers == 0)
        #expect(inkNotMirrored == 0)
        // Dots of 0.3 to 0.4 pt: few pixels are fully covered.
        #expect(drawn > 150 && opaque >= 20, "the still frame draws the orb")
        // The corners stay clear.
        #expect(light.first?.alpha == 0 && light.last?.alpha == 0)
    }

    /// A loop is drawn once per key, however many orbs ask while it is
    /// drawn, and each of them hears when it is ready.
    @Test func cacheDrawsEachLoopOnce() async throws {
        let builds = Mutex<[SolvingOrbFrames.Key]>([])
        let cache = SolvingOrbFrameCache { key in
            builds.withLock { $0.append(key) }
            return SolvingOrbFrames.draw(key, at: [0, 6], duration: 1)
        }
        let dark = SolvingOrbFrames.Key(size: 12, scale: 3, dark: true)
        var ready = 0
        for _ in 0..<3 {
            let pending = cache.loop(for: Self.cardKey) { ready += 1 } == nil
            #expect(pending)
        }
        try await waitUntil { ready == 3 }
        let loop = try #require(Self.drawnLoop(cache, Self.cardKey))
        #expect(Self.drawnLoop(cache, Self.cardKey)?.sheet === loop.sheet)
        #expect(builds.withLock { $0 } == [Self.cardKey])

        let darkPending = cache.loop(for: dark) { ready += 1 } == nil
        #expect(darkPending)
        try await waitUntil { ready == 4 }
        #expect(builds.withLock { $0 } == [Self.cardKey, dark])
        #expect(cache.still(for: dark)?.sheet === cache.still(for: dark)?.sheet)
    }

    /// Two orbs mounted apart play one animation from the shared epoch, so
    /// they show the same frame; the render server steps it.
    @Test func orbsPlayInPhase() async throws {
        let cache = Self.smallLoopCache()
        let (window, players) = try await Self.mount(count: 2, cache: cache)
        defer { window.isHidden = true }
        players[0].configure(.init(key: Self.cardKey, animates: true))
        try await waitUntil { Self.animation(players[0]) != nil }
        players[1].configure(.init(key: Self.cardKey, animates: true))

        let loop = try #require(Self.drawnLoop(cache, Self.cardKey))
        for player in players {
            let animation = try #require(Self.animation(player))
            #expect(animation.beginTime == player.layer.convertTime(SolvingOrbFrames.epoch, from: nil))
            #expect(animation.calculationMode == .discrete)
            #expect(animation.repeatCount == .infinity)
            #expect(animation.duration == loop.duration)
            #expect(animation.values?.count == loop.frames.count)
            #expect(animation.keyTimes?.count == loop.frames.count + 1)
            #expect(Self.contents(player) === loop.sheet)
        }
    }

    /// Reduce Motion and a covered Console list (`animates: false`), and an
    /// orb out of any window, hold the still frame with no animation.
    @Test func stillFrameWhenNotAnimating() async throws {
        let cache = Self.smallLoopCache()
        let (window, players) = try await Self.mount(count: 1, cache: cache)
        defer { window.isHidden = true }
        let player = players[0]
        let still = try #require(cache.still(for: Self.cardKey))

        player.configure(.init(key: Self.cardKey, animates: false))
        #expect(Self.animation(player) == nil)
        #expect(Self.contents(player) === still.sheet)

        player.configure(.init(key: Self.cardKey, animates: true))
        try await waitUntil { Self.animation(player) != nil }

        player.configure(.init(key: Self.cardKey, animates: false))
        #expect(Self.animation(player) == nil)
        #expect(Self.contents(player) === still.sheet)

        player.configure(.init(key: Self.cardKey, animates: true))
        #expect(Self.animation(player) != nil)
        player.removeFromSuperview()
        #expect(Self.animation(player) == nil)
        #expect(Self.contents(player) === still.sheet)
    }

    /// The SwiftUI view pauses its orb while the Console list is covered.
    @Test func coveredListHoldsTheStillFrame() async throws {
        let controller = UIHostingController(rootView: AnyView(SolvingOrbView(size: 12)))
        let window = try await makeTestWindow(
            frame: CGRect(x: 0, y: 0, width: 120, height: 120), rootViewController: controller)
        defer { window.isHidden = true }
        try await waitUntil { Self.player(in: controller.view).flatMap(Self.animation) != nil }

        controller.rootView = AnyView(SolvingOrbView(size: 12).environment(\.consoleListIsCovered, true))
        try await waitUntil { Self.player(in: controller.view).map { Self.animation($0) == nil } ?? false }
    }

    // MARK: Helpers

    private static func smallLoopCache() -> SolvingOrbFrameCache {
        SolvingOrbFrameCache { key in
            SolvingOrbFrames.draw(key, at: [0, 3, 6, 9], duration: 2)
        }
    }

    private static func mount(
        count: Int, cache: SolvingOrbFrameCache
    ) async throws -> (UIWindow, [SolvingOrbPlayerView]) {
        let controller = UIViewController()
        let window = try await makeTestWindow(
            frame: CGRect(x: 0, y: 0, width: 120, height: 120), rootViewController: controller)
        let players = (0..<count).map { index in
            let player = SolvingOrbPlayerView(cache: cache)
            player.frame = CGRect(x: 10 + 20 * Double(index), y: 10, width: 12, height: 12)
            controller.view.addSubview(player)
            return player
        }
        return (window, players)
    }

    /// A loop already drawn: asking again must not wait.
    private static func drawnLoop(
        _ cache: SolvingOrbFrameCache, _ key: SolvingOrbFrames.Key
    ) -> SolvingOrbFrames? {
        cache.loop(for: key) { Issue.record("the loop was already drawn") }
    }

    private static func animation(_ player: SolvingOrbPlayerView) -> CAKeyframeAnimation? {
        player.layer.animation(forKey: SolvingOrbPlayerView.animationKey) as? CAKeyframeAnimation
    }

    private static func contents(_ player: SolvingOrbPlayerView) -> AnyObject? {
        player.layer.contents.map { $0 as AnyObject }
    }

    private static func player(in view: UIView) -> SolvingOrbPlayerView? {
        if let player = view as? SolvingOrbPlayerView { return player }
        for subview in view.subviews {
            if let player = player(in: subview) { return player }
        }
        return nil
    }

    private struct Pixel {
        var gray: UInt8
        var alpha: UInt8
    }

    /// The first frame's pixels, gray unpremultiplied from the red channel.
    private static func pixels(_ frames: SolvingOrbFrames) throws -> [Pixel] {
        let sheet = frames.sheet
        let rect = try #require(frames.frames.first)
        let data = try #require(sheet.dataProvider?.data as Data?)
        let left = Int((rect.minX * Double(sheet.width)).rounded())
        let top = Int((rect.minY * Double(sheet.height)).rounded())
        let side = Int((rect.width * Double(sheet.width)).rounded())
        var pixels: [Pixel] = []
        for row in top..<(top + side) {
            for column in left..<(left + side) {
                // BGRA, premultiplied.
                let offset = row * sheet.bytesPerRow + column * 4
                let alpha = data[offset + 3]
                let red = data[offset + 2]
                let gray = alpha == 0 ? 0 : UInt8(min(255, (Int(red) * 255 + Int(alpha) / 2) / Int(alpha)))
                pixels.append(Pixel(gray: gray, alpha: alpha))
            }
        }
        return pixels
    }
}
