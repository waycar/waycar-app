import QuartzCore
import UIKit

/// The solving orb's loop drawn once into one sprite sheet, which Core
/// Animation plays by stepping a layer's `contentsRect` in the render server.
/// A Working orb then costs the app nothing per display frame, where a
/// `TimelineView` redrawing its 138-dot `Canvas` cost about 6 ms of
/// main-thread time per orb each second (iPhone simulator, app code at -O).
///
/// One sheet per size, scale and appearance: 199 frames, about 1.2 MB for
/// the 12 pt card orb at 3x and 0.9 MB for the 10 pt status-row orb
/// (0.6 and 0.4 MB at 2x). Its cost grows with the square of the size, so
/// it suits badge-sized orbs.
struct SolvingOrbFrames: @unchecked Sendable {  // `@unchecked`: a `CGImage` is immutable.
    /// What one sheet is drawn for.
    struct Key: Hashable, Sendable {
        /// The orb's side in points.
        var size: Double
        /// Pixels per point: the screen's scale.
        var scale: Double
        /// Dark appearance mirrors the ink (1 − ink), as the `Canvas` did.
        var dark: Bool
    }

    /// The loop's frame rate, half the memory of 60. At badge size the spin
    /// moves a dot under half a pixel per frame at 3x; only a band's snap
    /// moves faster, and that reads as a flick at any rate.
    static let framesPerSecond = 30.0
    /// Clear pixels around each frame, so a layer at a fractional position
    /// never samples its neighbour's edge.
    static let gutter = 1
    /// The scaled time of the still frame (Reduce Motion, and every orb
    /// until its loop is drawn), the same frame as before.
    static let stillTime = 0.6
    /// How much wider, in pixels, SwiftUI's `Canvas` (which drew the orb
    /// before) antialiases these sub-pixel dots than Core Graphics does.
    /// Drawn at their own radius, the frames carried 12–16 % less ink than
    /// the `Canvas` at 2x and 3x (iOS 27 simulator); this restores the
    /// orb's weight.
    static let canvasEdgeWidening = 0.06

    /// The media time every loop counts from: orbs mounted at different
    /// moments show the same frame, as the shared wall clock did before.
    static let epoch: CFTimeInterval = CACurrentMediaTime()

    /// Every frame, laid out in rows.
    let sheet: CGImage
    /// Each frame's rect in `sheet` in unit coordinates, for `contentsRect`.
    let frames: [CGRect]
    /// The wall-clock seconds the frames span: one solve cycle.
    let duration: CFTimeInterval

    /// One solve cycle at `framesPerSecond`, so the last frame runs into
    /// the first.
    static func loop(_ key: Key) -> SolvingOrbFrames? {
        let speed = SolvingOrbRenderer(size: key.size).preset.speed
        let duration = SolvingOrbRenderer.cycle / speed
        let count = max(1, Int((duration * framesPerSecond).rounded()))
        let times = (0..<count).map { SolvingOrbRenderer.cycle * Double($0) / Double(count) }
        return draw(key, at: times, duration: duration)
    }

    static func still(_ key: Key) -> SolvingOrbFrames? {
        draw(key, at: [stillTime], duration: 0)
    }

    /// Draws the orb at each scaled time into one sheet, as `SolvingOrbView`'s
    /// `Canvas` drew it: dots far to near, sRGB gray ink, at least 0.3 pt
    /// (plus `canvasEdgeWidening`).
    static func draw(_ key: Key, at times: [Double], duration: CFTimeInterval) -> SolvingOrbFrames? {
        guard !times.isEmpty, key.size > 0, key.scale > 0,
            let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        let renderer = SolvingOrbRenderer(size: key.size)
        let side = Int((key.size * key.scale).rounded(.up))
        let pixelsPerPoint = Double(side) / key.size
        let pitch = side + 2 * gutter
        let columns = Int(Double(times.count).squareRoot().rounded(.up))
        let rows = (times.count + columns - 1) / columns
        let width = columns * pitch
        let height = rows * pitch
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }

        var frames: [CGRect] = []
        frames.reserveCapacity(times.count)
        for (index, time) in times.enumerated() {
            let left = (index % columns) * pitch + gutter
            let top = (index / columns) * pitch + gutter
            context.saveGState()
            // The bitmap's y axis points up; the renderer's, like UIKit's, down.
            context.translateBy(x: CGFloat(left), y: CGFloat(height - top))
            context.scaleBy(x: pixelsPerPoint, y: -pixelsPerPoint)
            context.clip(to: CGRect(x: 0, y: 0, width: key.size, height: key.size))
            for dot in renderer.dots(at: time) {
                let ink = min(1, max(0, dot.white))
                let value = key.dark ? 1 - ink : ink
                let radius = max(0.3, dot.radius) + canvasEdgeWidening / pixelsPerPoint
                context.setFillColor(CGColor(srgbRed: value, green: value, blue: value, alpha: 1))
                context.fillEllipse(in: CGRect(
                    x: dot.x - radius, y: dot.y - radius, width: radius * 2, height: radius * 2))
            }
            context.restoreGState()
            frames.append(CGRect(
                x: Double(left) / Double(width), y: Double(top) / Double(height),
                width: Double(side) / Double(width), height: Double(side) / Double(height)))
        }
        guard let sheet = context.makeImage() else { return nil }
        return SolvingOrbFrames(sheet: sheet, frames: frames, duration: duration)
    }

    /// Steps `contentsRect` through the frames forever from `beginTime`, in
    /// the layer's time. Discrete, so no frame blends into the next.
    func animation(beginTime: CFTimeInterval) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: "contentsRect")
        animation.values = frames.map { NSValue(cgRect: $0) }
        // Discrete key times have one more entry than the values.
        animation.keyTimes = (0...frames.count).map { NSNumber(value: Double($0) / Double(frames.count)) }
        animation.calculationMode = .discrete
        animation.duration = duration
        animation.beginTime = beginTime
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        // The frames change 30 times a second; a 120 Hz screen need not
        // composite the orb any faster.
        let rate = Float(Self.framesPerSecond)
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
        return animation
    }
}

/// Draws each loop once per key, off the main thread, and keeps it for the
/// app's life: the keys in use are two sizes on one screen scale, in one or
/// both appearances. Still frames are one small frame each, drawn on first
/// use on the main actor, so an orb shows its still frame from its first
/// layout.
@MainActor
final class SolvingOrbFrameCache {
    static let shared = SolvingOrbFrameCache()

    typealias Build = @Sendable (SolvingOrbFrames.Key) -> SolvingOrbFrames?

    private enum Loop {
        /// Being drawn; each waiter runs once it is ready.
        case building(waiters: [@MainActor () -> Void])
        /// Drawn; nil when drawing failed, which leaves the still frame.
        case ready(SolvingOrbFrames?)
    }

    private let buildLoop: Build
    private var loops: [SolvingOrbFrames.Key: Loop] = [:]
    private var stills: [SolvingOrbFrames.Key: SolvingOrbFrames] = [:]

    init(buildLoop: @escaping Build = { SolvingOrbFrames.loop($0) }) {
        self.buildLoop = buildLoop
    }

    func still(for key: SolvingOrbFrames.Key) -> SolvingOrbFrames? {
        if let still = stills[key] { return still }
        let still = SolvingOrbFrames.still(key)
        stills[key] = still
        return still
    }

    /// The loop once it is drawn. Until then nil: the first request starts
    /// drawing it off the main thread, and `whenReady` runs when it is done.
    func loop(
        for key: SolvingOrbFrames.Key, whenReady: @escaping @MainActor () -> Void
    ) -> SolvingOrbFrames? {
        switch loops[key] {
        case .ready(let frames):
            return frames
        case .building(let waiters):
            loops[key] = .building(waiters: waiters + [whenReady])
            return nil
        case nil:
            loops[key] = .building(waiters: [whenReady])
            let build = buildLoop
            Task.detached(priority: .userInitiated) {
                let frames = build(key)
                await self.finish(key, frames)
            }
            return nil
        }
    }

    private func finish(_ key: SolvingOrbFrames.Key, _ frames: SolvingOrbFrames?) {
        guard case .building(let waiters) = loops[key] else { return }
        loops[key] = .ready(frames)
        for waiter in waiters { waiter() }
    }
}

/// One orb: its loop's sheet as the layer's contents and a keyframe
/// animation of `contentsRect`, which the render server steps by itself.
/// It plays only while asked to, on screen, in a foreground scene; otherwise,
/// and until the loop is drawn, it shows the still frame with no animation.
final class SolvingOrbPlayerView: UIView {
    struct Configuration: Equatable {
        var key: SolvingOrbFrames.Key
        /// False under Reduce Motion and while the Console list is covered.
        var animates: Bool
    }

    static let animationKey = "solvingOrb"

    private let cache: SolvingOrbFrameCache
    private var configuration: Configuration?
    private var shownSheet: CGImage?

    init(cache: SolvingOrbFrameCache) {
        self.cache = cache
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.contentsGravity = .resize
        for name in [
            UIScene.didEnterBackgroundNotification, UIScene.willEnterForegroundNotification,
            UIScene.didActivateNotification,
        ] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(sceneActivationChanged(_:)), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func configure(_ configuration: Configuration) {
        guard configuration != self.configuration else { return }
        self.configuration = configuration
        refresh()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    @objc private func sceneActivationChanged(_ notification: Notification) {
        guard let scene = notification.object as? UIScene, scene === window?.windowScene else { return }
        refresh()
    }

    /// A background scene draws nothing, so its orbs hold no animation.
    private var isInForegroundWindow: Bool {
        switch window?.windowScene?.activationState {
        case .foregroundActive, .foregroundInactive: true
        default: false
        }
    }

    private func refresh() {
        guard let configuration else { return }
        let loop = configuration.animates && isInForegroundWindow
            ? cache.loop(for: configuration.key) { [weak self] in self?.refresh() }
            : nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let loop {
            play(loop)
        } else {
            show(cache.still(for: configuration.key))
        }
        CATransaction.commit()
    }

    private func play(_ loop: SolvingOrbFrames) {
        guard shownSheet !== loop.sheet || layer.animation(forKey: Self.animationKey) == nil else { return }
        shownSheet = loop.sheet
        layer.contents = loop.sheet
        layer.contentsRect = loop.frames.first ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        layer.add(
            loop.animation(beginTime: layer.convertTime(SolvingOrbFrames.epoch, from: nil)),
            forKey: Self.animationKey)
    }

    private func show(_ still: SolvingOrbFrames?) {
        layer.removeAnimation(forKey: Self.animationKey)
        shownSheet = still?.sheet
        layer.contents = still?.sheet
        layer.contentsRect = still?.frames.first ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    }
}
