import AVFAudio
import UIKit
import WebKit
import YapperCore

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

  /// Keeps the screen from dimming or locking while a take is listening, since the host app's
  /// idle timer knows nothing about the keyboard. `UIApplication` is unavailable to extensions at
  /// compile time, so it is reached through its public `sharedApplication` accessor.
  private static func keepScreenAwake(_ on: Bool) {
    let application = UIApplication.self.value(forKey: "sharedApplication") as? UIApplication
    application?.isIdleTimerDisabled = on
  }

  func start(in parent: UIView, onFrame: @escaping (Data) -> Void, onFailure: @escaping (KeyboardNotice) -> Void) {
    stop()
    Self.keepScreenAwake(true)
    let config = WKWebViewConfiguration()
    config.allowsInlineMediaPlayback = true
    config.allowsPictureInPictureMediaPlayback = false
    config.allowsAirPlayForMediaPlayback = false
    config.suppressesIncrementalRendering = true
    config.websiteDataStore = .nonPersistent()
    config.mediaTypesRequiringUserActionForPlayback = []
    config.userContentController.add(self, name: "pcm")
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
    Self.keepScreenAwake(false)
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
    // Best effort: a screen wake lock keeps the display on if the native request is not honored.
    navigator.wakeLock?.request("screen").then(lock => { wake = lock; if (closed) lock.release(); }, () => {});
    (async () => {
      if (!navigator.mediaDevices?.getUserMedia) return interrupt("!unsupported");
      mic = await navigator.mediaDevices.getUserMedia({audio: {channelCount: 1, echoCancellation: false}});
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
