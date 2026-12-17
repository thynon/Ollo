import Accelerate
import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import os

struct OlloActiveAudioApp: Equatable {
  let processObjectID: AudioObjectID
  let mainAppBundleID: String
  let mainAppURL: URL?
}

// MARK: - CoreAudio Process Query

enum OlloCoreAudioProcessQuery {
  static func processObjectIDs() -> [AudioObjectID] {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var dataSize: UInt32 = 0
    guard
      AudioObjectGetPropertyDataSize(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        0,
        nil,
        &dataSize
      ) == noErr,
      dataSize > 0
    else {
      return []
    }
    let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
    var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        0,
        nil,
        &dataSize,
        &ids
      ) == noErr
    else {
      return []
    }
    return ids
  }

  static func bundleIdentifier(for processObject: AudioObjectID) -> String? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioProcessPropertyBundleID,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var cfString: CFString = "" as CFString
    var size = UInt32(MemoryLayout<CFString>.size)
    let status = withUnsafeMutablePointer(to: &cfString) { ptr in
      AudioObjectGetPropertyData(processObject, &address, 0, nil, &size, ptr)
    }
    guard status == noErr else { return nil }
    let value = cfString as String
    return value.isEmpty ? nil : value
  }

  static func isRunningOutput(for processObject: AudioObjectID) -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioProcessPropertyIsRunningOutput,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var running: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(processObject, &address, 0, nil, &size, &running)
    return status == noErr && running != 0
  }

  static func isDefaultOutputBluetooth() -> Bool {
    var defaultAddress = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var deviceID = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &defaultAddress,
        0,
        nil,
        &size,
        &deviceID
      ) == noErr,
      deviceID != kAudioObjectUnknown
    else {
      return false
    }

    var transportAddress = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyTransportType,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var transportType: UInt32 = 0
    var transportSize = UInt32(MemoryLayout<UInt32>.size)
    guard
      AudioObjectGetPropertyData(
        deviceID,
        &transportAddress,
        0,
        nil,
        &transportSize,
        &transportType
      ) == noErr
    else {
      return false
    }
    return transportType == kAudioDeviceTransportTypeBluetooth
      || transportType == kAudioDeviceTransportTypeBluetoothLE
  }

  static func pid(for processObject: AudioObjectID) -> pid_t? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioProcessPropertyPID,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var pid: pid_t = 0
    var size = UInt32(MemoryLayout<pid_t>.size)
    let status = AudioObjectGetPropertyData(processObject, &address, 0, nil, &size, &pid)
    guard status == noErr, pid > 0 else { return nil }
    return pid
  }

  /// Given a binary or helper bundle path (e.g. `.../汽水音乐.app/Contents/Frameworks/汽水音乐 Helper.app/...`),
  /// walks up to the outermost `.app` bundle URL so Electron/Chromium helpers resolve to their parent app.
  static func enclosingMainAppURL(for path: String) -> URL? {
    let url = URL(fileURLWithPath: path)
    let components = url.pathComponents
    var outermostIndex: Int?
    for (index, component) in components.enumerated() where component.hasSuffix(".app") {
      outermostIndex = index
      break
    }
    guard let outermostIndex else { return nil }
    let appComponents = Array(components.prefix(outermostIndex + 1))
    return NSURL.fileURL(withPathComponents: appComponents)
  }

  static func executablePath(for pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    return String(cString: buffer)
  }

  /// Returns dedicated music applications currently outputting audio (strictly filtered to
  /// `OlloKnownMusicApps` so videos, calls, or system sounds never trigger music mode).
  static func activeAudioApps(in objects: [AudioObjectID] = processObjectIDs()) -> [OlloActiveAudioApp] {
    var results: [OlloActiveAudioApp] = []

    for objectID in objects {
      guard isRunningOutput(for: objectID) else { continue }
      let procPID = pid(for: objectID) ?? 0

      // Resolve outermost .app bundle for Electron helper processes (e.g. com.soda.music.helper -> com.soda.music).
      let rawPath =
        (procPID > 0 ? NSRunningApplication(processIdentifier: procPID)?.bundleURL?.path : nil)
        ?? (procPID > 0 ? executablePath(for: procPID) : nil)
      let mainAppURL = rawPath.flatMap { enclosingMainAppURL(for: $0) }
      let mainBundleFromURL = mainAppURL.flatMap { Bundle(url: $0)?.bundleIdentifier }

      let candidateBundleID = mainBundleFromURL ?? bundleIdentifier(for: objectID)
      guard let candidateBundleID,
        let matchedMusicBundleID = OlloKnownMusicApps.matchingKnownBundleID(for: candidateBundleID)
      else {
        continue
      }

      results.append(
        OlloActiveAudioApp(
          processObjectID: objectID,
          mainAppBundleID: matchedMusicBundleID,
          mainAppURL: mainAppURL
        )
      )
    }

    return results.sorted { $0.processObjectID < $1.processObjectID }
  }
}

// MARK: - 5-Band vDSP Biquad Processor

/// Real-time safe 5-band audio spectrum analyzer using Accelerate's `vDSP_biquad` and `vDSP_rmsqv`.
final class OlloBiquadSpectrumProcessor {
  static let bandCount = 5
  private static let blockSize = 512
  private static let attack: Float = 0.82
  private static let release: Float = 0.38
  private static let gains: [Float] = [3.2, 4.8, 6.8, 10.5, 16.0]

  private enum FilterType {
    case lowPass
    case bandPass
    case highPass
  }

  private let sampleRate: Double
  private var writePos = 0
  private let monoBuffer: UnsafeMutablePointer<Float>
  private let filteredBuffer: UnsafeMutablePointer<Float>
  private var setups: [vDSP_biquad_Setup] = []
  private var delays: [UnsafeMutablePointer<Float>] = []
  private var envelopes: [Float] = Array(repeating: 0, count: bandCount)

  private var lock = os_unfair_lock()
  private var publishedBands: [Float] = Array(repeating: 0, count: bandCount)
  private var lastNonSilentTimestamp: CFAbsoluteTime = 0
  private var hasReceivedFrames = false
  private var firstFrameTimestamp: CFAbsoluteTime = 0
  private var lastRawAudioTimestamp: CFAbsoluteTime = 0

  init(sampleRate: Double = 48_000) {
    self.sampleRate = sampleRate
    monoBuffer = .allocate(capacity: Self.blockSize)
    monoBuffer.initialize(repeating: 0, count: Self.blockSize)
    filteredBuffer = .allocate(capacity: Self.blockSize)
    filteredBuffer.initialize(repeating: 0, count: Self.blockSize)

    let specs: [(FilterType, Double, Double)] = [
      (.lowPass, 150, 0.707),
      (.bandPass, 420, 0.45),
      (.bandPass, 1100, 0.60),
      (.bandPass, 2800, 0.65),
      (.highPass, 6000, 0.707),
    ]

    for (type, freq, q) in specs {
      let delay = UnsafeMutablePointer<Float>.allocate(capacity: 4)
      delay.initialize(repeating: 0, count: 4)
      delays.append(delay)

      if let setup = Self.makeBiquadSetup(type: type, freq: freq, q: q, sampleRate: sampleRate) {
        setups.append(setup)
      }
    }
  }

  deinit {
    for setup in setups {
      vDSP_biquad_DestroySetup(setup)
    }
    for delay in delays {
      delay.deallocate()
    }
    monoBuffer.deallocate()
    filteredBuffer.deallocate()
  }

  /// Called on CoreAudio real-time IO thread (no allocations, non-blocking publish).
  func process(samples: UnsafePointer<Float>, count: Int) {
    guard count > 0, setups.count == Self.bandCount else { return }
    var offset = 0
    var remaining = count

    while remaining > 0 {
      let toCopy = min(remaining, Self.blockSize - writePos)
      monoBuffer.advanced(by: writePos).update(from: samples.advanced(by: offset), count: toCopy)
      writePos += toCopy
      offset += toCopy
      remaining -= toCopy

      if writePos >= Self.blockSize {
        processBlock()
        writePos = 0
      }
    }
  }

  func reset() {
    os_unfair_lock_lock(&lock)
    for i in 0..<Self.bandCount {
      publishedBands[i] = 0
    }
    lastNonSilentTimestamp = 0
    hasReceivedFrames = false
    firstFrameTimestamp = 0
    lastRawAudioTimestamp = 0
    os_unfair_lock_unlock(&lock)
  }

  func snapshot(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> (values: [Float], hasLiveSignal: Bool) {
    os_unfair_lock_lock(&lock)
    let values = publishedBands
    let recent = (now - lastNonSilentTimestamp) < 0.45
    os_unfair_lock_unlock(&lock)
    return (values, recent)
  }

  /// Returns how long the active audio tap has delivered pure digital silence,
  /// or `nil` if no audio frames have been received yet.
  func silenceDuration(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> TimeInterval? {
    os_unfair_lock_lock(&lock)
    defer { os_unfair_lock_unlock(&lock) }
    guard hasReceivedFrames else { return nil }
    let anchor = max(firstFrameTimestamp, lastRawAudioTimestamp)
    return max(0, now - anchor)
  }

  private func processBlock() {
    var rawRMS: Float = 0
    vDSP_rmsqv(monoBuffer, 1, &rawRMS, vDSP_Length(Self.blockSize))
    if !rawRMS.isFinite { rawRMS = 0 }

    var peak: Float = 0
    for i in 0..<Self.bandCount {
      vDSP_biquad(
        setups[i],
        delays[i],
        monoBuffer,
        1,
        filteredBuffer,
        1,
        vDSP_Length(Self.blockSize)
      )
      var rms: Float = 0
      vDSP_rmsqv(filteredBuffer, 1, &rms, vDSP_Length(Self.blockSize))
      if !rms.isFinite { rms = 0 }

      let boosted = min(1.0, rms * Self.gains[i])
      let prev = envelopes[i]
      let next =
        boosted > prev
        ? prev * (1 - Self.attack) + boosted * Self.attack
        : prev * (1 - Self.release) + boosted * Self.release
      envelopes[i] = next
      if next > peak { peak = next }
    }

    if os_unfair_lock_trylock(&lock) {
      let now = CFAbsoluteTimeGetCurrent()
      if !hasReceivedFrames {
        hasReceivedFrames = true
        firstFrameTimestamp = now
      }
      if rawRMS > 0.0001 {
        lastRawAudioTimestamp = now
      }
      for i in 0..<Self.bandCount {
        publishedBands[i] = envelopes[i]
      }
      if peak > 0.008 {
        lastNonSilentTimestamp = now
      }
      os_unfair_lock_unlock(&lock)
    }
  }

  private static func makeBiquadSetup(
    type: FilterType,
    freq: Double,
    q: Double,
    sampleRate: Double
  ) -> vDSP_biquad_Setup? {
    let w0 = 2.0 * Double.pi * freq / sampleRate
    let sinw = sin(w0)
    let cosw = cos(w0)
    let alpha = sinw / (2.0 * q)

    let a0 = 1.0 + alpha
    let a1 = -2.0 * cosw
    let a2 = 1.0 - alpha

    let b0: Double
    let b1: Double
    let b2: Double
    switch type {
    case .lowPass:
      b0 = (1.0 - cosw) * 0.5
      b1 = 1.0 - cosw
      b2 = b0
    case .highPass:
      b0 = (1.0 + cosw) * 0.5
      b1 = -(1.0 + cosw)
      b2 = b0
    case .bandPass:
      b0 = alpha
      b1 = 0.0
      b2 = -alpha
    }

    var coeffs: [Double] = [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    return vDSP_biquad_CreateSetup(&coeffs, 1)
  }
}

// MARK: - CoreAudio Process Tap Monitor

private let olloAudioIOProc: AudioDeviceIOProc = {
  _, _, inInputData, _, _, _, clientData in
  guard let clientData else { return noErr }
  let monitor = Unmanaged<OlloAudioSpectrumMonitor>.fromOpaque(clientData).takeUnretainedValue()
  let mutableInput = UnsafeMutablePointer(mutating: inInputData)
  let bufferList = UnsafeMutableAudioBufferListPointer(mutableInput)

  if let firstBuffer = bufferList.first, let rawData = firstBuffer.mData {
    let sampleCount = Int(firstBuffer.mDataByteSize) / MemoryLayout<Float>.size
    let floatPtr = rawData.assumingMemoryBound(to: Float.self)
    monitor.processor.process(samples: floatPtr, count: sampleCount)
  }
  return noErr
}

enum OlloAudioCapturePermissionStatus: Equatable {
  case notDetermined
  case granted
  case denied
}

/// Captures real-time audio from active music processes using macOS 14.2+ CoreAudio Process Tap.
/// Falls back cleanly (leaving `hasLiveSignal == false`) if permission is denied or no tap target exists.
final class OlloAudioSpectrumMonitor {
  static let shared = OlloAudioSpectrumMonitor()

  let processor = OlloBiquadSpectrumProcessor()
  var onPermissionStatusChanged: ((OlloAudioCapturePermissionStatus) -> Void)?

  private let audioQueue = DispatchQueue(label: "app.ollo.audiotap", qos: .userInitiated)
  private var permissionStatus: OlloAudioCapturePermissionStatus = .notDetermined
  private var tapID: AudioObjectID = kAudioObjectUnknown
  private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
  private var ioProcID: AudioDeviceIOProcID?
  private var captureRunning = false
  private var captureGeneration = 0
  private var aliveListener: AudioObjectPropertyListenerBlock?
  private var aliveListenerDeviceID: AudioObjectID = kAudioObjectUnknown
  private let activeProcessObjects = OSAllocatedUnfairLock(initialState: Set<AudioObjectID>())
  private var currentTargetBundleID: String?
  private var shouldCapture = false
  private var smoothedMagnitudes: [Float] = Array(repeating: 0, count: OlloBiquadSpectrumProcessor.bandCount)

  private init() {}

  func updatePlaybackState(
    isPlaying: Bool,
    bundleIdentifier: String?,
    keepMonitoringTap: Bool = false,
    processObjects: Set<AudioObjectID>? = nil
  ) {
    audioQueue.async { [weak self] in
      guard let self else { return }
      let wantsCapture = isPlaying || keepMonitoringTap
      self.shouldCapture = wantsCapture
      let targetChanged = self.currentTargetBundleID != bundleIdentifier
      self.currentTargetBundleID = bundleIdentifier

      if !wantsCapture {
        self.stopCaptureSync()
        return
      }

      let activeObjects = self.activeProcessObjects.withLock { $0 }
      if !self.captureRunning || targetChanged || processObjects.map({ $0 != activeObjects }) == true {
        let targets = processObjects?.sorted()
          ?? self.resolveTargetProcessObjects(preferredBundleID: bundleIdentifier)
        if targets.isEmpty {
          self.stopCaptureSync()
          return
        }
        if Set(targets) != activeObjects || !self.captureRunning {
          self.stopCaptureSync()
          self.startCaptureSync(targetProcessObjects: targets)
        }
      }
    }
  }

  func isCapturingDigitalSilence(
    for processObjects: Set<AudioObjectID>, threshold: TimeInterval = 1.2
  ) -> Bool {
    activeProcessObjects.withLock { activeObjects in
      guard activeObjects == processObjects, !activeObjects.isEmpty,
        let duration = processor.silenceDuration()
      else { return false }
      return duration >= threshold
    }
  }

  func stop() {
    audioQueue.sync { [weak self] in
      self?.shouldCapture = false
      self?.stopCaptureSync()
    }
  }

  /// Probes CoreAudio Process Tap availability to trigger the macOS system audio capture prompt
  /// (if not yet determined) and reports the resulting permission status.
  func probeOrRequestPermission(completion: ((OlloAudioCapturePermissionStatus) -> Void)? = nil) {
    audioQueue.async { [weak self] in
      guard let self else { return }
      if self.captureRunning {
        self.updatePermissionStatus(.granted)
        if let completion {
          DispatchQueue.main.async { completion(.granted) }
        }
        return
      }

      let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
      description.isMono = true
      var testTapID = AudioObjectID(kAudioObjectUnknown)
      let status = AudioHardwareCreateProcessTap(description, &testTapID)
      if status == noErr, testTapID != kAudioObjectUnknown {
        AudioHardwareDestroyProcessTap(testTapID)
        self.updatePermissionStatus(.granted)
        if let completion {
          DispatchQueue.main.async { completion(.granted) }
        }
      } else {
        self.updatePermissionStatus(.denied)
        if let completion {
          DispatchQueue.main.async { completion(.denied) }
        }
      }
    }
  }

  private func updatePermissionStatus(_ status: OlloAudioCapturePermissionStatus) {
    guard permissionStatus != status else { return }
    permissionStatus = status
    let callback = onPermissionStatusChanged
    DispatchQueue.main.async {
      callback?(status)
    }
  }

  /// Called from the UI layer (~30fps) to fetch smoothed 5-band levels.
  func smoothedLevels() -> (values: [Float], hasLiveSignal: Bool) {
    let raw = processor.snapshot()
    let factor: Float = 0.42
    for i in 0..<min(smoothedMagnitudes.count, raw.values.count) {
      smoothedMagnitudes[i] += (raw.values[i] - smoothedMagnitudes[i]) * factor
    }
    return (smoothedMagnitudes, raw.hasLiveSignal)
  }

  // MARK: - Private CoreAudio Tap Setup

  private func resolveTargetProcessObjects(preferredBundleID: String?) -> [AudioObjectID] {
    // Resolve the preferred player and any fallback from one CoreAudio snapshot.
    let objects = OlloCoreAudioProcessQuery.processObjectIDs()
    let bluetooth = OlloCoreAudioProcessQuery.isDefaultOutputBluetooth()
    let active = OlloCoreAudioProcessQuery.activeAudioApps(in: objects)
    let targets = Self.activeTargets(in: active, preferred: preferredBundleID, bluetooth: bluetooth)
    if !targets.isEmpty { return targets }

    // Just-launched players may not have started producing output yet.
    return objects.filter { object in
      guard let identifier = OlloCoreAudioProcessQuery.bundleIdentifier(for: object) else { return false }
      if let known = OlloKnownMusicApps.matchingKnownBundleID(for: identifier) {
        return !bluetooth || known != OlloScriptPlayer.spotify.bundleID
      }
      guard let preferred = preferredBundleID?.lowercased(), !preferred.isEmpty else { return false }
      let lower = identifier.lowercased()
      return lower == preferred || lower.hasPrefix(preferred + ".")
    }.sorted()
  }

  static func activeTargets(
    in apps: [OlloActiveAudioApp], preferred: String?, bluetooth: Bool
  ) -> [AudioObjectID] {
    let eligible = apps.filter { !bluetooth || $0.mainAppBundleID != OlloScriptPlayer.spotify.bundleID }
    let matches = eligible.filter { $0.mainAppBundleID.caseInsensitiveCompare(preferred ?? "") == .orderedSame }
    return (matches.isEmpty ? eligible : matches).map(\.processObjectID)
  }

  private func startCaptureSync(targetProcessObjects: [AudioObjectID]) {
    guard !captureRunning, !targetProcessObjects.isEmpty else { return }

    let description = CATapDescription()
    description.processes = targetProcessObjects
    description.isMixdown = true
    description.isMono = true

    tapID = kAudioObjectUnknown
    guard AudioHardwareCreateProcessTap(description, &tapID) == noErr else {
      updatePermissionStatus(.denied)
      return
    }
    updatePermissionStatus(.granted)

    var tapUID: CFString = "" as CFString
    var uidSize = UInt32(MemoryLayout<CFString>.stride)
    var uidAddress = AudioObjectPropertyAddress(
      mSelector: kAudioTapPropertyUID,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    let uidStatus = withUnsafeMutablePointer(to: &tapUID) { ptr in
      AudioObjectGetPropertyData(tapID, &uidAddress, 0, nil, &uidSize, ptr)
    }
    guard uidStatus == noErr else {
      cleanupPartialSetup()
      return
    }

    let aggregateDict: [String: Any] = [
      kAudioAggregateDeviceNameKey: "Ollo_Music_Tap",
      kAudioAggregateDeviceUIDKey: UUID().uuidString,
      kAudioAggregateDeviceIsPrivateKey: true,
      kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]],
    ]

    aggregateDeviceID = kAudioObjectUnknown
    guard
      AudioHardwareCreateAggregateDevice(aggregateDict as CFDictionary, &aggregateDeviceID) == noErr
    else {
      cleanupPartialSetup()
      return
    }

    let selfPtr = Unmanaged.passUnretained(self).toOpaque()
    guard
      AudioDeviceCreateIOProcID(aggregateDeviceID, olloAudioIOProc, selfPtr, &ioProcID) == noErr,
      let validIOProcID = ioProcID
    else {
      cleanupPartialSetup()
      return
    }

    captureRunning = true
    activeProcessObjects.withLock { $0 = Set(targetProcessObjects) }

    if Self.isDeviceAlive(aggregateDeviceID) {
      startIO(validIOProcID)
    } else {
      startIOWhenAlive(validIOProcID)
    }
  }

  private static var deviceIsAliveAddress: AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyDeviceIsAlive,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
  }

  private static func isDeviceAlive(_ deviceID: AudioObjectID) -> Bool {
    guard deviceID != kAudioObjectUnknown else { return false }
    var address = deviceIsAliveAddress
    var alive: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive) == noErr
      && alive != 0
  }

  private func startIOWhenAlive(_ validIOProcID: AudioDeviceIOProcID) {
    let expectedGeneration = captureGeneration
    let deviceID = aggregateDeviceID
    var address = Self.deviceIsAliveAddress
    let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      guard let self,
        self.captureGeneration == expectedGeneration,
        self.aggregateDeviceID == deviceID,
        Self.isDeviceAlive(deviceID)
      else {
        return
      }
      self.removeAliveListener()
      self.startIO(validIOProcID)
    }

    guard AudioObjectAddPropertyListenerBlock(deviceID, &address, audioQueue, listener) == noErr
    else {
      startIO(validIOProcID)
      return
    }
    aliveListener = listener
    aliveListenerDeviceID = deviceID

    if Self.isDeviceAlive(deviceID) {
      removeAliveListener()
      startIO(validIOProcID)
    }
  }

  private func removeAliveListener() {
    guard let aliveListener, aliveListenerDeviceID != kAudioObjectUnknown else { return }
    var address = Self.deviceIsAliveAddress
    AudioObjectRemovePropertyListenerBlock(
      aliveListenerDeviceID,
      &address,
      audioQueue,
      aliveListener
    )
    self.aliveListener = nil
    aliveListenerDeviceID = kAudioObjectUnknown
  }

  private func startIO(_ validIOProcID: AudioDeviceIOProcID) {
    guard AudioDeviceStart(aggregateDeviceID, validIOProcID) == noErr else {
      stopCaptureSync()
      return
    }
  }

  private func cleanupPartialSetup() {
    removeAliveListener()
    if let validIOProcID = ioProcID, aggregateDeviceID != kAudioObjectUnknown {
      AudioDeviceDestroyIOProcID(aggregateDeviceID, validIOProcID)
    }
    if aggregateDeviceID != kAudioObjectUnknown {
      AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
    }
    if tapID != kAudioObjectUnknown {
      AudioHardwareDestroyProcessTap(tapID)
    }
    tapID = kAudioObjectUnknown
    aggregateDeviceID = kAudioObjectUnknown
    ioProcID = nil
  }

  private func stopCaptureSync() {
    captureGeneration &+= 1
    removeAliveListener()
    activeProcessObjects.withLock { $0.removeAll() }

    if captureRunning {
      if let validIOProcID = ioProcID, aggregateDeviceID != kAudioObjectUnknown {
        AudioDeviceStop(aggregateDeviceID, validIOProcID)
        AudioDeviceDestroyIOProcID(aggregateDeviceID, validIOProcID)
      }
      if aggregateDeviceID != kAudioObjectUnknown {
        AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
      }
      if tapID != kAudioObjectUnknown {
        AudioHardwareDestroyProcessTap(tapID)
      }

      tapID = kAudioObjectUnknown
      aggregateDeviceID = kAudioObjectUnknown
      ioProcID = nil
      captureRunning = false
    }

    processor.reset()
  }
}
