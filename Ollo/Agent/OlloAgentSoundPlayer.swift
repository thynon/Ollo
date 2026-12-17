import AppKit
import Foundation

enum OlloAgentSoundCue: String, CaseIterable, Equatable, Sendable {
  case approvalGranted = "08_approval_granted"
  case sessionCompleted = "03_agent_done"
  case approvalPrompt = "07_approval_high_danger"
  case sessionError = "04_pop_blip_soft"

  var preferenceKey: String { "OlloAgent.sound.\(rawValue)" }

  func isEnabled(in defaults: UserDefaults) -> Bool {
    defaults.object(forKey: preferenceKey) as? Bool ?? true
  }
}

@MainActor
final class OlloAgentSoundPlayer {
  static let shared = OlloAgentSoundPlayer()

  private var cache: [OlloAgentSoundCue: NSSound] = [:]

  func play(_ cue: OlloAgentSoundCue, bundle: Bundle = .main) {
    guard let sound = sound(for: cue, bundle: bundle) else { return }
    sound.stop()
    sound.play()
  }

  func resourceURL(for cue: OlloAgentSoundCue, bundle: Bundle = .main) -> URL? {
    bundle.url(forResource: cue.rawValue, withExtension: "wav")
      ?? bundle.url(forResource: cue.rawValue, withExtension: "wav", subdirectory: "Sounds")
      ?? bundle.url(forResource: cue.rawValue, withExtension: "wav", subdirectory: "Resources/Sounds")
  }

  private func sound(for cue: OlloAgentSoundCue, bundle: Bundle) -> NSSound? {
    if bundle == .main, let cached = cache[cue] {
      return cached
    }
    guard let url = resourceURL(for: cue, bundle: bundle),
      let sound = NSSound(contentsOf: url, byReference: true)
    else {
      return nil
    }
    if bundle == .main {
      cache[cue] = sound
    }
    return sound
  }
}
