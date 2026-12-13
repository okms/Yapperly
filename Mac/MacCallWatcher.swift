#if os(macOS)
  import CoreAudio
  import Foundation
  import YapperCore

  /// Notices when a calling app holds the microphone. It reads bundle IDs from Core Audio on this
  /// Mac and nothing else, and it runs only while the offer is turned on in Settings.
  @MainActor
  final class MacCallWatcher {
    var onEvent: ((CallWatch.Event) -> Void)?
    private var watch = CallWatch(own: Bundle.main.bundleIdentifier ?? "org.yapperly.Yapperly")
    private var timer: Timer?

    func start() {
      guard timer == nil else { return }
      let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
        Task { @MainActor in self?.poll() }
      }
      timer.tolerance = 0.5
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }

    func stop() {
      timer?.invalidate()
      timer = nil
    }

    private func poll() {
      let events = watch.update(
        active: Self.recordingApps(), at: ProcessInfo.processInfo.systemUptime)
      for event in events { onEvent?(event) }
    }

    private static func address(_ selector: AudioObjectPropertySelector)
      -> AudioObjectPropertyAddress
    {
      AudioObjectPropertyAddress(
        mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    }

    /// Bundle IDs of the processes reading from an input device right now.
    static func recordingApps() -> Set<String> {
      let system = AudioObjectID(kAudioObjectSystemObject)
      var list = address(kAudioHardwarePropertyProcessObjectList)
      var size: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr, size > 0 else {
        return []
      }
      var processes = [AudioObjectID](
        repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
      guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &processes) == noErr else {
        return []
      }
      var result = Set<String>()
      for process in processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size) {
        var input = address(kAudioProcessPropertyIsRunningInput)
        var running: UInt32 = 0
        var runningSize = UInt32(MemoryLayout<UInt32>.size)
        guard
          AudioObjectGetPropertyData(process, &input, 0, nil, &runningSize, &running) == noErr,
          running != 0
        else { continue }
        var bundle = address(kAudioProcessPropertyBundleID)
        var name: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &name) {
          AudioObjectGetPropertyData(process, &bundle, 0, nil, &nameSize, $0)
        }
        if status == noErr, let name {
          let id = name.takeRetainedValue() as String
          if !id.isEmpty { result.insert(id) }
        }
      }
      return result
    }
  }
#endif
