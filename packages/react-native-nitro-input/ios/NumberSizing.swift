//
//  NumberSizing.swift
//  NitroInput
//
//  What a number's size follows, worked out before its view exists
//  (`HybridNitroNumberMeasure`, on the JS thread) with the fonts and widths
//  the view lays out with (`NitroNumberView.reportIntrinsicSize`).
//
//  Mirrors `NumberSizing.kt` on Android.
//

import Foundation
import NitroModules
import UIKit

private typealias RollingEngine = margelo.nitro.nitroinput.RollingEngine

// MARK: - Props

/// The props a number's size follows, under the names both
/// `HybridNitroNumberView` and `NitroNumberSizing` give them, so one mapping
/// serves the view and the measure that runs before it exists.
protocol NumberSizingProps {
  var hidden: Bool? { get }
  var fractionDigits: Double? { get }
  var minimumIntegerDigits: Double? { get }
  var groupingSeparator: String? { get }
  var decimalSeparator: String? { get }
  var prefix: String? { get }
  var suffix: String? { get }
  var signDisplay: NitroNumberSignDisplay? { get }
  var plusSign: String? { get }
  var minusSign: String? { get }
  var digitGlyphs: [String]? { get }
  var groupingSizes: [Double]? { get }
  var textSize: Double? { get }
  var prefixFontSize: Double? { get }
  var suffixFontSize: Double? { get }
  var fractionFontSize: Double? { get }
  var textWeight: Double? { get }
  var textFamily: String? { get }
  var textLetterSpacing: Double? { get }
  var prefixSpacing: Double? { get }
  var suffixSpacing: Double? { get }
  var tabularNums: Bool? { get }
  var allowFontScaling: Bool? { get }
  var maxFontSizeMultiplier: Double? { get }
}

extension HybridNitroNumberView: NumberSizingProps {}
extension NitroNumberSizing: NumberSizingProps {}

enum NumberMapping {
  /// The format, but for `digitMax`, which only a moving wheel reads.
  static func format(_ p: some NumberSizingProps) -> NitroNumberView.Format {
    var format = NitroNumberView.Format()
    format.hidden = p.hidden ?? false
    format.fractionDigits = clampInt(p.fractionDigits, 0, 9, fallback: 0)
    format.minimumIntegerDigits = clampInt(p.minimumIntegerDigits, 1, 15, fallback: 1)
    format.groupingSeparator = p.groupingSeparator ?? ""
    format.decimalSeparator = p.decimalSeparator ?? "."
    format.prefix = p.prefix ?? ""
    format.suffix = p.suffix ?? ""
    format.signDisplay = signDisplay(p.signDisplay)
    format.plusSign = p.plusSign.flatMap { $0.isEmpty ? nil : $0 } ?? "+"
    format.minusSign = p.minusSign.flatMap { $0.isEmpty ? nil : $0 } ?? "-"
    format.groupingSizes = (p.groupingSizes ?? []).map { $0.isFinite ? max(0, Int($0.rounded())) : 0 }
    return format
  }

  /// The typography a width or a height follows; colours and alignment are the view's to add.
  static func sizingTypography(_ p: some NumberSizingProps) -> NitroNumberView.Typography {
    var typography = NitroNumberView.Typography()
    typography.fontSize = CGFloat(p.textSize ?? 32)
    typography.prefixFontSize = p.prefixFontSize.map { CGFloat($0) }
    typography.suffixFontSize = p.suffixFontSize.map { CGFloat($0) }
    typography.fractionFontSize = p.fractionFontSize.flatMap { $0.isFinite && $0 > 0 ? CGFloat($0) : nil }
    typography.fontWeight = CGFloat(p.textWeight ?? 400)
    typography.fontFamily = p.textFamily
    typography.letterSpacing = p.textLetterSpacing.flatMap { $0.isFinite ? CGFloat($0) : nil } ?? 0
    typography.prefixSpacing = p.prefixSpacing.flatMap { $0.isFinite ? CGFloat($0) : nil }
    typography.suffixSpacing = p.suffixSpacing.flatMap { $0.isFinite ? CGFloat($0) : nil }
    typography.tabularNums = p.tabularNums ?? true
    typography.digitGlyphs = p.digitGlyphs ?? []
    typography.allowFontScaling = p.allowFontScaling ?? false
    typography.maxFontSizeMultiplier = CGFloat(max(0, p.maxFontSizeMultiplier ?? 0))
    return typography
  }

  private static func clampInt(_ value: Double?, _ lower: Int, _ upper: Int, fallback: Int) -> Int {
    guard let value, value.isFinite else { return fallback }
    return min(upper, max(lower, Int(value.rounded())))
  }

  /// `RollingEngine.setSignDisplay`'s modes.
  private static func signDisplay(_ mode: NitroNumberSignDisplay?) -> Int32 {
    guard let mode else { return 0 }
    switch mode {
    case .auto: return 0
    case .always: return 1
    case .exceptzero: return 2
    case .negative: return 3
    case .never: return 4
    default: return 0
    }
  }
}

// MARK: - Fonts

/// A number's digit / prefix / suffix / fraction fonts, their advances and the
/// spacing between them: all its size follows. The view's `FontSet` adds the
/// colours, alignment and glyph images it draws with.
///
/// Not thread-safe: the view's lives on the main thread, the measure's under
/// its lock.
class NumberFonts {
  typealias GlyphRole = NitroNumberView.GlyphRole

  /// Drawn, and read aloud, for the sign, the digits and the separators of a
  /// hidden figure: always as many, so not even its length shows.
  static let hiddenText = "••••"

  let digit: UIFont
  let prefix: UIFont
  let suffix: UIFont
  let fraction: UIFont
  /// The Dynamic Type multiplier the fonts and spacing are scaled by.
  let scale: CGFloat
  /// The glyphs drawn for 0…9.
  let glyphs: [String]
  /// Letter spacing after a digit / prefix / suffix glyph, and the spacing at the affix seams (nil: the letter spacing), scaled with the fonts.
  let digitSpacing: CGFloat
  let prefixLetterSpacing: CGFloat
  let suffixLetterSpacing: CGFloat
  let fractionLetterSpacing: CGFloat
  let prefixSeam: CGFloat?
  let suffixSeam: CGFloat?
  /// Height of the line box (the digit font's line height).
  let lineHeight: CGFloat
  /// Each digit at its own advance instead of the widest's (`tabularNums={false}`).
  let proportional: Bool
  /// Width of the widest digit glyph.
  private(set) var digitWidth: CGFloat = 0
  /// The advance of each digit 0…9.
  private(set) var digitWidths: [CGFloat] = []
  /// The same for the fraction digits, in their own font.
  private(set) var fractionDigitWidth: CGFloat = 0
  private(set) var fractionDigitWidths: [CGFloat] = []

  // Keyed by a value type rather than a concatenated string: a lookup on the
  // frame path must not allocate.
  struct GlyphKey: Hashable {
    let text: String
    let role: GlyphRole
  }
  private var widthCache: [GlyphKey: CGFloat] = [:]

  init(_ t: NitroNumberView.Typography) {
    scale = NitroNumberView.systemFontMultiplier(t)
    proportional = !t.tabularNums
    digit = NitroNumberView.makeFont(size: t.fontSize * scale, weight: t.fontWeight, family: t.fontFamily, tabular: t.tabularNums)
    prefix = NitroNumberView.makeFont(size: (t.prefixFontSize ?? t.fontSize) * scale, weight: t.fontWeight, family: t.fontFamily, tabular: t.tabularNums)
    suffix = NitroNumberView.makeFont(size: (t.suffixFontSize ?? t.fontSize) * scale, weight: t.fontWeight, family: t.fontFamily, tabular: t.tabularNums)
    fraction = NitroNumberView.makeFont(size: (t.fractionFontSize ?? t.fontSize) * scale, weight: t.fontWeight, family: t.fontFamily, tabular: t.tabularNums)
    glyphs = Self.digitGlyphs(t)
    digitSpacing = t.letterSpacing * scale
    prefixLetterSpacing = t.letterSpacing * scale * (prefix.pointSize / digit.pointSize)
    suffixLetterSpacing = t.letterSpacing * scale * (suffix.pointSize / digit.pointSize)
    fractionLetterSpacing = t.letterSpacing * scale * (fraction.pointSize / digit.pointSize)
    prefixSeam = t.prefixSpacing.map { [scale] in $0 * scale }
    suffixSeam = t.suffixSpacing.map { [scale] in $0 * scale }
    lineHeight = ceil(digit.lineHeight)
    digitWidths = glyphs.map { width(of: $0, role: .digit) }
    digitWidth = digitWidths.max() ?? 0
    fractionDigitWidths = glyphs.map { width(of: $0, role: .fraction) }
    fractionDigitWidth = fractionDigitWidths.max() ?? 0
  }

  static func digitGlyphs(_ t: NitroNumberView.Typography) -> [String] {
    t.digitGlyphs.count == 10 && !t.digitGlyphs.contains(where: \.isEmpty) ? t.digitGlyphs : (0...9).map { String($0) }
  }

  /// The widest digit of `role`'s font (the digits' or the fraction's).
  func digitWidth(for role: GlyphRole) -> CGFloat {
    role == .fraction ? fractionDigitWidth : digitWidth
  }

  func digitWidths(for role: GlyphRole) -> [CGFloat] {
    role == .fraction ? fractionDigitWidths : digitWidths
  }

  func font(for role: GlyphRole) -> UIFont {
    switch role {
    case .digit: return digit
    case .prefix: return prefix
    case .suffix: return suffix
    case .fraction: return fraction
    }
  }

  /// Letter spacing after a glyph of `role`.
  func spacing(for role: GlyphRole) -> CGFloat {
    switch role {
    case .digit: return digitSpacing
    case .prefix: return prefixLetterSpacing
    case .suffix: return suffixLetterSpacing
    case .fraction: return fractionLetterSpacing
    }
  }

  func width(of text: String, role: GlyphRole) -> CGFloat {
    let key = GlyphKey(text: text, role: role)
    if let cached = widthCache[key] { return cached }
    let width = NSAttributedString(string: text, attributes: [.font: font(for: role)]).size().width
    widthCache[key] = width
    return width
  }
}

// MARK: - Measuring

/// Measures a number on the JS thread, before its view exists, with
/// `NumberFonts` and the `RollingEngine` the view uses, so it lays out at its
/// real size in the commit that mounts it.
///
/// Mirrors `HybridNitroNumberMeasure` on Android.
final class HybridNitroNumberMeasure: HybridNitroNumberMeasureSpec {
  // Reused across calls and reconfigured by each; the lock keeps a second
  // runtime out while one measures.
  private var engine = RollingEngine()
  private let lock = NSLock()

  /// Making a font set measures twenty digits, and a screen shows many numbers in few styles.
  private struct FontKey: Hashable {
    let typography: NitroNumberView.Typography
    let scale: CGFloat
  }
  private var fontSets: [FontKey: NumberFonts] = [:]
  private static let fontCapacity = 32

  func measure(sizing: NitroNumberSizing) throws -> NitroNumberSize {
    lock.lock()
    defer { lock.unlock() }
    let format = NumberMapping.format(sizing)
    let fonts = fonts(for: NumberMapping.sizingTypography(sizing))
    // The first value a view shows snaps, as it does here.
    engine.reset()
    engine.setSignDisplay(format.signDisplay)
    engine.setFormat(Int32(format.fractionDigits), Int32(format.minimumIntegerDigits))
    engine.animateTo(sizing.value, 0)
    let width = settledWidth(format: format, fonts: fonts, rtl: sizing.rightToLeft ?? false)
    return NitroNumberSize(width: Double(ceil(width)), height: Double(fonts.lineHeight))
  }

  private func fonts(for typography: NitroNumberView.Typography) -> NumberFonts {
    let key = FontKey(typography: typography, scale: NitroNumberView.systemFontMultiplier(typography))
    if let cached = fontSets[key] { return cached }
    let fonts = NumberFonts(typography)
    // A family that isn't registered yet measures as the system font: not
    // kept, or it would still be that once the app has loaded the family.
    if let family = typography.fontFamily, !family.isEmpty, !NitroNumberView.isFontAvailable(family) { return fonts }
    if fontSets.count >= Self.fontCapacity { fontSets.removeAll(keepingCapacity: true) }
    fontSets[key] = fonts
    return fonts
  }

  /// The run `NitroNumberView.buildElements` lays out, at rest: every wheel
  /// open on its target digit and no text swapping.
  private func settledWidth(format: NitroNumberView.Format, fonts: NumberFonts, rtl: Bool) -> CGFloat {
    var widths: [CGFloat] = []
    var roles: [NumberFonts.GlyphRole] = []
    func add(_ text: String, _ role: NumberFonts.GlyphRole) {
      guard !text.isEmpty else { return }
      widths.append(fonts.width(of: text, role: role))
      roles.append(role)
    }

    let sign = !format.hidden && engine.settledNegative() ? (engine.signPositive() ? format.plusSign : format.minusSign) : ""
    if rtl {
      let suffix = NitroNumberView.splitAffix(format.suffix, spaceAtEnd: false)
      add(suffix.ink, .suffix)
      add(suffix.gap, .suffix)
    } else {
      add(sign, .digit)
      add(format.prefix, .prefix)
    }
    let fd = format.fractionDigits
    if format.hidden { add(NumberFonts.hiddenText, .digit) }
    let count = format.hidden ? 0 : Int(engine.settledPowerCount())
    for power in stride(from: count - 1, through: 0, by: -1) {
      let role: NumberFonts.GlyphRole = power < fd ? .fraction : .digit
      let digit = max(0, min(9, Int(engine.targetDigit(Int32(power)))))
      widths.append(fonts.proportional ? fonts.digitWidths(for: role)[digit] : fonts.digitWidth(for: role))
      // The view spaces every wheel as an integer digit (`applySpacing`).
      roles.append(.digit)
      if power > fd, NitroNumberView.isGroupBoundary(power - fd, sizes: format.groupingSizes) {
        add(format.groupingSeparator, .digit)
      }
      if fd > 0, power == fd { add(format.decimalSeparator, .fraction) }
    }
    if rtl {
      let prefix = NitroNumberView.splitAffix(format.prefix, spaceAtEnd: true)
      add(prefix.gap, .prefix)
      add(prefix.ink, .prefix)
      add(sign, .digit)
    } else {
      add(format.suffix, .suffix)
    }

    // `applySpacing`: letter spacing after every cell, and the seams in its
    // place at the affix's edge that faces the digits.
    var gaps = roles.map { fonts.spacing(for: $0) }
    if let seam = fonts.prefixSeam {
      if !rtl, let last = roles.lastIndex(of: .prefix) {
        gaps[last] = seam
      } else if rtl, let first = roles.firstIndex(of: .prefix), first > 0 {
        gaps[first - 1] = seam
      }
    }
    if let seam = fonts.suffixSeam {
      if !rtl, let first = roles.firstIndex(of: .suffix), first > 0 {
        gaps[first - 1] = seam
      } else if rtl, let last = roles.lastIndex(of: .suffix) {
        gaps[last] = seam
      }
    }
    return zip(widths, gaps).reduce(CGFloat(0)) { $0 + ($1.0 + $1.1) }
  }
}
