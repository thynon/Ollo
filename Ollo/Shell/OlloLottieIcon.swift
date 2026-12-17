import SwiftUI

enum OlloLottieIconName: String, CaseIterable, Hashable {
  case home
  case file
  case agent
  case settings

  var resourceName: String { rawValue }
}

// MARK: - Lottie JSON Model

struct OlloLottieAnimation: Decodable {
  let fr: Double
  let ip: Double
  let op: Double
  let w: Double
  let h: Double
  let nm: String?
  let layers: [OlloLottieLayer]

  var duration: Double {
    guard fr > 0 else { return 0.6 }
    return max(0.01, (op - ip) / fr)
  }

  var restingFrame: Double {
    max(ip, op - 1)
  }
}

struct OlloLottieLayer: Decodable {
  let ty: Int
  let nm: String?
  let ks: OlloLottieTransform?
  let shapes: [OlloLottieShapeItem]?
  let hd: Bool?
}

struct OlloLottieTransform: Decodable {
  let p: OlloLottieAnimatableVec2?
  let a: OlloLottieAnimatableVec2?
  let s: OlloLottieAnimatableVec2?
  let r: OlloLottieAnimatableScalar?
  let o: OlloLottieAnimatableScalar?
}

struct OlloLottieShapeItem: Decodable {
  let ty: String
  let nm: String?
  let hd: Bool?

  // Group ("gr")
  let it: [OlloLottieShapeItem]?

  // Path ("sh")
  let ks: OlloLottieAnimatablePath?

  // Ellipse ("el") & Transform ("tr")
  let p: OlloLottieAnimatableVec2?
  let s: OlloLottieAnimatableVec2?
  let a: OlloLottieAnimatableVec2?

  // Stroke ("st") & Fill ("fl") & Transform ("tr")
  let w: OlloLottieAnimatableScalar?
  let o: OlloLottieAnimatableScalar?
  let lc: Int?
  let lj: Int?
  let ml: Double?

  // Transform rotation ("tr") or Fill rule ("fl")
  let rTransform: OlloLottieAnimatableScalar?
  let fillRule: Int?

  private enum CodingKeys: String, CodingKey {
    case ty, nm, hd, it, ks, p, s, a, w, o, lc, lj, ml, r
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    ty = try container.decode(String.self, forKey: .ty)
    nm = try container.decodeIfPresent(String.self, forKey: .nm)
    hd = try container.decodeIfPresent(Bool.self, forKey: .hd)
    it = try container.decodeIfPresent([OlloLottieShapeItem].self, forKey: .it)
    ks = try container.decodeIfPresent(OlloLottieAnimatablePath.self, forKey: .ks)
    p = try container.decodeIfPresent(OlloLottieAnimatableVec2.self, forKey: .p)
    s = try container.decodeIfPresent(OlloLottieAnimatableVec2.self, forKey: .s)
    a = try container.decodeIfPresent(OlloLottieAnimatableVec2.self, forKey: .a)
    w = try container.decodeIfPresent(OlloLottieAnimatableScalar.self, forKey: .w)
    o = try container.decodeIfPresent(OlloLottieAnimatableScalar.self, forKey: .o)
    lc = try container.decodeIfPresent(Int.self, forKey: .lc)
    lj = try container.decodeIfPresent(Int.self, forKey: .lj)
    ml = try container.decodeIfPresent(Double.self, forKey: .ml)

    if ty == "fl" {
      fillRule = try container.decodeIfPresent(Int.self, forKey: .r)
      rTransform = nil
    } else if ty == "tr" {
      rTransform = try container.decodeIfPresent(OlloLottieAnimatableScalar.self, forKey: .r)
      fillRule = nil
    } else {
      fillRule = nil
      rTransform = nil
    }
  }
}

struct OlloLottieBezierHandle: Decodable {
  let x: Double
  let y: Double

  private enum CodingKeys: String, CodingKey {
    case x, y
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    if let arr = try? container.decode([Double].self, forKey: .x) {
      x = arr.first ?? 0
    } else {
      x = (try? container.decode(Double.self, forKey: .x)) ?? 0
    }
    if let arr = try? container.decode([Double].self, forKey: .y) {
      y = arr.first ?? 0
    } else {
      y = (try? container.decode(Double.self, forKey: .y)) ?? 0
    }
  }
}

struct OlloLottieScalarKeyframe: Decodable {
  let t: Double
  let s: [Double]?
  let e: [Double]?
  let o: OlloLottieBezierHandle?
  let i: OlloLottieBezierHandle?
  let h: Int?
}

struct OlloLottieAnimatableScalar: Decodable {
  let staticValue: Double
  let keyframes: [OlloLottieScalarKeyframe]

  private enum CodingKeys: String, CodingKey {
    case a, k
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let animated = (try? container.decode(Int.self, forKey: .a)) ?? 0
    if animated == 1, let kfs = try? container.decode([OlloLottieScalarKeyframe].self, forKey: .k) {
      keyframes = kfs
      staticValue = kfs.first?.s?.first ?? 0
    } else if let val = try? container.decode(Double.self, forKey: .k) {
      staticValue = val
      keyframes = []
    } else if let arr = try? container.decode([Double].self, forKey: .k) {
      staticValue = arr.first ?? 0
      keyframes = []
    } else {
      staticValue = 0
      keyframes = []
    }
  }

  func value(at frame: Double) -> Double {
    guard !keyframes.isEmpty else { return staticValue }
    if frame <= keyframes[0].t {
      return keyframes[0].s?.first ?? staticValue
    }
    for idx in 0..<(keyframes.count - 1) {
      let current = keyframes[idx]
      let next = keyframes[idx + 1]
      if frame < next.t {
        let start = current.s?.first ?? staticValue
        if current.h == 1 { return start }
        let end = current.e?.first ?? next.s?.first ?? start
        let span = max(1e-6, next.t - current.t)
        let u = (frame - current.t) / span
        let eased = OlloLottieEasing.ease(u, outHandle: current.o, inHandle: current.i)
        return start + (end - start) * eased
      }
    }
    let last = keyframes[keyframes.count - 1]
    return last.s?.first ?? last.e?.first ?? staticValue
  }
}

struct OlloLottieAnimatableVec2: Decodable {
  let staticValue: CGPoint
  let keyframes: [OlloLottieScalarKeyframe]

  private enum CodingKeys: String, CodingKey {
    case a, k
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let animated = (try? container.decode(Int.self, forKey: .a)) ?? 0
    if animated == 1, let kfs = try? container.decode([OlloLottieScalarKeyframe].self, forKey: .k) {
      keyframes = kfs
      let first = kfs.first?.s ?? [0, 0]
      staticValue = CGPoint(
        x: first.count > 0 ? first[0] : 0,
        y: first.count > 1 ? first[1] : 0
      )
    } else if let arr = try? container.decode([Double].self, forKey: .k) {
      staticValue = CGPoint(
        x: arr.count > 0 ? arr[0] : 0,
        y: arr.count > 1 ? arr[1] : 0
      )
      keyframes = []
    } else {
      staticValue = .zero
      keyframes = []
    }
  }

  func value(at frame: Double) -> CGPoint {
    guard !keyframes.isEmpty else { return staticValue }
    if frame <= keyframes[0].t {
      return Self.point(from: keyframes[0].s, fallback: staticValue)
    }
    for idx in 0..<(keyframes.count - 1) {
      let current = keyframes[idx]
      let next = keyframes[idx + 1]
      if frame < next.t {
        let start = Self.point(from: current.s, fallback: staticValue)
        if current.h == 1 { return start }
        let end = Self.point(from: current.e ?? next.s, fallback: start)
        let span = max(1e-6, next.t - current.t)
        let u = (frame - current.t) / span
        let eased = OlloLottieEasing.ease(u, outHandle: current.o, inHandle: current.i)
        return CGPoint(
          x: start.x + (end.x - start.x) * eased,
          y: start.y + (end.y - start.y) * eased
        )
      }
    }
    let last = keyframes[keyframes.count - 1]
    return Self.point(from: last.s ?? last.e, fallback: staticValue)
  }

  private static func point(from values: [Double]?, fallback: CGPoint) -> CGPoint {
    guard let values, values.count >= 2 else { return fallback }
    return CGPoint(x: values[0], y: values[1])
  }
}

struct OlloLottieBezierShape: Decodable {
  let v: [[Double]]
  let i: [[Double]]
  let o: [[Double]]
  let c: Bool?

  func toPath() -> Path {
    var path = Path()
    let count = v.count
    guard count > 0 else { return path }

    let first = CGPoint(x: v[0][0], y: v[0][1])
    path.move(to: first)

    let closed = c ?? false
    let segmentCount = closed ? count : max(0, count - 1)
    for idx in 0..<segmentCount {
      let nextIdx = (idx + 1) % count
      let p0 = CGPoint(x: v[idx][0], y: v[idx][1])
      let p1 = CGPoint(x: v[nextIdx][0], y: v[nextIdx][1])
      let outT = idx < o.count && o[idx].count >= 2 ? CGPoint(x: o[idx][0], y: o[idx][1]) : .zero
      let inT =
        nextIdx < i.count && i[nextIdx].count >= 2
        ? CGPoint(x: i[nextIdx][0], y: i[nextIdx][1]) : .zero

      let c1 = CGPoint(x: p0.x + outT.x, y: p0.y + outT.y)
      let c2 = CGPoint(x: p1.x + inT.x, y: p1.y + inT.y)
      path.addCurve(to: p1, control1: c1, control2: c2)
    }

    if closed {
      path.closeSubpath()
    }
    return path
  }

  static func interpolate(
    from start: OlloLottieBezierShape,
    to end: OlloLottieBezierShape,
    t: Double
  ) -> OlloLottieBezierShape {
    guard start.v.count == end.v.count,
      start.i.count == end.i.count,
      start.o.count == end.o.count
    else {
      return t < 0.5 ? start : end
    }

    func lerpPoints(_ a: [[Double]], _ b: [[Double]]) -> [[Double]] {
      zip(a, b).map { pA, pB in
        guard pA.count >= 2, pB.count >= 2 else { return pA }
        return [
          pA[0] + (pB[0] - pA[0]) * t,
          pA[1] + (pB[1] - pA[1]) * t,
        ]
      }
    }

    return OlloLottieBezierShape(
      v: lerpPoints(start.v, end.v),
      i: lerpPoints(start.i, end.i),
      o: lerpPoints(start.o, end.o),
      c: start.c ?? end.c
    )
  }
}

struct OlloLottiePathKeyframe: Decodable {
  let t: Double
  let s: [OlloLottieBezierShape]?
  let e: [OlloLottieBezierShape]?
  let o: OlloLottieBezierHandle?
  let i: OlloLottieBezierHandle?
  let h: Int?
}

struct OlloLottieAnimatablePath: Decodable {
  let staticShape: OlloLottieBezierShape?
  let keyframes: [OlloLottiePathKeyframe]

  private enum CodingKeys: String, CodingKey {
    case a, k
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let animated = (try? container.decode(Int.self, forKey: .a)) ?? 0
    if animated == 1, let kfs = try? container.decode([OlloLottiePathKeyframe].self, forKey: .k) {
      keyframes = kfs
      staticShape = kfs.first?.s?.first
    } else if let shape = try? container.decode(OlloLottieBezierShape.self, forKey: .k) {
      staticShape = shape
      keyframes = []
    } else {
      staticShape = nil
      keyframes = []
    }
  }

  func shape(at frame: Double) -> OlloLottieBezierShape? {
    guard !keyframes.isEmpty else { return staticShape }
    if frame <= keyframes[0].t {
      return keyframes[0].s?.first ?? staticShape
    }
    for idx in 0..<(keyframes.count - 1) {
      let current = keyframes[idx]
      let next = keyframes[idx + 1]
      if frame < next.t {
        guard let start = current.s?.first else { return staticShape }
        if current.h == 1 { return start }
        let end = current.e?.first ?? next.s?.first ?? start
        let span = max(1e-6, next.t - current.t)
        let u = (frame - current.t) / span
        let eased = OlloLottieEasing.ease(u, outHandle: current.o, inHandle: current.i)
        return OlloLottieBezierShape.interpolate(from: start, to: end, t: eased)
      }
    }
    let last = keyframes[keyframes.count - 1]
    return last.s?.first ?? last.e?.first ?? staticShape
  }
}

// MARK: - Cubic-Bezier Easing

enum OlloLottieEasing {
  static func ease(
    _ x: Double,
    outHandle: OlloLottieBezierHandle?,
    inHandle: OlloLottieBezierHandle?
  ) -> Double {
    let clamped = min(1, max(0, x))
    guard let o = outHandle, let i = inHandle else { return clamped }
    return cubicBezierY(forX: clamped, x1: o.x, y1: o.y, x2: i.x, y2: i.y)
  }

  static func cubicBezierY(
    forX x: Double,
    x1: Double,
    y1: Double,
    x2: Double,
    y2: Double
  ) -> Double {
    if x <= 0 { return 0 }
    if x >= 1 { return 1 }

    func sample(_ a: Double, _ b: Double, _ t: Double) -> Double {
      let inv = 1 - t
      return 3 * inv * inv * t * a + 3 * inv * t * t * b + t * t * t
    }

    func derivative(_ a: Double, _ b: Double, _ t: Double) -> Double {
      let inv = 1 - t
      return 3 * inv * inv * a + 6 * inv * t * (b - a) + 3 * t * t * (1 - b)
    }

    var t = x
    for _ in 0..<8 {
      let currentX = sample(x1, x2, t) - x
      if abs(currentX) < 1e-6 {
        return sample(y1, y2, t)
      }
      let d = derivative(x1, x2, t)
      if abs(d) < 1e-6 { break }
      t = min(1, max(0, t - currentX / d))
    }

    // Bisection fallback for steep curves
    var low = 0.0
    var high = 1.0
    t = x
    for _ in 0..<12 {
      let currentX = sample(x1, x2, t)
      if abs(currentX - x) < 1e-6 { break }
      if currentX < x {
        low = t
      } else {
        high = t
      }
      t = 0.5 * (low + high)
    }
    return sample(y1, y2, t)
  }
}

// MARK: - Animation Cache & Loader

enum OlloLottieIconStore {
  private static var cache: [OlloLottieIconName: OlloLottieAnimation] = [:]
  private static let lock = NSLock()

  static func animation(for name: OlloLottieIconName, bundle: Bundle = .main) -> OlloLottieAnimation?
  {
    lock.lock()
    if let cached = cache[name] {
      lock.unlock()
      return cached
    }
    lock.unlock()

    let url =
      bundle.url(forResource: name.resourceName, withExtension: "json")
      ?? bundle.url(forResource: name.resourceName, withExtension: "json", subdirectory: "LottieIcons")
      ?? bundle.url(
        forResource: name.resourceName,
        withExtension: "json",
        subdirectory: "Resources/LottieIcons"
      )

    guard let url,
      let data = try? Data(contentsOf: url),
      let decoded = try? JSONDecoder().decode(OlloLottieAnimation.self, from: data)
    else {
      return nil
    }

    lock.lock()
    cache[name] = decoded
    lock.unlock()
    return decoded
  }
}

// MARK: - Vector Renderer

enum OlloLottieRenderer {
  static func render(
    animation: OlloLottieAnimation,
    at frame: Double,
    in context: inout GraphicsContext,
    size: CGSize,
    tint: Color
  ) {
    guard animation.w > 0, animation.h > 0 else { return }
    let scale = min(size.width / animation.w, size.height / animation.h)
    let offsetX = (size.width - animation.w * scale) * 0.5
    let offsetY = (size.height - animation.h * scale) * 0.5

    var rootContext = context
    rootContext.translateBy(x: offsetX, y: offsetY)
    rootContext.scaleBy(x: scale, y: scale)

    for layer in animation.layers.reversed() where layer.ty == 4 && layer.hd != true {
      var layerContext = rootContext
      if let ks = layer.ks {
        applyTransform(
          position: ks.p?.value(at: frame) ?? .zero,
          anchor: ks.a?.value(at: frame) ?? .zero,
          scale: ks.s?.value(at: frame) ?? CGPoint(x: 100, y: 100),
          rotationDegrees: ks.r?.value(at: frame) ?? 0,
          opacityPercent: ks.o?.value(at: frame) ?? 100,
          to: &layerContext
        )
      }
      if let shapes = layer.shapes {
        renderItems(shapes, at: frame, in: &layerContext, tint: tint)
      }
    }
  }

  private static func renderItems(
    _ items: [OlloLottieShapeItem],
    at frame: Double,
    in context: inout GraphicsContext,
    tint: Color
  ) {
    var localContext = context

    // Apply group transform ("tr") first to establish this group's coordinate space
    if let transformItem = items.first(where: { $0.ty == "tr" }) {
      applyTransform(
        position: transformItem.p?.value(at: frame) ?? .zero,
        anchor: transformItem.a?.value(at: frame) ?? .zero,
        scale: transformItem.s?.value(at: frame) ?? CGPoint(x: 100, y: 100),
        rotationDegrees: transformItem.rTransform?.value(at: frame) ?? 0,
        opacityPercent: transformItem.o?.value(at: frame) ?? 100,
        to: &localContext
      )
    }

    var accumulatedPath = Path()
    var hasGeometry = false

    for item in items where item.hd != true {
      switch item.ty {
      case "gr":
        if let children = item.it {
          renderItems(children, at: frame, in: &localContext, tint: tint)
        }

      case "sh":
        if let bezier = item.ks?.shape(at: frame) {
          accumulatedPath.addPath(bezier.toPath())
          hasGeometry = true
        }

      case "el":
        let center = item.p?.value(at: frame) ?? .zero
        let ellipseSize = item.s?.value(at: frame) ?? .zero
        let rect = CGRect(
          x: center.x - ellipseSize.x * 0.5,
          y: center.y - ellipseSize.y * 0.5,
          width: ellipseSize.x,
          height: ellipseSize.y
        )
        accumulatedPath.addPath(Path(ellipseIn: rect))
        hasGeometry = true

      case "fl":
        guard hasGeometry else { continue }
        let opacity = max(0, min(1, (item.o?.value(at: frame) ?? 100) / 100))
        let eoFill = item.fillRule == 2
        localContext.fill(
          accumulatedPath,
          with: .color(tint.opacity(opacity)),
          style: FillStyle(eoFill: eoFill, antialiased: true)
        )

      case "st":
        guard hasGeometry else { continue }
        let strokeWidth = max(0, item.w?.value(at: frame) ?? 1.5)
        let opacity = max(0, min(1, (item.o?.value(at: frame) ?? 100) / 100))
        let lineCap = cgLineCap(for: item.lc ?? 2)
        let lineJoin = cgLineJoin(for: item.lj ?? 2)
        let miterLimit = CGFloat(item.ml ?? 10)
        localContext.stroke(
          accumulatedPath,
          with: .color(tint.opacity(opacity)),
          style: StrokeStyle(
            lineWidth: strokeWidth,
            lineCap: lineCap,
            lineJoin: lineJoin,
            miterLimit: miterLimit
          )
        )

      default:
        break
      }
    }
  }

  private static func applyTransform(
    position: CGPoint,
    anchor: CGPoint,
    scale: CGPoint,
    rotationDegrees: Double,
    opacityPercent: Double,
    to context: inout GraphicsContext
  ) {
    if position != .zero {
      context.translateBy(x: position.x, y: position.y)
    }
    if abs(rotationDegrees) > 1e-6 {
      context.rotate(by: .degrees(rotationDegrees))
    }
    if abs(scale.x - 100) > 1e-6 || abs(scale.y - 100) > 1e-6 {
      context.scaleBy(x: scale.x / 100.0, y: scale.y / 100.0)
    }
    if anchor != .zero {
      context.translateBy(x: -anchor.x, y: -anchor.y)
    }
    let alpha = max(0, min(1, opacityPercent / 100.0))
    if alpha < 1 {
      context.opacity *= alpha
    }
  }

  private static func cgLineCap(for lottieCap: Int) -> CGLineCap {
    switch lottieCap {
    case 1: return .butt
    case 2: return .round
    case 3: return .square
    default: return .round
    }
  }

  private static func cgLineJoin(for lottieJoin: Int) -> CGLineJoin {
    switch lottieJoin {
    case 1: return .miter
    case 2: return .round
    case 3: return .bevel
    default: return .round
    }
  }
}

// MARK: - SwiftUI Icon View

struct OlloLottieIconView: View {
  let icon: OlloLottieIconName
  let playTrigger: Int
  let color: Color
  let size: CGFloat
  let reduceMotion: Bool

  @State private var playbackStartDate: Date?
  @State private var isPlaying = false

  var body: some View {
    if let animation = OlloLottieIconStore.animation(for: icon) {
      TimelineView(.animation(paused: !isPlaying)) { timeline in
        let frame = currentFrame(for: animation, at: timeline.date)
        Canvas(rendersAsynchronously: false) { context, canvasSize in
          OlloLottieRenderer.render(
            animation: animation,
            at: frame,
            in: &context,
            size: canvasSize,
            tint: color
          )
        }
        .frame(width: size, height: size)
        .onChange(of: timeline.date) { _, now in
          guard isPlaying, let start = playbackStartDate else { return }
          if now.timeIntervalSince(start) >= animation.duration {
            isPlaying = false
            playbackStartDate = nil
          }
        }
      }
      .onChange(of: playTrigger) { _, _ in
        startPlaybackIfAllowed()
      }
      .onChange(of: reduceMotion) { _, reduced in
        if reduced {
          isPlaying = false
          playbackStartDate = nil
        }
      }
    } else {
      Color.clear
        .frame(width: size, height: size)
    }
  }

  private func currentFrame(for animation: OlloLottieAnimation, at date: Date) -> Double {
    guard isPlaying, !reduceMotion, let start = playbackStartDate else {
      return animation.restingFrame
    }
    let elapsed = max(0, date.timeIntervalSince(start))
    if elapsed >= animation.duration {
      return animation.restingFrame
    }
    let rawFrame = animation.ip + elapsed * animation.fr
    return min(animation.restingFrame, max(animation.ip, rawFrame))
  }

  private func startPlaybackIfAllowed() {
    guard !reduceMotion else {
      isPlaying = false
      playbackStartDate = nil
      return
    }
    playbackStartDate = Date()
    isPlaying = true
  }
}
