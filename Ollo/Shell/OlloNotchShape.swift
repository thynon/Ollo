import SwiftUI

struct OlloNotchShape: Shape {
  /// Top concave flare span (pt) matching Apple's bezel-to-notch transition.
  var topRadius: CGFloat = 6
  /// Visual bottom continuous corner radius (pt), matching the ~10 pt physical MacBook notch.
  var bottomRadius: CGFloat = 10

  /// Apple-style continuous corner (squircle) Bezier constants:
  /// curves start ~1.28× the visual radius from the vertex with a 0.723 handle ratio
  /// so curvature ramps smoothly from the straight edge instead of snapping to a circle.
  private static let continuousLeadIn: CGFloat = 1.28
  private static let continuousHandleRatio: CGFloat = 0.723

  var animatableData: AnimatablePair<CGFloat, CGFloat> {
    get { AnimatablePair(topRadius, bottomRadius) }
    set {
      topRadius = newValue.first
      bottomRadius = newValue.second
    }
  }

  func path(in rect: CGRect) -> Path {
    let upper = min(topRadius, min(rect.width, rect.height) / 2)
    let leftX = rect.minX + upper
    let rightX = rect.maxX - upper
    let bodyWidth = max(0, rightX - leftX)
    let availableBottomHeight = max(0, rect.height - upper)
    let lower = min(
      bottomRadius * Self.continuousLeadIn,
      min(bodyWidth / 2, availableBottomHeight)
    )

    let upperHandle = upper * Self.continuousHandleRatio
    let upperInset = upper - upperHandle
    let lowerInset = lower * (1 - Self.continuousHandleRatio)

    var path = Path()

    // Top edge spanning the full flared width, then sweeping into the notch side
    // with a continuous concave curve.
    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    path.addCurve(
      to: CGPoint(x: rightX, y: rect.minY + upper),
      control1: CGPoint(x: rect.maxX - upperHandle, y: rect.minY),
      control2: CGPoint(x: rightX, y: rect.minY + upperInset)
    )

    // Right side and bottom-right continuous convex corner.
    path.addLine(to: CGPoint(x: rightX, y: rect.maxY - lower))
    path.addCurve(
      to: CGPoint(x: rightX - lower, y: rect.maxY),
      control1: CGPoint(x: rightX, y: rect.maxY - lowerInset),
      control2: CGPoint(x: rightX - lowerInset, y: rect.maxY)
    )

    // Bottom edge and bottom-left continuous convex corner.
    path.addLine(to: CGPoint(x: leftX + lower, y: rect.maxY))
    path.addCurve(
      to: CGPoint(x: leftX, y: rect.maxY - lower),
      control1: CGPoint(x: leftX + lowerInset, y: rect.maxY),
      control2: CGPoint(x: leftX, y: rect.maxY - lowerInset)
    )

    // Left side and top-left continuous concave corner back to the bezel edge.
    path.addLine(to: CGPoint(x: leftX, y: rect.minY + upper))
    path.addCurve(
      to: CGPoint(x: rect.minX, y: rect.minY),
      control1: CGPoint(x: leftX, y: rect.minY + upperInset),
      control2: CGPoint(x: rect.minX + upperHandle, y: rect.minY)
    )
    path.closeSubpath()
    return path
  }
}
