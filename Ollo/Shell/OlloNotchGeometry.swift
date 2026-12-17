import AppKit

enum OlloNotchState: Equatable {
  case collapsed
  case hovering
  case expanded
}

struct OlloNotchSizePreferences: Equatable {
  static let defaultExpandedWidth: CGFloat = 600
  static let defaultExpandedHeight: CGFloat = 250
  static let defaultHoverGrowth: CGFloat = 8

  static let minExpandedWidth: CGFloat = 420
  static let maxExpandedWidth: CGFloat = 960
  static let minExpandedHeight: CGFloat = 160
  static let maxExpandedHeight: CGFloat = 420
  static let maxCollapsedWidth: CGFloat = 380
  static let maxCollapsedHeight: CGFloat = 52
  static let minHoverGrowth: CGFloat = 4
  static let maxHoverGrowth: CGFloat = 18

  static let `default` = OlloNotchSizePreferences()

  var collapsedWidth: CGFloat? = nil
  var collapsedHeight: CGFloat? = nil
  var expandedWidth: CGFloat = defaultExpandedWidth
  var expandedHeight: CGFloat = defaultExpandedHeight
  var hoverGrowth: CGFloat = defaultHoverGrowth

  var isCollapsedDefault: Bool {
    collapsedWidth == nil && collapsedHeight == nil
  }

  var isHoveringDefault: Bool {
    abs(hoverGrowth - Self.defaultHoverGrowth) < 0.01
  }

  var isExpandedDefault: Bool {
    abs(expandedWidth - Self.defaultExpandedWidth) < 0.01
      && abs(expandedHeight - Self.defaultExpandedHeight) < 0.01
  }

  var hasAnyCustomization: Bool {
    !isCollapsedDefault || !isHoveringDefault || !isExpandedDefault
  }
}

@MainActor
final class OlloNotchSizeSettings: ObservableObject {
  static let shared = OlloNotchSizeSettings()

  private enum Keys {
    static let collapsedWidth = "OlloNotchSize.collapsedWidth"
    static let collapsedHeight = "OlloNotchSize.collapsedHeight"
    static let expandedWidth = "OlloNotchSize.expandedWidth"
    static let expandedHeight = "OlloNotchSize.expandedHeight"
    static let hoverGrowth = "OlloNotchSize.hoverGrowth"
    static let locksExpandedAspectRatio = "OlloNotchSize.locksExpandedAspectRatio"
  }

  private let userDefaults: UserDefaults

  @Published var preferences: OlloNotchSizePreferences {
    didSet {
      guard oldValue != preferences else { return }
      persist(preferences)
    }
  }

  @Published var locksExpandedAspectRatio: Bool {
    didSet {
      userDefaults.set(locksExpandedAspectRatio, forKey: Keys.locksExpandedAspectRatio)
    }
  }

  init(userDefaults: UserDefaults = .standard) {
    self.userDefaults = userDefaults
    let collapsedWidth = userDefaults.object(forKey: Keys.collapsedWidth) as? Double
    let collapsedHeight = userDefaults.object(forKey: Keys.collapsedHeight) as? Double
    let expandedWidth =
      (userDefaults.object(forKey: Keys.expandedWidth) as? Double)
      .map { CGFloat($0) } ?? OlloNotchSizePreferences.defaultExpandedWidth
    let expandedHeight =
      (userDefaults.object(forKey: Keys.expandedHeight) as? Double)
      .map { CGFloat($0) } ?? OlloNotchSizePreferences.defaultExpandedHeight
    let hoverGrowth =
      (userDefaults.object(forKey: Keys.hoverGrowth) as? Double)
      .map { CGFloat($0) } ?? OlloNotchSizePreferences.defaultHoverGrowth

    self.preferences = OlloNotchSizePreferences(
      collapsedWidth: collapsedWidth.map { CGFloat($0) },
      collapsedHeight: collapsedHeight.map { CGFloat($0) },
      expandedWidth: expandedWidth,
      expandedHeight: expandedHeight,
      hoverGrowth: hoverGrowth
    )
    self.locksExpandedAspectRatio = userDefaults.bool(forKey: Keys.locksExpandedAspectRatio)
  }

  func setCollapsedSize(width: CGFloat?, height: CGFloat?, hardwareSize: CGSize) {
    var next = preferences
    if let width {
      let rounded = width.rounded()
      next.collapsedWidth =
        abs(rounded - hardwareSize.width.rounded()) < 0.5 ? nil : max(hardwareSize.width, rounded)
    } else {
      next.collapsedWidth = nil
    }
    if let height {
      let rounded = height.rounded()
      next.collapsedHeight =
        abs(rounded - hardwareSize.height.rounded()) < 0.5 ? nil : max(hardwareSize.height, rounded)
    } else {
      next.collapsedHeight = nil
    }
    preferences = next
  }

  func setExpandedSize(width: CGFloat, height: CGFloat) {
    var next = preferences
    next.expandedWidth = width.rounded()
    next.expandedHeight = height.rounded()
    preferences = next
  }

  func setHoverGrowth(_ value: CGFloat) {
    var next = preferences
    next.hoverGrowth = min(
      OlloNotchSizePreferences.maxHoverGrowth,
      max(OlloNotchSizePreferences.minHoverGrowth, value.rounded())
    )
    preferences = next
  }

  func resetCollapsed() {
    var next = preferences
    next.collapsedWidth = nil
    next.collapsedHeight = nil
    preferences = next
  }

  func resetHovering() {
    var next = preferences
    next.hoverGrowth = OlloNotchSizePreferences.defaultHoverGrowth
    preferences = next
  }

  func resetExpanded() {
    var next = preferences
    next.expandedWidth = OlloNotchSizePreferences.defaultExpandedWidth
    next.expandedHeight = OlloNotchSizePreferences.defaultExpandedHeight
    preferences = next
  }

  func resetAll() {
    preferences = .default
  }

  private func persist(_ prefs: OlloNotchSizePreferences) {
    if let w = prefs.collapsedWidth {
      userDefaults.set(Double(w), forKey: Keys.collapsedWidth)
    } else {
      userDefaults.removeObject(forKey: Keys.collapsedWidth)
    }
    if let h = prefs.collapsedHeight {
      userDefaults.set(Double(h), forKey: Keys.collapsedHeight)
    } else {
      userDefaults.removeObject(forKey: Keys.collapsedHeight)
    }
    userDefaults.set(Double(prefs.expandedWidth), forKey: Keys.expandedWidth)
    userDefaults.set(Double(prefs.expandedHeight), forKey: Keys.expandedHeight)
    userDefaults.set(Double(prefs.hoverGrowth), forKey: Keys.hoverGrowth)
  }
}

/// The silhouette, pointer corridor and rendered buttons share one footprint. Only the
/// position of the wider slot changes when switching pages, even with a file count badge.
enum OlloFunctionDockLayout {
  static let inset: CGFloat = 4
  static let spacing: CGFloat = 4
  static let iconWidth: CGFloat = 34
  static let selectedWidth: CGFloat = 92
  static let width = inset * 2 + selectedWidth
    + (iconWidth + spacing) * CGFloat(OlloNotchFeature.allCases.count - 1)

  static func itemWidth(_ feature: OlloNotchFeature, selected: OlloNotchFeature) -> CGFloat {
    feature == selected ? selectedWidth : iconWidth
  }
}

struct OlloNotchGeometry: Equatable {
  static let topBleed: CGFloat = 0
  static let hoverGrowth: CGFloat = OlloNotchSizePreferences.defaultHoverGrowth
  static let springOvershootPadding: CGFloat = 24
  /// Width of each collapsed-state music wing (left vinyl disc + right waveform).
  static let musicSideSlotWidth: CGFloat = 36
  /// Vertical gap between the expanded notch shell's bottom edge and the floating function dock.
  static let bottomFunctionDockSpacing: CGFloat = 10
  /// Height of the detached floating function capsule below the expanded notch.
  static let bottomFunctionDockHeight: CGFloat = 36
  static let bottomFunctionDockWidth = OlloFunctionDockLayout.width
  /// Small horizontal forgiveness padding on the dock hit-test corridor.
  static let bottomFunctionDockHitHorizontalPadding: CGFloat = 6
  /// Vertical gap between the floating function dock and the Files frosted action panel below it.
  static let filesFloatingPanelSpacing: CGFloat = 14
  /// Dimensions of the optional frosted post-staging action panel shown below the Files tab.
  static let filesFloatingPanelWidth: CGFloat = 404
  static let filesFloatingPanelHeight: CGFloat = 148

  static var bottomFunctionDockFootprint: CGFloat {
    bottomFunctionDockSpacing + bottomFunctionDockHeight
  }

  static var filesFloatingPanelFootprint: CGFloat {
    filesFloatingPanelSpacing + filesFloatingPanelHeight
  }

  let screenFrame: CGRect
  let topRadius: CGFloat
  let expandedTopRadius: CGFloat
  let restingBottomRadius: CGFloat
  let hoveringBottomRadius: CGFloat
  let expandedBottomRadius: CGFloat
  let hardwareRestingSize: CGSize
  let defaultCollapsedSize: CGSize
  let restingSize: CGSize
  let hoverGrowth: CGFloat
  let preferences: OlloNotchSizePreferences
  let cameraFrame: CGRect?
  let menuBarBottom: CGFloat

  init(
    screenFrame: CGRect,
    safeAreaTop: CGFloat,
    leftAuxiliaryArea: CGRect?,
    rightAuxiliaryArea: CGRect?,
    menuBarHeight: CGFloat,
    backingScaleFactor: CGFloat = 2,
    preferences: OlloNotchSizePreferences = .default
  ) {
    let normalizedScale = max(1, backingScaleFactor)
    self.screenFrame = screenFrame
    self.preferences = preferences

    let cameraCutout: (left: CGRect, right: CGRect)? =
      if safeAreaTop > 0,
        let leftAuxiliaryArea,
        let rightAuxiliaryArea,
        rightAuxiliaryArea.minX > leftAuxiliaryArea.maxX
      {
        (leftAuxiliaryArea, rightAuxiliaryArea)
      } else {
        nil
      }

    let cutoutHeight = cameraCutout != nil ? safeAreaTop : max(24, menuBarHeight)
    menuBarBottom = screenFrame.maxY - max(cutoutHeight, menuBarHeight)
    let resolvedTopRadius = Self.clamp(cutoutHeight * 0.1875, min: 5, max: 8)
    let resolvedBottomRadius = Self.clamp(cutoutHeight * 0.328125, min: 8, max: 14)

    self.topRadius = resolvedTopRadius
    self.expandedTopRadius = Self.clamp(resolvedTopRadius + 2, min: 7, max: 10)
    self.restingBottomRadius = resolvedBottomRadius
    self.hoveringBottomRadius = resolvedBottomRadius + 1.5
    self.expandedBottomRadius = Self.clamp(cutoutHeight * 0.625, min: 18, max: 24)

    let hardwareSize: CGSize
    if let cameraCutout {
      let inset = 1 / normalizedScale
      let cutoutWidth = cameraCutout.right.minX - cameraCutout.left.maxX
      cameraFrame = CGRect(
        x: cameraCutout.left.maxX,
        y: screenFrame.maxY - safeAreaTop,
        width: cutoutWidth,
        height: safeAreaTop
      )
      hardwareSize = CGSize(
        width: max(0, cutoutWidth - inset * 2) + resolvedTopRadius * 2,
        height: safeAreaTop + Self.topBleed
      )
    } else {
      cameraFrame = nil
      hardwareSize = CGSize(width: 150, height: cutoutHeight + Self.topBleed)
    }

    self.hardwareRestingSize = hardwareSize
    let defaultCollapsedW = hardwareSize.width
    let maxCollapsedW = max(
      defaultCollapsedW,
      min(OlloNotchSizePreferences.maxCollapsedWidth, screenFrame.width - 80)
    )
    let maxCollapsedH = max(
      hardwareSize.height,
      OlloNotchSizePreferences.maxCollapsedHeight
    )
    self.defaultCollapsedSize = CGSize(width: defaultCollapsedW, height: hardwareSize.height)
    let resolvedCollapsedW = Self.clamp(
      preferences.collapsedWidth ?? defaultCollapsedW,
      min: defaultCollapsedW,
      max: maxCollapsedW
    )
    let resolvedCollapsedH = Self.clamp(
      preferences.collapsedHeight ?? hardwareSize.height,
      min: hardwareSize.height,
      max: maxCollapsedH
    )
    self.restingSize = CGSize(width: resolvedCollapsedW, height: resolvedCollapsedH)
    self.hoverGrowth = Self.clamp(
      preferences.hoverGrowth,
      min: OlloNotchSizePreferences.minHoverGrowth,
      max: OlloNotchSizePreferences.maxHoverGrowth
    )
  }

  init(screen: NSScreen, preferences: OlloNotchSizePreferences = .default) {
    self.init(
      screenFrame: screen.frame,
      safeAreaTop: screen.safeAreaInsets.top,
      leftAuxiliaryArea: screen.auxiliaryTopLeftArea,
      rightAuxiliaryArea: screen.auxiliaryTopRightArea,
      menuBarHeight: screen.frame.maxY - screen.visibleFrame.maxY,
      backingScaleFactor: screen.backingScaleFactor,
      preferences: preferences
    )
  }

  var collapsedWidthRange: ClosedRange<CGFloat> {
    let lower = defaultCollapsedSize.width
    let upper = max(
      lower,
      min(OlloNotchSizePreferences.maxCollapsedWidth, screenFrame.width - 80)
    )
    return lower...upper
  }

  var collapsedHeightRange: ClosedRange<CGFloat> {
    let lower = hardwareRestingSize.height
    let upper = max(lower, OlloNotchSizePreferences.maxCollapsedHeight)
    return lower...upper
  }

  var expandedWidthRange: ClosedRange<CGFloat> {
    let lower = max(restingSize.width, OlloNotchSizePreferences.minExpandedWidth)
    let upper = max(
      lower,
      min(OlloNotchSizePreferences.maxExpandedWidth, screenFrame.width - 40)
    )
    return lower...upper
  }

  var expandedHeightRange: ClosedRange<CGFloat> {
    let lower = max(restingSize.height, OlloNotchSizePreferences.minExpandedHeight)
    let upper = max(
      lower,
      min(OlloNotchSizePreferences.maxExpandedHeight, screenFrame.height - 40)
    )
    return lower...upper
  }

  var hoveringSize: CGSize {
    CGSize(
      width: restingSize.width + hoverGrowth,
      height: restingSize.height + hoverGrowth
    )
  }

  static let defaultExpandedSize = CGSize(
    width: OlloNotchSizePreferences.defaultExpandedWidth,
    height: OlloNotchSizePreferences.defaultExpandedHeight
  )

  var expandedSize: CGSize {
    let widthRange = expandedWidthRange
    let heightRange = expandedHeightRange
    let targetWidth = Self.clamp(
      preferences.expandedWidth,
      min: widthRange.lowerBound,
      max: widthRange.upperBound
    )
    let targetHeight = Self.clamp(
      preferences.expandedHeight,
      min: heightRange.lowerBound,
      max: heightRange.upperBound
    )
    return CGSize(width: targetWidth, height: targetHeight)
  }

  /// Integral-point backing frame for the AppKit window large enough for the
  /// expanded state, detached bottom function dock, spring overshoot, and
  /// calibration readout HUD, so `NSWindow` never resizes during animation or
  /// rounds a `.5` pt origin.
  var windowFrame: CGRect {
    let paddedWidth = expandedSize.width + Self.springOvershootPadding * 2
    let paddedHeight =
      expandedSize.height
      + Self.bottomFunctionDockFootprint
      + Self.filesFloatingPanelFootprint
      + Self.springOvershootPadding
    let minX = floor(centerX - paddedWidth / 2)
    let maxX = ceil(centerX + paddedWidth / 2)
    let maxY = ceil(screenFrame.maxY + Self.topBleed)
    let minY = floor(maxY - paddedHeight)
    return CGRect(
      x: minX,
      y: minY,
      width: maxX - minX,
      height: maxY - minY
    )
  }

  func size(for state: OlloNotchState, hasActiveMusic: Bool = false) -> CGSize {
    let musicExtraWidth: CGFloat = hasActiveMusic ? Self.musicSideSlotWidth * 2 : 0
    switch state {
    case .collapsed:
      return CGSize(
        width: min(restingSize.width + musicExtraWidth, max(restingSize.width, screenFrame.width - 80)),
        height: restingSize.height
      )
    case .hovering:
      return CGSize(
        width: min(hoveringSize.width + musicExtraWidth, max(hoveringSize.width, screenFrame.width - 80)),
        height: hoveringSize.height
      )
    case .expanded:
      return expandedSize
    }
  }

  func topRadius(for state: OlloNotchState) -> CGFloat {
    switch state {
    case .collapsed, .hovering:
      return topRadius
    case .expanded:
      return expandedTopRadius
    }
  }

  func bottomRadius(for state: OlloNotchState) -> CGFloat {
    switch state {
    case .collapsed:
      return restingBottomRadius
    case .hovering:
      return hoveringBottomRadius
    case .expanded:
      return expandedBottomRadius
    }
  }

  func hitFrame(for state: OlloNotchState, hasActiveMusic: Bool = false) -> CGRect {
    makeSurfaceFrame(size: size(for: state, hasActiveMusic: hasActiveMusic))
  }

  /// Screen-space frame of the detached floating function dock centered below the expanded notch.
  var bottomFunctionDockFrame: CGRect {
    let expandedFrame = hitFrame(for: .expanded)
    let width = min(Self.bottomFunctionDockWidth, expandedFrame.width)
    return CGRect(
      x: centerX - width / 2,
      y: expandedFrame.minY - Self.bottomFunctionDockSpacing - Self.bottomFunctionDockHeight,
      width: width,
      height: Self.bottomFunctionDockHeight
    )
  }

  /// Screen-space frame of the frosted Files quick-action panel centered below the bottom dock.
  var filesFloatingPanelFrame: CGRect {
    let expandedFrame = hitFrame(for: .expanded)
    let dockFrame = bottomFunctionDockFrame
    let width = min(Self.filesFloatingPanelWidth, expandedFrame.width)
    return CGRect(
      x: centerX - width / 2,
      y: dockFrame.minY - Self.filesFloatingPanelSpacing - Self.filesFloatingPanelHeight,
      width: width,
      height: Self.filesFloatingPanelHeight
    )
  }

  /// Inclusive top-edge hit test so a pointer resting flush against the screen's top edge
  /// (`y == screenFrame.maxY`, where half-open `CGRect.contains` returns `false`) still
  /// triggers hover and click reliably.
  func containsPointer(
    _ point: CGPoint,
    in state: OlloNotchState,
    hasActiveMusic: Bool = false,
    includesFilesFloatingPanel: Bool = false
  ) -> Bool {
    let frame = hitFrame(for: state, hasActiveMusic: hasActiveMusic)
    let topTolerance: CGFloat = 4
    if point.x >= frame.minX
      && point.x <= frame.maxX
      && point.y >= frame.minY
      && point.y <= frame.maxY + topTolerance
    {
      return true
    }
    if state == .expanded {
      // Include the detached bottom dock plus the vertical bridge corridor from the shell bottom
      // so moving down from the notch into the dock never flickers mouse acceptance or collapses.
      let dock = bottomFunctionDockFrame
      let pad = Self.bottomFunctionDockHitHorizontalPadding
      if point.x >= dock.minX - pad
        && point.x <= dock.maxX + pad
        && point.y >= dock.minY
        && point.y <= frame.minY
      {
        return true
      }

      if includesFilesFloatingPanel {
        let panel = filesFloatingPanelFrame
        // Bridge corridor between the bottom dock and the frosted floating panel below it.
        let corridorHalfWidth = max(dock.width * 0.5 + 18, 120)
        if point.x >= centerX - corridorHalfWidth
          && point.x <= centerX + corridorHalfWidth
          && point.y >= panel.maxY
          && point.y <= dock.minY
        {
          return true
        }
        if point.x >= panel.minX - pad
          && point.x <= panel.maxX + pad
          && point.y >= panel.minY - 4
          && point.y <= panel.maxY
        {
          return true
        }
      }
    }
    return false
  }

  /// Slightly generous hit region near the collapsed notch for auto-opening external file drags.
  func containsExternalDragTrigger(_ point: CGPoint, hasActiveMusic: Bool = false) -> Bool {
    let frame = hitFrame(for: .hovering, hasActiveMusic: hasActiveMusic)
    return point.x >= frame.minX - 24
      && point.x <= frame.maxX + 24
      && point.y >= frame.minY - 24
      && point.y <= frame.maxY + 4
  }

  /// Forgiving bounds around the expanded notch so moving between drop cards does not collapse early.
  func containsExternalDragActiveRegion(_ point: CGPoint) -> Bool {
    let frame = hitFrame(for: .expanded)
    return point.x >= frame.minX - 36
      && point.x <= frame.maxX + 36
      && point.y >= frame.minY - 36
      && point.y <= frame.maxY + 4
  }

  func metrics(for shellSize: CGSize, topRadius: CGFloat? = nil) -> OlloNotchMetrics {
    OlloNotchMetrics(
      geometry: self,
      shellSize: shellSize,
      topRadius: topRadius ?? expandedTopRadius
    )
  }

  var expandedMetrics: OlloNotchMetrics {
    OlloNotchMetrics(geometry: self, shellSize: expandedSize, topRadius: expandedTopRadius)
  }

  private var centerX: CGFloat {
    cameraFrame?.midX ?? screenFrame.midX
  }

  private func makeSurfaceFrame(size: CGSize) -> CGRect {
    CGRect(
      x: centerX - size.width / 2,
      y: screenFrame.maxY + Self.topBleed - size.height,
      width: size.width,
      height: size.height
    )
  }

  private static func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
    Swift.min(Swift.max(value, lower), upper)
  }
}

/// Window-canvas-space layout metrics for the notch shell.
///
/// Uniform spacing guarantee:
/// - `contentBoundaryFrame` sits `contentBoundaryInset` (5 pt) inside all 4 visible walls
///   (accounting for `topRadius` concave ears on the left and right).
/// - `leftSafeRegion`, `rightSafeRegion`, and `mainContentRegion` maintain an exact
///   `regionSpacing` (2 pt) gap from `contentBoundaryFrame`, from `cameraHousingForbiddenRegion`,
///   and from each other on every side.
struct OlloNotchMetrics: Equatable {
  static let contentBoundaryInset: CGFloat = 5
  static let regionSpacing: CGFloat = 2

  let shellBounds: CGRect
  let contentBoundaryFrame: CGRect
  let cameraHousingForbiddenRegion: CGRect?
  let leftSafeRegion: CGRect
  let rightSafeRegion: CGRect
  let mainContentRegion: CGRect
  let bottomFunctionDockRegion: CGRect

  init(geometry: OlloNotchGeometry, shellSize: CGSize, topRadius: CGFloat? = nil) {
    let inset = Self.contentBoundaryInset
    let spacing = Self.regionSpacing
    let canvasSize = geometry.windowFrame.size
    let resolvedTopRadius = topRadius ?? geometry.expandedTopRadius

    shellBounds = CGRect(
      x: (canvasSize.width - shellSize.width) / 2,
      y: OlloNotchGeometry.topBleed,
      width: shellSize.width,
      height: max(0, shellSize.height - OlloNotchGeometry.topBleed)
    )

    // Visible straight body excludes the top concave ears on left and right, so all 4 sides
    // of `contentBoundaryFrame` sit uniformly `inset` (5 pt) inside the visible black edges.
    let horizontalInset = resolvedTopRadius + inset
    contentBoundaryFrame = CGRect(
      x: shellBounds.minX + horizontalInset,
      y: shellBounds.minY + inset,
      width: max(0, shellBounds.width - horizontalInset * 2),
      height: max(0, shellBounds.height - inset * 2)
    )

    cameraHousingForbiddenRegion = geometry.cameraFrame.map { frame in
      CGRect(
        x: frame.minX - geometry.windowFrame.minX,
        y: geometry.windowFrame.maxY - frame.maxY,
        width: frame.width,
        height: frame.height
      )
    }

    let cameraLeft = cameraHousingForbiddenRegion?.minX ?? shellBounds.midX
    let cameraRight = cameraHousingForbiddenRegion?.maxX ?? shellBounds.midX
    let bandHeight = min(
      geometry.restingSize.height - OlloNotchGeometry.topBleed, shellBounds.height)
    let bandTop = contentBoundaryFrame.minY + spacing
    let bandBottom = min(
      contentBoundaryFrame.maxY - spacing,
      cameraHousingForbiddenRegion?.maxY ?? (shellBounds.minY + bandHeight)
    )
    let topRowHeight = max(0, bandBottom - bandTop)

    let leftMinX = contentBoundaryFrame.minX + spacing
    let leftMaxX = cameraLeft - spacing
    leftSafeRegion = CGRect(
      x: leftMinX,
      y: bandTop,
      width: max(0, leftMaxX - leftMinX),
      height: topRowHeight
    )

    let rightMinX = cameraRight + spacing
    let rightMaxX = contentBoundaryFrame.maxX - spacing
    rightSafeRegion = CGRect(
      x: rightMinX,
      y: bandTop,
      width: max(0, rightMaxX - rightMinX),
      height: topRowHeight
    )

    let contentMinY = bandBottom + spacing
    let contentMaxY = contentBoundaryFrame.maxY - spacing
    mainContentRegion = CGRect(
      x: contentBoundaryFrame.minX + spacing,
      y: contentMinY,
      width: max(0, contentBoundaryFrame.width - spacing * 2),
      height: max(0, contentMaxY - contentMinY)
    )

    let dockWidth = min(OlloNotchGeometry.bottomFunctionDockWidth, shellBounds.width)
    bottomFunctionDockRegion = CGRect(
      x: shellBounds.midX - dockWidth / 2,
      y: shellBounds.maxY + OlloNotchGeometry.bottomFunctionDockSpacing,
      width: dockWidth,
      height: OlloNotchGeometry.bottomFunctionDockHeight
    )
  }

  /// Translates a window-canvas rect into shell-local coordinates (origin at `shellBounds.origin`).
  func localRect(from canvasRect: CGRect) -> CGRect {
    CGRect(
      x: canvasRect.minX - shellBounds.minX,
      y: canvasRect.minY - shellBounds.minY,
      width: canvasRect.width,
      height: canvasRect.height
    )
  }

  var localLeftSafeRegion: CGRect { localRect(from: leftSafeRegion) }
  var localRightSafeRegion: CGRect { localRect(from: rightSafeRegion) }
  var localMainContentRegion: CGRect { localRect(from: mainContentRegion) }
}
