package com.margelo.nitro.nitroinput

import androidx.annotation.Keep
import com.facebook.jni.HybridData
import com.facebook.proguard.annotations.DoNotStrip

/**
 * Kotlin handle to the shared C++ [RollingEngine] (see `cpp/RollingEngine.hpp`).
 * Times are in seconds. See the C++ header for the semantics of each call.
 */
@Keep
@DoNotStrip
class RollingEngine {
  @DoNotStrip
  @Keep
  private val mHybridData: HybridData = initHybrid()

  private external fun initHybrid(): HybridData

  external fun setFormat(fractionDigits: Int, minimumIntegerDigits: Int)
  external fun setTiming(durationSeconds: Double, easing: Int, bounce: Double, staggerSeconds: Double, direction: Int)
  external fun setTransition(transition: Int)
  external fun setFlash(seconds: Double)
  external fun setPopOnChange(overshoot: Double)
  external fun setReduceMotion(reduceMotion: Boolean)
  external fun setContinuous(continuous: Boolean)
  /** The highest digit the wheel at integer [power] shows before it wraps (a clock's 5); see `RollingEngine::setDigitMax`. */
  external fun setDigitMax(power: Int, max: Int)
  external fun clearDigitMax()
  /** Places the wheel at [index] wraps after: 10, or `max + 1`. [frameInto] carries it per wheel too. */
  external fun wheelModulus(index: Int): Int
  /** ECMA-402's signDisplay: 0 auto, 1 always, 2 exceptZero, 3 negative, 4 never. */
  external fun setSignDisplay(mode: Int)
  /** True when the sign shown (or last shown) is a plus. */
  external fun signPositive(): Boolean
  external fun signFactor(): Double
  /** A text slot (0 prefix, 1 suffix, 2 grouping, 3 decimal, 4 sign) changed; see `RollingEngine::changeText`. */
  external fun changeText(slot: Int, now: Double)
  /** `setFormat`, the change played; see `RollingEngine::changeFormat`. */
  external fun changeFormat(fractionDigits: Int, minimumIntegerDigits: Int, now: Double)
  external fun setValue(value: Double)
  external fun animateTo(value: Double, now: Double)
  external fun setLoading(loading: Boolean, now: Double)
  external fun tick(now: Double): Boolean
  external fun needsFrames(): Boolean
  external fun isRolling(): Boolean
  /** Hides the figure or shows it again; see `RollingEngine::setHidden`. [frameInto] carries how far it is. */
  external fun setHidden(hidden: Boolean, now: Double)
  /** Whether the drawn width is still on its way to the settled one. */
  external fun isResizing(): Boolean
  external fun reset()
  external fun setRevealTiming(durationSeconds: Double, bounce: Double, style: Int, staggerSeconds: Double)
  external fun setRevealGrow(grow: Double)
  external fun holdReveal(value: Double)
  external fun reveal(value: Double, now: Double)
  external fun isRevealing(): Boolean
  external fun clearRevealMilestones()
  external fun addRevealMilestone(value: Double)
  external fun setRevealMilestoneHold(holdSeconds: Double)
  external fun revealMilestonesReached(): Int
  external fun revealMilestoneValue(index: Int): Double
  /**
   * Fills [out] with the render state without allocating:
   * `[signFactor, loadingProgress, revealScale, wheelCount, (position, width, linear, blankZero, fromGlyph, toGlyph, blend, fromAbove, flash, flashUp, focus, grow, blurOut, progress, modulus)…]`,
   * then each text slot's swap, the decimal columns and the hiding (factor, the figure's opacity, the hidden text's).
   * Returns the number of doubles written, or -1 if [out] is too small.
   */
  external fun frameInto(out: DoubleArray): Int
  external fun shimmerPhase(now: Double, periodSeconds: Double): Double
  external fun targetValue(): Double
  external fun hasShownValue(): Boolean
  external fun settledPowerCount(): Int
  external fun settledNegative(): Boolean
  external fun targetDigit(power: Int): Int
}
