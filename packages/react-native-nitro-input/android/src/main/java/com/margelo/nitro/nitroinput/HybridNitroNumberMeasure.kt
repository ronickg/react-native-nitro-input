package com.margelo.nitro.nitroinput

import android.content.res.Resources
import androidx.annotation.Keep
import com.facebook.proguard.annotations.DoNotStrip
import com.margelo.nitro.NitroModules
import com.margelo.nitro.nitroinput.NitroNumberView.Typography
import kotlin.math.ceil

/**
 * Measures a number on the JS thread, before its view exists, with
 * [NumberFonts] and the [RollingEngine] the view uses, so it lays out at its
 * real size in the commit that mounts it. `Paint`, `ReactFontManager` and the
 * C++ engine are safe off the main thread, as React Native's own text
 * measurement relies on.
 *
 * Mirrors `HybridNitroNumberMeasure` on iOS.
 */
@Keep
@DoNotStrip
class HybridNitroNumberMeasure : HybridNitroNumberMeasureSpec() {
  // Reused across calls and reconfigured by each: measures come one at a
  // time from the JS thread, and the lock keeps a second runtime out.
  private val engine = RollingEngine()

  /** Making a font set measures twenty digits, and a screen shows many numbers in few styles. */
  private data class FontKey(val typography: Typography, val density: Float, val fontScale: Float)
  private val fontSets = HashMap<FontKey, NumberFonts>()

  @Synchronized
  override fun measure(sizing: NitroNumberSizing): NitroNumberSize {
    val context = NitroModules.applicationContext
    val resources = context?.resources ?: Resources.getSystem()
    val density = resources.displayMetrics.density
    val props = NumberMeasureProps(sizing)
    val format = numberFormatOf(props)
    val typography = numberSizingTypographyOf(props)
    val key = FontKey(typography, density, resources.configuration.fontScale)
    // A family the app loads later resolves to another typeface from then on.
    val typeface = NumberFonts.makeTypeface(typography, context?.assets)
    val fonts = fontSets[key]?.takeIf { it.typeface == typeface }
      ?: NumberFonts(typography, density, key.fontScale, context?.assets, typeface).also {
        if (fontSets.size >= FONT_CAPACITY) fontSets.clear()
        fontSets[key] = it
      }
    // The first value a view shows snaps, as it does here.
    engine.reset()
    engine.setSignDisplay(format.signDisplay)
    engine.setFormat(format.fractionDigits, format.minimumIntegerDigits)
    engine.animateTo(sizing.value, 0.0)
    val width = NumberLayout.settledWidth(engine, format, fonts, sizing.rightToLeft ?: false)
    return NitroNumberSize(ceil(width / density).toDouble(), ceil(fonts.lineHeight / density).toDouble())
  }

  private companion object {
    const val FONT_CAPACITY = 32
  }
}
