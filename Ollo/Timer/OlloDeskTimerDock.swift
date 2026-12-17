import CoreGraphics
import Foundation

extension OlloDeskTimerDockEdge {
  var isSide: Bool { self == .left || self == .right }

  var restingGap: CGFloat {
    isSide ? (OlloTimerDockContact.depth - OlloTimerDockContact.freeSize.width) / 2 : 0
  }

  /// Clearance is measured from the surface of the free capsule, not the cursor.
  func clearance(at center: CGPoint, in bounds: CGRect) -> CGFloat {
    switch self {
    case .left: center.x - bounds.minX - OlloTimerDockContact.freeSize.width / 2
    case .right: bounds.maxX - center.x - OlloTimerDockContact.freeSize.width / 2
    case .bottom: center.y - bounds.minY - OlloTimerDockContact.freeSize.height / 2
    case .floating: .infinity
    }
  }
}

/// Geometry in the direction normal to the bezel. The dial itself never scales.
struct OlloTimerDockContact: Equatable {
  static let freeSize = CGSize(width: 60, height: 36)
  static let depth: CGFloat = 36
  static let breakGap: CGFloat = 17

  var edge: OlloDeskTimerDockEdge = .floating
  var clearance: CGFloat = 0
  /// Remaining ink on each side of a broken connection, decaying independently of the pointer.
  var recoil: CGFloat = 0

  var pull: CGFloat {
    guard edge != .floating else { return 1 }
    let travel: CGFloat = edge.isSide ? 18 : 11
    let t = min(1, max(0, (clearance - edge.restingGap) / travel))
    return t * t * (3 - 2 * t)
  }

  var size: CGSize {
    switch edge {
    case .floating: Self.freeSize
    case .bottom: CGSize(width: 44 + 16 * pull, height: Self.depth)
    case .left, .right:
      // As the short side pulls free it first bulges across the direction of travel.
      CGSize(width: Self.depth + 24 * pull, height: 44 + 7 * sin(.pi * pull) - 8 * pull)
    }
  }

  var gap: CGFloat {
    max(0, clearance + (edge.isSide ? (Self.freeSize.width - size.width) / 2 : 0))
  }
}

/// AppKit screen coordinates. Docking and peeling have different thresholds so a slow
/// drag can hold a thin bridge without repeatedly snapping in and out of the bezel.
struct OlloTimerDockMotion {
  struct Target: Equatable {
    var center: CGPoint
    var edge: OlloDeskTimerDockEdge
  }

  private(set) var center: CGPoint
  private(set) var contact: OlloTimerDockContact

  init(at target: Target, in bounds: CGRect) {
    center = target.center
    contact = Self.contact(at: center, edge: target.edge, in: bounds)
  }

  private static func contact(
    at center: CGPoint, edge: OlloDeskTimerDockEdge, in bounds: CGRect
  ) -> OlloTimerDockContact {
    guard edge != .floating else { return OlloTimerDockContact() }
    return OlloTimerDockContact(edge: edge, clearance: edge.clearance(at: center, in: bounds))
  }

  private static func nearestEdge(to point: CGPoint, in bounds: CGRect) -> OlloDeskTimerDockEdge {
    [OlloDeskTimerDockEdge.left, .right, .bottom].min {
      $0.clearance(at: point, in: bounds) < $1.clearance(at: point, in: bounds)
    } ?? .floating
  }

  static func target(
    for point: CGPoint, in bounds: CGRect, previousEdge: OlloDeskTimerDockEdge,
    contactGap: CGFloat? = nil
  ) -> Target {
    let previousGap = previousEdge.clearance(at: point, in: bounds)
    let nearest = nearestEdge(to: point, in: bounds)
    let edge: OlloDeskTimerDockEdge
    if previousGap < OlloTimerDockContact.breakGap {
      edge = previousEdge
    } else if nearest.clearance(at: point, in: bounds) <= 7 {
      edge = nearest
    } else {
      edge = .floating
    }
    var target = settled(at: point, edge: edge, in: bounds)
    if edge == previousEdge && edge != .floating {
      // Keep the anchor on the bezel while sliding tangentially. A deliberate outward
      // pull stretches the connection until release or rupture.
      let offset = max(0, previousGap - (contactGap ?? edge.restingGap) - 3)
      switch edge {
      case .left: target.center.x += offset
      case .right: target.center.x -= offset
      case .bottom: target.center.y += offset
      case .floating: break
      }
    }
    return target
  }

  static func settled(at point: CGPoint, edge: OlloDeskTimerDockEdge, in bounds: CGRect) -> Target {
    let radius = OlloTimerDockContact.depth / 2
    let xInset: CGFloat = edge == .bottom ? 34 : 30
    let yInset: CGFloat = edge.isSide ? 34 : 18
    var center = CGPoint(
      x: min(max(bounds.minX + xInset, point.x), bounds.maxX - xInset),
      y: min(max(bounds.minY + yInset, point.y), bounds.maxY - 34)
    )
    switch edge {
    case .left: center.x = bounds.minX + radius
    case .right: center.x = bounds.maxX - radius
    case .bottom: center.y = bounds.minY + radius
    case .floating: break
    }
    return Target(center: center, edge: edge)
  }

  /// The short damping time lets the dial follow the hand. Limit only travel through
  /// the contact zone so a flick still shows the neck and its two retracting tips.
  @discardableResult
  mutating func advance(toward target: Target, in bounds: CGRect, elapsed: TimeInterval) -> Bool {
    let dt = min(max(elapsed, 0), 1.0 / 30)
    let follow = 1 - exp(-dt / 0.032)
    var next = CGPoint(
      x: center.x + (target.center.x - center.x) * follow,
      y: center.y + (target.center.y - center.y) * follow
    )
    let wasConnected = contact.edge != .floating && contact.recoil == 0
    let edge = wasConnected ? contact.edge : target.edge
    let captureGap: CGFloat = 11
    if edge != .floating {
      let oldGap = edge.clearance(at: center, in: bounds)
      let newGap = edge.clearance(at: next, in: bounds)
      let step = CGFloat(dt) * (edge.isSide ? 305 : 245)
      let limited: CGFloat
      if wasConnected {
        let lastNeck = OlloTimerDockContact.breakGap - 2
        // Screen-coordinate subtraction can round the sampled neck just below the threshold.
        let limit = oldGap < lastNeck - 0.01 ? lastNeck : OlloTimerDockContact.breakGap + 2
        limited = min(limit, oldGap + step, max(oldGap - step, newGap))
      } else {
        limited = oldGap > captureGap ? max(newGap, captureGap - step / 2) : newGap
      }
      switch edge {
      case .left: next.x += limited - newGap
      case .right: next.x -= limited - newGap
      case .bottom: next.y += limited - newGap
      case .floating: break
      }
    }
    if hypot(next.x - target.center.x, next.y - target.center.y) < 0.15 { next = target.center }
    center = next

    let currentGap = edge.clearance(at: center, in: bounds)
    // At a corner the next anchor can lie inside the old edge's release band. A
    // rapid reversal can also leave the free dial there before it has torn away.
    if center == target.center && target.edge != .floating {
      contact = Self.contact(at: center, edge: target.edge, in: bounds)
    } else if center != target.center
      && (currentGap <= captureGap || (wasConnected && currentGap < OlloTimerDockContact.breakGap))
    {
      contact = Self.contact(at: center, edge: edge, in: bounds)
    } else if wasConnected || contact.recoil > 0 {
      let recoil = wasConnected ? 1 : max(0, contact.recoil - CGFloat(dt / 0.105))
      let gap = contact.edge.clearance(at: center, in: bounds)
      contact =
        recoil > 0 && gap > 0
        ? OlloTimerDockContact(edge: contact.edge, clearance: gap, recoil: recoil)
        : OlloTimerDockContact()
    }
    return center == target.center && contact.recoil == 0 && contact.edge == target.edge
  }
}

/// The window is only a transparent host. Its origin is never the drag anchor.
struct OlloTimerBarLayout: Equatable {
  var center: CGPoint
  var contact: OlloTimerDockContact
  var expandsLeft: Bool
  var isDragging: Bool

  func interactiveRect(stripWidth: CGFloat) -> CGRect {
    let size = contact.size
    // Include the close badge above the pill, but leave the rest of the panel click-through.
    return CGRect(
      x: center.x - size.width / 2 - (expandsLeft ? stripWidth : 0) - 4,
      y: center.y - size.height / 2 - 4,
      width: size.width + stripWidth + 8, height: size.height + 4
    )
  }

  static func frameAndLayout(
    for motion: OlloTimerDockMotion, in bounds: CGRect, dragging: Bool
  ) -> (frame: CGRect, layout: Self) {
    let center = motion.center
    let size = CGSize(width: min(940, bounds.width), height: min(180, bounds.height))
    let frame = CGRect(
      x: min(max(bounds.minX, (center.x - size.width / 2).rounded()), bounds.maxX - size.width),
      y: min(max(bounds.minY, (center.y - size.height / 2).rounded()), bounds.maxY - size.height),
      width: size.width, height: size.height
    )
    let layout = Self(
      center: CGPoint(x: center.x - frame.minX, y: frame.maxY - center.y),
      contact: motion.contact, expandsLeft: center.x > bounds.midX, isDragging: dragging
    )
    return (frame, layout)
  }
}
