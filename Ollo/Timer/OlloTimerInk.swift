import SwiftUI

/// A single opaque contour. At rest the neck becomes the flat side of the dock,
/// with two concave fillets that run tangent to the bezel.
struct OlloSideBlobEdgeShape: Shape {
  let contact: OlloTimerDockContact

  func path(in rect: CGRect) -> Path {
    guard rect.width > 0, rect.height > 0 else { return Path() }
    guard contact.edge != .floating else { return Capsule().path(in: rect) }
    let bottom = contact.edge == .bottom
    let w = bottom ? rect.height : rect.width
    let h = (bottom ? rect.width : rect.height) / 2
    let wall = w + contact.gap
    let radius = min(w / 2, h, 13 + 5 * contact.pull)
    let k = CGFloat(0.68) - 0.128 * contact.pull
    // Draw the right edge once, then mirror or rotate the coordinate system.
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      switch contact.edge {
      case .bottom: CGPoint(x: rect.midX - y, y: rect.minY + x)
      case .left: CGPoint(x: rect.maxX - x, y: rect.midY + y)
      default: CGPoint(x: rect.minX + x, y: rect.midY + y)
      }
    }
    var path = Path()
    if contact.recoil > 0 {
      path.addPath(Capsule().path(in: rect))
      let amount = contact.recoil * contact.recoil
      let tip = min(7 * amount, contact.gap * 0.40)
      let shoulder = 12 * contact.recoil
      // Use a consistent winding with the capsule even when reflecting the left side.
      let sign: CGFloat = contact.edge == .left ? -1 : 1
      path.move(to: p(w - 8, -sign * shoulder))
      path.addCurve(
        to: p(w + tip, 0), control1: p(w + 1, -sign * tip * 0.23),
        control2: p(w + tip, -sign * tip * 0.52))
      path.addCurve(
        to: p(w - 8, sign * shoulder), control1: p(w + tip, sign * tip * 0.52),
        control2: p(w + 1, sign * tip * 0.23))
      path.closeSubpath()
      path.move(to: p(wall, -shoulder))
      path.addCurve(
        to: p(wall - tip, 0), control1: p(wall, -tip * 0.22), control2: p(wall - tip, -tip * 0.6))
      path.addCurve(
        to: p(wall, shoulder), control1: p(wall - tip, tip * 0.6), control2: p(wall, tip * 0.22))
      path.closeSubpath()
      return path
    }

    let stretch = min(1, contact.gap / OlloTimerDockContact.breakGap)
    let tuck = bottom ? contact.pull : contact.pull * contact.pull
    let neck =
      2 + (h - 2) * pow(1 - stretch, 1.6) * (1 - tuck)
      + (bottom ? 9 : 4) * tuck * (1 - stretch)
    let flare = 6 + 4 * contact.pull
    let waistX = wall - max(4, (1 - contact.pull) * 8 + contact.gap * 0.42)
    let shoulderX = w - min(w / 2, 11 + 7 * contact.pull)
    let span = waistX - shoulderX
    let footX = waistX + (wall - waistX) * 0.78
    let shoulderHandle = bottom ? min(span * 0.82, 15) : span * 0.53
    let neckHandle = bottom ? span * 0.2 : span * 0.38
    path.move(to: p(0, radius - h))
    path.addCurve(
      to: p(radius, -h), control1: p(0, radius - h - k * radius),
      control2: p(radius - k * radius, -h))
    path.addLine(to: p(shoulderX, -h))
    path.addCurve(
      to: p(waistX, -neck), control1: p(shoulderX + shoulderHandle, -h),
      control2: p(waistX - neckHandle, -neck))
    path.addCurve(
      to: p(wall, -neck - flare), control1: p(footX, -neck), control2: p(wall, -neck - 0.23 * flare)
    )
    path.addLine(to: p(wall, neck + flare))
    path.addCurve(
      to: p(waistX, neck), control1: p(wall, neck + 0.23 * flare), control2: p(footX, neck))
    path.addCurve(
      to: p(shoulderX, h), control1: p(waistX - neckHandle, neck),
      control2: p(shoulderX + shoulderHandle, h))
    path.addLine(to: p(radius, h))
    path.addCurve(
      to: p(0, h - radius), control1: p(radius - k * radius, h),
      control2: p(0, h - radius + k * radius))
    path.closeSubpath()
    return path
  }
}

/// The grip tracks the pointer until the duration limit. Beyond it the resistance
/// increases continuously, with at most ten more points of travel.
enum OlloTimerStretchKinematics {
  static func width(forDragDelta dx: CGFloat) -> CGFloat {
    let limit = OlloDeskTimerStore.maxStretchDelta
    guard dx > limit else { return max(0, dx) }
    let excess = dx - limit
    let travel: CGFloat = 10
    return limit + travel * (excess / (travel + excess))
  }

  /// Soft onset and saturation keep small adjustments and reversals near the limit calm.
  static func tension(forWidth width: CGFloat) -> CGFloat {
    let pull = min(1, max(0, width / OlloDeskTimerStore.maxStretchDelta))
    return OlloLiquidDockKinematics.smoothstep(0, 1, pull / (0.75 + 0.25 * pull))
  }

  static let tracking = Animation.interactiveSpring(
    response: 0.14, dampingFraction: 1, blendDuration: 0)
  static let recovery = Animation.spring(response: 0.28, dampingFraction: 1, blendDuration: 0)
}

/// Only the ink lags behind the hand. Layout, the grip and the time update immediately.
struct OlloTimerStretchInk: View {
  let stretchWidth: CGFloat
  let labelWidth: CGFloat
  var isTracking = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var tension: CGFloat = 0

  var body: some View {
    OlloElasticStretchCapsule(tension: reduceMotion ? 0 : tension, labelWidth: labelWidth)
      .fill(.black)
      .onChange(of: stretchWidth, initial: true) { previous, width in
        let response =
          isTracking ? OlloTimerStretchKinematics.tracking : OlloTimerStretchKinematics.recovery
        withAnimation(reduceMotion || previous == width ? nil : response) {
          tension = OlloTimerStretchKinematics.tension(forWidth: width)
        }
      }
  }
}

/// Full-height ends protect the label and grip. As the ink thins, the narrowest
/// point drifts toward the pulling hand. Equal handles there keep the curvature continuous.
struct OlloElasticStretchCapsule: Shape {
  var tension: CGFloat
  let labelWidth: CGFloat

  var animatableData: CGFloat {
    get { tension }
    set { tension = newValue }
  }

  func path(in rect: CGRect) -> Path {
    guard rect.width > 0, rect.height > 0 else { return Path() }
    let r = min(rect.height, rect.width) / 2
    let left = rect.minX + r
    let right = rect.maxX - r
    let start = max(left, rect.minX + labelWidth)
    let end = right - 5
    let span = end - start
    let load = min(1, max(0, tension))
    // Retain at least 60% of the body. Limit the slope when the hand quickly doubles back.
    let pinch = min(r * 0.4 * load, span * 0.08)
    guard pinch > 0 else { return Capsule().path(in: rect) }
    let waist = start + span * (0.5 + 0.09 * load)
    let shoulder = (waist - start) * 0.34
    let tip = (end - waist) * 0.34
    let tangent = (end - waist) * 0.48
    let top = rect.minY
    let bottom = rect.maxY
    var path = Path()
    path.move(to: CGPoint(x: left, y: top))
    path.addLine(to: CGPoint(x: start, y: top))
    path.addCurve(
      to: CGPoint(x: waist, y: top + pinch),
      control1: CGPoint(x: start + shoulder, y: top),
      control2: CGPoint(x: waist - tangent, y: top + pinch))
    path.addCurve(
      to: CGPoint(x: end, y: top),
      control1: CGPoint(x: waist + tangent, y: top + pinch),
      control2: CGPoint(x: end - tip, y: top))
    path.addLine(to: CGPoint(x: right, y: top))
    path.addArc(
      center: CGPoint(x: right, y: rect.midY), radius: r,
      startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
    path.addLine(to: CGPoint(x: end, y: bottom))
    path.addCurve(
      to: CGPoint(x: waist, y: bottom - pinch),
      control1: CGPoint(x: end - tip, y: bottom),
      control2: CGPoint(x: waist + tangent, y: bottom - pinch))
    path.addCurve(
      to: CGPoint(x: start, y: bottom),
      control1: CGPoint(x: waist - tangent, y: bottom - pinch),
      control2: CGPoint(x: start + shoulder, y: bottom))
    path.addLine(to: CGPoint(x: left, y: bottom))
    path.addArc(
      center: CGPoint(x: left, y: rect.midY), radius: r,
      startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
    path.closeSubpath()
    return path
  }
}

/// One clock drives the emerging pill and its neck, including the reverse merge.
struct OlloTimerPeelKinematics: Equatable {
  var progress: CGFloat
  let pillHeight: CGFloat
  var targetWidth: CGFloat
  let gap: CGFloat
  let reduceMotion: Bool

  private func phase(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
    OlloLiquidDockKinematics.smoothstep(start, end, progress)
  }

  var separationDistance: CGFloat {
    let full = pillHeight + gap
    if reduceMotion { return full }
    return full * phase(0, 0.82) + 1.6 * (phase(0.58, 0.78) - phase(0.78, 1))
  }

  var capsuleWidth: CGFloat {
    if reduceMotion { return targetWidth }
    return pillHeight + (targetWidth - pillHeight) * phase(0, 0.73)
  }

  var neckThickness: CGFloat {
    guard !reduceMotion, progress < 0.69 else { return 0 }
    return pillHeight * (1 - 0.91 * phase(0.17, 0.72))
  }

  var recoil: CGFloat {
    guard !reduceMotion, progress >= 0.69 else { return 0 }
    return 1 - phase(0.69, 0.94)
  }

  var contentOpacity: Double {
    Double(reduceMotion ? progress : phase(0.42, 0.81))
  }
}

/// The two lobes are solid throughout the peel. Only the ink between them separates.
struct OlloTimerInkBridge: Shape {
  let neck: CGFloat
  let recoil: CGFloat

  func path(in rect: CGRect) -> Path {
    guard rect.width > 0, rect.height > 0 else { return Path() }
    let r = rect.height / 2
    let x = rect.midX
    let y = rect.midY
    let dx = rect.width * 0.22
    var path = Path()
    if neck > 0 {
      let t = neck / 2
      path.move(to: CGPoint(x: rect.minX, y: y - r))
      path.addCurve(
        to: CGPoint(x: x, y: y - t), control1: CGPoint(x: rect.minX + dx, y: y - r),
        control2: CGPoint(x: x - dx * 0.65, y: y - t))
      path.addCurve(
        to: CGPoint(x: rect.maxX, y: y - r), control1: CGPoint(x: x + dx * 0.65, y: y - t),
        control2: CGPoint(x: rect.maxX - dx, y: y - r))
      path.addLine(to: CGPoint(x: rect.maxX, y: y + r))
      path.addCurve(
        to: CGPoint(x: x, y: y + t), control1: CGPoint(x: rect.maxX - dx, y: y + r),
        control2: CGPoint(x: x + dx * 0.65, y: y + t))
      path.addCurve(
        to: CGPoint(x: rect.minX, y: y + r), control1: CGPoint(x: x - dx * 0.65, y: y + t),
        control2: CGPoint(x: rect.minX + dx, y: y + r))
      path.closeSubpath()
    } else if recoil > 0 {
      for sign: CGFloat in [-1, 1] {
        let start = x + sign * (rect.width / 2 - r)
        let tip = start - sign * max(0, rect.width / 2 - r - 0.7) * recoil
        path.move(to: CGPoint(x: start + sign * 6, y: y - 12))
        path.addCurve(
          to: CGPoint(x: tip, y: y), control1: CGPoint(x: start, y: y - 4),
          control2: CGPoint(x: tip, y: y - 3))
        path.addCurve(
          to: CGPoint(x: start + sign * 6, y: y + 12), control1: CGPoint(x: tip, y: y + 3),
          control2: CGPoint(x: start, y: y + 4))
        path.closeSubpath()
      }
    }
    return path
  }
}
