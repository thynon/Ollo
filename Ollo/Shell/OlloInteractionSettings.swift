import Combine
import Foundation

/// Shared by the accessory app, pointer monitor and the settings window. A nil page
/// preserves the last selection. Explicit file drops and approvals bypass it.
@MainActor
final class OlloInteractionSettings: ObservableObject {
  static let shared = OlloInteractionSettings()
  private let defaults: UserDefaults

  private enum Key {
    static let page = "OlloNotch.openingFeature"
    static let delay = "OlloNotch.collapseDelay"
    static let statusItem = "OlloApp.showsStatusItem"
    static let music = "OlloMusic.showsCollapsedPlayer"
    static let drop = "OlloFiles.expandsOnDrag"
  }

  @Published var openingFeature: OlloNotchFeature? {
    didSet { defaults.set(openingFeature?.rawValue, forKey: Key.page) }
  }
  @Published var collapseDelay: Int {
    didSet { defaults.set(collapseDelay, forKey: Key.delay) }
  }
  @Published var showsStatusItem: Bool {
    didSet { defaults.set(showsStatusItem, forKey: Key.statusItem) }
  }
  @Published var showsCollapsedPlayer: Bool {
    didSet { defaults.set(showsCollapsedPlayer, forKey: Key.music) }
  }
  @Published var expandsOnFileDrag: Bool {
    didSet { defaults.set(expandsOnFileDrag, forKey: Key.drop) }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    openingFeature = defaults.string(forKey: Key.page).flatMap(OlloNotchFeature.init(rawValue:))
    collapseDelay = min(1000, max(100, defaults.object(forKey: Key.delay) as? Int ?? 200))
    showsStatusItem = defaults.object(forKey: Key.statusItem) as? Bool ?? true
    showsCollapsedPlayer = defaults.object(forKey: Key.music) as? Bool ?? true
    expandsOnFileDrag = defaults.object(forKey: Key.drop) as? Bool ?? true
  }
}
