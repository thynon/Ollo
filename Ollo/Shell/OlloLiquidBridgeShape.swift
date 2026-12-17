import SwiftUI

/// Production fluid timing constants for Design 2 (Apple Dynamic Island twin-blob metaball peel).
enum OlloLiquidDockTiming {
  static let openDuration: Double = 0.66
  static let openDelay: Double = 0.08
  /// Floating dock retracts and melts back into the notch bottom first.
  static let closeDuration: Double = 0.22
  /// Main expanded shell starts folding up right as the floating dock finishes absorbing (`~0.16s`).
  static let closeShellDelay: Double = 0.16
  static let closeContentFadeDuration: Double = 0.14
}

/// Pure kinematics for Design 2 ("Twin-Blob Peel"):
/// A plump horizontal capsule peels smoothly off the bottom of the expanded notch shell through a
/// wide, soft GPU metaball bridge (`blur + alphaThreshold`), snaps cleanly with a subtle elastic
/// bounce (`easeOutBack`) and jelly cushion, then hands off seamlessly to the razor-sharp vector pill.
struct OlloLiquidDockKinematics: Equatable {
  enum Phase: Equatable {
    case hidden
    case peeling
    case bridging
    case settling
    case settled
  }

  /// Vertical offset where the tucked lobe sits completely hidden behind even a 24 pt collapsed notch.
  static let tuckedStartGap: CGFloat = -22
  static let tuckedHeight: CGFloat = 22
  static let peelEndProgress: CGFloat = 0.24
  static let bridgeEndProgress: CGFloat = 0.55
  static let maxBlurRadius: CGFloat = 10.5
  static let maxContentBlurRadius: CGFloat = 8

  let progress: CGFloat
  let restingGap: CGFloat
  let restingHeight: CGFloat
  let reduceMotion: Bool

  init(
    progress: CGFloat,
    restingGap: CGFloat = OlloNotchGeometry.bottomFunctionDockSpacing,
    restingHeight: CGFloat = OlloNotchGeometry.bottomFunctionDockHeight,
    reduceMotion: Bool = false
  ) {
    self.progress = progress
    self.restingGap = restingGap
    self.restingHeight = restingHeight
    self.reduceMotion = reduceMotion
  }

  /// Distance from the main notch shell's bottom edge (`y = 0`) to the dock capsule's top edge.
  var gap: CGFloat {
    if reduceMotion { return restingGap }
    let p = Self.clamp(progress, min: 0, max: 1)
    if p <= Self.peelEndProgress {
      return Self.lerp(Self.tuckedStartGap, 0, Self.smoothstep(0, Self.peelEndProgress, p))
    }
    let u = (p - Self.peelEndProgress) / (1 - Self.peelEndProgress)
    return restingGap * Self.easeOutBack(u, overshoot: 0.85)
  }

  /// Continuous capsule height: swells out smoothly, stretches gently (+3 pt) while bridged,
  /// and cushions (-2 pt) as the capsule settles into its resting floating position.
  var dockHeight: CGFloat {
    if reduceMotion { return restingHeight }
    let p = Self.clamp(progress, min: 0, max: 1)
    let base = Self.lerp(Self.tuckedHeight, restingHeight, Self.smoothstep(0, 0.28, p))
    let pull = sin(Self.clamp((p - 0.16) / 0.42, min: 0, max: 1) * .pi) * 3.0
    let cushion = sin(Self.clamp((p - 0.56) / 0.36, min: 0, max: 1) * .pi) * 2.0
    return base + pull - cushion
  }

  /// Continuous capsule width flowing from a plump twin-blob lobe (~56% of resting width)
  /// to `targetWidth` with a gentle ~3.8 pt elastic liquid overshoot before settling cleanly.
  func dockWidth(targetWidth: CGFloat) -> CGFloat {
    let clampedTarget = max(restingHeight, targetWidth)
    if reduceMotion { return clampedTarget }
    let p = Self.clamp(progress, min: 0, max: 1)
    let startWidth = min(clampedTarget, max(84, clampedTarget * 0.56))
    let flow = Self.easeOutCubic(Self.clamp(p / 0.88, min: 0, max: 1))
    let overshoot = sin(Self.clamp((p - 0.58) / 0.42, min: 0, max: 1) * .pi) * 3.8
    return Self.lerp(startWidth, clampedTarget, flow) + overshoot
  }

  /// Gaussian blur radius driving the GPU metaball fusion field (clears smoothly to 0 after snap).
  var blurRadius: CGFloat {
    if reduceMotion { return 0 }
    let p = Self.clamp(progress, min: 0, max: 1)
    if p < 0.02 { return 0 }
    if p <= 0.46 { return Self.maxBlurRadius }
    return Self.lerp(Self.maxBlurRadius, 0, Self.smoothstep(0.46, 0.68, p))
  }

  /// Wide metaball tether capsule bridging the notch bottom slab (`y = 0`) and emerging dock pill.
  /// Coordinates are relative to `(centerX, notchBottomY)`.
  func bridgeRect(targetWidth: CGFloat) -> CGRect? {
    if reduceMotion { return nil }
    let p = Self.clamp(progress, min: 0, max: 1)
    guard p > 0.08, p < Self.bridgeEndProgress else { return nil }
    let t = Self.clamp((p - 0.18) / (Self.bridgeEndProgress - 0.18), min: 0, max: 1)
    let startBridgeW = max(32, targetWidth * 0.42)
    let bw = Self.lerp(startBridgeW, 10, pow(t, 1.15))
    let bh = max(14, gap + 16)
    return CGRect(x: -bw / 2, y: -8, width: bw, height: bh)
  }

  /// Opacity of the GPU metaball Canvas layer. Stays fully opaque until the crisp vector capsule
  /// reaches 1.0 (`0.56 -> 0.64`), then fades out cleanly (`0.64 -> 0.72`) to prevent any alpha dip.
  var metaballOpacity: Double {
    if reduceMotion { return 0 }
    let p = Self.clamp(progress, min: 0, max: 1)
    if p <= 0.01 { return 0 }
    let fadeIn = Self.smoothstep(0.01, 0.06, p)
    let fadeOut = 1 - Self.smoothstep(0.64, 0.72, p)
    return Double(fadeIn * fadeOut)
  }

  /// Opacity of the razor-sharp settled vector capsule (takes over seamlessly once separated).
  var vectorCapsuleOpacity: Double {
    if reduceMotion { return Double(Self.clamp(progress, min: 0, max: 1)) }
    return Double(Self.smoothstep(0.56, 0.64, progress))
  }

  /// Opacity of the interactive tab icons and active label inside the capsule.
  var contentOpacity: Double {
    if reduceMotion { return Double(Self.clamp(progress, min: 0, max: 1)) }
    return Double(Self.smoothstep(0.42, 0.78, progress))
  }

  /// Subtle scale-in for the tab row as the wide capsule finishes blooming.
  var contentScale: CGFloat {
    if reduceMotion { return 1 }
    let reveal = Self.smoothstep(0.38, 0.84, progress)
    return 0.90 + 0.10 * reveal
  }

  /// Soft optical blur on the tab row that clears to 0 once settled (and stays 0 when collapsed).
  var contentBlurRadius: CGFloat {
    if reduceMotion { return 0 }
    let p = Self.clamp(progress, min: 0, max: 1)
    if p <= 0.01 || p >= 0.86 { return 0 }
    return (1 - Self.smoothstep(0.42, 0.86, p)) * Self.maxContentBlurRadius
  }

  /// Soft drop shadow beneath the floating capsule once clear of the notch.
  var shadowOpacity: Double {
    if reduceMotion { return Double(Self.clamp(progress, min: 0, max: 1)) }
    return Double(Self.smoothstep(0.38, 0.74, progress))
  }

  var phase: Phase {
    if reduceMotion || progress <= 0.01 { return .hidden }
    let p = Self.clamp(progress, min: 0, max: 1)
    if p <= Self.peelEndProgress { return .peeling }
    if p < Self.bridgeEndProgress { return .bridging }
    if p < 0.99 { return .settling }
    return .settled
  }

  static func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
    Swift.min(Swift.max(value, lower), upper)
  }

  static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
    a + (b - a) * t
  }

  static func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
    guard edge1 > edge0 else { return x >= edge1 ? 1 : 0 }
    let t = clamp((x - edge0) / (edge1 - edge0), min: 0, max: 1)
    return t * t * (3 - 2 * t)
  }

  static func easeOutCubic(_ t: CGFloat) -> CGFloat {
    1 - pow(1 - clamp(t, min: 0, max: 1), 3)
  }

  static func easeOutBack(_ t: CGFloat, overshoot s: CGFloat = 0.85) -> CGFloat {
    let x = clamp(t, min: 0, max: 1) - 1
    return 1 + (s + 1) * x * x * x + s * x * x
  }
}

/// Native GPU SwiftUI `Canvas` rendering the Design 2 twin-blob metaball liquid silhouette and its
/// continuous outer dark-glass rim using dual-threshold `blur + alphaThreshold` passes.
/// All shapes are drawn strictly inside positive Canvas bounds to guarantee exact coordinate stability.
struct OlloLiquidMetaballCanvas: View {
  let kinematics: OlloLiquidDockKinematics
  let targetDockWidth: CGFloat
  let maxHalfWidth: CGFloat

  /// Internal vertical offset of the notch bottom edge (`y = 0` in dock coordinates) inside the Canvas.
  static let seamY: CGFloat = 44
  static let sideTrimPadding: CGFloat = 26

  var body: some View {
    let width = kinematics.dockWidth(targetWidth: targetDockWidth)
    let height = kinematics.dockHeight
    let visibleSpan = min(
      maxHalfWidth * 2,
      max(targetDockWidth + 48, OlloNotchGeometry.bottomFunctionDockWidth + 48)
    )
    let canvasWidth = visibleSpan + Self.sideTrimPadding * 2
    let canvasHeight = Self.seamY + OlloNotchGeometry.bottomFunctionDockFootprint + 24

    Canvas(opaque: false, rendersAsynchronously: false) { ctx, size in
      // Early-out with zero GPU filter work when collapsed or settled while keeping the view mounted
      // so SwiftUI never freshly inserts the Canvas mid-animation at a jumped target Y position.
      guard kinematics.metaballOpacity > 0.005 else { return }
      let cx = size.width * 0.5
      let blur = max(1.0, kinematics.blurRadius)

      func drawLiquidShapes(into layer: inout GraphicsContext) {
        // Notch bottom slab strictly inside positive Canvas coordinates [0...width, 0...seamY]
        let slab = CGRect(x: 0, y: 0, width: size.width, height: Self.seamY)
        layer.fill(Path(slab), with: .color(.black))

        // Plump peeling dock capsule
        let pillRect = CGRect(
          x: cx - width * 0.5,
          y: Self.seamY + kinematics.gap,
          width: width,
          height: height
        )
        layer.fill(Capsule(style: .continuous).path(in: pillRect), with: .color(.black))

        // Wide metaball bridge tether while still attached to the notch bottom
        if let bridge = kinematics.bridgeRect(targetWidth: targetDockWidth) {
          let shifted = CGRect(
            x: cx + bridge.minX,
            y: Self.seamY + bridge.minY,
            width: bridge.width,
            height: bridge.height
          )
          layer.fill(Capsule(style: .continuous).path(in: shifted), with: .color(.black))
        }
      }

      // 1. Unified outer glass rim (~0.8 pt continuous halo around the entire fused silhouette)
      var rimCtx = ctx
      rimCtx.addFilter(.alphaThreshold(min: 0.46, color: .white.opacity(0.12)))
      rimCtx.addFilter(.blur(radius: blur))
      rimCtx.drawLayer { layer in
        drawLiquidShapes(into: &layer)
      }

      // 2. Pure black liquid body covering the interior cleanly
      var bodyCtx = ctx
      bodyCtx.addFilter(.alphaThreshold(min: 0.50, color: .black))
      bodyCtx.addFilter(.blur(radius: blur))
      bodyCtx.drawLayer { layer in
        drawLiquidShapes(into: &layer)
      }
    }
    .frame(width: canvasWidth, height: canvasHeight)
    // Mask strictly below `mainContentRegion` (only 1.5 pt overlap over the notch bottom border)
    // and trim outer slab corners where the blur rounds off the horizontal ends.
    .mask(
      VStack(spacing: 0) {
        Color.clear.frame(height: Self.seamY - 1.5)
        Color.black.padding(.horizontal, Self.sideTrimPadding)
      }
    )
    .offset(y: -Self.seamY)
    .opacity(kinematics.metaballOpacity)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
