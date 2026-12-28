import type { HybridObject } from 'react-native-nitro-modules'
import type { NitroNumberSignDisplay } from './NitroNumber.nitro'

/**
 * What a number's size follows: the subset of `NitroNumberProps` the native
 * views read when they report `onSizeChange`, under the same names and types,
 * already resolved the same way by `NitroNumber`.
 */
export interface NitroNumberSizing {
  value: number
  hidden?: boolean
  fractionDigits?: number
  minimumIntegerDigits?: number
  groupingSeparator?: string
  decimalSeparator?: string
  prefix?: string
  suffix?: string
  signDisplay?: NitroNumberSignDisplay
  plusSign?: string
  minusSign?: string
  digitGlyphs?: string[]
  groupingSizes?: number[]
  textSize?: number
  prefixFontSize?: number
  suffixFontSize?: number
  fractionFontSize?: number
  textWeight?: number
  textFamily?: string
  textLetterSpacing?: number
  prefixSpacing?: number
  suffixSpacing?: number
  tabularNums?: boolean
  allowFontScaling?: boolean
  maxFontSizeMultiplier?: number
  rightToLeft?: boolean
}

/** A size in points (iOS) or dp (Android), its width not rounded: `NitroNumber` rounds it up to the pixel. */
export interface NitroNumberSize {
  width: number
  height: number
}

/**
 * Measures a number on the JS thread, before its view exists, with the fonts
 * and widths the view lays out with: `NitroNumber` has its real size in the
 * commit that mounts it, as React Native's `Text` does, instead of no width
 * until the view's first `onSizeChange` arrives.
 *
 * It follows from the props alone, so it can become the view's own
 * `measureContent` once Nitro views have one (margelo/nitro#1431).
 */
export interface NitroNumberMeasure extends HybridObject<{ ios: 'swift'; android: 'kotlin' }> {
  /** What the view reports through `onSizeChange` once mounted, at rest. */
  measure(sizing: NitroNumberSizing): NitroNumberSize
}
