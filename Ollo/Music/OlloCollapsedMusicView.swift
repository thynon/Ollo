import AppKit
import SwiftUI

/// Left/right wings shown in the collapsed (and hovering) notch while music is active.
/// Left wing (~36 pt): spinning vinyl record with album artwork / source app icon.
/// Right wing (~36 pt): 5-bar real-time audio spectrum waveform tinted by artwork accent color.
struct OlloCollapsedMusicView: View {
  @ObservedObject var musicStore: OlloMusicStore = .shared
  @AppStorage("OlloMusic.rotatesArtwork") private var rotatesArtwork = true
  @AppStorage("OlloMusic.colorsWaveform") private var colorsWaveform = true

  let shellHeight: CGFloat
  let topRadius: CGFloat
  let reduceMotion: Bool

  private var slotWidth: CGFloat { OlloNotchGeometry.musicSideSlotWidth }

  var body: some View {
    HStack(spacing: 0) {
      OlloMusicVinylView(
        artwork: musicStore.displayArtwork,
        accentColor: musicStore.accentColor,
        isPlaying: musicStore.isPlaying,
        diameter: min(26, max(20, shellHeight - 6)),
        reduceMotion: reduceMotion || !rotatesArtwork
      )
      .frame(width: slotWidth, height: shellHeight, alignment: .center)
      .accessibilityIdentifier("OlloCollapsedMusicVinyl")

      Spacer(minLength: 0)

      OlloMusicWaveformView(
        isPlaying: musicStore.isPlaying,
        tintColor: (colorsWaveform ? musicStore.accentColor : nil) ?? Color.white.opacity(0.92),
        maxHeight: min(16, max(12, shellHeight - 14)),
        reduceMotion: reduceMotion
      )
      .frame(width: slotWidth, height: shellHeight, alignment: .center)
      .accessibilityIdentifier("OlloCollapsedMusicWaveform")
    }
    .padding(.horizontal, topRadius)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .allowsHitTesting(false)
  }
}

private struct OlloMusicVinylView: View {
  let artwork: NSImage?
  let accentColor: Color?
  let isPlaying: Bool
  let diameter: CGFloat
  let reduceMotion: Bool

  @State private var accumulatedDegrees: Double = 0
  @State private var lastTickDate: Date?

  private var degreesPerSecond: Double { 45 }  // 8s per full revolution

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying || reduceMotion)) {
      context in
      let angle = resolvedAngle(at: context.date)
      vinylDisc
        .rotationEffect(.degrees(angle))
        .onChange(of: context.date) { _, newDate in
          guard isPlaying && !reduceMotion else {
            lastTickDate = nil
            return
          }
          if let last = lastTickDate {
            let dt = min(0.1, max(0, newDate.timeIntervalSince(last)))
            accumulatedDegrees = (accumulatedDegrees + dt * degreesPerSecond)
              .truncatingRemainder(dividingBy: 360)
          }
          lastTickDate = newDate
        }
        .onChange(of: isPlaying) { _, playing in
          lastTickDate = playing ? Date() : nil
        }
    }
    .scaleEffect(isPlaying ? 1.0 : 0.90)
    .opacity(isPlaying ? 1.0 : 0.72)
    .animation(reduceMotion ? .none : .smooth(duration: 0.25), value: isPlaying)
  }

  private func resolvedAngle(at date: Date) -> Double {
    guard isPlaying && !reduceMotion, let last = lastTickDate else {
      return accumulatedDegrees
    }
    let dt = min(0.1, max(0, date.timeIntervalSince(last)))
    return accumulatedDegrees + dt * degreesPerSecond
  }

  private var vinylDisc: some View {
    ZStack {
      Group {
        if let artwork {
          Image(nsImage: artwork)
            .resizable()
            .scaledToFill()
        } else {
          Circle()
            .fill(
              LinearGradient(
                colors: [
                  (accentColor ?? Color(red: 0.96, green: 0.34, blue: 0.48)),
                  (accentColor ?? Color(red: 0.58, green: 0.26, blue: 0.92)).opacity(0.7),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
              )
            )
            .overlay {
              Image(systemName: "music.note")
                .font(.system(size: diameter * 0.44, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
            }
        }
      }
      .frame(width: diameter, height: diameter)
      .clipShape(Circle())

      // Subtle center spindle dot
      Circle()
        .fill(Color.black.opacity(0.88))
        .frame(width: 4, height: 4)
    }
    .frame(width: diameter, height: diameter)
  }
}

private struct OlloMusicWaveformView: View {
  let isPlaying: Bool
  let tintColor: Color
  let maxHeight: CGFloat
  let reduceMotion: Bool

  private let barCount = OlloBiquadSpectrumProcessor.bandCount
  private let barWidth: CGFloat = 2.5
  private let barSpacing: CGFloat = 2.5

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { context in
      let heights = barLevels(at: context.date)
      HStack(alignment: .center, spacing: barSpacing) {
        ForEach(0..<barCount, id: \.self) { index in
          Capsule(style: .continuous)
            .fill(tintColor)
            .frame(
              width: barWidth,
              height: max(barWidth, maxHeight * CGFloat(heights[index]))
            )
        }
      }
      .frame(height: maxHeight, alignment: .center)
    }
    .opacity(isPlaying ? 1.0 : 0.45)
    .animation(reduceMotion ? .none : .smooth(duration: 0.22), value: isPlaying)
  }

  private func barLevels(at date: Date) -> [Float] {
    guard isPlaying else {
      return Array(repeating: 0.20, count: barCount)
    }

    let (liveValues, hasLiveSignal) = OlloAudioSpectrumMonitor.shared.smoothedLevels()
    if hasLiveSignal && liveValues.count >= barCount {
      return (0..<barCount).map { i in
        let mapped = min(1.0, max(0.20, liveValues[i] * 1.45 + 0.18))
        return reduceMotion ? (0.30 + mapped * 0.35) : mapped
      }
    }

    // Graceful procedural fallback when audio capture permission isn't granted or Bluetooth skips Spotify.
    let t = date.timeIntervalSinceReferenceDate
    let frequencies: [Double] = [3.4, 4.9, 6.2, 4.3, 5.5]
    let phases: [Double] = [0.0, 1.3, 2.6, 0.7, 3.8]
    let weights: [Double] = [0.78, 0.96, 1.0, 0.90, 0.74]

    return (0..<barCount).map { i in
      let primary = sin(t * frequencies[i] + phases[i]) * 0.5 + 0.5
      let secondary = sin(t * (frequencies[i] * 0.53) + phases[i] * 1.7) * 0.5 + 0.5
      let combined = (primary * 0.65 + secondary * 0.35) * weights[i]
      let level = Float(0.22 + combined * (reduceMotion ? 0.32 : 0.76))
      return min(1.0, max(0.20, level))
    }
  }
}
