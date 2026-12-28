import React, {
  forwardRef,
  useImperativeHandle,
  useMemo,
  useRef,
  useState,
} from 'react'
import {
  I18nManager,
  PixelRatio,
  StyleSheet,
  type ColorValue,
  type TextStyle,
  type ViewProps,
  Platform,
} from 'react-native'
import {
  callback,
  getHostComponent,
  NitroModules,
  type HybridRef,
} from 'react-native-nitro-modules'
import NitroNumberViewConfig from '../nitrogen/generated/shared/json/NitroNumberViewConfig.json'
import type {
  NitroNumberAffixAlign,
  NitroNumberDirection,
  NitroNumberTransition,
  NitroNumberEasing,
  NitroNumberMethods,
  NitroNumberProps as NativeNitroNumberProps,
  NitroNumberRevealStyle,
  NitroNumberShimmerDirection,
  NitroNumberSignDisplay,
  NitroNumberTextAlign,
} from './specs/NitroNumber.nitro'
import type { NitroNumberMeasure, NitroNumberSizing } from './specs/NitroNumberMeasure.nitro'
import { toNumericWeight, toProcessedColor } from './styleHelpers'
import { figureOf, formatProps, toNumber, withMinorDigits } from './formatProps'
import type { NumberFormat } from './NumberFormat'

/**
 * The raw Nitro host component. Prefer {@link NitroNumber}, which adds
 * auto-sizing, color/weight conversion and a convenient handle.
 */
export const NativeNitroNumberView = getHostComponent<
  NativeNitroNumberProps,
  NitroNumberMethods
>('NitroNumberView', () => NitroNumberViewConfig)

/** The native Nitro `HybridObject` behind a mounted {@link NitroNumber}. */
export type NitroNumberRef = HybridRef<
  NativeNitroNumberProps,
  NitroNumberMethods
>

export interface NitroNumberProps extends Omit<ViewProps, 'children'> {
  /**
   * The number to display. Every change rolls each digit natively to its new
   * glyph, in the direction of the change. The first value is shown instantly.
   *
   * A `bigint` or a decimal string (`"1234.56"`) is taken as is, with no
   * conversion on your side: money kept as minor units passes straight in
   * with `minorDigits`. With a `format`, it is rounded by the format, in
   * decimal, so it never goes through a double first. The digits themselves
   * animate as a double: exact while `|value| × 10^fractionDigits` stays
   * within 2^53, and at most 18 digits are shown.
   */
  value: number | bigint | string
  /**
   * The decimal places `value` is counted in: `value={123456n}` with
   * `minorDigits={2}` is 1234.56, cents to dollars without dividing. Applied
   * to a bigint or a decimal string exactly. Default: `0`.
   */
  minorDigits?: number
  /**
   * Digits shown after the decimal separator. Default: `0`, or with a
   * `format`, what the format shows for each value: its
   * `trailingZeroDisplay`, a minimum below its maximum and significant
   * digits all decide it per value, and the decimal columns roll in and out as
   * the count changes. Set, it holds every value to this many.
   */
  fractionDigits?: number
  /** Zero-pads the integer part to at least this many digits. Default: `1`. */
  minimumIntegerDigits?: number
  /** Inserted between every three integer digits (e.g. `','`). Default: none. */
  groupingSeparator?: string
  /** Placed between integer and fraction digits. Default: `'.'`. */
  decimalSeparator?: string
  /** Static text drawn before the number, e.g. `'$'`. */
  prefix?: string
  /** Static text drawn after the number, e.g. `'%'`. */
  suffix?: string
  /**
   * How a value change plays. `'roll'` (default) is the odometer: every
   * changed digit rolls through the digits between its old and new glyph, in
   * the direction of the change. `'numeric'` is the numeric transition, the
   * effect of SwiftUI's `.contentTransition(.numericText())`: each changed
   * glyph swaps in place, the old one softening, shrinking and sliding out
   * while the new one slides in from the other side and comes into focus, the
   * digits cascading from the left; unchanged digits stay put. `'scramble'`
   * shows a different random digit every few frames until each changed digit
   * locks on its target, from the left.
   *
   * Each swap style has its own defaults for `duration`, `easing` and
   * `stagger`: numeric 480 / (its own clocks) / 150, scramble 500 / `'linear'` / 60.
   */
  transition?: NitroNumberTransition
  /**
   * The change flash: every digit whose glyph changes lights up in this
   * colour when the value grew (e.g. a green), stays lit while it moves,
   * and fades back over `flashDuration` once it has landed. Unset: no flash.
   */
  flashUpColor?: ColorValue
  /** The change flash's colour when the value shrank (e.g. a red). Unset: no flash. */
  flashDownColor?: ColorValue
  /** Milliseconds a change flash takes to fade, once the digit has landed. Default: `600`. */
  flashDuration?: number
  /**
   * A punch of the whole figure on every value change, its peak overshoot
   * as a fraction of the size, `0` (none, the default) to `1`; rung out like
   * the reveal's landing pop. `0.08` is a nudge, `0.2` a slam.
   */
  popOnChange?: number
  /** Duration in ms of the roll played when `value` changes. `0` snaps. Default: `500` (each swap transition has its own, see `transition`). */
  duration?: number
  /** Timing curve of the roll. Default: `'easeInOut'` (the scramble has its own, see `transition`; the numeric transition keeps SwiftUI's own clocks and ignores it). */
  easing?: NitroNumberEasing
  /** Overshoot of the `'spring'` easing, `0`–`1`. Default: `0.15` (the numeric transition has its own, fixed). */
  bounce?: number
  /**
   * Delay in ms between the start of each digit's roll, least significant
   * digit first, so a change cascades like a mechanical carry. In the numeric
   * transition it is the span of the whole cascade instead: the digits that
   * change start spread evenly over it from the leftmost to the rightmost,
   * however many there are, the way the effect cascades on iOS. Default: `0`
   * (`150` for the numeric transition).
   */
  stagger?: number
  /**
   * Which way the digits roll. `'auto'` follows the sign of the change;
   * `'up'` / `'down'` force one; `'shortest'` rolls each digit its own
   * shorter way round (1 → 2 is one step up even when the value falls, where
   * `'auto'` rolls nine steps down), which is calmer on big jumps. The numeric transition and the reveal ignore it. Default: `'auto'`.
   */
  direction?: NitroNumberDirection
  /**
   * Jackpot reveal, the casino "you won" presentation. While `false` the view
   * holds the opening frame of `value` ("$0.00": its layout, every digit blank
   * except the mandatory ones); when it turns `true` the figure plays its
   * `revealStyle` to `value` and lands with a pop. Pair it with
   * `textAlign="center"` for a centred hero figure. Leave it `undefined` for
   * a normal NitroNumber. To let the user skip the reveal, call `jumpTo(value)`.
   */
  reveal?: boolean
  /**
   * `'count'` (default) is the win-meter rollup: the figure tallies up from 0
   * like a slot's win counter, taking off at once, running at a constant
   * rate and braking into the total (and into each tier with
   * `revealMilestones`), swelling slightly as it climbs, digits swapping in
   * place and leading digits appearing as the count reaches them. `'spin'`
   * is the jackpot reels: every digit spins like a slot reel, then the reels
   * brake and lock one at a time from the left, each with a mechanical bounce.
   */
  revealStyle?: NitroNumberRevealStyle
  /** Duration of the reveal in ms (the count, or the time until the last reel locks). Default: `2200`. */
  revealDuration?: number
  /** Peak overshoot of the reveal's landing pop, `0` (none) to `1`. Default: `0.12`. */
  revealBounce?: number
  /**
   * `'count'` style: how much smaller the figure opens, as a fraction of its
   * size, growing to full size over the count, the way a big win's meter is
   * enlarged as it climbs. `0` = no growth. Default: `0.2`.
   */
  revealGrow?: number
  /** `'spin'` style: ms between one reel locking and the next, shortened to fit `revealDuration`. Default: `200`. */
  revealStagger?: number
  /**
   * `'count'` style: the win tiers of a casino rollup ("Big win" → "Mega win"
   * → "Epic win"), in the figure's units. When the count reaches one, the
   * figure punches, pauses on it for `revealMilestoneHold` and
   * `onRevealMilestone` fires, so the app can slam its banner in, fire the
   * confetti and play the sting on that beat. Values at or above `value` are ignored.
   */
  revealMilestones?: number[]
  /** `'count'` style: ms the count pauses on each milestone (the banner's moment). Default: `0`. */
  revealMilestoneHold?: number
  /** Called once a reveal has landed (count finished or last reel locked, and the pop rung out). */
  onRevealEnd?: () => void
  /** Called when the count reaches a milestone: its index among the usable milestones and its value. */
  onRevealMilestone?: (index: number, value: number) => void
  /**
   * Loading glint: the ink keeps its color while a slanted, text-wide band of
   * `shimmerColor` sweeps through the glyphs (a "shine" skeleton). Toggling
   * cross-fades; the number keeps its size so nothing jumps when the value
   * arrives. Default: `false`.
   */
  loading?: boolean
  /**
   * Hides the amount, for a "hide my balance" switch: four dots stand in for
   * the sign, the digits and the separators ("$••••"), always as many, so
   * neither the amount's length nor a change of it shows. A `prefix` and a
   * `suffix` stay, but for the one compact notation adds (the M of 1.2M);
   * `'all'` hides them as well, and with them the currency ("••••").
   * VoiceOver and TalkBack read the dots; pass an `accessibilityLabel`
   * ("Balance hidden") for words of your own, and leave the amount out of it.
   * Toggling fades between the two over `duration`. Default: `false`.
   */
  hidden?: boolean | 'all'
  /** Color of the glint's core, e.g. your theme's lightest neutral. Defaults to `#D6D9E1` (`#2B2E37` in dark mode). */
  shimmerColor?: ColorValue
  /** Duration of one sweep in ms (linear, repeating). Default: `950`. */
  shimmerDuration?: number
  /** The band's slant in degrees: 0 upright, positive leans it like "/", negative the other way. Default: `31`. */
  shimmerAngle?: number
  /** The band's width as a fraction of the number's: `0.5` is a narrow glint. Default: `1`. */
  shimmerWidth?: number
  /**
   * The glyphs' colour outside the band while loading: a light grey makes the
   * figure a skeleton that the band lights up. Default: `color`.
   */
  shimmerBaseColor?: ColorValue
  /** Which way the band sweeps. Default: `'auto'`, the layout direction. */
  shimmerDirection?: NitroNumberShimmerDirection
  /** A pause after each sweep, in ms. Default: `0`. */
  shimmerDelay?: number
  /** Font size of the digits in points. Default: `32`. */
  fontSize?: number
  /** Font size of `prefix`, e.g. a smaller currency symbol. Defaults to `fontSize`. */
  prefixFontSize?: number
  /** Font size of `suffix`, e.g. a smaller currency code. Defaults to `fontSize`. */
  suffixFontSize?: number
  /**
   * How prefix and suffix line up with the digits: `'top'` pins glyph tops,
   * `'bottom'` pins the bottom of the line boxes, `'baseline'` shares the
   * digits' baseline, `'center'` centres. Default: `'baseline'`.
   */
  affixAlign?: NitroNumberAffixAlign
  /** Alignment of `prefix` only. Defaults to `affixAlign`. */
  prefixAlign?: NitroNumberAffixAlign
  /** Alignment of `suffix` only. Defaults to `affixAlign`. */
  suffixAlign?: NitroNumberAffixAlign
  /**
   * Points added after every glyph, like `Text`'s `letterSpacing` (negative
   * tightens). A smaller prefix or suffix gets it in proportion to its size.
   * Default: `0`.
   */
  letterSpacing?: number
  /** Points between the prefix and the digits, in place of the letter spacing there. Defaults to the letter spacing. */
  prefixSpacing?: number
  /** Points between the digits and the suffix, in place of the letter spacing there. Defaults to the letter spacing. */
  suffixSpacing?: number
  /** Points the prefix is moved down after `prefixAlign` places it (negative: up). Default: `0`. */
  prefixOffset?: number
  /** Points the suffix is moved down after `suffixAlign` places it (negative: up). Default: `0`. */
  suffixOffset?: number
  /**
   * `true` (the default): every digit as wide as the widest, so columns never
   * move, what a ticker or a price wants. `false`: each digit at its own
   * width, the font's proportional figures, for a face whose "1" is narrow
   * (or that has no tabular figures at all); a changing column's width
   * then eases once from the old digit's to the new one's.
   */
  tabularNums?: boolean
  /**
   * A `NumberFormat` the number follows: its prefix and suffix (the currency
   * where the locale puts it), grouping and decimal separators, minimum
   * integer digits, and per value the digits it prints: rounded with its
   * `roundingMode`, trimmed by its `trailingZeroDisplay`. The figure is what
   * `format.format(value)` shows. The individual props override what it says.
   */
  format?: NumberFormat
  /**
   * Scale the number down when the view is narrower than its content, and back
   * up (never above `fontSize`) when it fits again. Give the view a fixed
   * `width` in `style`; the view keeps its full-size height so the box around
   * it never moves, only the amount scales. Like `Text`'s prop. Default: `false`.
   */
  adjustsFontSizeToFit?: boolean
  /** Smallest scale `adjustsFontSizeToFit` may apply, `0`–`1`. Default: `0.5`. */
  minimumFontScale?: number
  /**
   * Scale the fonts with the system text size (Dynamic Type / Android font
   * scale) like `Text` does. Off by default so amounts keep their design size.
   */
  allowFontScaling?: boolean
  /** Upper bound for `allowFontScaling`, e.g. `1.3`. `0` means no cap. Default: `0`. */
  maxFontSizeMultiplier?: number
  /** Font weight, like `Text`'s `fontWeight`. Default: `'normal'`. */
  fontWeight?: TextStyle['fontWeight']
  /** Font family name, like `Text`'s `fontFamily`. Defaults to the system font. */
  fontFamily?: string
  /** Text color. Defaults to the platform's primary label color. */
  color?: ColorValue
  /**
   * Where the number sits when the view is wider than its content, e.g. when
   * you give it a fixed `width` so it doesn't reflow as digits appear.
   * Default: `'auto'`: the start edge of the layout direction, as `Text`.
   * `'left'` and `'right'` are absolute.
   */
  textAlign?: NitroNumberTextAlign
  /**
   * Which values carry a sign, as `Intl.NumberFormat`'s `signDisplay`:
   * `'always'` and `'exceptZero'` put a plus on gains ("+$12.40"), and a plus
   * that turns into a minus swaps like any other glyph. A value that rounds to
   * zero at the shown fraction digits counts as zero. Default: `'auto'`
   * (negatives), or the `format`'s.
   */
  signDisplay?: NitroNumberSignDisplay
  /** The glyph drawn for a plus sign. Default: `'+'`. */
  plusSign?: string
  /** The glyph drawn for a minus sign, e.g. `'−'` (U+2212). Default: `'-'`, or the `format` locale's. */
  minusSign?: string
  /** The prefix's color. Default: `color`. */
  prefixColor?: ColorValue
  /** The suffix's color. Default: `color`. */
  suffixColor?: ColorValue
  /** The fraction digits' and decimal separator's color: dimmer cents. Default: `color`. */
  fractionColor?: ColorValue
  /** The fraction digits' and decimal separator's size: smaller cents. Default: `fontSize`. */
  fractionFontSize?: number
  /**
   * How smaller fraction digits line up with the integer ones: `'baseline'`,
   * or `'top'` for superscript cents ("$12⁹⁹"). Default: `'baseline'`.
   */
  fractionAlign?: NitroNumberAffixAlign
  /**
   * The ten glyphs drawn for 0 to 9, for native digits (Arabic-Indic,
   * Devanagari…). Default: `'0'`…`'9'`, or the `format`'s numbering system.
   */
  digitGlyphs?: string[]
  /**
   * Digit group sizes counted from the decimal point: the first group, then
   * every later one. `[3, 2]` is Indian grouping (12,34,567), `[2]` a clock
   * (12:34:56 with `groupingSeparator=":"`). Default: `[3]`, or the `format`'s.
   */
  groupingSizes?: number[]
  /**
   * The highest digit a position shows before it wraps to 0, keyed by integer
   * position (0 the ones, 1 the tens…), as NumberFlow's `digits`:
   * `{ 1: { max: 5 } }` makes the tens of a clock's seconds wrap after 5, so
   * 59 → 00 turns them one step instead of five back.
   */
  digits?: Record<number, { max: number }>
  /**
   * Rolls turn the wheels below the highest one that changes a full turn too,
   * so 100 → 200 seems to pass through every value between. Rolls only.
   * Default: `false`.
   */
  continuous?: boolean
  /**
   * `false` shows every change at once, without a roll or a reveal (the flash
   * and the pop still play). Default: `true`.
   */
  animated?: boolean
  /** Snap instead of animating while the system's Reduce Motion is on. Default: `true`. */
  respectReduceMotion?: boolean
  /** Called when the figure starts moving from rest: a change, or a reveal. */
  onAnimationStart?: () => void
  /**
   * Called when the figure comes to rest, with the value it shows: once for a
   * run of changes that arrived while it was moving. Snapped changes fire neither.
   */
  onAnimationEnd?: (value: number) => void
  /** Receives the native Nitro object once the view is mounted. */
  onNativeRef?: (ref: NitroNumberRef) => void
}

/** Imperative handle exposed through `ref`. Methods are no-ops before mount. */
export interface NitroNumberHandle {
  /**
   * Shows `value` immediately with continuously positioned digits (odometer
   * style, `12.5` shows the last digit half way between `2` and `3`). No roll
   * is played. Useful for scrubbing, e.g. from a scroll or drag handler.
   */
  jumpTo(value: number): void
  /** Rolls to `value` natively, exactly like changing the `value` prop. */
  animateTo(value: number): void
  /** Plays a jackpot reveal to `value` (counts up from 0), whatever the `reveal` prop says. */
  revealTo(value: number): void
  /** The value currently shown or being rolled towards. */
  getValue(): number
  /** The native Nitro object, or `null` before mount. */
  readonly native: NitroNumberRef | null
}

interface Size {
  width: number
  height: number
}

/** A size the view reported, and the measured one that was in force when it did. */
interface ReportedSize extends Size {
  against: Size | null
}

const EMPTY: number[] = []
const EMPTY_STRINGS: string[] = []

/**
 * Rounded up to the pixel, as `Text` is. To the point, up to three pixels were
 * left over, and until its first change of width a number cannot tell which
 * side of it they belong: it stood that far off its edge. The hundredth of a
 * pixel is for a sum that lands just past a whole one. The views round their
 * reports the same way; a report goes through here too, as it may have been
 * single precision.
 */
function pixelSize({ width, height }: Size): Size {
  const scale = PixelRatio.get()
  return { width: Math.ceil(width * scale - 0.01) / scale, height }
}

// One per app, made on first use. `null` when the native side has none (an
// app built against an older version, or a test without native modules): the
// number then takes its size from the view's first report, as it used to.
let measurer: NitroNumberMeasure | null | undefined
function measureSizing(sizing: NitroNumberSizing): Size | null {
  if (measurer === undefined) {
    try {
      const made = NitroModules.createHybridObject<NitroNumberMeasure>('NitroNumberMeasure')
      measurer = typeof made?.measure === 'function' ? made : null
    } catch {
      measurer = null
    }
  }
  if (measurer === null) return null
  try {
    return pixelSize(measurer.measure(sizing))
  } catch {
    return null
  }
}

/**
 * What of the value the width follows. With digits all as wide, only how many
 * there are and the sign, so a value that ticks measures nothing.
 */
function widthKey({ value, tabularNums, fractionDigits }: NitroNumberSizing): number | string {
  return tabularNums ? `${Math.sign(value)}:${value.toFixed(Math.min(Math.max(fractionDigits ?? 0, 0), 20)).length}` : value
}

/** What the native callbacks reach: one NitroNumber's refs and state setter. */
interface NumberSelf {
  nativeRef: React.MutableRefObject<NitroNumberRef | null>
  latestOnNativeRef: React.MutableRefObject<((native: NitroNumberRef) => void) | undefined>
  setReported: React.Dispatch<React.SetStateAction<ReportedSize | null>>
  measuredRef: React.MutableRefObject<Size | null>
  outdatedRef: React.MutableRefObject<Size | null>
  shownValueRef: React.MutableRefObject<number>
  latestOnRevealEnd: React.MutableRefObject<(() => void) | undefined>
  latestOnRevealMilestone: React.MutableRefObject<((index: number, milestone: number) => void) | undefined>
  latestOnAnimationStart: React.MutableRefObject<(() => void) | undefined>
  latestOnAnimationEnd: React.MutableRefObject<((value: number) => void) | undefined>
  compactRef: React.MutableRefObject<boolean>
  latestValue: React.MutableRefObject<ReturnType<typeof withMinorDigits>>
}

type Deref<T extends object> = () => T | undefined

/**
 * A weak reference where the engine has them (Hermes, JSC, V8), else a strong
 * one. Two functions on purpose: an engine keeps one scope per function for
 * everything its closures capture, so a `() => target` fallback written beside
 * the weak closure would put `target` in the weak closure's scope too.
 */
function weakly<T extends object>(target: T): Deref<T> {
  return typeof WeakRef === 'function' ? weakDeref(new WeakRef(target)) : strongDeref(target)
}

function weakDeref<T extends object>(ref: WeakRef<T>): Deref<T> {
  return () => ref.deref()
}

function strongDeref<T extends object>(target: T): Deref<T> {
  return () => target
}

/**
 * A Nitro callback that calls `handler(self, ...args)` for as long as the
 * component behind `self` is alive, holding `self` only weakly.
 *
 * Why. Nitro keeps every callback prop of a view as a JS function held from
 * C++ (in the Fabric props of its shadow node), which Hermes treats as a GC
 * root. A closure written inside the component shares the render's scope,
 * so it reaches the fiber (through `setReported`) and the hybrid view's handle
 * (through `nativeRef`), and the fiber holds the shadow node that holds the
 * props that hold the closure: a loop through native code that Hermes can
 * never collect. Every unmounted NitroNumber stayed, its fiber subtree, its
 * hybrid view and Nitro's C++ part included: over 4,000 after a minute of
 * a scrolling list, and the app's memory climbed with them. Built here, in
 * module scope, the closure holds only the weak reference and `handler`
 * (itself module-level); the fiber is what keeps `self` alive.
 */
function relay<A extends unknown[]>(self: NumberSelf, handler: (self: NumberSelf, ...args: A) => void) {
  return relayTo(weakly(self), handler)
}

/**
 * The closure itself, made where `self` is not in scope at all: Hermes (in
 * debuggable builds, at least) keeps every variable of a function that makes
 * a closure in that closure's scope, used or not, and a `self` there would
 * hold the component strongly again.
 */
function relayTo<A extends unknown[]>(live: Deref<NumberSelf>, handler: (self: NumberSelf, ...args: A) => void) {
  return callback((...args: A) => {
    const target = live()
    if (target !== undefined) handler(target, ...args)
  })
}

function attachNative(self: NumberSelf, instance: NitroNumberRef) {
  self.nativeRef.current = instance
  self.latestOnNativeRef.current?.(instance)
}

function sameSize(a: Size | null, b: Size): boolean {
  return a !== null && a.width === b.width && a.height === b.height
}

/** The size to lay out at: the measured one, unless the view has reported another since. */
function sizeInForce(measured: Size | null, reported: ReportedSize | null): Size | null {
  return reported !== null && (measured === null || reported.against === measured) ? reported : measured
}

function applySize(self: NumberSelf, width: number, height: number) {
  const size = pixelSize({ width, height })
  const measured = self.measuredRef.current
  // The report of the props before these, overtaken by them on its way: the view has these by now.
  if (
    sameSize(self.outdatedRef.current, size) &&
    !sameSize(measured, size) &&
    self.nativeRef.current?.value === self.shownValueRef.current
  ) {
    return
  }
  // A report that matches what is laid out already costs no commit.
  self.setReported((previous) =>
    sameSize(sizeInForce(measured, previous), size) ? previous : { ...size, against: measured }
  )
}

function fireRevealEnd(self: NumberSelf) {
  self.latestOnRevealEnd.current?.()
}

function fireRevealMilestone(self: NumberSelf, index: number, milestone: number) {
  self.latestOnRevealMilestone.current?.(index, milestone)
}

function fireAnimationStart(self: NumberSelf) {
  self.latestOnAnimationStart.current?.()
}

/** The figure a compact format rolls is not the value (1.2 for 1,234): report the value. */
function fireAnimationEnd(self: NumberSelf, shown: number) {
  self.latestOnAnimationEnd.current?.(self.compactRef.current ? toNumber(self.latestValue.current) : shown)
}

/** Each transition's own timing, used when the props leave it unsaid. */
const TRANSITION_DEFAULTS: Record<NitroNumberTransition, { duration: number; easing: NitroNumberEasing; stagger: number }> = {
  roll: { duration: 500, easing: 'easeInOut', stagger: 0 },
  numeric: { duration: 480, easing: 'spring', stagger: 150 },
  scramble: { duration: 500, easing: 'linear', stagger: 60 },
}

/**
 * A number that animates its changes natively: an odometer roll, SwiftUI's
 * numeric transition or a scramble.
 *
 * Change `value` and every digit rolls to its new glyph on the native side.
 * Use the ref's `animateTo` / `jumpTo` for imperative updates.
 *
 * The view sizes itself to its content unless you pass an explicit `width` /
 * `height` in `style`.
 */
export const NitroNumber = forwardRef<NitroNumberHandle, NitroNumberProps>(
  function NitroNumber(
    {
      value,
      minorDigits,
      fractionDigits,
      minimumIntegerDigits,
      groupingSeparator,
      decimalSeparator,
      prefix,
      suffix,
      transition,
      flashUpColor,
      flashDownColor,
      flashDuration,
      popOnChange,
      duration,
      easing,
      bounce,
      stagger,
      direction,
      reveal,
      revealStyle,
      revealDuration,
      revealBounce,
      revealGrow,
      revealStagger,
      revealMilestones,
      revealMilestoneHold,
      onRevealEnd,
      onRevealMilestone,
      loading,
      hidden,
      shimmerColor,
      shimmerDuration,
      shimmerAngle,
      shimmerWidth,
      shimmerBaseColor,
      shimmerDirection,
      shimmerDelay,
      fontSize,
      prefixFontSize,
      suffixFontSize,
      affixAlign,
      prefixAlign,
      suffixAlign,
      letterSpacing,
      prefixSpacing,
      suffixSpacing,
      prefixOffset,
      suffixOffset,
      tabularNums,
      format,
      adjustsFontSizeToFit,
      minimumFontScale,
      allowFontScaling,
      maxFontSizeMultiplier,
      fontWeight,
      fontFamily,
      color,
      textAlign,
      signDisplay,
      plusSign,
      minusSign,
      prefixColor,
      suffixColor,
      fractionColor,
      fractionFontSize,
      fractionAlign,
      digitGlyphs,
      groupingSizes,
      digits,
      continuous,
      animated,
      respectReduceMotion,
      onAnimationStart,
      onAnimationEnd,
      onNativeRef,
      accessibilityLabel,
      style,
      ...viewProps
    },
    ref
  ) {
    const nativeRef = useRef<NitroNumberRef | null>(null)
    // React Native on Android never clears a label that is taken away, and
    // TalkBack went on reading it: one with the amount in it, over a number
    // since hidden. An empty one gives the number its own words back.
    const labelledRef = useRef(false)
    if (accessibilityLabel) labelledRef.current = true
    const spokenLabel = accessibilityLabel ?? (Platform.OS === 'android' && labelledRef.current ? '' : undefined)
    // Whether a compact format is rolling (its figure is not the value); set below.
    const compactRef = useRef(false)
    const latestOnNativeRef = useRef(onNativeRef)
    latestOnNativeRef.current = onNativeRef
    const latestOnRevealEnd = useRef(onRevealEnd)
    latestOnRevealEnd.current = onRevealEnd
    const latestOnRevealMilestone = useRef(onRevealMilestone)
    latestOnRevealMilestone.current = onRevealMilestone
    // The value as the format takes it: minor units shifted in, exactly.
    const input = withMinorDigits(value, minorDigits)
    const latestValue = useRef(input)
    latestValue.current = input
    const latestOnAnimationStart = useRef(onAnimationStart)
    latestOnAnimationStart.current = onAnimationStart
    const latestOnAnimationEnd = useRef(onAnimationEnd)
    latestOnAnimationEnd.current = onAnimationEnd

    const [reported, setReported] = useState<ReportedSize | null>(null)
    // The size measured for the current props and for the ones before them, and
    // what the last render laid out and showed.
    const measuredRef = useRef<Size | null>(null)
    const outdatedRef = useRef<Size | null>(null)
    const laidOutRef = useRef<Size | null>(null)
    const shownValueRef = useRef(NaN)

    // The native callbacks: wrapped with `callback()` and referentially stable
    // (a new wrapper re-sets the prop every render), and built in module scope
    // around a weak reference to this component's state (see `relay`).
    const self = useMemo<NumberSelf>(
      () => ({
        nativeRef,
        latestOnNativeRef,
        setReported,
        measuredRef,
        outdatedRef,
        shownValueRef,
        latestOnRevealEnd,
        latestOnRevealMilestone,
        latestOnAnimationStart,
        latestOnAnimationEnd,
        compactRef,
        latestValue,
      }),
      // Every member is a ref or a state setter, stable for the component's life.
      // eslint-disable-next-line react-hooks/exhaustive-deps
      []
    )
    const hybridRef = useMemo(() => relay(self, attachNative), [self])
    const onSizeChange = useMemo(() => relay(self, applySize), [self])
    // The latest handlers are read through refs, so a caller passing an inline
    // arrow doesn't re-set the native prop each render.
    const onRevealEndCallback = useMemo(() => relay(self, fireRevealEnd), [self])
    const onRevealMilestoneCallback = useMemo(() => relay(self, fireRevealMilestone), [self])
    const onAnimationStartCallback = useMemo(() => relay(self, fireAnimationStart), [self])
    const onAnimationEndCallback = useMemo(() => relay(self, fireAnimationEnd), [self])
    // A new array literal each render must not re-set the native prop. Always an
    // array (empty = no tiers): removing the prop would reach native as `null`,
    // which Nitro's array parser rejects ("Value is null, expected an Object").
    const milestonesKey = revealMilestones?.join(',') ?? ''
    const stableMilestones = useMemo(
      () => (revealMilestones ? [...revealMilestones] : []),
      // eslint-disable-next-line react-hooks/exhaustive-deps
      [milestonesKey]
    )

    // One handle for the component's lifetime: `getValue` reads the latest
    // prop through a ref, so a value change doesn't hand the parent a new object.
    useImperativeHandle(
      ref,
      () => ({
        jumpTo: (next) => nativeRef.current?.jumpTo(next),
        animateTo: (next) => nativeRef.current?.animateTo(next),
        revealTo: (next) => nativeRef.current?.revealTo(next),
        getValue: () =>
          compactRef.current ? toNumber(latestValue.current) : nativeRef.current?.value ?? toNumber(latestValue.current),
        get native() {
          return nativeRef.current
        },
      }),
      []
    )

    // Every native prop is sent with an explicit value: an optional prop that
    // is *removed* reaches native as `null`, which Nitro's parser rejects and
    // React Native turns into a fatal error. `Infinity` stands for "platform
    // default" where there is no value to express it (colors), `''` for fonts.
    // Not `NaN`: Nitro only calls a native setter when a prop's value changed,
    // and NaN never equals itself, so a NaN sentinel re-set the colour on every
    // render and had the whole configuration re-applied on every value change.
    const processedColor = useMemo(() => toProcessedColor(color) ?? Infinity, [color])
    const processedShimmerColor = useMemo(
      () => toProcessedColor(shimmerColor) ?? Infinity,
      [shimmerColor]
    )
    const processedShimmerBase = useMemo(() => toProcessedColor(shimmerBaseColor) ?? Infinity, [shimmerBaseColor])
    const processedFlashUp = useMemo(() => toProcessedColor(flashUpColor) ?? Infinity, [flashUpColor])
    const processedFlashDown = useMemo(() => toProcessedColor(flashDownColor) ?? Infinity, [flashDownColor])
    const numericWeight = toNumericWeight(fontWeight) ?? 400
    const resolvedFontSize = fontSize ?? 32
    const resolvedAffixAlign = affixAlign ?? 'baseline'
    const derived = format ? formatProps(format) : undefined
    // What the format shows for this value: the figure rounded its way, in the
    // fraction digits it prints. Compact notation also swaps the suffix: "1.2K"
    // rolls the figure 1.2.
    const figure = useMemo(() => (format ? figureOf(format, input) : undefined), [format, input])
    const compact = derived?.compact ? figure : undefined
    compactRef.current = compact !== undefined
    // Which way the value moved, for a compact figure that fell while the value grew (999 → 1K).
    const numericValue = toNumber(input)
    const previousValue = useRef(numericValue)
    const compactDirection =
      compact && direction === undefined ? (numericValue >= previousValue.current ? 'up' : 'down') : undefined
    previousValue.current = numericValue
    // Without a format the engine rounds the double, as it always has.
    const shownValue = figure ? figure.value : numericValue
    const processedPrefixColor = useMemo(() => toProcessedColor(prefixColor) ?? Infinity, [prefixColor])
    const processedSuffixColor = useMemo(() => toProcessedColor(suffixColor) ?? Infinity, [suffixColor])
    const processedFractionColor = useMemo(() => toProcessedColor(fractionColor) ?? Infinity, [fractionColor])
    // Arrays reach native only when their contents change.
    const digitMaxKey = digits ? JSON.stringify(digits) : ''
    const digitMax = useMemo(() => {
      if (!digits) return EMPTY
      const out: number[] = []
      for (const [position, spec] of Object.entries(digits)) {
        const index = Number(position)
        if (!Number.isInteger(index) || index < 0 || index >= 20) continue
        while (out.length <= index) out.push(9)
        out[index] = spec.max
      }
      return out
      // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [digitMaxKey])
    const glyphs = digitGlyphs ?? derived?.digitGlyphs ?? EMPTY_STRINGS
    const glyphsKey = glyphs.join('|')
    const stableGlyphs = useMemo(() => glyphs, [glyphsKey]) // eslint-disable-line react-hooks/exhaustive-deps
    const groups = groupingSizes ?? derived?.groupingSizes ?? EMPTY
    const groupsKey = groups.join(',')
    const stableGroups = useMemo(() => groups, [groupsKey]) // eslint-disable-line react-hooks/exhaustive-deps
    const still = animated === false

    // The layout direction, resolved the way React Native resolves it for its
    // own views: the view's `style.direction` if it says, else the app's. Fabric
    // does not hand a Hybrid View its resolved direction, so native is told.
    const layoutDirection = useMemo(
      () => (StyleSheet.flatten(style) as { direction?: unknown } | undefined)?.direction,
      [style]
    )
    const rightToLeft = layoutDirection === 'rtl' || (layoutDirection !== 'ltr' && I18nManager.isRTL)

    // The props the size follows: the native view's and the measure's alike.
    const sizing: NitroNumberSizing = {
      value: shownValue,
      hidden: !!hidden,
      fractionDigits: fractionDigits ?? figure?.fractionDigits ?? 0,
      minimumIntegerDigits: minimumIntegerDigits ?? derived?.minimumIntegerDigits ?? 1,
      groupingSeparator: groupingSeparator ?? derived?.groupingSeparator ?? '',
      decimalSeparator: decimalSeparator ?? derived?.decimalSeparator ?? '.',
      // A compact figure's own affix gives its size away (the M of 1.2M).
      prefix: hidden === 'all' ? '' : prefix ?? (hidden ? undefined : compact?.prefix) ?? derived?.prefix ?? '',
      suffix: hidden === 'all' ? '' : suffix ?? (hidden ? undefined : compact?.suffix) ?? derived?.suffix ?? '',
      signDisplay: signDisplay ?? derived?.signDisplay ?? 'auto',
      plusSign: plusSign ?? derived?.plusSign ?? '+',
      minusSign: minusSign ?? derived?.minusSign ?? '-',
      digitGlyphs: stableGlyphs,
      groupingSizes: stableGroups,
      textSize: resolvedFontSize,
      prefixFontSize: prefixFontSize ?? resolvedFontSize,
      suffixFontSize: suffixFontSize ?? resolvedFontSize,
      fractionFontSize: fractionFontSize ?? Infinity,
      textWeight: numericWeight,
      textFamily: fontFamily ?? '',
      textLetterSpacing: letterSpacing ?? 0,
      prefixSpacing: prefixSpacing ?? Infinity,
      suffixSpacing: suffixSpacing ?? Infinity,
      tabularNums: tabularNums ?? true,
      allowFontScaling: allowFontScaling ?? false,
      maxFontSizeMultiplier: maxFontSizeMultiplier ?? 0,
      rightToLeft,
    }
    // Measured while it renders, so the commit that brings a value brings its
    // width too, as a `Text`'s does. The view reports a size of its own only
    // when it shows something else: a value driven through the handle, a font
    // or a text size the system changed.
    const { value: _, ...sizedBy } = sizing
    const measured = useMemo(
      () => {
        const native = nativeRef.current
        // Driven through the handle, it does not show `value`: only it knows its size.
        if (
          native !== null &&
          laidOutRef.current !== null &&
          shownValueRef.current === shownValue &&
          native.value !== shownValue
        ) {
          return { ...laidOutRef.current }
        }
        return measureSizing(sizing)
      },
      // eslint-disable-next-line react-hooks/exhaustive-deps
      [widthKey(sizing), ...Object.values(sizedBy)]
    )
    if (measuredRef.current !== measured) {
      outdatedRef.current = measuredRef.current
      measuredRef.current = measured
    }
    shownValueRef.current = shownValue
    const shownSize = sizeInForce(measured, reported)
    laidOutRef.current = shownSize
    const autoSize = shownSize
      ? { width: shownSize.width, height: shownSize.height }
      : { height: resolvedFontSize * 1.25 }

    return (
      <NativeNitroNumberView
        {...viewProps}
        {...(spokenLabel === undefined ? undefined : { accessibilityLabel: spokenLabel })}
        style={[autoSize, style]}
        hybridRef={hybridRef}
        {...sizing}
        transition={transition ?? 'roll'}
        flashUpColor={processedFlashUp}
        flashDownColor={processedFlashDown}
        flashDuration={flashDuration ?? 600}
        popOnChange={popOnChange ?? 0}
        duration={still ? 0 : duration ?? TRANSITION_DEFAULTS[transition ?? 'roll'].duration}
        easing={easing ?? TRANSITION_DEFAULTS[transition ?? 'roll'].easing}
        bounce={bounce ?? 0.15}
        stagger={stagger ?? TRANSITION_DEFAULTS[transition ?? 'roll'].stagger}
        rollDirection={direction ?? compactDirection ?? 'auto'}
        revealState={reveal === undefined ? 0 : reveal ? 2 : 1}
        revealStyle={revealStyle ?? 'count'}
        revealDuration={still ? 0 : revealDuration ?? 2200}
        revealBounce={revealBounce ?? 0.12}
        revealGrow={revealGrow ?? 0.2}
        revealStagger={revealStagger ?? 200}
        revealMilestones={stableMilestones}
        revealMilestoneHold={revealMilestoneHold ?? 0}
        onRevealEnd={onRevealEndCallback}
        onRevealMilestone={onRevealMilestoneCallback}
        onAnimationStart={onAnimationStartCallback}
        onAnimationEnd={onAnimationEndCallback}
        loading={loading ?? false}
        shimmerColor={processedShimmerColor}
        shimmerDuration={shimmerDuration ?? 950}
        shimmerAngle={shimmerAngle ?? 31}
        shimmerWidth={shimmerWidth ?? 1}
        shimmerBaseColor={processedShimmerBase}
        shimmerDirection={shimmerDirection ?? 'auto'}
        shimmerDelay={shimmerDelay ?? 0}
        affixAlign={resolvedAffixAlign}
        prefixAlign={prefixAlign ?? resolvedAffixAlign}
        suffixAlign={suffixAlign ?? resolvedAffixAlign}
        prefixOffset={prefixOffset ?? 0}
        suffixOffset={suffixOffset ?? 0}
        digitMax={digitMax}
        continuous={continuous ?? false}
        prefixColor={processedPrefixColor}
        suffixColor={processedSuffixColor}
        fractionColor={processedFractionColor}
        fractionAlign={fractionAlign ?? 'baseline'}
        respectReduceMotion={respectReduceMotion ?? true}
        adjustsFontSizeToFit={adjustsFontSizeToFit ?? false}
        minimumFontScale={minimumFontScale ?? 0.5}
        textColor={processedColor}
        textAlignment={textAlign ?? 'auto'}
        onSizeChange={onSizeChange}
      />
    )
  }
)
