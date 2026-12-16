#if DEBUG
  import SwiftUI
  import UIKit

  /// Made-up pictures for the demo, drawn on the device and served at `example.com` addresses
  /// without the network.
  enum DemoPictures {
    /// Where the demo's pictures are served.
    static let base = "https://example.com/pictures/"
    /// Where the demo's feed icons are served.
    static let iconBase = "https://example.com/icons/"

    /// A landscape's colors: sky top and bottom, sun, near and far hills.
    private struct Scene {
      let name: String
      let skyTop: UIColor
      let skyBottom: UIColor
      let sun: UIColor
      let far: UIColor
      let near: UIColor
      let size: CGSize
    }

    private static func color(_ hex: Int) -> UIColor {
      UIColor(
        red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    private static let scenes = [
      Scene(
        name: "harbor", skyTop: color(0x2B4C7E), skyBottom: color(0xF2A65A), sun: color(0xFFD27F),
        far: color(0x3E5C76), near: color(0x1D2D44), size: CGSize(width: 640, height: 400)),
      Scene(
        name: "meadow", skyTop: color(0x8EC5FC), skyBottom: color(0xE0F2F1), sun: color(0xFFF59D),
        far: color(0x81C784), near: color(0x388E3C), size: CGSize(width: 640, height: 420)),
      Scene(
        name: "dunes", skyTop: color(0xF6D365), skyBottom: color(0xFDA085), sun: color(0xFFFFFF),
        far: color(0xE09F3E), near: color(0x9E2A2B), size: CGSize(width: 600, height: 380)),
      Scene(
        name: "night", skyTop: color(0x0F2027), skyBottom: color(0x2C5364), sun: color(0xE8EAF6),
        far: color(0x203A43), near: color(0x0B1418), size: CGSize(width: 640, height: 400)),
      Scene(
        name: "glacier", skyTop: color(0xA1C4FD), skyBottom: color(0xC2E9FB), sun: color(0xFFFFFF),
        far: color(0x90A4AE), near: color(0x546E7A), size: CGSize(width: 560, height: 420)),
      Scene(
        name: "orchard", skyTop: color(0xFBC2EB), skyBottom: color(0xA6C1EE), sun: color(0xFFF3E0),
        far: color(0x7CB342), near: color(0x33691E), size: CGSize(width: 640, height: 400)),
    ]

    /// A feed icon: a glyph on a colored tile.
    private struct Icon {
      let name: String
      let symbol: String
      let tint: UIColor
    }

    private static let icons = [
      Icon(name: "harbor", symbol: "newspaper.fill", tint: color(0x1F3A68)),
      Icon(name: "metro", symbol: "tram.fill", tint: color(0xC62828)),
      Icon(name: "circuit", symbol: "cpu.fill", tint: color(0x00897B)),
      Icon(name: "bytes", symbol: "curlybraces", tint: color(0x6A1B9A)),
      Icon(name: "kitchen", symbol: "fork.knife", tint: color(0xEF6C00)),
      Icon(name: "field", symbol: "camera.fill", tint: color(0x2E7D32)),
      Icon(name: "comics", symbol: "face.smiling.inverse", tint: color(0xF9A825)),
      Icon(name: "signal", symbol: "antenna.radiowaves.left.and.right", tint: color(0x607D8B)),
      Icon(name: "garden", symbol: "leaf.fill", tint: color(0x558B2F)),
      Icon(name: "bakery", symbol: "birthday.cake.fill", tint: color(0xAD1457)),
    ]

    /// The address of the scene named `name`.
    static func picture(_ name: String) -> String { "\(base)\(name).png" }

    /// The address of the icon named `name`.
    static func icon(_ name: String) -> String { "\(iconBase)\(name).png" }

    /// Every demo picture and icon as PNG data, by address.
    @MainActor
    static func all() -> [String: Data] {
      var pictures: [String: Data] = [:]
      for scene in scenes {
        pictures[picture(scene.name)] = draw(scene)
      }
      pictures[picture("comic")] = drawComic()
      for icon in icons {
        pictures[self.icon(icon.name)] = draw(icon)
      }
      return pictures
    }

    private static func draw(_ scene: Scene) -> Data {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      return UIGraphicsImageRenderer(size: scene.size, format: format).pngData { context in
        let bounds = CGRect(origin: .zero, size: scene.size)
        let colors = [scene.skyTop.cgColor, scene.skyBottom.cgColor] as CFArray
        if let gradient = CGGradient(
          colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])
        {
          context.cgContext.drawLinearGradient(
            gradient, start: .zero, end: CGPoint(x: 0, y: bounds.height), options: [])
        }
        scene.sun.setFill()
        UIBezierPath(
          ovalIn: CGRect(
            x: bounds.width * 0.68, y: bounds.height * 0.18, width: bounds.height * 0.22,
            height: bounds.height * 0.22)
        ).fill()
        hills(in: bounds, base: 0.62, height: 0.2, waves: 2.3, phase: 0.4).apply { path in
          scene.far.setFill()
          path.fill()
        }
        hills(in: bounds, base: 0.76, height: 0.14, waves: 1.6, phase: 1.9).apply { path in
          scene.near.setFill()
          path.fill()
        }
      }
    }

    private static func hills(
      in bounds: CGRect, base: CGFloat, height: CGFloat, waves: CGFloat, phase: CGFloat
    ) -> UIBezierPath {
      let path = UIBezierPath()
      path.move(to: CGPoint(x: 0, y: bounds.height))
      for step in 0...64 {
        let fraction = CGFloat(step) / 64
        let wave = sin(fraction * .pi * 2 * waves + phase)
        path.addLine(
          to: CGPoint(
            x: fraction * bounds.width,
            y: bounds.height * (base - height * 0.5 * (wave + 1) * 0.6)))
      }
      path.addLine(to: CGPoint(x: bounds.width, y: bounds.height))
      path.close()
      return path
    }

    private static func drawComic() -> Data {
      let size = CGSize(width: 600, height: 220)
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
        UIColor.white.setFill()
        UIBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
        UIColor.black.setStroke()
        for panel in 0..<3 {
          let frame = CGRect(x: 10 + CGFloat(panel) * 195, y: 10, width: 185, height: 200)
          let border = UIBezierPath(rect: frame)
          border.lineWidth = 3
          border.stroke()
          let head = UIBezierPath(
            ovalIn: CGRect(x: frame.midX - 22, y: frame.minY + 70, width: 44, height: 44))
          head.lineWidth = 3
          head.stroke()
          let figure = UIBezierPath()
          figure.move(to: CGPoint(x: frame.midX, y: frame.minY + 114))
          figure.addLine(to: CGPoint(x: frame.midX, y: frame.minY + 165))
          figure.move(to: CGPoint(x: frame.midX - 26, y: frame.minY + 135))
          figure.addLine(to: CGPoint(x: frame.midX + 26, y: frame.minY + 135 - CGFloat(panel) * 18))
          figure.lineWidth = 3
          figure.stroke()
          let bubble = UIBezierPath(
            roundedRect: CGRect(x: frame.minX + 14, y: frame.minY + 14, width: 157, height: 40),
            cornerRadius: 18)
          bubble.lineWidth = 2
          bubble.stroke()
          let words = ["The feed!", "It updated…", "…by itself!"][panel]
          (words as NSString).draw(
            at: CGPoint(x: frame.minX + 30, y: frame.minY + 24),
            withAttributes: [.font: UIFont.systemFont(ofSize: 17, weight: .semibold)])
        }
      }
    }

    private static func draw(_ icon: Icon) -> Data {
      let side: CGFloat = 96
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        .pngData { _ in
          icon.tint.setFill()
          UIBezierPath(rect: CGRect(x: 0, y: 0, width: side, height: side)).fill()
          let configuration = UIImage.SymbolConfiguration(pointSize: 46, weight: .semibold)
          if let glyph = UIImage(systemName: icon.symbol, withConfiguration: configuration)?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
          {
            let glyphSize = glyph.size
            glyph.draw(
              at: CGPoint(x: (side - glyphSize.width) / 2, y: (side - glyphSize.height) / 2))
          }
        }
    }
  }

  extension UIBezierPath {
    /// Run `body` with this path, for drawing it inline.
    fileprivate func apply(_ body: (UIBezierPath) -> Void) {
      body(self)
    }
  }
#endif
