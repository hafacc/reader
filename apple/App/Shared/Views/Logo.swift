import SwiftUI

/// The logo's geometry in `design/icons/logo.svg`'s 64-unit box, and its animation's pace.
private enum LogoGeometry {
  static let viewSize: CGFloat = 64
  static let corner: CGFloat = 15
  static let center = CGPoint(x: 19, y: 45)
  static let dotRadius: CGFloat = 6
  static let spacing: CGFloat = 13.2
  static let firstRadius: CGFloat = 16.8
  static let stroke: CGFloat = 8.1
  static let lastRadius = firstRadius + spacing
  // The still logo's outer edge, which no wave crosses.
  static let edge = lastRadius + stroke / 2
  static let stepSeconds = 0.7
  static let slots = [-1, 0, 1, 2]
  static let amber = Color(red: 0xF3 / 255, green: 0x9A / 255, blue: 0x1E / 255)
  static let blue = Color(red: 0x8F / 255, green: 0xB4 / 255, blue: 0xEC / 255)
}

/// One arc of the logo at a moment of its animation.
private struct Wave {
  let radius: CGFloat
  let width: CGFloat
  let color: Color
}

private func smooth(_ value: CGFloat) -> CGFloat {
  let clamped = min(max(value, 0), 1)
  return clamped * clamped * (3 - 2 * clamped)
}

/// The arcs after `phase` steps outward; even whole numbers match the still logo.
private func waves(at phase: Double) -> [Wave] {
  let whole = Int(phase.rounded(.down))
  let fraction = CGFloat(phase - Double(whole))
  return LogoGeometry.slots.map { slot in
    let travel = LogoGeometry.firstRadius + LogoGeometry.spacing * (CGFloat(slot) + fraction)
    let color = (slot - whole).isMultiple(of: 2) ? Color.white : LogoGeometry.blue
    if travel <= LogoGeometry.lastRadius {
      let grown = smooth(
        (travel - (LogoGeometry.firstRadius - LogoGeometry.spacing)) / LogoGeometry.spacing)
      return Wave(radius: travel, width: LogoGeometry.stroke * grown, color: color)
    } else {
      // Past the last arc it holds its outer edge and thins inward.
      let width =
        LogoGeometry.stroke
        * (1 - smooth((travel - LogoGeometry.lastRadius) / LogoGeometry.spacing))
      return Wave(radius: LogoGeometry.edge - width / 2, width: width, color: color)
    }
  }
}

/// The Reader logo, drawn from `design/icons/logo.svg`: a navy tile, an amber dot and two arcs.
///
/// While `loading`, the arcs travel outward from the dot, like a broadcast; still when Reduce
/// Motion is on. Labeled with the app's name for VoiceOver unless `labeled` is false, as where the
/// name is written beside it.
struct Logo: View {
  /// Whether the arcs move.
  var loading = false
  /// Whether VoiceOver reads it as the app's name.
  var labeled = true

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  // When the arcs set off; nil while they are still.
  @State private var start: Date?

  var body: some View {
    TimelineView(.animation(paused: !loading || reduceMotion)) { timeline in
      let moved = start.map { start in max(0, timeline.date.timeIntervalSince(start)) } ?? 0
      let phase = loading && !reduceMotion ? moved / LogoGeometry.stepSeconds : 0
      Canvas { context, size in
        draw(in: &context, size: size, phase: phase)
      }
    }
    .aspectRatio(1, contentMode: .fit)
    .onChange(of: loading, initial: true) { start = loading ? .now : nil }
    .accessibilityElement()
    .accessibilityLabel(labeled ? Copy.appName : "")
    .accessibilityHidden(!labeled)
  }

  private func draw(in context: inout GraphicsContext, size: CGSize, phase: Double) {
    let unit = min(size.width, size.height) / LogoGeometry.viewSize
    context.scaleBy(x: unit, y: unit)
    let tile = Path(
      roundedRect: CGRect(x: 0, y: 0, width: LogoGeometry.viewSize, height: LogoGeometry.viewSize),
      cornerRadius: LogoGeometry.corner, style: .continuous)
    context.fill(tile, with: .color(Color("LogoNavy")))
    var clipped = context
    clipped.clip(to: tile)
    for wave in waves(at: phase) where wave.width > 0.01 {
      var arc = Path()
      arc.addArc(
        center: LogoGeometry.center, radius: wave.radius, startAngle: .degrees(-90),
        endAngle: .degrees(0), clockwise: false)
      clipped.stroke(
        arc, with: .color(wave.color), style: StrokeStyle(lineWidth: wave.width, lineCap: .round))
    }
    let dot = CGRect(
      x: LogoGeometry.center.x - LogoGeometry.dotRadius,
      y: LogoGeometry.center.y - LogoGeometry.dotRadius,
      width: LogoGeometry.dotRadius * 2, height: LogoGeometry.dotRadius * 2)
    context.fill(Path(ellipseIn: dot), with: .color(LogoGeometry.amber))
  }
}

/// `content` with, when `shown`, a small accent dot on its top corner saying a refresh would help.
/// Decorative: the control it marks says it in words.
struct DueDot: ViewModifier {
  /// Whether the dot shows.
  let shown: Bool

  func body(content: Content) -> some View {
    content.overlay(alignment: .topTrailing) {
      if shown {
        Circle()
          .fill(Color.accentColor)
          .frame(width: 9, height: 9)
          .padding(2)
          .background(Circle().fill(.background))
          .offset(x: 4, y: -4)
          .accessibilityHidden(true)
      }
    }
  }
}

extension View {
  /// This view with a dot on its top corner while `shown`; see ``DueDot``.
  func dueDot(_ shown: Bool) -> some View {
    modifier(DueDot(shown: shown))
  }
}
