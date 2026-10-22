import AppKit
import QuartzCore
import SwiftUI

// The parts of a card that keep moving: the spinner, the pulsing dot and the
// bars. A SwiftUI animation is worked out by the app itself, frame by frame,
// so a spinner that never stops costs a full update of its card at the
// display's refresh rate for as long as a run is going. Core Animation hands
// the whole animation to the window server once and the app sleeps until
// something actually changes, so these pieces are drawn with layers.

/// A value that moves in a straight line from one moment to another and
/// stays put on either side of them: a progress bar heading for 97% by the
/// time a run usually takes, or a countdown draining to nothing.
struct Ramp: Equatable {
    var start: Date
    var from: Double
    var end: Date
    var to: Double

    static func fixed(_ value: Double) -> Ramp {
        Ramp(start: .distantPast, from: value, end: .distantPast, to: value)
    }

    func value(at date: Date) -> Double {
        guard end > start else {
            return to
        }
        let progress = date.timeIntervalSince(start) / end.timeIntervalSince(start)
        return from + (to - from) * min(1, max(0, progress))
    }
}

/// A bar across the width it is given: a fill that follows a ramp, or a
/// piece sweeping across when there is nothing to measure yet.
struct MotionBar: View {
    enum Motion: Equatable {
        case ramp(Ramp)
        case sweep
    }

    var motion: Motion
    /// The fill, from its leading end to its trailing end.
    var colors: [Color]
    /// A soft glow around the fill, in this colour.
    var glow: Color? = nil
    /// What the bar runs along.
    var track: Color? = nil
    var rounded = true

    var body: some View {
        BarLayers(motion: motion, colors: colors, glow: glow, track: track, rounded: rounded)
            // A click on a bar is a click on its card.
            .allowsHitTesting(false)
    }
}

/// The ring with a quarter of it going round, on a running card.
struct Spinner: View {
    let accent: Color

    var body: some View {
        SpinnerLayers(accent: accent)
            .frame(width: 11, height: 11)
            .allowsHitTesting(false)
    }
}

/// The dot that breathes in the pill of a running card.
struct PulseDot: View {
    let color: Color

    var body: some View {
        PulseLayers(color: color)
            .frame(width: 5, height: 5)
            .allowsHitTesting(false)
    }
}

// MARK: - The layers

private extension Color {
    /// This colour as the view would draw it, light or dark.
    func cgColor(in environment: EnvironmentValues) -> CGColor {
        resolve(in: environment).cgColor
    }
}

private func withoutActions(_ changes: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    changes()
    CATransaction.commit()
}

/// A layer-backed view in the same top-left coordinates as SwiftUI, that
/// lays its layers out whenever it changes size.
private class MotionView: NSView {
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            layoutLayers()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        matchScreen()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        matchScreen()
    }

    /// Layers of our own are drawn at 1x unless told otherwise.
    private func matchScreen() {
        guard let window, let layer else { return }
        func scale(_ layer: CALayer) {
            layer.contentsScale = window.backingScaleFactor
            layer.sublayers?.forEach(scale)
        }
        withoutActions {
            layer.sublayers?.forEach(scale)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func layoutLayers() {}
}

private struct BarLayers: NSViewRepresentable {
    let motion: MotionBar.Motion
    let colors: [Color]
    let glow: Color?
    let track: Color?
    let rounded: Bool

    func makeNSView(context: Context) -> BarView {
        BarView()
    }

    func updateNSView(_ view: BarView, context: Context) {
        let environment = context.environment
        view.update(
            motion: motion,
            colors: colors.map { $0.cgColor(in: environment) },
            glow: glow?.cgColor(in: environment),
            track: track?.cgColor(in: environment),
            rounded: rounded
        )
    }
}

private final class BarView: MotionView {
    /// How long the fill takes to catch up when it jumps: jobs finished, the
    /// run did, a countdown was paused.
    private static let bridge: TimeInterval = 0.6
    /// How much of the track a sweep covers.
    private static let sweepPiece: CGFloat = 0.35

    private let track = CALayer()
    /// The fill's glow: a solid copy of it under the gradient, casting a
    /// shadow in its own colour.
    private let glow = CALayer()
    private let fill = CAGradientLayer()

    private var motion: MotionBar.Motion?
    private var rounded = true
    private var wake: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        track.masksToBounds = true
        fill.masksToBounds = true
        fill.startPoint = CGPoint(x: 0, y: 0.5)
        fill.endPoint = CGPoint(x: 1, y: 0.5)
        glow.shadowOffset = .zero
        glow.shadowOpacity = 1
        glow.shadowRadius = 4
        for piece in [glow, fill] as [CALayer] {
            // Grows from the leading end.
            piece.anchorPoint = CGPoint(x: 0, y: 0.5)
            track.addSublayer(piece)
        }
        layer?.addSublayer(track)

        // Core Animation's clock stands still while the Mac sleeps and the
        // wall clock does not: after a nap the fill moves on to where it
        // should be by now.
        wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lay(bridging: true) }
        }
    }

    deinit {
        if let wake {
            NSWorkspace.shared.notificationCenter.removeObserver(wake)
        }
    }

    func update(motion: MotionBar.Motion, colors: [CGColor], glow: CGColor?, track: CGColor?, rounded: Bool) {
        withoutActions {
            fill.colors = colors.count == 1 ? colors + colors : colors
            self.glow.isHidden = glow == nil
            self.glow.backgroundColor = glow
            self.glow.shadowColor = glow
            self.track.backgroundColor = track
        }

        if rounded != self.rounded {
            self.rounded = rounded
            layoutLayers()
        }

        guard motion != self.motion else {
            return
        }
        // From one ramp to the next the fill glides; anything else starts
        // over where the new motion says.
        let bridging = self.motion != nil && self.motion != .sweep
        self.motion = motion
        lay(bridging: bridging)
    }

    override func layoutLayers() {
        withoutActions {
            track.frame = bounds
            let radius = rounded ? bounds.height / 2 : 0
            for piece in [track, glow, fill] {
                piece.cornerRadius = radius
            }
        }
        lay(bridging: false)
    }

    /// Puts the fill where the motion has it now and hands the rest of the
    /// way to Core Animation.
    private func lay(bridging: Bool) {
        guard let motion, bounds.width > 0 else {
            return
        }

        let full = bounds.width
        let height = bounds.height
        let pieces: [CALayer] = [glow, fill]
        // Where the fill is on screen right now, to glide on from.
        let shown = (fill.presentation() ?? fill).bounds.width
        pieces.forEach { $0.removeAllAnimations() }

        switch motion {
        case .sweep:
            let width = full * Self.sweepPiece
            withoutActions {
                for piece in pieces {
                    piece.bounds = CGRect(x: 0, y: 0, width: width, height: height)
                    piece.position = CGPoint(x: -width, y: height / 2)
                }
            }

            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = -width
            sweep.toValue = full
            sweep.duration = 1.6
            sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            sweep.repeatCount = .infinity
            pieces.forEach { $0.add(sweep, forKey: "sweep") }

        case .ramp(let ramp):
            let now = Date()
            let media = fill.convertTime(CACurrentMediaTime(), from: nil)
            func width(at date: Date) -> CGFloat {
                CGFloat(ramp.value(at: date)) * full
            }

            withoutActions {
                for piece in pieces {
                    piece.bounds = CGRect(x: 0, y: 0, width: width(at: now), height: height)
                    piece.position = CGPoint(x: 0, y: height / 2)
                }
            }

            var from = now
            if bridging, abs(shown - width(at: now)) > 0.5 {
                from = now.addingTimeInterval(Self.bridge)
                animateWidth(from: shown, to: width(at: from), begin: media, duration: Self.bridge, key: "bridge")
            }
            if ramp.end > from {
                animateWidth(from: width(at: from), to: width(at: ramp.end), begin: media + from.timeIntervalSince(now), duration: ramp.end.timeIntervalSince(from), key: "ramp")
            }
        }
    }

    /// Leaves the fill's own width where its ramp has it now, so drawing the
    /// layers (a snapshot) shows the bar as it is on screen.
    func settle() {
        guard case .ramp(let ramp) = motion else {
            return
        }
        let width = CGFloat(ramp.value(at: Date())) * bounds.width
        withoutActions {
            for piece in [glow, fill] {
                piece.bounds.size.width = width
            }
        }
    }

    private func animateWidth(from: CGFloat, to: CGFloat, begin: CFTimeInterval, duration: CFTimeInterval, key: String) {
        let animation = CABasicAnimation(keyPath: "bounds.size.width")
        animation.fromValue = from
        animation.toValue = to
        animation.beginTime = begin
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        // Holds the end until the next part takes over, or for good.
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        glow.add(animation, forKey: key)
        fill.add(animation, forKey: key)
    }
}

private struct SpinnerLayers: NSViewRepresentable {
    let accent: Color

    func makeNSView(context: Context) -> SpinnerView {
        SpinnerView()
    }

    func updateNSView(_ view: SpinnerView, context: Context) {
        view.update(accent: accent.cgColor(in: context.environment), ring: accent.opacity(0.16).cgColor(in: context.environment))
    }
}

private final class SpinnerView: MotionView {
    private let ring = CAShapeLayer()
    private let arc = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        for circle in [ring, arc] {
            circle.fillColor = nil
            circle.lineWidth = 1.5
            layer?.addSublayer(circle)
        }
        arc.lineCap = .butt

        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = 2 * Double.pi
        spin.duration = 0.9
        spin.timingFunction = CAMediaTimingFunction(name: .linear)
        spin.repeatCount = .infinity
        arc.add(spin, forKey: "spin")
    }

    func update(accent: CGColor, ring: CGColor) {
        withoutActions {
            arc.strokeColor = accent
            self.ring.strokeColor = ring
        }
    }

    override func layoutLayers() {
        withoutActions {
            ring.frame = bounds
            arc.frame = bounds
            ring.path = CGPath(ellipseIn: bounds, transform: nil)

            // A quarter of the ring, from twelve o'clock to three.
            let quarter = CGMutablePath()
            quarter.addRelativeArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: bounds.width / 2, startAngle: -.pi / 2, delta: .pi / 2)
            arc.path = quarter
        }
    }
}

private struct PulseLayers: NSViewRepresentable {
    let color: Color

    func makeNSView(context: Context) -> PulseView {
        PulseView()
    }

    func updateNSView(_ view: PulseView, context: Context) {
        view.update(color: color.cgColor(in: context.environment))
    }
}

private final class PulseView: MotionView {
    private let dot = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.addSublayer(dot)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0.35
        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = 1
        shrink.toValue = 0.75

        for animation in [fade, shrink] {
            animation.duration = 0.8
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animation.autoreverses = true
            animation.repeatCount = .infinity
            dot.add(animation, forKey: animation.keyPath)
        }
    }

    func update(color: CGColor) {
        withoutActions {
            dot.backgroundColor = color
        }
    }

    override func layoutLayers() {
        withoutActions {
            dot.frame = bounds
            dot.cornerRadius = bounds.width / 2
        }
    }
}

extension NSView {
    /// A snapshot draws the layers as they were last set, not where their
    /// animations have got to. Brings every bar in here up to now first.
    func settleMotion() {
        (self as? BarView)?.settle()
        subviews.forEach { $0.settleMotion() }
    }
}

// MARK: - Clocks

extension TimelineSchedule where Self == PeriodicTimelineSchedule {
    /// Every `interval` counted from `start`: the moments a count of whole
    /// seconds or minutes since then goes up. A hair after each one, so the
    /// count taken at the tick has already gone up.
    static func counting(from start: Date, every interval: TimeInterval) -> PeriodicTimelineSchedule {
        .periodic(from: start.addingTimeInterval(0.05), by: interval)
    }
}
