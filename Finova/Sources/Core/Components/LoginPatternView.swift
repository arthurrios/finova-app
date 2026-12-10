//
//  LoginPatternView.swift
//  Finova
//
//  The Login artwork drawn in code, so it fits any shape of space: soft magenta tiles that lean
//  the same way as the logo, the logo mark in the middle, and its glow.
//
//  Arthur: the picture (`loginImage`) is close to square. On the iPad a crop of it works, but on
//  the iPhone Duo and on short iPhones it only shrank or was cut. This view draws a new version for
//  the exact size, so it fills the space without stretching. A full-size iPhone keeps the picture.
//
//  The layout is the same on every draw (a fixed seed), so the art never jumps between launches.
//

import UIKit

final class LoginPatternView: UIView {
  /// Horizontal shift per point of height of every slanted edge (the logo's lean).
  private static let slant: CGFloat = 0.6

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    backgroundColor = .clear
    contentMode = .redraw
    isUserInteractionEnabled = false
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func draw(_ rect: CGRect) {
    guard let context = UIGraphicsGetCurrentContext(), bounds.width > 0, bounds.height > 0 else { return }
    let unit = self.unit
    drawTiles(in: context, unit: unit)
    drawMark(in: context, unit: unit)
  }

  /// One unit is the height of a logo tile: a third of the art's height, but between 36 and 80 pt,
  /// so a short strip (the open Duo on its side) still shows a mark of a useful size.
  private var unit: CGFloat { min(80, max(36, bounds.height * 0.33)) }

  /// Where the logo mark is drawn, in this view's bounds. The splash logo lands on it.
  var markRect: CGRect {
    let size = CGSize(width: Self.markSize.width * unit, height: Self.markSize.height * unit)
    return CGRect(
      x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
      width: size.width, height: size.height)
  }

  // MARK: - Background tiles

  private func drawTiles(in context: CGContext, unit: CGFloat) {
    var random = SeededRandom(seed: 0xF1_0FA)
    let tileHeight = unit * 1.08
    let gap = unit * 0.13
    let radius = unit * 0.1
    let width = bounds.width
    let height = bounds.height
    let center = CGPoint(x: bounds.midX, y: bounds.midY)

    var y = -random.next() * tileHeight * 0.6
    while y < height {
      var x = -Self.slant * tileHeight - random.next() * tileHeight * 1.6
      while x < width + tileHeight {
        let tileWidth = tileHeight * (0.9 + random.next() * 1.4)
        // Top edge from (x + lean, y); bottom edge from (x, y + tileHeight).
        let lean = Self.slant * tileHeight
        let points = [
          CGPoint(x: x + lean, y: y), CGPoint(x: x + lean + tileWidth, y: y),
          CGPoint(x: x + tileWidth, y: y + tileHeight), CGPoint(x: x, y: y + tileHeight),
        ]
        let middle = CGPoint(x: x + lean / 2 + tileWidth / 2, y: y + tileHeight / 2)
        let strength = tileStrength(at: middle, center: center, unit: unit) + random.next() * 0.035
        // Each tile fades strongly across itself, as in the picture.
        fill(Self.roundedPolygon(points, radius: radius), in: context, strength: strength,
             from: points[1], to: points[3], fade: 0.3)
        x += tileWidth + gap * 1.15
      }
      y += tileHeight + gap
    }
  }

  /// How strong a tile's magenta is: strongest toward the top right, a little toward the bottom
  /// left, faint in the middle and around the logo (as in the picture).
  private func tileStrength(at point: CGPoint, center: CGPoint, unit: CGFloat) -> CGFloat {
    let u = point.x / bounds.width
    let v = point.y / bounds.height
    let topRight = exp(-(pow(u - 1, 2) + pow(v, 2)) / 0.28)
    let bottomLeft = exp(-(pow(u, 2) + pow(v - 1, 2)) / 0.3)
    var strength = 0.05 + 0.34 * topRight + 0.16 * bottomLeft
    // Lighter around the logo, so the mark stands out.
    let distance = hypot(point.x - center.x, point.y - center.y) / unit
    let clearing = min(max((distance - 0.6) / 1.8, 0), 1)
    strength *= 0.4 + 0.6 * clearing
    return strength
  }

  // MARK: - Logo mark

  /// The mark, in logo-tile units with its top left corner at (0, 0): about 1.96 wide, 1.49 tall.
  private static let backTile: [CGPoint] = [
    CGPoint(x: 0.60, y: 0), CGPoint(x: 1.45, y: 0), CGPoint(x: 0.85, y: 1.0), CGPoint(x: 0, y: 1.0),
  ]
  private static let frontTile: [CGPoint] = [
    CGPoint(x: 1.29, y: 0.49), CGPoint(x: 1.96, y: 0.49), CGPoint(x: 1.37, y: 1.47),
    CGPoint(x: 0.47, y: 1.47), CGPoint(x: 0.71, y: 1.07), CGPoint(x: 0.95, y: 1.07),
  ]
  private static let markSize = CGSize(width: 1.96, height: 1.47)

  private func drawMark(in context: CGContext, unit: CGFloat) {
    let origin = markRect.origin
    func place(_ points: [CGPoint]) -> [CGPoint] {
      points.map { CGPoint(x: origin.x + $0.x * unit, y: origin.y + $0.y * unit) }
    }
    let radius = unit * 0.09
    let magenta = Colors.mainMagenta

    // The back tile: half strength, lighter toward its bottom left.
    let back = place(Self.backTile)
    // In a transparency layer, so its soft shadow comes from the whole gradient shape at once.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: unit * 0.06), blur: unit * 0.3,
                      color: magenta.withAlphaComponent(0.25).cgColor)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    fill(Self.roundedPolygon(back, radius: radius), in: context, strength: 0.62,
         from: back[1], to: back[3], fade: 0.7)
    context.endTransparencyLayer()
    context.restoreGState()

    // The front tile: solid, with a soft glow under it.
    let front = place(Self.frontTile)
    let frontPath = Self.roundedPolygon(front, radius: radius)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: unit * 0.1), blur: unit * 0.45,
                      color: magenta.withAlphaComponent(0.45).cgColor)
    context.addPath(frontPath)
    context.setFillColor(magenta.cgColor)
    context.fillPath()
    context.restoreGState()
  }

  // MARK: - Helpers

  /// Fills `path` with magenta that is `strength` strong at `from` and `strength * fade` at `to`.
  private func fill(_ path: CGPath, in context: CGContext, strength: CGFloat,
                    from: CGPoint, to: CGPoint, fade: CGFloat = 0.6) {
    let magenta = Colors.mainMagenta
    let colors = [
      magenta.withAlphaComponent(min(1, strength * 1.15)).cgColor,
      magenta.withAlphaComponent(strength * fade).cgColor,
    ] as CFArray
    guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                                    locations: [0, 1])
    else { return }
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.drawLinearGradient(gradient, start: from, end: to, options: [])
    context.restoreGState()
  }

  /// A closed shape through `points` with every corner rounded by `radius`.
  private static func roundedPolygon(_ points: [CGPoint], radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let count = points.count
    let last = points[count - 1]
    let first = points[0]
    path.move(to: CGPoint(x: (last.x + first.x) / 2, y: (last.y + first.y) / 2))
    for index in 0..<count {
      path.addArc(tangent1End: points[index], tangent2End: points[(index + 1) % count], radius: radius)
    }
    path.closeSubpath()
    return path
  }
}

/// A small fixed-seed generator (SplitMix64), so the tiles land in the same places every time.
private struct SeededRandom {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  /// A number from 0 up to (not including) 1.
  mutating func next() -> CGFloat {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    z ^= z >> 31
    return CGFloat(z >> 11) / CGFloat(1 << 53)
  }
}
