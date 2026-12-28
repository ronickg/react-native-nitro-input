package com.margelo.nitro.nitroinput

import android.content.res.AssetManager
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import android.text.TextPaint
import com.facebook.react.common.assets.ReactFontManager
import com.margelo.nitro.nitroinput.NitroNumberView.Format
import com.margelo.nitro.nitroinput.NitroNumberView.GlyphRole
import com.margelo.nitro.nitroinput.NitroNumberView.Typography
import kotlin.math.ceil
import kotlin.math.min

/**
 * What a number's size follows, worked out before its view exists
 * ([HybridNitroNumberMeasure], on the JS thread) with the fonts and widths the
 * view lays out with (`NitroNumberView.reportIntrinsicSize`).
 *
 * Mirrors `NumberSizing.swift` on iOS.
 */

/**
 * The props a number's size follows, under the names both
 * [HybridNitroNumberView] and [NitroNumberSizing] give them, so one mapping
 * serves the view and the measure that runs before it exists.
 */
internal interface NumberSizingProps {
  val hidden: Boolean?
  val fractionDigits: Double?
  val minimumIntegerDigits: Double?
  val groupingSeparator: String?
  val decimalSeparator: String?
  val prefix: String?
  val suffix: String?
  val signDisplay: NitroNumberSignDisplay?
  val plusSign: String?
  val minusSign: String?
  val digitGlyphs: Array<String>?
  val groupingSizes: DoubleArray?
  val textSize: Double?
  val prefixFontSize: Double?
  val suffixFontSize: Double?
  val fractionFontSize: Double?
  val textWeight: Double?
  val textFamily: String?
  val textLetterSpacing: Double?
  val prefixSpacing: Double?
  val suffixSpacing: Double?
  val tabularNums: Boolean?
  val allowFontScaling: Boolean?
  val maxFontSizeMultiplier: Double?
}

/** [NitroNumberSizing] read through [NumberSizingProps]. */
internal class NumberMeasureProps(s: NitroNumberSizing) : NumberSizingProps {
  override val hidden = s.hidden
  override val fractionDigits = s.fractionDigits
  override val minimumIntegerDigits = s.minimumIntegerDigits
  override val groupingSeparator = s.groupingSeparator
  override val decimalSeparator = s.decimalSeparator
  override val prefix = s.prefix
  override val suffix = s.suffix
  override val signDisplay = s.signDisplay
  override val plusSign = s.plusSign
  override val minusSign = s.minusSign
  override val digitGlyphs = s.digitGlyphs
  override val groupingSizes = s.groupingSizes
  override val textSize = s.textSize
  override val prefixFontSize = s.prefixFontSize
  override val suffixFontSize = s.suffixFontSize
  override val fractionFontSize = s.fractionFontSize
  override val textWeight = s.textWeight
  override val textFamily = s.textFamily
  override val textLetterSpacing = s.textLetterSpacing
  override val prefixSpacing = s.prefixSpacing
  override val suffixSpacing = s.suffixSpacing
  override val tabularNums = s.tabularNums
  override val allowFontScaling = s.allowFontScaling
  override val maxFontSizeMultiplier = s.maxFontSizeMultiplier
}

private fun clampInt(value: Double?, lower: Int, upper: Int, fallback: Int): Int =
  if (value == null || !value.isFinite()) fallback else Math.rint(value).toInt().coerceIn(lower, upper)

/** The format, but for `digitMax`, which only a moving wheel reads. */
internal fun numberFormatOf(p: NumberSizingProps) = Format(
  hidden = p.hidden ?: false,
  fractionDigits = clampInt(p.fractionDigits, 0, 9, 0),
  minimumIntegerDigits = clampInt(p.minimumIntegerDigits, 1, 15, 1),
  groupingSeparator = p.groupingSeparator ?: "",
  decimalSeparator = p.decimalSeparator ?: ".",
  prefix = p.prefix ?: "",
  suffix = p.suffix ?: "",
  signDisplay = when (p.signDisplay) {
    NitroNumberSignDisplay.ALWAYS -> 1
    NitroNumberSignDisplay.EXCEPTZERO -> 2
    NitroNumberSignDisplay.NEGATIVE -> 3
    NitroNumberSignDisplay.NEVER -> 4
    NitroNumberSignDisplay.AUTO, null -> 0
  },
  plusSign = p.plusSign?.takeIf { it.isNotEmpty() } ?: "+",
  minusSign = p.minusSign?.takeIf { it.isNotEmpty() } ?: "-",
  groupingSizes = p.groupingSizes?.map { if (it.isFinite()) Math.max(0, Math.rint(it).toInt()) else 0 } ?: emptyList(),
)

/** The typography a width or a height follows; colours and alignment are the view's to add. */
internal fun numberSizingTypographyOf(p: NumberSizingProps) = Typography(
  fontSize = (p.textSize ?: 32.0).toFloat(),
  prefixFontSize = p.prefixFontSize?.toFloat(),
  suffixFontSize = p.suffixFontSize?.toFloat(),
  fractionFontSize = p.fractionFontSize?.takeIf { it.isFinite() && it > 0 }?.toFloat(),
  fontWeight = clampInt(p.textWeight, 100, 900, 400),
  fontFamily = p.textFamily,
  letterSpacing = p.textLetterSpacing?.takeIf { it.isFinite() }?.toFloat() ?: 0f,
  prefixSpacing = p.prefixSpacing?.takeIf { it.isFinite() }?.toFloat(),
  suffixSpacing = p.suffixSpacing?.takeIf { it.isFinite() }?.toFloat(),
  tabularNums = p.tabularNums ?: true,
  digitGlyphs = p.digitGlyphs?.toList() ?: emptyList(),
  allowFontScaling = p.allowFontScaling ?: false,
  maxFontSizeMultiplier = Math.max(0.0, p.maxFontSizeMultiplier ?: 0.0).toFloat(),
)

/**
 * A number's digit / prefix / suffix / fraction paints, their advances and the
 * spacing between them, in px: all its size follows. The view's `FontSet` adds
 * the colours, alignment and glyph caches it draws with.
 *
 * Not thread-safe: the view's lives on the main thread, the measure's under
 * its lock.
 */
internal open class NumberFonts(
  t: Typography,
  density: Float,
  /** The system's font scale (`Configuration.fontScale`), applied under `allowFontScaling`. */
  fontScale: Float,
  assets: AssetManager?,
  val typeface: Typeface = makeTypeface(t, assets),
) {
  protected val scale = when {
    !t.allowFontScaling -> 1f
    t.maxFontSizeMultiplier > 0f -> min(fontScale, t.maxFontSizeMultiplier)
    else -> fontScale
  }
  val digit = makePaint(t, t.fontSize * scale * density)
  val prefix = makePaint(t, (t.prefixFontSize ?: t.fontSize) * scale * density)
  val suffix = makePaint(t, (t.suffixFontSize ?: t.fontSize) * scale * density)
  val fraction = makePaint(t, (t.fractionFontSize ?: t.fontSize) * scale * density)
  /** The glyphs drawn for 0…9. */
  val glyphs: Array<String> =
    if (t.digitGlyphs.size == 10 && t.digitGlyphs.none { it.isEmpty() }) t.digitGlyphs.toTypedArray() else DIGITS
  /** Letter spacing after a digit / prefix / suffix / fraction glyph, and the seams (null: the letter spacing). */
  val digitSpacing = t.letterSpacing * scale * density
  val prefixLetterSpacing = digitSpacing * ((t.prefixFontSize ?: t.fontSize) / t.fontSize)
  val suffixLetterSpacing = digitSpacing * ((t.suffixFontSize ?: t.fontSize) / t.fontSize)
  val fractionLetterSpacing = digitSpacing * ((t.fractionFontSize ?: t.fontSize) / t.fontSize)
  val prefixSeam = t.prefixSpacing?.let { it * scale * density }
  val suffixSeam = t.suffixSpacing?.let { it * scale * density }
  protected val digitMetrics: Paint.FontMetrics = digit.fontMetrics
  /** Height of the line box (the digit paint's line height). */
  val lineHeight: Float = ceil(digitMetrics.descent - digitMetrics.ascent)
  /** Each digit at its own advance instead of the widest's (`tabularNums={false}`). */
  val proportional = !t.tabularNums
  /** The advance of each digit 0…9, and of the widest. */
  val digitWidths = FloatArray(10) { digit.measureText(glyphs[it]) }
  val digitWidth: Float = digitWidths.max()
  /** The same for the fraction digits, in their own font. */
  val fractionDigitWidths = FloatArray(10) { fraction.measureText(glyphs[it]) }
  val fractionDigitWidth: Float = fractionDigitWidths.max()

  fun paint(role: GlyphRole): TextPaint = when (role) {
    GlyphRole.DIGIT -> digit
    GlyphRole.PREFIX -> prefix
    GlyphRole.SUFFIX -> suffix
    GlyphRole.FRACTION -> fraction
  }

  /** The widest digit of [role]'s font (the digits' or the fraction's). */
  fun digitWidth(role: GlyphRole): Float = if (role == GlyphRole.FRACTION) fractionDigitWidth else digitWidth

  fun digitWidths(role: GlyphRole): FloatArray = if (role == GlyphRole.FRACTION) fractionDigitWidths else digitWidths

  /** Letter spacing after a glyph of [role]. */
  fun spacing(role: GlyphRole): Float = when (role) {
    GlyphRole.DIGIT -> digitSpacing
    GlyphRole.PREFIX -> prefixLetterSpacing
    GlyphRole.SUFFIX -> suffixLetterSpacing
    GlyphRole.FRACTION -> fractionLetterSpacing
  }

  private fun makePaint(t: Typography, sizePx: Float): TextPaint {
    val paint = TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG)
    paint.typeface = typeface
    paint.textSize = sizePx
    // Tabular figures unless each digit is laid out at its own width.
    paint.fontFeatureSettings = if (t.tabularNums) "tnum" else "pnum"
    return paint
  }

  companion object {
    private val DIGITS = Array(10) { it.toString() }

    fun makeTypeface(t: Typography, assets: AssetManager?): Typeface {
      val family = t.fontFamily
      return try {
        if (!family.isNullOrEmpty()) {
          ReactFontManager.getInstance().getTypeface(family, Typeface.NORMAL, t.fontWeight, assets)
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
          Typeface.create(Typeface.DEFAULT, t.fontWeight, false)
        } else if (t.fontWeight >= 600) {
          Typeface.DEFAULT_BOLD
        } else {
          Typeface.DEFAULT
        }
      } catch (e: Throwable) {
        if (t.fontWeight >= 600) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
      }
    }
  }
}

internal object NumberLayout {
  /**
   * Drawn, and read aloud, for the sign, the digits and the separators of a
   * hidden figure: always as many, so not even its length shows.
   */
  const val HIDDEN_TEXT = "••••"

  /**
   * Whether a grouping separator follows the [k]th integer digit counted from
   * the decimal point: every three by default, or [sizes] (the first group,
   * then each later one: [3, 2] is 12,34,567). A size of 0 is none.
   */
  fun isGroupBoundary(k: Int, sizes: List<Int>): Boolean {
    val primary = if (sizes.isEmpty()) 3 else sizes[0]
    if (primary <= 0 || k < primary) return false
    val secondary = if (sizes.size > 1) sizes[1] else primary
    if (secondary <= 0) return k == primary
    return (k - primary) % secondary == 0
  }

  /**
   * Splits an affix from the space it keeps against the digits - a prefix's
   * trailing run, a suffix's leading one - as (ink, gap). An affix that is all
   * space is one block.
   */
  fun splitAffix(text: String, spaceAtEnd: Boolean): Pair<String, String> {
    val isSpace = { c: Char -> c == ' ' || c == '\u00A0' || c == '\u2009' || c == '\u202F' }
    var n = 0
    while (n < text.length && isSpace(if (spaceAtEnd) text[text.length - 1 - n] else text[n])) n++
    if (n == 0 || n == text.length) return Pair(text, "")
    return if (spaceAtEnd) Pair(text.substring(0, text.length - n), text.substring(text.length - n))
    else Pair(text.substring(n), text.substring(0, n))
  }

  /**
   * The width in px of the run `NitroNumberView.buildElements` lays out for
   * the value [engine] has settled on, at rest: every wheel open on its target
   * digit and no text swapping.
   */
  fun settledWidth(engine: RollingEngine, format: Format, fonts: NumberFonts, rtl: Boolean): Float {
    val widths = ArrayList<Float>()
    val roles = ArrayList<GlyphRole>()
    fun add(text: String, role: GlyphRole) {
      if (text.isEmpty()) return
      widths.add(fonts.paint(role).measureText(text))
      roles.add(role)
    }

    val sign = if (format.hidden || !engine.settledNegative()) "" else if (engine.signPositive()) format.plusSign else format.minusSign
    if (rtl) {
      val (ink, gap) = splitAffix(format.suffix, spaceAtEnd = false)
      add(ink, GlyphRole.SUFFIX)
      add(gap, GlyphRole.SUFFIX)
    } else {
      add(sign, GlyphRole.DIGIT)
      add(format.prefix, GlyphRole.PREFIX)
    }
    val fd = format.fractionDigits
    if (format.hidden) add(HIDDEN_TEXT, GlyphRole.DIGIT)
    else for (power in engine.settledPowerCount() - 1 downTo 0) {
      val role = if (power < fd) GlyphRole.FRACTION else GlyphRole.DIGIT
      widths.add(if (fonts.proportional) fonts.digitWidths(role)[engine.targetDigit(power).coerceIn(0, 9)] else fonts.digitWidth(role))
      roles.add(role)
      if (power > fd && isGroupBoundary(power - fd, format.groupingSizes)) add(format.groupingSeparator, GlyphRole.DIGIT)
      if (fd > 0 && power == fd) add(format.decimalSeparator, GlyphRole.FRACTION)
    }
    if (rtl) {
      val (ink, gap) = splitAffix(format.prefix, spaceAtEnd = true)
      add(gap, GlyphRole.PREFIX)
      add(ink, GlyphRole.PREFIX)
      add(sign, GlyphRole.DIGIT)
    } else {
      add(format.suffix, GlyphRole.SUFFIX)
    }

    // `applySpacing`: letter spacing after every cell, and the seams in its
    // place at the affix's edge that faces the digits.
    val gaps = FloatArray(roles.size) { fonts.spacing(roles[it]) }
    fonts.prefixSeam?.let { seam ->
      val i = if (rtl) roles.indexOf(GlyphRole.PREFIX) - 1 else roles.lastIndexOf(GlyphRole.PREFIX)
      if (i >= 0) gaps[i] = seam
    }
    fonts.suffixSeam?.let { seam ->
      val i = if (rtl) roles.lastIndexOf(GlyphRole.SUFFIX) else roles.indexOf(GlyphRole.SUFFIX) - 1
      if (i >= 0) gaps[i] = seam
    }
    var total = 0f
    for (i in gaps.indices) total += widths[i] + gaps[i]
    return total
  }
}
