import Foundation
import Testing
import YapperCore

@Suite struct MacPanelLayoutTests {
  @Test func capsuleOffersTranslationWithoutHover() {
    for panel in [MacPanelStyle.bottomPanel, .notch, .topCenter] {
      #expect(panel.showsRecordingControls(hovered: false, confirmingCancel: false, offersTranslation: false))
      #expect(!panel.showsRecordingControls(hovered: false, confirmingCancel: true, offersTranslation: true))
    }
    let style = MacPanelStyle.bottomCapsule
    #expect(!style.showsRecordingControls(hovered: false, confirmingCancel: true, offersTranslation: true))
    #expect(!style.showsRecordingControls(hovered: true, confirmingCancel: true, offersTranslation: true))
    #expect(style.showsRecordingControls(hovered: false, confirmingCancel: false, offersTranslation: true))
    #expect(!style.showsRecordingControls(hovered: false, confirmingCancel: false, offersTranslation: false))
    #expect(style.showsRecordingControls(hovered: true, confirmingCancel: false, offersTranslation: false))
  }

  @Test func capsuleLiftsSpeechWithoutChangingSilenceOrPeaks() {
    let capsule = MacPanelStyle.bottomCapsule
    #expect(MacPanelStyle.capsuleWaveformHeight == 28)
    #expect(capsule.waveformLevel(0) == 0)
    #expect(abs(capsule.waveformLevel(0.5) - 0.720577) < 0.00001)
    #expect(capsule.waveformLevel(1) == 1)
    for style in MacPanelStyle.allCases where style != capsule {
      #expect(style.waveformLevel(0.5) == 0.5)
    }
  }

  // MARK: Fixtures

  /// 14" MacBook Pro: 1512×982, menu bar + notch strip of 37pt, 656pt on each side of the notch.
  static let notchedMetrics = MacScreenMetrics(
    screenFrame: MacRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: MacRect(x: 0, y: 0, width: 1512, height: 945),
    safeTopInset: 37,
    notchWidth: MacScreenMetrics.notchWidth(
      screenWidth: 1512, auxLeftWidth: 656, auxRightWidth: 656, safeTopInset: 37)
  )

  /// 27" 1440p external display, 25pt menu bar, no notch.
  static let external1440 = MacScreenMetrics(
    screenFrame: MacRect(x: 0, y: 0, width: 2560, height: 1440),
    visibleFrame: MacRect(x: 0, y: 0, width: 2560, height: 1415)
  )

  /// 4K external display offset to the right of the main one, with a dock at the bottom.
  static let external4K = MacScreenMetrics(
    screenFrame: MacRect(x: 1512, y: -400, width: 3840, height: 2160),
    visibleFrame: MacRect(x: 1512, y: -300, width: 3840, height: 2035)
  )

  static func narrow(width: Double) -> MacScreenMetrics {
    MacScreenMetrics(
      screenFrame: MacRect(x: 0, y: 0, width: width, height: 800),
      visibleFrame: MacRect(x: 0, y: 0, width: width, height: 775))
  }

  // MARK: Style

  @Test func stylePersistenceAndDefaults() throws {
    #expect(MacPanelStyle.bottomPanel.rawValue == "Bottom panel")
    #expect(MacPanelStyle.bottomCapsule.rawValue == "Bottom capsule")
    #expect(MacPanelStyle.notch.rawValue == "Notch")
    #expect(MacPanelStyle.topCenter.rawValue == "Top center")
    #expect(MacPanelStyle.none.rawValue == "None")
    #expect(MacPanelStyle.allCases == [.bottomPanel, .bottomCapsule, .notch, .topCenter, .none])
    #expect(MacPanelStyle.storageKey == "macPanelStyle")
    #expect(MacPanelStyle.alwaysShowMiniKey == "macAlwaysShowMiniCapsule")
    #expect(MacPanelStyle.clickMenuBarToRecordKey == "macClickMenuBarToRecord")
    #expect(MacPanelStyle.defaultStyle == .bottomCapsule)

    #expect(MacPanelStyle(storedRawValue: nil) == .bottomCapsule)
    #expect(MacPanelStyle(storedRawValue: "") == .bottomCapsule)
    #expect(MacPanelStyle(storedRawValue: "garbage") == .bottomCapsule)
    #expect(MacPanelStyle(storedRawValue: "notch") == .bottomCapsule)  // raw values are case sensitive
    for style in MacPanelStyle.allCases {
      #expect(MacPanelStyle(storedRawValue: style.rawValue) == style)
    }

    for style in MacPanelStyle.allCases {
      let data = try JSONEncoder().encode(style)
      #expect(String(decoding: data, as: UTF8.self) == "\"\(style.rawValue)\"")
      #expect(try JSONDecoder().decode(MacPanelStyle.self, from: data) == style)
    }
  }

  @Test func stylePresentation() {
    #expect(!MacPanelStyle.bottomPanel.anchorsAtTop)
    #expect(MacPanelStyle.bottomCapsule.anchorsAtTop)
    #expect(MacPanelStyle.notch.anchorsAtTop)
    #expect(MacPanelStyle.topCenter.anchorsAtTop)
    #expect(MacPanelStyle.bottomCapsule.isCompact)
    #expect(!MacPanelStyle.bottomPanel.isCompact)
    #expect(!MacPanelStyle.notch.isCompact)
    #expect(!MacPanelStyle.topCenter.isCompact)
    #expect(!MacPanelStyle.none.anchorsAtTop)
    #expect(!MacPanelStyle.none.isCompact)
    #expect(MacPanelStyle.none.isHidden)
    #expect(!MacPanelStyle.bottomPanel.isHidden)
    #expect(!MacPanelGeometry.usesHardwareNotch(style: .none, metrics: Self.notchedMetrics))

    #expect(MacPanelStyle.bottomPanel.summary == "Centered recorder with a waveform or inline live text.")
    #expect(MacPanelStyle.bottomCapsule.summary == "Compact recorder below the menu bar. Hover for controls.")
    #expect(MacPanelStyle.notch.summary == "Expands from the MacBook notch, or top center on external displays.")
    #expect(MacPanelStyle.topCenter.summary == "Floating glass panel centered below the menu bar.")
    #expect(MacPanelStyle.none.summary == "Menu bar indicator only; no floating dictation panel.")
  }

  @Test func noneStyleGeometry() {
    let metrics = Self.notchedMetrics
    // .none uses generic (non-capsule, non-top) geometry
    #expect(MacPanelGeometry.panelWidth(for: .none, metrics: metrics) == 388)
    let frame = MacPanelGeometry.initialFrame(style: .none, metrics: metrics, height: 56)
    #expect(frame == MacRect(x: 562, y: 24, width: 388, height: 56))
  }

  // MARK: Rect and metrics

  @Test func rectEdges() {
    let rect = MacRect(x: 10, y: 20, width: 100, height: 60)
    #expect(rect.minX == 10)
    #expect(rect.midX == 60)
    #expect(rect.maxX == 110)
    #expect(rect.minY == 20)
    #expect(rect.midY == 50)
    #expect(rect.maxY == 80)
  }

  @Test func notchWidthFromAuxiliaryAreas() {
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 1512, auxLeftWidth: 656, auxRightWidth: 656, safeTopInset: 37) == 200)
    #expect(Self.notchedMetrics.notchWidth == 200)
    #expect(Self.notchedMetrics.safeTopInset == 37)
    #expect(Self.notchedMetrics.hasHardwareNotch)

    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 2560, auxLeftWidth: 0, auxRightWidth: 0, safeTopInset: 0) == 0)
    // Inset present but no auxiliary areas.
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 1512, auxLeftWidth: 0, auxRightWidth: 656, safeTopInset: 37) == 0)
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 1512, auxLeftWidth: 656, auxRightWidth: 0, safeTopInset: 37) == 0)
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 1512, auxLeftWidth: 656, auxRightWidth: 656, safeTopInset: 0) == 0)
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 1512, auxLeftWidth: 656, auxRightWidth: 656, safeTopInset: -5) == 0)
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 1512, auxLeftWidth: -1, auxRightWidth: 656, safeTopInset: 37) == 0)

    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 1000, auxLeftWidth: 600, auxRightWidth: 600, safeTopInset: 37) == 0)
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: .nan, auxLeftWidth: 656, auxRightWidth: 656, safeTopInset: 37) == 0)
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: .infinity, auxLeftWidth: 656, auxRightWidth: 656, safeTopInset: 37) == 0)
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 1512, auxLeftWidth: .nan, auxRightWidth: 656, safeTopInset: 37) == 0)
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 1512, auxLeftWidth: 656, auxRightWidth: .infinity, safeTopInset: 37) == 0)
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 1512, auxLeftWidth: 656, auxRightWidth: 656, safeTopInset: .nan) == 0)
    #expect(
      MacScreenMetrics.notchWidth(
        screenWidth: 1512, auxLeftWidth: 656, auxRightWidth: 656, safeTopInset: .infinity) == 0)
  }

  // MARK: Hardware notch detection

  @Test func hardwareNotchDetectionAndStyleSelection() {
    let frame = MacRect(x: 0, y: 0, width: 1000, height: 700)
    let defaults = MacScreenMetrics(screenFrame: frame, visibleFrame: frame)
    #expect(defaults.safeTopInset == 0)
    #expect(defaults.notchWidth == 0)
    #expect(!defaults.hasHardwareNotch)

    let negative = MacScreenMetrics(
      screenFrame: frame, visibleFrame: frame, safeTopInset: -10, notchWidth: -200)
    #expect(negative.safeTopInset == 0)
    #expect(negative.notchWidth == 0)

    let notFinite = MacScreenMetrics(
      screenFrame: frame, visibleFrame: frame, safeTopInset: .nan, notchWidth: .infinity)
    #expect(notFinite.safeTopInset == 0)
    #expect(notFinite.notchWidth == 0)
    #expect(!notFinite.hasHardwareNotch)

    let infiniteInset = MacScreenMetrics(
      screenFrame: frame, visibleFrame: frame, safeTopInset: .infinity, notchWidth: .nan)
    #expect(infiniteInset.safeTopInset == 0)
    #expect(infiniteInset.notchWidth == 0)

    do {
      let frame = MacRect(x: 0, y: 0, width: 1000, height: 700)
      #expect(!MacScreenMetrics(screenFrame: frame, visibleFrame: frame, safeTopInset: 37).hasHardwareNotch)
      #expect(!MacScreenMetrics(screenFrame: frame, visibleFrame: frame, notchWidth: 200).hasHardwareNotch)
      #expect(
        MacScreenMetrics(screenFrame: frame, visibleFrame: frame, safeTopInset: 37, notchWidth: 200)
          .hasHardwareNotch)
    }

    for style in MacPanelStyle.allCases {
      #expect(
        MacPanelGeometry.usesHardwareNotch(style: style, metrics: Self.notchedMetrics) == (style == .notch))
      #expect(!MacPanelGeometry.usesHardwareNotch(style: style, metrics: Self.external1440))
      #expect(!MacPanelGeometry.usesHardwareNotch(style: style, metrics: Self.external4K))
    }
  }

  // MARK: Widths

  @Test func panelWidthsByDisplay() {
    let metrics = Self.notchedMetrics
    #expect(MacPanelGeometry.panelWidth(for: .bottomPanel, metrics: metrics) == 429)
    #expect(MacPanelGeometry.panelWidth(for: .bottomCapsule, metrics: metrics) == 240)
    #expect(MacPanelGeometry.panelWidth(for: .topCenter, metrics: metrics) == 388)
    // notch 200 + 2 × 122 of wing space
    #expect(MacPanelGeometry.panelWidth(for: .notch, metrics: metrics) == 444)

    for metrics in [Self.external1440, Self.external4K] {
      #expect(MacPanelGeometry.panelWidth(for: .bottomPanel, metrics: metrics) == 429)
      #expect(MacPanelGeometry.panelWidth(for: .bottomCapsule, metrics: metrics) == 240)
      #expect(MacPanelGeometry.panelWidth(for: .topCenter, metrics: metrics) == 388)
      #expect(MacPanelGeometry.panelWidth(for: .notch, metrics: metrics) == 388)
    }
  }

  @Test func hardwareNotchWidthScalesFromMinimum() {
    let metrics = MacScreenMetrics(
      screenFrame: MacRect(x: 0, y: 0, width: 1000, height: 700),
      visibleFrame: MacRect(x: 0, y: 0, width: 1000, height: 663),
      safeTopInset: 30,
      notchWidth: 100)  // 100 + 244 = 344 < 412
    #expect(MacPanelGeometry.panelWidth(for: .notch, metrics: metrics) == 412)

    do {
      let metrics = MacScreenMetrics(
        screenFrame: MacRect(x: 0, y: 0, width: 1728, height: 1117),
        visibleFrame: MacRect(x: 0, y: 0, width: 1728, height: 1080),
        safeTopInset: 37,
        notchWidth: 260)
      #expect(MacPanelGeometry.panelWidth(for: .notch, metrics: metrics) == 504)
    }
  }

  @Test func narrowDisplaySizingAndNotchFallback() {
    let medium = Self.narrow(width: 300)
    #expect(MacPanelGeometry.panelWidth(for: .bottomPanel, metrics: medium) == 268)
    #expect(MacPanelGeometry.panelWidth(for: .topCenter, metrics: medium) == 268)
    #expect(MacPanelGeometry.panelWidth(for: .notch, metrics: medium) == 268)
    #expect(MacPanelGeometry.panelWidth(for: .bottomCapsule, metrics: medium) == 240)

    let tiny = Self.narrow(width: 200)
    #expect(MacPanelGeometry.panelWidth(for: .bottomPanel, metrics: tiny) == 260)
    #expect(MacPanelGeometry.panelWidth(for: .topCenter, metrics: tiny) == 260)
    #expect(MacPanelGeometry.panelWidth(for: .bottomCapsule, metrics: tiny) == 200)

    // 300pt screen, 200pt notch: a 252pt panel would leave 12pt wings (< 72).
    let narrowNotched = MacScreenMetrics(
      screenFrame: MacRect(x: 0, y: 0, width: 300, height: 800),
      visibleFrame: MacRect(x: 0, y: 0, width: 300, height: 763),
      safeTopInset: 37,
      notchWidth: 200)
    #expect(!MacPanelGeometry.usesHardwareNotch(style: .notch, metrics: narrowNotched))
    #expect(MacPanelGeometry.panelWidth(for: .notch, metrics: narrowNotched) == 268)
    let notch = MacPanelGeometry.initialFrame(style: .notch, metrics: narrowNotched, height: 120)
    let top = MacPanelGeometry.initialFrame(style: .topCenter, metrics: narrowNotched, height: 120)
    #expect(notch == top)
    #expect(notch.maxY == narrowNotched.visibleFrame.maxY - 10)

    let tinyNotched = MacScreenMetrics(
      screenFrame: MacRect(x: 0, y: 0, width: 200, height: 800),
      visibleFrame: MacRect(x: 0, y: 0, width: 200, height: 763),
      safeTopInset: 37,
      notchWidth: 100)
    #expect(!MacPanelGeometry.usesHardwareNotch(style: .notch, metrics: tinyNotched))
    #expect(MacPanelGeometry.panelWidth(for: .notch, metrics: tinyNotched) == 260)

    #expect(MacPanelGeometry.minimumNotchWingWidth == 72)
    #expect(MacPanelGeometry.defaultNotchHorizontalInset == 14)
    // 200 + 2 × (72 + 14) + 48 = 420
    func metrics(width: Double) -> MacScreenMetrics {
      MacScreenMetrics(
        screenFrame: MacRect(x: 0, y: 0, width: width, height: 800),
        visibleFrame: MacRect(x: 0, y: 0, width: width, height: 763),
        safeTopInset: 37,
        notchWidth: 200)
    }
    let exact = metrics(width: 420)
    #expect(MacPanelGeometry.usesHardwareNotch(style: .notch, metrics: exact))
    let panel = MacPanelGeometry.panelWidth(for: .notch, metrics: exact)
    #expect(MacPanelGeometry.wingWidth(totalWidth: panel, notchWidth: 200) >= 72)
    #expect(!MacPanelGeometry.usesHardwareNotch(style: .notch, metrics: metrics(width: 419)))
  }

  // MARK: Wings

  @Test func symmetricNonnegativeWingWidth() {
    #expect(MacPanelGeometry.wingWidth(totalWidth: 444, notchWidth: 200) == 108)
    #expect(MacPanelGeometry.wingWidth(totalWidth: 444, notchWidth: 200, horizontalInset: 0) == 122)
    #expect(MacPanelGeometry.wingWidth(totalWidth: 444, notchWidth: 200, horizontalInset: 20) == 102)
    let width = MacPanelGeometry.panelWidth(for: .notch, metrics: Self.notchedMetrics)
    let wing = MacPanelGeometry.wingWidth(totalWidth: width, notchWidth: Self.notchedMetrics.notchWidth)
    #expect(wing * 2 + Self.notchedMetrics.notchWidth + 28 == width)

    #expect(MacPanelGeometry.wingWidth(totalWidth: 200, notchWidth: 200) == 0)
    #expect(MacPanelGeometry.wingWidth(totalWidth: 100, notchWidth: 200) == 0)
    #expect(MacPanelGeometry.wingWidth(totalWidth: 210, notchWidth: 200) == 0)
  }

  // MARK: Initial frames

  @Test func initialFramesAcrossDisplays() {
    let metrics = Self.notchedMetrics
    #expect(
      MacPanelGeometry.initialFrame(style: .bottomPanel, metrics: metrics, height: 120)
        == MacRect(x: 541.5, y: 412.5, width: 429, height: 120))
    #expect(
      MacPanelGeometry.initialFrame(style: .bottomCapsule, metrics: metrics, height: 56)
        == MacRect(x: 636, y: 887, width: 240, height: 56))
    #expect(
      MacPanelGeometry.initialFrame(style: .topCenter, metrics: metrics, height: 120)
        == MacRect(x: 562, y: 815, width: 388, height: 120))
    // Notch style: flush with the physical top bezel of the screen, not the visible frame.
    let notch = MacPanelGeometry.initialFrame(style: .notch, metrics: metrics, height: 120)
    #expect(notch == MacRect(x: 534, y: 862, width: 444, height: 120))
    #expect(notch.maxY == metrics.screenFrame.maxY)
    #expect(notch.midX == metrics.screenFrame.midX)

    do {
      let metrics = Self.external1440
      #expect(
        MacPanelGeometry.initialFrame(style: .bottomPanel, metrics: metrics, height: 120)
          == MacRect(x: 1065.5, y: 647.5, width: 429, height: 120))
      #expect(
        MacPanelGeometry.initialFrame(style: .bottomCapsule, metrics: metrics, height: 56)
          == MacRect(x: 1160, y: 1357, width: 240, height: 56))
      #expect(
        MacPanelGeometry.initialFrame(style: .topCenter, metrics: metrics, height: 120)
          == MacRect(x: 1086, y: 1285, width: 388, height: 120))
    }

    for metrics in [Self.external1440, Self.external4K] {
      let notch = MacPanelGeometry.initialFrame(style: .notch, metrics: metrics, height: 120)
      let top = MacPanelGeometry.initialFrame(style: .topCenter, metrics: metrics, height: 120)
      #expect(notch == top)
      #expect(notch.maxY == metrics.visibleFrame.maxY - 10)
    }

    do {
      let metrics = Self.external4K
      // visibleFrame: x 1512…5352 (midX 3432), y -300…1735.
      #expect(
        MacPanelGeometry.initialFrame(style: .bottomPanel, metrics: metrics, height: 120)
          == MacRect(x: 3217.5, y: 657.5, width: 429, height: 120))
      #expect(
        MacPanelGeometry.initialFrame(style: .bottomCapsule, metrics: metrics, height: 56)
          == MacRect(x: 3312, y: 1677, width: 240, height: 56))
      #expect(
        MacPanelGeometry.initialFrame(style: .topCenter, metrics: metrics, height: 120)
          == MacRect(x: 3238, y: 1605, width: 388, height: 120))
      #expect(
        MacPanelGeometry.initialFrame(style: .notch, metrics: metrics, height: 120)
          == MacRect(x: 3238, y: 1605, width: 388, height: 120))
    }
  }

  @Test func initialFrameConstraints() {
    let metrics = Self.narrow(width: 300)
    let frame = MacPanelGeometry.initialFrame(style: .bottomPanel, metrics: metrics, height: 100)
    #expect(frame.width == 268)
    #expect(frame.x == 16)
    #expect(frame.minX >= metrics.visibleFrame.minX)
    #expect(frame.maxX <= metrics.visibleFrame.maxX)
    #expect(frame.midX == metrics.visibleFrame.midX)

    do {
      let metrics = Self.external1440
      for height in [0.0, -20, .nan, .infinity, -.infinity] {
        let bottom = MacPanelGeometry.initialFrame(style: .bottomPanel, metrics: metrics, height: height)
        #expect(bottom.height == 56)
        #expect(bottom.y == 679.5)
        let top = MacPanelGeometry.initialFrame(style: .topCenter, metrics: metrics, height: height)
        #expect(top.height == 56)
        #expect(top.y == 1415 - 56 - 10)
        let notch = MacPanelGeometry.initialFrame(
          style: .notch, metrics: Self.notchedMetrics, height: height)
        #expect(notch.height == 56)
        #expect(notch.y == 982 - 56)
      }
    }

    do {
      let metrics = Self.external1440
      // 1415 - 1390 - 10 = 15 stays; 1415 - 1405 - 10 = 0 clamps to the 12pt margin.
      let fits = MacPanelGeometry.initialFrame(style: .topCenter, metrics: metrics, height: 1390)
      #expect(fits.y == 15)
      let clamped = MacPanelGeometry.initialFrame(style: .topCenter, metrics: metrics, height: 1400)
      #expect(clamped.y == 12)
      let notchClamped = MacPanelGeometry.initialFrame(
        style: .notch, metrics: Self.notchedMetrics, height: 940)
      #expect(notchClamped.y == 42)  // 982 - 940, above the 12pt margin
    }

    do {
      let metrics = Self.external1440
      // Taller than the display: pinned to the bottom edge instead of floating off the top.
      let panel = MacPanelGeometry.initialFrame(style: .bottomPanel, metrics: metrics, height: 5000)
      #expect(panel.y == metrics.visibleFrame.minY)
      let capsule = MacPanelGeometry.initialFrame(style: .bottomCapsule, metrics: metrics, height: 5000)
      #expect(capsule.y == metrics.visibleFrame.minY)
      // Just too tall for the default margin: shifted down so the top stays on screen.
      let tall = MacPanelGeometry.initialFrame(style: .bottomPanel, metrics: metrics, height: 1400)
      #expect(tall.y == 7.5)
      #expect(tall.midY == metrics.visibleFrame.midY)
    }
  }

  // MARK: Resizing

  @Test func recorderResizing() {
    let metrics = Self.notchedMetrics
    for style in [MacPanelStyle.bottomPanel, .bottomCapsule] {
      let start = MacPanelGeometry.initialFrame(style: style, metrics: metrics, height: 56)
      let grown = MacPanelGeometry.resizedFrame(
        current: start, newHeight: 240, style: style, metrics: metrics)
      #expect(style.isCompact ? grown.maxY == start.maxY : grown.midY == start.midY)
      #expect(grown.height == 240)
      #expect(grown.x == start.x)
      #expect(grown.width == start.width)
      let shrunk = MacPanelGeometry.resizedFrame(
        current: grown, newHeight: 56, style: style, metrics: metrics)
      #expect(shrunk == start)
    }

    do {
      let metrics = Self.notchedMetrics  // visible maxY 945, so the top limit is 933
      let start = MacRect(x: 562, y: 24, width: 388, height: 120)
      let tall = MacPanelGeometry.resizedFrame(
        current: start, newHeight: 930, style: .bottomPanel, metrics: metrics)
      #expect(tall == MacRect(x: 562, y: 7.5, width: 388, height: 930))
      let exact = MacPanelGeometry.resizedFrame(
        current: start, newHeight: 909, style: .bottomPanel, metrics: metrics)
      #expect(exact.y == 18)
      let huge = MacPanelGeometry.resizedFrame(
        current: start, newHeight: 2000, style: .bottomCapsule, metrics: metrics)
      #expect(huge.y == metrics.visibleFrame.minY)
      #expect(huge.height == 2000)
    }
  }

  @Test func topAnchoredResizing() {
    let metrics = Self.notchedMetrics
    let start = MacPanelGeometry.initialFrame(style: .topCenter, metrics: metrics, height: 120)
    let grown = MacPanelGeometry.resizedFrame(
      current: start, newHeight: 300, style: .topCenter, metrics: metrics)
    #expect(grown == MacRect(x: 562, y: 635, width: 388, height: 300))
    #expect(grown.maxY == start.maxY)
    let back = MacPanelGeometry.resizedFrame(
      current: grown, newHeight: 120, style: .topCenter, metrics: metrics)
    #expect(back == start)

    do {
      let metrics = Self.external1440
      let start = MacPanelGeometry.initialFrame(style: .notch, metrics: metrics, height: 80)
      let grown = MacPanelGeometry.resizedFrame(
        current: start, newHeight: 260, style: .notch, metrics: metrics)
      #expect(grown.maxY == start.maxY)
      #expect(grown.y == start.maxY - 260)
    }

    do {
      let metrics = Self.notchedMetrics
      let start = MacPanelGeometry.initialFrame(style: .notch, metrics: metrics, height: 80)
      #expect(start.maxY == 982)
      let grown = MacPanelGeometry.resizedFrame(
        current: start, newHeight: 260, style: .notch, metrics: metrics)
      #expect(grown == MacRect(x: 534, y: 722, width: 444, height: 260))
      #expect(grown.maxY == metrics.screenFrame.maxY)
      // Even if the incoming frame drifted, the hardware notch re-anchors to the bezel.
      let drifted = MacRect(x: 534, y: 800, width: 444, height: 80)
      let fixed = MacPanelGeometry.resizedFrame(
        current: drifted, newHeight: 100, style: .notch, metrics: metrics)
      #expect(fixed.maxY == 982)
      #expect(fixed.y == 882)
    }

    do {
      let metrics = Self.notchedMetrics
      let topCenter = MacPanelGeometry.resizedFrame(
        current: MacRect(x: 562, y: 815, width: 388, height: 120),
        newHeight: 5000, style: .topCenter, metrics: metrics)
      #expect(topCenter.y == 12)
      #expect(topCenter.height == 5000)
      let notch = MacPanelGeometry.resizedFrame(
        current: MacRect(x: 534, y: 862, width: 444, height: 120),
        newHeight: 5000, style: .notch, metrics: metrics)
      #expect(notch.y == 12)
      #expect(notch.height == 5000)
    }
  }

  @Test func resizePlacementAndInvalidHeights() {
    let metrics = Self.external4K
    for style in MacPanelStyle.allCases {
      let start = MacPanelGeometry.initialFrame(style: style, metrics: metrics, height: 80)
      let resized = MacPanelGeometry.resizedFrame(
        current: start, newHeight: 200, style: style, metrics: metrics)
      #expect(resized.x == start.x)
      #expect(resized.width == start.width)
      #expect(resized.height == 200)
    }

    let current = MacRect(x: 562, y: 24, width: 388, height: 120)
    for style in MacPanelStyle.allCases {
      for height in [0.0, -1, .nan, .infinity, -.infinity] {
        #expect(
          MacPanelGeometry.resizedFrame(
            current: current, newHeight: height, style: style, metrics: Self.notchedMetrics) == current)
        #expect(
          MacPanelGeometry.resizedFrame(
            current: current, newHeight: height, style: style, metrics: Self.external1440) == current)
      }
    }
  }

}

@Test func classicRecorderWidth() {
  let frame = MacRect(x: 0, y: 0, width: 3200, height: 1800)
  let metrics = MacScreenMetrics(screenFrame: frame, visibleFrame: frame)
  #expect(MacPanelGeometry.panelWidth(for: .bottomPanel, metrics: metrics) == 429)
}

@Test func speechShapeRespondsToPitchAtConstantLevel() {
  func tone(_ frequency: Double) -> Data {
    var pcm = Data()
    for index in 0..<512 {
      let phase = Double(index) * 2 * Double.pi * frequency / 16_000
      var sample = Int16(sin(phase) * 8000).littleEndian
      withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
    }
    return pcm
  }
  let low = RecorderEnvelope(pcm: tone(375))
  let high = RecorderEnvelope(pcm: tone(2000))
  for count in [14, 16, 28, 96] {
    let a = low.bars(level: 0.8, count: count)
    let b = high.bars(level: 0.8, count: count)
    #expect(a.count == count)
    #expect(a.firstIndex(of: a.max()!)! < b.firstIndex(of: b.max()!)!)
    #expect(zip(a, b).contains { $0 > $1 + 0.25 })
    #expect(zip(a, b).contains { $1 > $0 + 0.25 })
    #expect(a.allSatisfy { $0.isFinite && (0...0.8).contains($0) })
    #expect(low.bars(level: 0, count: count).allSatisfy { $0 == 0 })
    #expect(RecorderEnvelope(pcm: Data(count: 1024)).bars(level: 1, count: count).allSatisfy { $0 == 0 })
  }
}

@Test func spectrumRejectsConstantOffsetAndInvalidLevels() {
  for size in [0, 1, 3, 17, 256, 513, 1024] {
    let meter = RecorderEnvelope(pcm: Data(repeating: 7, count: size))
    for level in [Float(1), .infinity, .nan] {
      #expect(meter.bars(level: level, count: 14).allSatisfy { $0 == 0 })
    }
  }
}
