import AVFoundation
import UIKit
import WebKit
import YapperCore
import os

/// Keeps the display on for the life of a take, from Starting through Translating.
///
/// The idle timer belongs to the host app, and iOS ignores `isIdleTimerDisabled` from a keyboard
/// extension. A web Screen Wake Lock ends at that same switch, so neither kept the screen on.
/// Video playback is different: the system holds the display on for a playing `AVPlayer` whichever
/// process owns it. So a take plays a tiny silent film, muted and hidden behind the action button.
/// The other two requests stay as harmless extras. All of them end with the take.
@MainActor
final class ScreenWake {
  static let log = Logger(subsystem: "org.yapperly.keyboard", category: "wake")
  private var activity: (any NSObjectProtocol)?
  private var player: AVQueuePlayer?
  private var looper: AVPlayerLooper?
  private var layer: AVPlayerLayer?
  private var report: Task<Void, Never>?

  /// `UIApplication.shared` is unavailable to extensions at compile time.
  private static var application: UIApplication? {
    UIApplication.self.value(forKey: "sharedApplication") as? UIApplication
  }

  func set(_ on: Bool, behind view: UIView) {
    guard on != (activity != nil) else { return }
    if on { start(behind: view) } else { stop() }
  }

  private func start(behind view: UIView) {
    activity = ProcessInfo.processInfo.beginActivity(
      options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "Dictation in progress")
    let application = Self.application
    application?.isIdleTimerDisabled = true
    if let film = Self.film() {
      let player = AVQueuePlayer()
      player.isMuted = true
      player.allowsExternalPlayback = false
      player.preventsDisplaySleepDuringVideoPlayback = true
      looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: film))
      let layer = AVPlayerLayer(player: player)
      layer.frame = CGRect(x: 8, y: 8, width: 2, height: 2)
      view.layer.insertSublayer(layer, at: 0)
      player.play()
      self.player = player
      self.layer = layer
    }
    Self.log.notice("wake on: application \(application != nil), film \(self.player != nil)")
    // Device-only evidence that the film really plays. Nothing about the take is logged.
    report = Task { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      guard let self, !Task.isCancelled, let player = self.player else { return }
      let item = player.currentItem
      let problem = (item?.error ?? self.looper?.error).map { String(describing: $0) } ?? "none"
      Self.log.notice(
        """
        wake film: control \(player.timeControlStatus.rawValue), item \(item?.status.rawValue ?? -1), \
        loops \(self.looper?.loopCount ?? -1), time \(player.currentTime().seconds), \
        idle timer off \(Self.application?.isIdleTimerDisabled ?? false), error \(problem, privacy: .public)
        """)
    }
  }

  private func stop() {
    report?.cancel()
    report = nil
    player?.pause()
    looper?.disableLooping()
    looper = nil
    player?.removeAllItems()
    player = nil
    layer?.removeFromSuperlayer()
    layer = nil
    if let activity { ProcessInfo.processInfo.endActivity(activity) }
    activity = nil
    Self.application?.isIdleTimerDisabled = false
    Self.log.notice("wake off")
  }

  /// The film has to be a file for `AVPlayer`. It holds no user data.
  private static func film() -> URL? {
    guard let data = Data(base64Encoded: filmData) else { return nil }
    let url = FileManager.default.temporaryDirectory.appending(path: "wake.mp4")
    if (try? Data(contentsOf: url)) != data {
      do { try data.write(to: url, options: .atomic) } catch { return nil }
    }
    return url
  }

  /// Thirty seconds of black, 64 by 64 pixels at five frames a second, with no audio track.
  /// Made with FFmpeg: `ffmpeg -f lavfi -i color=c=black:s=64x64:r=5 -t 30 -c:v libx264
  /// -profile:v baseline -pix_fmt yuv420p -g 150 -bf 0 -an -map_metadata -1 -fflags +bitexact
  /// -flags:v +bitexact -bsf:v filter_units=remove_types=6 -movflags +faststart wake.mp4`
  private static let filmData =
    """
    AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAVXbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAdTAAAQAAAQAA\
    AAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAA\
    BKZ0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAdTAAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAA\
    AAAAAAAAAAAAAABAAAAAAEAAAABAAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAHUwAAAAAAABAAAAAAQebWRpYQAAACBtZGhk\
    AAAAAAAAAAAAAAAAAAAoAAAEsABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAADyW1p\
    bmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAA4lzdGJsAAAAuXN0c2QA\
    AAAAAAAAAQAAAKlhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAEAAQABIAAAASAAAAAAAAAABDExhdmMgbGlieDI2NAAAAAAA\
    AAAAAAAAAAAAAAAAAAAAGP//AAAAL2F2Y0MBQsAK/+EAF2dCwArZBCbARAAAAwAEAAADACg8SJkgAQAFaMuDyyAAAAAQcGFzcAAA\
    AAEAAAABAAAAFGJ0cnQAAAAAAAABlAAAAAAAAAAYc3R0cwAAAAAAAAABAAAAlgAACAAAAAAUc3RzcwAAAAAAAAABAAAAAQAAABxz\
    dHNjAAAAAAAAAAEAAAABAAAAlgAAAAEAAAJsc3RzegAAAAAAAAAAAAAAlgAAABsAAAAKAAAACwAAAAoAAAAKAAAACgAAAAoAAAAK\
    AAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAA\
    CgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAA\
    AAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoA\
    AAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAK\
    AAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAA\
    CgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAA\
    AAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoA\
    AAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAABRzdGNvAAAAAAAAAAEAAAWHAAAAPXVkdGEAAAA1\
    bWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAbWRpcmFwcGwAAAAAAAAAAAAAAAAIaWxzdAAAAAhmcmVlAAAF9m1kYXQAAAAXZYiEBHyY\
    oAA2IycnJ1111111111114AAAAAGQZo4CPhGAAAAB0GaVAI+EYAAAAAGQZpgEfCMAAAABkGagBHwjAAAAAZBmqAR8IwAAAAGQZrA\
    EfCMAAAABkGa4BHwjAAAAAZBmwAR8IwAAAAGQZsgEfCMAAAABkGbQBHwjAAAAAZBm2AR8IwAAAAGQZuAEfCMAAAABkGboBHwjAAA\
    AAZBm8AR8IwAAAAGQZvgEfCMAAAABkGaABHwjAAAAAZBmiAR8IwAAAAGQZpAEfCMAAAABkGaYBHwjAAAAAZBmoAR8IwAAAAGQZqg\
    EfCMAAAABkGawBHwjAAAAAZBmuAR8IwAAAAGQZsAEfCMAAAABkGbIBHwjAAAAAZBm0AR8IwAAAAGQZtgEfCMAAAABkGbgBHwjAAA\
    AAZBm6AR8IwAAAAGQZvAEfCMAAAABkGb4BHwjAAAAAZBmgAR8IwAAAAGQZogEfCMAAAABkGaQBHwjAAAAAZBmmAR8IwAAAAGQZqA\
    EfCMAAAABkGaoBHwjAAAAAZBmsAR8IwAAAAGQZrgEfCMAAAABkGbABHwjAAAAAZBmyAR8IwAAAAGQZtAEfCMAAAABkGbYBHwjAAA\
    AAZBm4AR8IwAAAAGQZugEfCMAAAABkGbwBHwjAAAAAZBm+AR8IwAAAAGQZoAEfCMAAAABkGaIBHwjAAAAAZBmkAR8IwAAAAGQZpg\
    EfCMAAAABkGagBHwjAAAAAZBmqAR8IwAAAAGQZrAEfCMAAAABkGa4BHwjAAAAAZBmwAR8IwAAAAGQZsgEfCMAAAABkGbQBHwjAAA\
    AAZBm2AR8IwAAAAGQZuAEfCMAAAABkGboBHwjAAAAAZBm8AR8IwAAAAGQZvgEfCMAAAABkGaABHwjAAAAAZBmiAR8IwAAAAGQZpA\
    EfCMAAAABkGaYBHwjAAAAAZBmoAR8IwAAAAGQZqgEfCMAAAABkGawBHwjAAAAAZBmuAR8IwAAAAGQZsAEfCMAAAABkGbIBHwjAAA\
    AAZBm0AR8IwAAAAGQZtgEfCMAAAABkGbgBHwjAAAAAZBm6AR8IwAAAAGQZvAEfCMAAAABkGb4BHwjAAAAAZBmgAR8IwAAAAGQZog\
    EfCMAAAABkGaQBHwjAAAAAZBmmAR8IwAAAAGQZqAEfCMAAAABkGaoBHwjAAAAAZBmsAR8IwAAAAGQZrgEfCMAAAABkGbABHwjAAA\
    AAZBmyAR8IwAAAAGQZtAEfCMAAAABkGbYBHwjAAAAAZBm4AR8IwAAAAGQZugEfCMAAAABkGbwBHwjAAAAAZBm+AR8IwAAAAGQZoA\
    EfCMAAAABkGaIBHwjAAAAAZBmkAR8IwAAAAGQZpgEfCMAAAABkGagBHwjAAAAAZBmqAR8IwAAAAGQZrAEfCMAAAABkGa4BHwjAAA\
    AAZBmwAR8IwAAAAGQZsgEfCMAAAABkGbQBHwjAAAAAZBm2AR8IwAAAAGQZuAEfCMAAAABkGboBHwjAAAAAZBm8AR8IwAAAAGQZvg\
    EfCMAAAABkGaABHwjAAAAAZBmiAR8IwAAAAGQZpAEfCMAAAABkGaYBHwjAAAAAZBmoAR8IwAAAAGQZqgEfCMAAAABkGawBHwjAAA\
    AAZBmuAR8IwAAAAGQZsAEfCMAAAABkGbIBHwjAAAAAZBm0AR8IwAAAAGQZtgEfCMAAAABkGbgBHwjAAAAAZBm6AR8IwAAAAGQZvA\
    EfCMAAAABkGb4BHwjAAAAAZBmgAR8IwAAAAGQZogEfCMAAAABkGaQBHwjAAAAAZBmmAR8IwAAAAGQZqAEfCMAAAABkGaoBHwjAAA\
    AAZBmsAR8IwAAAAGQZrgEfCMAAAABkGbABHwjAAAAAZBmyAR8IwAAAAGQZtAEfCMAAAABkGbYBHwjAAAAAZBm4AR8IwAAAAGQZug\
    EfCMAAAABkGbwBHwjAAAAAZBm+AR8IwAAAAGQZoAEfCMAAAABkGaIBHwjAAAAAZBmkAR8IwAAAAGQZpgEfCMAAAABkGagBDwjAAA\
    AAZBmqA/wjA=
    """
}

/// One explicit tap owns one local page. Only audio frames cross the page boundary.
@available(iOS 26.0, *)
@MainActor
final class VoiceCapture: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
  private static let origin = URL(string: "https://keyboard.yapperly.invalid/")!
  private weak var page: WKWebView?
  private var frame: ((Data) -> Void)?
  private var failure: ((KeyboardNotice) -> Void)?
  private var watchdog: Task<Void, Never>?
  private var lastFrame: ContinuousClock.Instant?

  func start(
    in parent: UIView, voiceIsolation: Bool, onFrame: @escaping (Data) -> Void,
    onFailure: @escaping (KeyboardNotice) -> Void
  ) {
    stop()
    let config = WKWebViewConfiguration()
    config.allowsInlineMediaPlayback = true
    config.allowsPictureInPictureMediaPlayback = false
    config.allowsAirPlayForMediaPlayback = false
    config.suppressesIncrementalRendering = true
    config.websiteDataStore = .nonPersistent()
    config.mediaTypesRequiringUserActionForPlayback = []
    config.userContentController.add(self, name: "pcm")
    // The page reads this before it opens the microphone. A fixed literal, never page input.
    config.userContentController.addUserScript(
      WKUserScript(
        source: "window.voiceIsolation = \(voiceIsolation ? "true" : "false");",
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
    web.isUserInteractionEnabled = false
    web.accessibilityElementsHidden = true
    web.isOpaque = false
    web.uiDelegate = self
    web.navigationDelegate = self
    parent.insertSubview(web, at: 0)
    page = web
    frame = onFrame
    failure = onFailure
    web.loadHTMLString(Self.document, baseURL: Self.origin)
    let start = ContinuousClock.now
    watchdog = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let self else { return }
        if let lastFrame {
          if lastFrame.duration(to: .now) > .seconds(3) {
            fail(.interrupted)
            return
          }
        } else if start.duration(to: .now) > .seconds(25) {
          fail(.timeout)
          return
        }
      }
    }
  }

  func stop() {
    watchdog?.cancel()
    watchdog = nil
    lastFrame = nil
    frame = nil
    failure = nil
    guard let web = page else { return }
    page = nil
    web.configuration.userContentController.removeScriptMessageHandler(forName: "pcm")
    web.stopLoading()
    web.setMicrophoneCaptureState(.none, completionHandler: nil)
    web.evaluateJavaScript("window.finish?.()", completionHandler: nil)
    web.removeFromSuperview()
  }

  private func fail(_ description: KeyboardNotice) {
    let report = failure
    stop()
    report?(description)
  }

  private func local(_ origin: WKSecurityOrigin) -> Bool {
    origin.protocol == "https" && origin.host == Self.origin.host && (origin.port == 0 || origin.port == 443)
  }

  func webView(
    _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
    decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
  ) {
    guard webView === page, frame.isMainFrame, local(origin), type == .microphone else {
      decisionHandler(.deny)
      return
    }
    let allowed = KeyboardMicrophone.canRequest(
      extensionGranted: AVAudioApplication.shared.recordPermission == .granted,
      appGranted: Bridge.microphoneAllowed)
    decisionHandler(allowed ? .grant : .deny)
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard webView === page, action.targetFrame?.isMainFrame == true,
      action.navigationType == .other, action.request.url == Self.origin || action.request.url?.absoluteString == "about:blank"
    else { return .cancel }
    return .allow
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    if webView === page { fail(.interrupted) }
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let page, message.webView === page, message.frameInfo.isMainFrame,
      local(message.frameInfo.securityOrigin), let payload = message.body as? String else { return }
    guard payload.utf8.count <= 8192, let bytes = Data(base64Encoded: payload),
      !bytes.isEmpty, bytes.count.isMultiple(of: 2)
    else {
      if payload.hasPrefix("!wake:"), payload.utf8.count <= 64 {
        ScreenWake.log.notice("web wake lock: \(String(payload.dropFirst(6)), privacy: .public)")
        return
      }
      switch payload {
      case "!permission": fail(.permission)
      case "!unsupported": fail(.unsupported)
      case "!ended": fail(.ended)
      case "!format": fail(.format)
      case "!busy": fail(.busy)
      default: fail(.audio)
      }
      return
    }
    lastFrame = .now
    frame?(bytes)
  }

  private static let document = #"""
    <!doctype html><meta http-equiv="Content-Security-Policy"
      content="default-src 'none'; script-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
    <script>
    let closed = false, mic, audio, processor, wake;
    const send = value => window.webkit.messageHandlers.pcm.postMessage(value);
    window.finish = () => {
      closed = true;
      if (processor) processor.disconnect();
      mic?.getTracks().forEach(track => track.stop());
      audio?.close();
      wake?.release?.().catch(() => {});
    };
    function interrupt(reason) {
      if (closed) return;
      window.finish();
      send(reason);
    }
    window.addEventListener("pagehide", window.finish);
    // Best effort beside the native film in ScreenWake. The outcome is logged, never shown.
    navigator.wakeLock?.request("screen").then(lock => {
      wake = lock;
      if (closed) lock.release(); else send("!wake:held");
    }, error => { if (!closed) send("!wake:" + error.name); });
    (async () => {
      if (!navigator.mediaDevices?.getUserMedia) return interrupt("!unsupported");
      // WebKit implements only echoCancellation: on captures through Apple's voice-processing
      // unit (noise suppression and gain included), off through the unprocessed microphone.
      // It discards the other two names today; they state the intent if it adopts them.
      const isolate = window.voiceIsolation === true;
      mic = await navigator.mediaDevices.getUserMedia({audio: {
        channelCount: 1, echoCancellation: isolate, noiseSuppression: isolate, voiceIsolation: isolate}});
      if (closed) return window.finish();
      const track = mic.getAudioTracks()[0];
      if (!track || track.readyState === "ended") return interrupt("!ended");
      track.onended = () => interrupt("!ended");
      audio = new AudioContext({sampleRate: 16000});
      if (audio.sampleRate !== 16000) return interrupt("!format");
      await audio.resume();
      if (closed) return;
      const source = audio.createMediaStreamSource(mic);
      processor = audio.createScriptProcessor(1024, 1, 1);
      let buf, int16, bytes;
      processor.onaudioprocess = event => {
        // WebKit can briefly mute a live track. The native watchdog bounds the wait.
        if (closed || track.muted || track.readyState === "ended") return;
        const samples = event.inputBuffer.getChannelData(0);
        const len = samples.length;
        if (!int16 || int16.length !== len) {
          buf = new ArrayBuffer(2 * len);
          int16 = new Int16Array(buf);
          bytes = new Uint8Array(buf);
        }
        for (let i = 0; i < len; i++) {
          let s = samples[i] * 32768;
          if (s > 32767) s = 32767;
          else if (s < -32768) s = -32768;
          int16[i] = s;
        }
        let raw = "";
        for (let i = 0; i < bytes.length; i++) raw += String.fromCharCode(bytes[i]);
        send(btoa(raw));
      };
      source.connect(processor);
      // The output buffer stays silent. Connecting it keeps the input graph running.
      processor.connect(audio.destination);
    })().catch(error => {
      switch (error.name) {
        case "NotAllowedError": interrupt("!permission"); break;
        case "NotReadableError": interrupt("!busy"); break;
        case "NotSupportedError": interrupt("!format"); break;
        default: interrupt("!interrupted");
      }
    });
    </script>
    """#
}
