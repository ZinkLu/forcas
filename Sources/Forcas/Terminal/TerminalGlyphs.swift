import AppKit
import CoreGraphics
import ForcasCore

/// Procedural pixel-aligned renderer for terminal box drawing, block elements, Braille patterns,
/// and Powerline symbols. Drawing these directly in backing-pixel coordinates keeps adjacent
/// cells seamless without font-metric padding gaps or subpixel seams.
enum TerminalGlyphs {
  private enum Stroke: UInt8 {
    case none = 0
    case light = 1
    case heavy = 2
    case double = 3
  }

  private struct BoxArms {
    let up: Stroke
    let right: Stroke
    let down: Stroke
    let left: Stroke
  }

  private struct PixelBox {
    let x0: Int
    let y0: Int
    let x1: Int
    let y1: Int
    let scale: CGFloat
    let lightPx: Int
    let heavyPx: Int

    var width: Int { x1 - x0 }
    var height: Int { y1 - y0 }

    func fill(_ context: CGContext, _ lx0: Int, _ ly0: Int, _ lx1: Int, _ ly1: Int) {
      guard lx1 > lx0, ly1 > ly0 else { return }
      context.fill(
        CGRect(
          x: CGFloat(lx0) / scale,
          y: CGFloat(ly0) / scale,
          width: CGFloat(lx1 - lx0) / scale,
          height: CGFloat(ly1 - ly0) / scale))
    }

    func fracX(_ numerator: Int, _ denominator: Int) -> Int {
      Self.fraction(x0, x1, numerator, denominator)
    }

    func fracY(_ numerator: Int, _ denominator: Int) -> Int {
      Self.fraction(y0, y1, numerator, denominator)
    }

    private static func fraction(_ p0: Int, _ p1: Int, _ numerator: Int, _ denominator: Int) -> Int {
      if numerator <= 0 { return p0 }
      if numerator >= denominator { return p1 }
      let span = p1 - p0
      guard span > 1 else { return p0 }
      let offset = (span * numerator + denominator / 2) / denominator
      return p0 + min(span - 1, max(1, offset))
    }
  }

  static func supports(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x2500...0x259F, 0x2800...0x28FF, 0xE0B0...0xE0BF: true
    default: false
    }
  }

  /// Draws procedural glyphs for `run` when every character in the run is supported.
  /// Returns `true` if the run was rendered procedurally and Core Text should be skipped.
  @MainActor
  static func draw(
    _ run: TerminalRun, in context: CGContext, rect: CGRect, layout: TerminalLayout,
    color: TerminalColor, alpha: CGFloat
  ) -> Bool {
    var iterator = run.text.unicodeScalars.makeIterator()
    guard let first = iterator.next(), supports(first) else { return false }

    guard let second = iterator.next() else {
      drawScalar(first, in: context, rect: rect, layout: layout, color: color, alpha: alpha)
      return true
    }

    if second.value == 0xFE0E, iterator.next() == nil {
      drawScalar(first, in: context, rect: rect, layout: layout, color: color, alpha: alpha)
      return true
    }

    var count = 2
    guard supports(second) else { return false }
    while let scalar = iterator.next() {
      guard supports(scalar) else { return false }
      count += 1
    }
    guard count == run.width else { return false }

    for (index, scalar) in run.text.unicodeScalars.enumerated() {
      let startX = layout.pixel(CGFloat(run.column + index) * layout.column)
      let endX = layout.pixel(CGFloat(run.column + index + 1) * layout.column)
      let cellRect = CGRect(x: startX, y: rect.minY, width: endX - startX, height: rect.height)
      drawScalar(scalar, in: context, rect: cellRect, layout: layout, color: color, alpha: alpha)
    }
    return true
  }

  @MainActor
  private static func drawScalar(
    _ scalar: Unicode.Scalar, in context: CGContext, rect: CGRect, layout: TerminalLayout,
    color: TerminalColor, alpha: CGFloat
  ) {
    let scale = max(1, layout.scale)
    let px0 = Int((rect.minX * scale).rounded())
    let px1 = Int((rect.maxX * scale).rounded())
    let py0 = Int((rect.minY * scale).rounded())
    let py1 = Int((rect.maxY * scale).rounded())
    guard px1 > px0, py1 > py0 else { return }

    let minCellPx = Int((min(layout.column, TerminalLayout.row) * scale).rounded())
    let lightPx = max(1, min(Int(scale.rounded()), max(1, minCellPx / 3)))
    let heavyPx = max(lightPx + 1, lightPx * 2)
    let box = PixelBox(
      x0: px0, y0: py0, x1: px1, y1: py1, scale: scale, lightPx: lightPx, heavyPx: heavyPx)

    context.saveGState()
    defer { context.restoreGState() }

    let value = scalar.value
    switch value {
    case 0x2580...0x259F:
      drawBlockElement(value, in: context, box: box, color: color, alpha: alpha)
    case 0x2500...0x257F:
      drawBoxDrawing(value, in: context, box: box, rect: rect, color: color, alpha: alpha)
    case 0x2800...0x28FF:
      drawBraille(value, in: context, box: box, layout: layout, color: color, alpha: alpha)
    case 0xE0B0...0xE0BF:
      drawPowerline(value, in: context, box: box, rect: rect, color: color, alpha: alpha)
    default:
      break
    }
  }

  // MARK: - Block Elements (U+2580...U+259F)

  private static func drawBlockElement(
    _ codepoint: UInt32, in context: CGContext, box: PixelBox, color: TerminalColor, alpha: CGFloat
  ) {
    context.setShouldAntialias(false)

    switch codepoint {
    case 0x2591, 0x2592, 0x2593:
      let shade: CGFloat = codepoint == 0x2591 ? 0.25 : codepoint == 0x2592 ? 0.50 : 0.75
      context.setFillColor(color.ink(alpha: alpha * shade).cgColor)
      box.fill(context, box.x0, box.y0, box.x1, box.y1)
      return
    default:
      context.setFillColor(color.ink(alpha: alpha).cgColor)
    }

    switch codepoint {
    case 0x2580:
      // Upper half block ▀
      box.fill(context, box.x0, box.y0, box.x1, box.fracY(1, 2))
    case 0x2581...0x2587:
      // Lower 1/8 through 7/8 blocks ▁▂▃▄▅▆▇
      let eighths = Int(codepoint - 0x2580)
      box.fill(context, box.x0, box.fracY(8 - eighths, 8), box.x1, box.y1)
    case 0x2588:
      // Full block █
      box.fill(context, box.x0, box.y0, box.x1, box.y1)
    case 0x2589...0x258F:
      // Left 7/8 through 1/8 blocks ▉▊▋▌▍▎▏
      let eighths = Int(0x2590 - codepoint)
      box.fill(context, box.x0, box.y0, box.fracX(eighths, 8), box.y1)
    case 0x2590:
      // Right half block ▐
      box.fill(context, box.fracX(1, 2), box.y0, box.x1, box.y1)
    case 0x2594:
      // Upper 1/8 block ▔
      box.fill(context, box.x0, box.y0, box.x1, box.fracY(1, 8))
    case 0x2595:
      // Right 1/8 block ▕
      box.fill(context, box.fracX(7, 8), box.y0, box.x1, box.y1)
    case 0x2596...0x259F:
      drawQuadrants(codepoint, in: context, box: box)
    default:
      break
    }
  }

  private static func drawQuadrants(_ codepoint: UInt32, in context: CGContext, box: PixelBox) {
    // Bitmask: 1 = UL, 2 = UR, 4 = LL, 8 = LR.
    let mask: UInt8 =
      switch codepoint {
      case 0x2596: 0b0100  // ▖ LL
      case 0x2597: 0b1000  // ▗ LR
      case 0x2598: 0b0001  // ▘ UL
      case 0x2599: 0b1101  // ▙ UL + LL + LR
      case 0x259A: 0b1001  // ▚ UL + LR
      case 0x259B: 0b0111  // ▛ UL + UR + LL
      case 0x259C: 0b1011  // ▜ UL + UR + LR
      case 0x259D: 0b0010  // ▝ UR
      case 0x259E: 0b0110  // ▞ UR + LL
      case 0x259F: 0b1110  // ▟ UR + LL + LR
      default: 0
      }

    let midX = box.fracX(1, 2)
    let midY = box.fracY(1, 2)
    if mask & 0b0011 == 0b0011 {
      box.fill(context, box.x0, box.y0, box.x1, midY)
    } else {
      if mask & 0b0001 != 0 { box.fill(context, box.x0, box.y0, midX, midY) }
      if mask & 0b0010 != 0 { box.fill(context, midX, box.y0, box.x1, midY) }
    }
    if mask & 0b1100 == 0b1100 {
      box.fill(context, box.x0, midY, box.x1, box.y1)
    } else {
      if mask & 0b0100 != 0 { box.fill(context, box.x0, midY, midX, box.y1) }
      if mask & 0b1000 != 0 { box.fill(context, midX, midY, box.x1, box.y1) }
    }
  }

  // MARK: - Box Drawing (U+2500...U+257F)

  private static func drawBoxDrawing(
    _ codepoint: UInt32, in context: CGContext, box: PixelBox, rect: CGRect,
    color: TerminalColor, alpha: CGFloat
  ) {
    let cgColor = color.ink(alpha: alpha).cgColor
    switch codepoint {
    case 0x2504...0x250B, 0x254C...0x254F:
      context.setShouldAntialias(false)
      context.setFillColor(cgColor)
      drawDashedBox(codepoint, in: context, box: box)
    case 0x256D...0x2570:
      drawRoundedCorner(codepoint, in: context, box: box, rect: rect, cgColor: cgColor)
    case 0x2571...0x2573:
      drawDiagonalBox(codepoint, in: context, box: box, rect: rect, cgColor: cgColor)
    default:
      guard let arms = boxArms(for: codepoint) else { return }
      context.setShouldAntialias(false)
      context.setFillColor(cgColor)
      if arms.up == .double || arms.right == .double || arms.down == .double || arms.left == .double {
        drawDoubleArms(arms, in: context, box: box)
      } else {
        drawLightHeavyArms(arms, in: context, box: box)
      }
    }
  }

  private static func drawLightHeavyArms(_ arms: BoxArms, in context: CGContext, box: PixelBox) {
    let vxL0 = box.x0 + (box.width - box.lightPx) / 2
    let vxL1 = vxL0 + box.lightPx
    let vxH0 = box.x0 + (box.width - box.heavyPx) / 2
    let vxH1 = vxH0 + box.heavyPx

    let hyL0 = box.y0 + (box.height - box.lightPx) / 2
    let hyL1 = hyL0 + box.lightPx
    let hyH0 = box.y0 + (box.height - box.heavyPx) / 2
    let hyH1 = hyH0 + box.heavyPx

    let cx = (vxL0 + vxL1) / 2
    let cy = (hyL0 + hyL1) / 2

    func vBand(_ stroke: Stroke) -> (Int, Int) {
      stroke == .heavy ? (vxH0, vxH1) : (vxL0, vxL1)
    }

    func hBand(_ stroke: Stroke) -> (Int, Int) {
      stroke == .heavy ? (hyH0, hyH1) : (hyL0, hyL1)
    }

    if arms.left != .none {
      let (y0, y1) = hBand(arms.left)
      let endX: Int
      if arms.right != .none {
        endX = cx
      } else if arms.up != .none && arms.down != .none {
        endX = min(vBand(arms.up).1, vBand(arms.down).1)
      } else if arms.up != .none {
        endX = vBand(arms.up).1
      } else if arms.down != .none {
        endX = vBand(arms.down).1
      } else {
        endX = cx
      }
      box.fill(context, box.x0, y0, endX, y1)
    }

    if arms.right != .none {
      let (y0, y1) = hBand(arms.right)
      let startX: Int
      if arms.left != .none {
        startX = cx
      } else if arms.up != .none && arms.down != .none {
        startX = max(vBand(arms.up).0, vBand(arms.down).0)
      } else if arms.up != .none {
        startX = vBand(arms.up).0
      } else if arms.down != .none {
        startX = vBand(arms.down).0
      } else {
        startX = cx
      }
      box.fill(context, startX, y0, box.x1, y1)
    }

    if arms.up != .none {
      let (x0, x1) = vBand(arms.up)
      let endY: Int
      if arms.down != .none {
        endY = cy
      } else if arms.left != .none && arms.right != .none {
        endY = min(hBand(arms.left).1, hBand(arms.right).1)
      } else if arms.left != .none {
        endY = hBand(arms.left).1
      } else if arms.right != .none {
        endY = hBand(arms.right).1
      } else {
        endY = cy
      }
      box.fill(context, x0, box.y0, x1, endY)
    }

    if arms.down != .none {
      let (x0, x1) = vBand(arms.down)
      let startY: Int
      if arms.up != .none {
        startY = cy
      } else if arms.left != .none && arms.right != .none {
        startY = max(hBand(arms.left).0, hBand(arms.right).0)
      } else if arms.left != .none {
        startY = hBand(arms.left).0
      } else if arms.right != .none {
        startY = hBand(arms.right).0
      } else {
        startY = cy
      }
      box.fill(context, x0, startY, x1, box.y1)
    }
  }

  private static func drawDoubleArms(_ arms: BoxArms, in context: CGContext, box: PixelBox) {
    let t = box.lightPx
    let vxL0 = box.x0 + (box.width - t) / 2
    let vxL1 = vxL0 + t
    let vxD0 = vxL0 - t
    let vxD1 = vxL0
    let vxD2 = vxL1
    let vxD3 = vxL1 + t

    let hyL0 = box.y0 + (box.height - t) / 2
    let hyL1 = hyL0 + t
    let hyD0 = hyL0 - t
    let hyD1 = hyL0
    let hyD2 = hyL1
    let hyD3 = hyL1 + t

    // Horizontal double rails.
    if arms.left == .double && arms.right == .double {
      if arms.up == .double {
        box.fill(context, box.x0, hyD0, vxD1, hyD1)
        box.fill(context, vxD2, hyD0, box.x1, hyD1)
      } else {
        box.fill(context, box.x0, hyD0, box.x1, hyD1)
      }
      if arms.down == .double {
        box.fill(context, box.x0, hyD2, vxD1, hyD3)
        box.fill(context, vxD2, hyD2, box.x1, hyD3)
      } else {
        box.fill(context, box.x0, hyD2, box.x1, hyD3)
      }
    } else if arms.left == .double {
      let topEnd: Int
      let bottomEnd: Int
      if arms.up == .double && arms.down == .double {
        topEnd = vxD1
        bottomEnd = vxD1
      } else if arms.up == .double {
        topEnd = vxD1
        bottomEnd = vxD3
      } else if arms.down == .double {
        topEnd = vxD3
        bottomEnd = vxD1
      } else {
        topEnd = vxL1
        bottomEnd = vxL1
      }
      box.fill(context, box.x0, hyD0, topEnd, hyD1)
      box.fill(context, box.x0, hyD2, bottomEnd, hyD3)
    } else if arms.right == .double {
      let topStart: Int
      let bottomStart: Int
      if arms.up == .double && arms.down == .double {
        topStart = vxD2
        bottomStart = vxD2
      } else if arms.up == .double {
        topStart = vxD2
        bottomStart = vxD0
      } else if arms.down == .double {
        topStart = vxD0
        bottomStart = vxD2
      } else {
        topStart = vxL0
        bottomStart = vxL0
      }
      box.fill(context, topStart, hyD0, box.x1, hyD1)
      box.fill(context, bottomStart, hyD2, box.x1, hyD3)
    }

    // Vertical double rails.
    if arms.up == .double && arms.down == .double {
      if arms.left == .double {
        box.fill(context, vxD0, box.y0, vxD1, hyD1)
        box.fill(context, vxD0, hyD2, vxD1, box.y1)
      } else {
        box.fill(context, vxD0, box.y0, vxD1, box.y1)
      }
      if arms.right == .double {
        box.fill(context, vxD2, box.y0, vxD3, hyD1)
        box.fill(context, vxD2, hyD2, vxD3, box.y1)
      } else {
        box.fill(context, vxD2, box.y0, vxD3, box.y1)
      }
    } else if arms.up == .double {
      let leftEnd: Int
      let rightEnd: Int
      if arms.left == .double && arms.right == .double {
        leftEnd = hyD1
        rightEnd = hyD1
      } else if arms.left == .double {
        leftEnd = hyD1
        rightEnd = hyD3
      } else if arms.right == .double {
        leftEnd = hyD3
        rightEnd = hyD1
      } else {
        leftEnd = hyL1
        rightEnd = hyL1
      }
      box.fill(context, vxD0, box.y0, vxD1, leftEnd)
      box.fill(context, vxD2, box.y0, vxD3, rightEnd)
    } else if arms.down == .double {
      let leftStart: Int
      let rightStart: Int
      if arms.left == .double && arms.right == .double {
        leftStart = hyD2
        rightStart = hyD2
      } else if arms.left == .double {
        leftStart = hyD2
        rightStart = hyD0
      } else if arms.right == .double {
        leftStart = hyD0
        rightStart = hyD2
      } else {
        leftStart = hyL0
        rightStart = hyL0
      }
      box.fill(context, vxD0, leftStart, vxD1, box.y1)
      box.fill(context, vxD2, rightStart, vxD3, box.y1)
    }

    // Light arms in mixed single/double junctions.
    if arms.left == .light && arms.right == .light {
      box.fill(context, box.x0, hyL0, box.x1, hyL1)
    } else if arms.left == .light {
      let endX = arms.up == .double && arms.down == .double ? vxD1 : vxD3
      box.fill(context, box.x0, hyL0, endX, hyL1)
    } else if arms.right == .light {
      let startX = arms.up == .double && arms.down == .double ? vxD2 : vxD0
      box.fill(context, startX, hyL0, box.x1, hyL1)
    }

    if arms.up == .light && arms.down == .light {
      box.fill(context, vxL0, box.y0, vxL1, box.y1)
    } else if arms.up == .light {
      let endY = arms.left == .double && arms.right == .double ? hyD1 : hyD3
      box.fill(context, vxL0, box.y0, vxL1, endY)
    } else if arms.down == .light {
      let startY = arms.left == .double && arms.right == .double ? hyD2 : hyD0
      box.fill(context, vxL0, startY, vxL1, box.y1)
    }
  }

  private static func drawDashedBox(_ codepoint: UInt32, in context: CGContext, box: PixelBox) {
    let horizontal: Bool
    let heavy: Bool
    let count: Int
    switch codepoint {
    case 0x2504: (horizontal, heavy, count) = (true, false, 3)
    case 0x2505: (horizontal, heavy, count) = (true, true, 3)
    case 0x2506: (horizontal, heavy, count) = (false, false, 3)
    case 0x2507: (horizontal, heavy, count) = (false, true, 3)
    case 0x2508: (horizontal, heavy, count) = (true, false, 4)
    case 0x2509: (horizontal, heavy, count) = (true, true, 4)
    case 0x250A: (horizontal, heavy, count) = (false, false, 4)
    case 0x250B: (horizontal, heavy, count) = (false, true, 4)
    case 0x254C: (horizontal, heavy, count) = (true, false, 2)
    case 0x254D: (horizontal, heavy, count) = (true, true, 2)
    case 0x254E: (horizontal, heavy, count) = (false, false, 2)
    case 0x254F: (horizontal, heavy, count) = (false, true, 2)
    default: return
    }

    let thickness = heavy ? box.heavyPx : box.lightPx
    if horizontal {
      let y0 = box.y0 + (box.height - thickness) / 2
      let y1 = y0 + thickness
      let span = box.width
      let gap = max(1, span / (count * 3))
      for index in 0..<count {
        let segStart = box.x0 + (index * span) / count
        let slotEnd = box.x0 + ((index + 1) * span) / count
        let segEnd = max(segStart + 1, slotEnd - gap)
        box.fill(context, segStart, y0, min(box.x1, segEnd), y1)
      }
    } else {
      let x0 = box.x0 + (box.width - thickness) / 2
      let x1 = x0 + thickness
      let span = box.height
      let gap = max(1, span / (count * 3))
      for index in 0..<count {
        let segStart = box.y0 + (index * span) / count
        let slotEnd = box.y0 + ((index + 1) * span) / count
        let segEnd = max(segStart + 1, slotEnd - gap)
        box.fill(context, x0, segStart, x1, min(box.y1, segEnd))
      }
    }
  }

  private static func drawRoundedCorner(
    _ codepoint: UInt32, in context: CGContext, box: PixelBox, rect: CGRect, cgColor: CGColor
  ) {
    let vxL0 = box.x0 + (box.width - box.lightPx) / 2
    let vxL1 = vxL0 + box.lightPx
    let hyL0 = box.y0 + (box.height - box.lightPx) / 2
    let hyL1 = hyL0 + box.lightPx

    let cx = CGFloat(vxL0 + vxL1) * 0.5 / box.scale
    let cy = CGFloat(hyL0 + hyL1) * 0.5 / box.scale
    let strokeWidth = CGFloat(box.lightPx) / box.scale
    let x0 = CGFloat(box.x0) / box.scale
    let x1 = CGFloat(box.x1) / box.scale
    let y0 = CGFloat(box.y0) / box.scale
    let y1 = CGFloat(box.y1) / box.scale
    let radius = max(0, min(cx - x0, x1 - cx, cy - y0, y1 - cy))

    let start: CGPoint
    let end: CGPoint
    switch codepoint {
    case 0x256D:  // ╭ down and right
      start = CGPoint(x: x1, y: cy)
      end = CGPoint(x: cx, y: y1)
    case 0x256E:  // ╮ down and left
      start = CGPoint(x: x0, y: cy)
      end = CGPoint(x: cx, y: y1)
    case 0x256F:  // ╯ up and left
      start = CGPoint(x: x0, y: cy)
      end = CGPoint(x: cx, y: y0)
    case 0x2570:  // ╰ up and right
      start = CGPoint(x: x1, y: cy)
      end = CGPoint(x: cx, y: y0)
    default:
      return
    }

    context.clip(to: rect)
    context.setShouldAntialias(true)
    context.setStrokeColor(cgColor)
    context.setLineWidth(strokeWidth)
    context.setLineCap(.butt)
    context.beginPath()
    context.move(to: start)
    context.addArc(tangent1End: CGPoint(x: cx, y: cy), tangent2End: end, radius: radius)
    context.addLine(to: end)
    context.strokePath()
  }

  private static func drawDiagonalBox(
    _ codepoint: UInt32, in context: CGContext, box: PixelBox, rect: CGRect, cgColor: CGColor
  ) {
    let x0 = CGFloat(box.x0) / box.scale
    let x1 = CGFloat(box.x1) / box.scale
    let y0 = CGFloat(box.y0) / box.scale
    let y1 = CGFloat(box.y1) / box.scale

    context.clip(to: rect)
    context.setShouldAntialias(true)
    context.setStrokeColor(cgColor)
    context.setLineWidth(CGFloat(box.lightPx) / box.scale)
    context.setLineCap(.square)
    context.beginPath()
    if codepoint == 0x2571 || codepoint == 0x2573 {
      context.move(to: CGPoint(x: x1, y: y0))
      context.addLine(to: CGPoint(x: x0, y: y1))
    }
    if codepoint == 0x2572 || codepoint == 0x2573 {
      context.move(to: CGPoint(x: x0, y: y0))
      context.addLine(to: CGPoint(x: x1, y: y1))
    }
    context.strokePath()
  }

  private static func boxArms(for codepoint: UInt32) -> BoxArms? {
    let n = Stroke.none
    let l = Stroke.light
    let h = Stroke.heavy
    let d = Stroke.double
    switch codepoint {
    case 0x2500: return BoxArms(up: n, right: l, down: n, left: l)
    case 0x2501: return BoxArms(up: n, right: h, down: n, left: h)
    case 0x2502: return BoxArms(up: l, right: n, down: l, left: n)
    case 0x2503: return BoxArms(up: h, right: n, down: h, left: n)
    // Light and heavy corners (U+250C...U+251B)
    case 0x250C: return BoxArms(up: n, right: l, down: l, left: n)
    case 0x250D: return BoxArms(up: n, right: h, down: l, left: n)
    case 0x250E: return BoxArms(up: n, right: l, down: h, left: n)
    case 0x250F: return BoxArms(up: n, right: h, down: h, left: n)
    case 0x2510: return BoxArms(up: n, right: n, down: l, left: l)
    case 0x2511: return BoxArms(up: n, right: n, down: l, left: h)
    case 0x2512: return BoxArms(up: n, right: n, down: h, left: l)
    case 0x2513: return BoxArms(up: n, right: n, down: h, left: h)
    case 0x2514: return BoxArms(up: l, right: l, down: n, left: n)
    case 0x2515: return BoxArms(up: l, right: h, down: n, left: n)
    case 0x2516: return BoxArms(up: h, right: l, down: n, left: n)
    case 0x2517: return BoxArms(up: h, right: h, down: n, left: n)
    case 0x2518: return BoxArms(up: l, right: n, down: n, left: l)
    case 0x2519: return BoxArms(up: l, right: n, down: n, left: h)
    case 0x251A: return BoxArms(up: h, right: n, down: n, left: l)
    case 0x251B: return BoxArms(up: h, right: n, down: n, left: h)
    // Light and heavy vertical-and-right tees (U+251C...U+2523)
    case 0x251C: return BoxArms(up: l, right: l, down: l, left: n)
    case 0x251D: return BoxArms(up: l, right: h, down: l, left: n)
    case 0x251E: return BoxArms(up: h, right: l, down: l, left: n)
    case 0x251F: return BoxArms(up: l, right: l, down: h, left: n)
    case 0x2520: return BoxArms(up: h, right: l, down: h, left: n)
    case 0x2521: return BoxArms(up: h, right: h, down: l, left: n)
    case 0x2522: return BoxArms(up: l, right: h, down: h, left: n)
    case 0x2523: return BoxArms(up: h, right: h, down: h, left: n)
    // Light and heavy vertical-and-left tees (U+2524...U+252B)
    case 0x2524: return BoxArms(up: l, right: n, down: l, left: l)
    case 0x2525: return BoxArms(up: l, right: n, down: l, left: h)
    case 0x2526: return BoxArms(up: h, right: n, down: l, left: l)
    case 0x2527: return BoxArms(up: l, right: n, down: h, left: l)
    case 0x2528: return BoxArms(up: h, right: n, down: h, left: l)
    case 0x2529: return BoxArms(up: h, right: n, down: l, left: h)
    case 0x252A: return BoxArms(up: l, right: n, down: h, left: h)
    case 0x252B: return BoxArms(up: h, right: n, down: h, left: h)
    // Light and heavy down-and-horizontal tees (U+252C...U+2533)
    case 0x252C: return BoxArms(up: n, right: l, down: l, left: l)
    case 0x252D: return BoxArms(up: n, right: l, down: l, left: h)
    case 0x252E: return BoxArms(up: n, right: h, down: l, left: l)
    case 0x252F: return BoxArms(up: n, right: h, down: l, left: h)
    case 0x2530: return BoxArms(up: n, right: l, down: h, left: l)
    case 0x2531: return BoxArms(up: n, right: l, down: h, left: h)
    case 0x2532: return BoxArms(up: n, right: h, down: h, left: l)
    case 0x2533: return BoxArms(up: n, right: h, down: h, left: h)
    // Light and heavy up-and-horizontal tees (U+2534...U+253B)
    case 0x2534: return BoxArms(up: l, right: l, down: n, left: l)
    case 0x2535: return BoxArms(up: l, right: l, down: n, left: h)
    case 0x2536: return BoxArms(up: l, right: h, down: n, left: l)
    case 0x2537: return BoxArms(up: l, right: h, down: n, left: h)
    case 0x2538: return BoxArms(up: h, right: l, down: n, left: l)
    case 0x2539: return BoxArms(up: h, right: l, down: n, left: h)
    case 0x253A: return BoxArms(up: h, right: h, down: n, left: l)
    case 0x253B: return BoxArms(up: h, right: h, down: n, left: h)
    // Light and heavy crosses (U+253C...U+254B)
    case 0x253C: return BoxArms(up: l, right: l, down: l, left: l)
    case 0x253D: return BoxArms(up: l, right: l, down: l, left: h)
    case 0x253E: return BoxArms(up: l, right: h, down: l, left: l)
    case 0x253F: return BoxArms(up: l, right: h, down: l, left: h)
    case 0x2540: return BoxArms(up: h, right: l, down: l, left: l)
    case 0x2541: return BoxArms(up: l, right: l, down: h, left: l)
    case 0x2542: return BoxArms(up: h, right: l, down: h, left: l)
    case 0x2543: return BoxArms(up: h, right: l, down: l, left: h)
    case 0x2544: return BoxArms(up: h, right: h, down: l, left: l)
    case 0x2545: return BoxArms(up: l, right: l, down: h, left: h)
    case 0x2546: return BoxArms(up: l, right: h, down: h, left: l)
    case 0x2547: return BoxArms(up: h, right: h, down: l, left: h)
    case 0x2548: return BoxArms(up: l, right: h, down: h, left: h)
    case 0x2549: return BoxArms(up: h, right: l, down: h, left: h)
    case 0x254A: return BoxArms(up: h, right: h, down: h, left: l)
    case 0x254B: return BoxArms(up: h, right: h, down: h, left: h)
    // Double and mixed single/double lines (U+2550...U+256C)
    case 0x2550: return BoxArms(up: n, right: d, down: n, left: d)
    case 0x2551: return BoxArms(up: d, right: n, down: d, left: n)
    case 0x2552: return BoxArms(up: n, right: d, down: l, left: n)
    case 0x2553: return BoxArms(up: n, right: l, down: d, left: n)
    case 0x2554: return BoxArms(up: n, right: d, down: d, left: n)
    case 0x2555: return BoxArms(up: n, right: n, down: l, left: d)
    case 0x2556: return BoxArms(up: n, right: n, down: d, left: l)
    case 0x2557: return BoxArms(up: n, right: n, down: d, left: d)
    case 0x2558: return BoxArms(up: l, right: d, down: n, left: n)
    case 0x2559: return BoxArms(up: d, right: l, down: n, left: n)
    case 0x255A: return BoxArms(up: d, right: d, down: n, left: n)
    case 0x255B: return BoxArms(up: l, right: n, down: n, left: d)
    case 0x255C: return BoxArms(up: d, right: n, down: n, left: l)
    case 0x255D: return BoxArms(up: d, right: n, down: n, left: d)
    case 0x255E: return BoxArms(up: l, right: d, down: l, left: n)
    case 0x255F: return BoxArms(up: d, right: l, down: d, left: n)
    case 0x2560: return BoxArms(up: d, right: d, down: d, left: n)
    case 0x2561: return BoxArms(up: l, right: n, down: l, left: d)
    case 0x2562: return BoxArms(up: d, right: n, down: d, left: l)
    case 0x2563: return BoxArms(up: d, right: n, down: d, left: d)
    case 0x2564: return BoxArms(up: n, right: d, down: l, left: d)
    case 0x2565: return BoxArms(up: n, right: l, down: d, left: l)
    case 0x2566: return BoxArms(up: n, right: d, down: d, left: d)
    case 0x2567: return BoxArms(up: l, right: d, down: n, left: d)
    case 0x2568: return BoxArms(up: d, right: l, down: n, left: l)
    case 0x2569: return BoxArms(up: d, right: d, down: n, left: d)
    case 0x256A: return BoxArms(up: l, right: d, down: l, left: d)
    case 0x256B: return BoxArms(up: d, right: l, down: d, left: l)
    case 0x256C: return BoxArms(up: d, right: d, down: d, left: d)
    // Half lines and light/heavy transitions (U+2574...U+257F)
    case 0x2574: return BoxArms(up: n, right: n, down: n, left: l)
    case 0x2575: return BoxArms(up: l, right: n, down: n, left: n)
    case 0x2576: return BoxArms(up: n, right: l, down: n, left: n)
    case 0x2577: return BoxArms(up: n, right: n, down: l, left: n)
    case 0x2578: return BoxArms(up: n, right: n, down: n, left: h)
    case 0x2579: return BoxArms(up: h, right: n, down: n, left: n)
    case 0x257A: return BoxArms(up: n, right: h, down: n, left: n)
    case 0x257B: return BoxArms(up: n, right: n, down: h, left: n)
    case 0x257C: return BoxArms(up: n, right: h, down: n, left: l)
    case 0x257D: return BoxArms(up: l, right: n, down: h, left: n)
    case 0x257E: return BoxArms(up: n, right: l, down: n, left: h)
    case 0x257F: return BoxArms(up: h, right: n, down: l, left: n)
    default: return nil
    }
  }

  // MARK: - Braille Patterns (U+2800...U+28FF)

  private static func drawBraille(
    _ codepoint: UInt32, in context: CGContext, box: PixelBox, layout: TerminalLayout,
    color: TerminalColor, alpha: CGFloat
  ) {
    let bits = codepoint - 0x2800
    guard bits != 0 else { return }

    context.setShouldAntialias(false)
    context.setFillColor(color.ink(alpha: alpha).cgColor)

    let nominalW = Int((layout.column * box.scale).rounded())
    let nominalH = Int((TerminalLayout.row * box.scale).rounded())
    let dotW = max(1, min(box.width / 3, Int((CGFloat(nominalW) * 0.24).rounded())))
    let dotH = max(1, min(box.height / 6, max(dotW, Int((CGFloat(nominalH) * 0.11).rounded()))))

    let leftSlotEnd = box.x0 + box.width / 2
    let col0X = box.x0 + max(0, (leftSlotEnd - box.x0 - dotW) / 2)
    let col1X = leftSlotEnd + max(0, (box.x1 - leftSlotEnd - dotW) / 2)

    func rowY(_ row: Int) -> Int {
      let slotTop = box.y0 + (row * box.height) / 4
      let slotBottom = box.y0 + ((row + 1) * box.height) / 4
      return slotTop + max(0, (slotBottom - slotTop - dotH) / 2)
    }

    let dots: [(UInt32, Int, Int)] = [
      (0x01, col0X, rowY(0)),
      (0x02, col0X, rowY(1)),
      (0x04, col0X, rowY(2)),
      (0x08, col1X, rowY(0)),
      (0x10, col1X, rowY(1)),
      (0x20, col1X, rowY(2)),
      (0x40, col0X, rowY(3)),
      (0x80, col1X, rowY(3))
    ]
    for (mask, x, y) in dots where bits & mask != 0 {
      box.fill(context, x, y, x + dotW, y + dotH)
    }
  }

  // MARK: - Powerline Symbols (U+E0B0...U+E0BF)

  private static func drawPowerline(
    _ codepoint: UInt32, in context: CGContext, box: PixelBox, rect: CGRect,
    color: TerminalColor, alpha: CGFloat
  ) {
    let cgColor = color.ink(alpha: alpha).cgColor
    let x0 = CGFloat(box.x0) / box.scale
    let x1 = CGFloat(box.x1) / box.scale
    let y0 = CGFloat(box.y0) / box.scale
    let y1 = CGFloat(box.y1) / box.scale
    let midY = CGFloat(box.y0 + box.y1) * 0.5 / box.scale
    let w = x1 - x0
    let ry = (y1 - y0) * 0.5
    let strokeWidth = CGFloat(box.lightPx) / box.scale
    let kappa: CGFloat = 0.5522847498

    context.clip(to: rect)
    context.setShouldAntialias(true)

    switch codepoint {
    case 0xE0B0:
      // Solid right-pointing triangle
      context.setFillColor(cgColor)
      context.beginPath()
      context.move(to: CGPoint(x: x0, y: y0))
      context.addLine(to: CGPoint(x: x1, y: midY))
      context.addLine(to: CGPoint(x: x0, y: y1))
      context.closePath()
      context.fillPath()
    case 0xE0B1:
      // Thin right-pointing chevron
      let inset = strokeWidth * 0.5
      context.setStrokeColor(cgColor)
      context.setLineWidth(strokeWidth)
      context.setLineJoin(.round)
      context.setLineCap(.square)
      context.beginPath()
      context.move(to: CGPoint(x: x0, y: y0))
      context.addLine(to: CGPoint(x: x1 - inset, y: midY))
      context.addLine(to: CGPoint(x: x0, y: y1))
      context.strokePath()
    case 0xE0B2:
      // Solid left-pointing triangle
      context.setFillColor(cgColor)
      context.beginPath()
      context.move(to: CGPoint(x: x1, y: y0))
      context.addLine(to: CGPoint(x: x0, y: midY))
      context.addLine(to: CGPoint(x: x1, y: y1))
      context.closePath()
      context.fillPath()
    case 0xE0B3:
      // Thin left-pointing chevron
      let inset = strokeWidth * 0.5
      context.setStrokeColor(cgColor)
      context.setLineWidth(strokeWidth)
      context.setLineJoin(.round)
      context.setLineCap(.square)
      context.beginPath()
      context.move(to: CGPoint(x: x1, y: y0))
      context.addLine(to: CGPoint(x: x0 + inset, y: midY))
      context.addLine(to: CGPoint(x: x1, y: y1))
      context.strokePath()
    case 0xE0B4:
      // Solid right semicircle
      context.setFillColor(cgColor)
      context.beginPath()
      context.move(to: CGPoint(x: x0, y: y0))
      context.addCurve(
        to: CGPoint(x: x1, y: midY),
        control1: CGPoint(x: x0 + w * kappa, y: y0),
        control2: CGPoint(x: x1, y: midY - ry * kappa))
      context.addCurve(
        to: CGPoint(x: x0, y: y1),
        control1: CGPoint(x: x1, y: midY + ry * kappa),
        control2: CGPoint(x: x0 + w * kappa, y: y1))
      context.closePath()
      context.fillPath()
    case 0xE0B5:
      // Thin right semicircle
      let inset = strokeWidth * 0.5
      let tipX = max(x0, x1 - inset)
      let span = tipX - x0
      context.setStrokeColor(cgColor)
      context.setLineWidth(strokeWidth)
      context.setLineCap(.butt)
      context.beginPath()
      context.move(to: CGPoint(x: x0, y: y0 + inset))
      context.addCurve(
        to: CGPoint(x: tipX, y: midY),
        control1: CGPoint(x: x0 + span * kappa, y: y0 + inset),
        control2: CGPoint(x: tipX, y: midY - (ry - inset) * kappa))
      context.addCurve(
        to: CGPoint(x: x0, y: y1 - inset),
        control1: CGPoint(x: tipX, y: midY + (ry - inset) * kappa),
        control2: CGPoint(x: x0 + span * kappa, y: y1 - inset))
      context.strokePath()
    case 0xE0B6:
      // Solid left semicircle
      context.setFillColor(cgColor)
      context.beginPath()
      context.move(to: CGPoint(x: x1, y: y0))
      context.addCurve(
        to: CGPoint(x: x0, y: midY),
        control1: CGPoint(x: x1 - w * kappa, y: y0),
        control2: CGPoint(x: x0, y: midY - ry * kappa))
      context.addCurve(
        to: CGPoint(x: x1, y: y1),
        control1: CGPoint(x: x0, y: midY + ry * kappa),
        control2: CGPoint(x: x1 - w * kappa, y: y1))
      context.closePath()
      context.fillPath()
    case 0xE0B7:
      // Thin left semicircle
      let inset = strokeWidth * 0.5
      let tipX = min(x1, x0 + inset)
      let span = x1 - tipX
      context.setStrokeColor(cgColor)
      context.setLineWidth(strokeWidth)
      context.setLineCap(.butt)
      context.beginPath()
      context.move(to: CGPoint(x: x1, y: y0 + inset))
      context.addCurve(
        to: CGPoint(x: tipX, y: midY),
        control1: CGPoint(x: x1 - span * kappa, y: y0 + inset),
        control2: CGPoint(x: tipX, y: midY - (ry - inset) * kappa))
      context.addCurve(
        to: CGPoint(x: x1, y: y1 - inset),
        control1: CGPoint(x: tipX, y: midY + (ry - inset) * kappa),
        control2: CGPoint(x: x1 - span * kappa, y: y1 - inset))
      context.strokePath()
    case 0xE0B8:
      // Lower-left solid triangle
      context.setFillColor(cgColor)
      context.beginPath()
      context.move(to: CGPoint(x: x0, y: y0))
      context.addLine(to: CGPoint(x: x1, y: y1))
      context.addLine(to: CGPoint(x: x0, y: y1))
      context.closePath()
      context.fillPath()
    case 0xE0B9, 0xE0BF:
      // Thin backslash diagonal
      context.setStrokeColor(cgColor)
      context.setLineWidth(strokeWidth)
      context.setLineCap(.square)
      context.beginPath()
      context.move(to: CGPoint(x: x0, y: y0))
      context.addLine(to: CGPoint(x: x1, y: y1))
      context.strokePath()
    case 0xE0BA:
      // Lower-right solid triangle
      context.setFillColor(cgColor)
      context.beginPath()
      context.move(to: CGPoint(x: x1, y: y0))
      context.addLine(to: CGPoint(x: x1, y: y1))
      context.addLine(to: CGPoint(x: x0, y: y1))
      context.closePath()
      context.fillPath()
    case 0xE0BB, 0xE0BD:
      // Thin forward-slash diagonal
      context.setStrokeColor(cgColor)
      context.setLineWidth(strokeWidth)
      context.setLineCap(.square)
      context.beginPath()
      context.move(to: CGPoint(x: x1, y: y0))
      context.addLine(to: CGPoint(x: x0, y: y1))
      context.strokePath()
    case 0xE0BC:
      // Upper-left solid triangle
      context.setFillColor(cgColor)
      context.beginPath()
      context.move(to: CGPoint(x: x0, y: y0))
      context.addLine(to: CGPoint(x: x1, y: y0))
      context.addLine(to: CGPoint(x: x0, y: y1))
      context.closePath()
      context.fillPath()
    case 0xE0BE:
      // Upper-right solid triangle
      context.setFillColor(cgColor)
      context.beginPath()
      context.move(to: CGPoint(x: x0, y: y0))
      context.addLine(to: CGPoint(x: x1, y: y0))
      context.addLine(to: CGPoint(x: x1, y: y1))
      context.closePath()
      context.fillPath()
    default:
      break
    }
  }
}
