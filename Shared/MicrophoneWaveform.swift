import SwiftUI
import YapperCore

struct MicrophoneWaveform: View {
  static let empty = MicrophoneHistory()
  let history: MicrophoneHistory

  var body: some View {
    Canvas { graphics, size in
      graphics.withCGContext { context in
        WaveformRenderer.draw(history, in: context, size: size)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

#if canImport(UIKit)
  import UIKit

  /// Stationary speech bars for the iPhone and iPad recorder and the keyboard. Each bar keeps
  /// its place and follows one band of the speech spectrum, like the Mac recorder, instead of
  /// scrolling a level history. Only band levels are kept, never audio.
  @MainActor
  final class SpeechBarsView: UIView {
    var barColor: UIColor = .white {
      didSet { setNeedsDisplay() }
    }
    /// Points per bar. Smaller values give finer bars.
    var pitch: Double = 4 {
      didSet { resize() }
    }
    var scale: MicrophoneHistory.DisplayScale = .standard

    private var history = MicrophoneHistory()
    private var envelope = RecorderEnvelope(pcm: Data())
    private var targets: [Float] = []
    private var smoother = WaveformSmoother(count: 0)
    private var link: CADisplayLink?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isOpaque = false
      backgroundColor = .clear
      contentMode = .redraw
      isUserInteractionEnabled = false
      isAccessibilityElement = false
      accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Feed one captured frame of 16 kHz mono PCM16 and its RMS level.
    func push(pcm: Data, level: Float) {
      history.append(rms: level, scale: scale)
      envelope = RecorderEnvelope(pcm: pcm)
      retarget()
    }

    /// Return every bar to rest, for a new take or after one ends.
    func reset() {
      history.reset()
      envelope = RecorderEnvelope(pcm: Data())
      targets = Array(repeating: 0, count: barCount)
      smoother = WaveformSmoother(count: barCount)
      stopLink()
      setNeedsDisplay()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      resize()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { stopLink() } else { animate() }
    }

    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      WaveformRenderer.draw(
        bars: smoother.displayed, in: context, size: bounds.size, color: barColor.cgColor,
        fadesHistory: false)
    }

    private var barCount: Int {
      SpeechBarDensity.count(width: Double(bounds.width), pitch: pitch)
    }

    private func resize() {
      guard barCount != targets.count else { return }
      smoother = WaveformSmoother(count: barCount)
      retarget()
    }

    private func retarget() {
      targets = envelope.bars(level: history.bars.last ?? 0, count: barCount)
      animate()
    }

    /// A link runs only while the bars can be seen and may move.
    private var canAnimate: Bool {
      window != nil && !isHidden && superview?.isHidden != true
        && !UIAccessibility.isReduceMotionEnabled
    }

    private func animate() {
      if !canAnimate {
        // Jump straight to the target so a hidden or reduced-motion meter never runs a link.
        _ = smoother.step(toward: targets, attack: 1, release: 1)
        stopLink()
        setNeedsDisplay()
        return
      }
      guard link == nil, !smoother.isSettled(against: targets) else {
        setNeedsDisplay()
        return
      }
      let link = CADisplayLink(target: self, selector: #selector(tick))
      link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
      link.add(to: .main, forMode: .common)
      self.link = link
    }

    @objc private func tick() {
      guard canAnimate else {
        _ = smoother.step(toward: targets, attack: 1, release: 1)
        stopLink()
        setNeedsDisplay()
        return
      }
      _ = smoother.step(toward: targets)
      setNeedsDisplay()
      if smoother.isSettled(against: targets) { stopLink() }
    }

    private func stopLink() {
      link?.invalidate()
      link = nil
    }
  }
#endif
