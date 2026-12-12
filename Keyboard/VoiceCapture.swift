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
  private var failure: ((String) -> Void)?
  private var watchdog: Task<Void, Never>?
  private var lastFrame: ContinuousClock.Instant?

  func start(in parent: UIView, onFrame: @escaping (Data) -> Void, onFailure: @escaping (String) -> Void) {
    stop()
    let config = WKWebViewConfiguration()
    config.allowsInlineMediaPlayback = true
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
            fail("Microphone interrupted. Try again.")
            return
          }
        } else if start.duration(to: .now) > .seconds(25) {
          fail("Microphone unavailable. Check access or start recording in Yapperly.")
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

  private func fail(_ description: String) {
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
    if webView === page { fail("Recording interrupted. Try again.") }
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let page, message.webView === page, message.frameInfo.isMainFrame,
      local(message.frameInfo.securityOrigin), let payload = message.body as? String else { return }
    guard payload.utf8.count <= 8192, let bytes = Data(base64Encoded: payload),
      !bytes.isEmpty, bytes.count.isMultiple(of: 2)
    else {
      switch payload {
      case "!permission": fail("Open Yapperly and allow microphone access, then retry.")
      case "!unsupported": fail("iOS did not expose a microphone to the keyboard.")
      case "!ended": fail("iOS ended microphone capture. Tap to retry.")
      case "!format": fail("Unsupported audio format. Try the built-in microphone.")
      case "!busy": fail("Microphone unavailable. End other recordings and retry.")
      default: fail("Keyboard audio failed to start. Tap to retry.")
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
    let closed = false, mic, audio, processor;
    const send = value => window.webkit.messageHandlers.pcm.postMessage(value);
    window.finish = () => {
      closed = true;
      if (processor) processor.disconnect();
      mic?.getTracks().forEach(track => track.stop());
      audio?.close();
    };
    function interrupt(reason) {
      if (closed) return;
      window.finish();
      send(reason);
    }
    window.addEventListener("pagehide", window.finish);
    (async () => {
      if (!navigator.mediaDevices?.getUserMedia) return interrupt("!unsupported");
      mic = await navigator.mediaDevices.getUserMedia({audio: {channelCount: 1}});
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
      processor.onaudioprocess = event => {
        // WebKit can briefly mute a live track. The native watchdog bounds the wait.
        if (closed || track.muted || track.readyState === "ended") return;
        const samples = event.inputBuffer.getChannelData(0);
        const data = new DataView(new ArrayBuffer(2 * samples.length));
        samples.forEach((x, i) => data.setInt16(2 * i, Math.max(-32768, Math.min(32767, x * 32768)), true));
        send(btoa(String.fromCharCode(...new Uint8Array(data.buffer))));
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
