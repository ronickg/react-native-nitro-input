import React, {
  forwardRef,
  useEffect,
  useImperativeHandle,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react'
import {
  I18nManager,
  StyleSheet,
  type ColorValue,
  type StyleProp,
  type TextStyle,
  type ViewProps,
} from 'react-native'
import {
  callback,
  getHostComponent,
  NitroModules,
  type HybridRef,
} from 'react-native-nitro-modules'
import NitroInputViewConfig from '../nitrogen/generated/shared/json/NitroInputViewConfig.json'
import type {
  NitroInputAffixAlign,
  NitroInputAutoCapitalize,
  NitroInputEasing,
  NitroInputEffect,
  NitroInputKeyboardAppearance,
  NitroInputKeyboardType,
  NitroInputLabelBehavior,
  NitroInputMethods,
  NitroInputMode,
  NitroInputProps as NativeNitroInputProps,
  NitroInputReturnKeyType,
  NitroInputSubmitBehavior,
  NitroInputTextAlign,
  NitroInputTextAlignVertical,
  NitroInputSignPlacement,
  NitroInputVariant,
  NitroInputNotation,
  NitroInputMaskAffinity,
  NitroInputTextCase,
  NitroInputCharacterMapping,
} from './specs/NitroInput.nitro'
import type { NitroInputMeasure, NitroInputSizing } from './specs/NitroInputMeasure.nitro'
import {
  allocateWorkletId,
  isWorklet,
  registerFocusChange,
  registerKeyPress,
  registerSelectionChange,
  registerTextEvent,
  registerCallback,
  registerTransform,
  unregisterWorklet,
  type NitroInputSelection,
  type NitroInputTransform,
  type WorkletFocusEvent,
} from './worklets'
import type { SharedValueLike } from './useNitroInputState'
import { toNumericWeight, toProcessedColor } from './styleHelpers'
import { formatProps } from './formatProps'
import type { NumberFormat } from './NumberFormat'

/**
 * React Native's registry of mounted text inputs. `TextInput.State` only
 * exposes the read side publicly, but `Keyboard.dismiss()`,
 * `keyboardShouldPersistTaps` and a ScrollView's auto-blur all go through
 * `currentlyFocusedInput()`, so a field that never registers is invisible to
 * them. The internal module is the only way in; it is imported behind a guard
 * so a React Native version that moves it degrades instead of throwing.
 */
interface TextInputRegistry {
  currentlyFocusedInput(): unknown
  focusInput(input: unknown): void
  blurInput(input: unknown): void
  registerInput(input: unknown): void
  unregisterInput(input: unknown): void
}

interface TextInputCommands {
  focusTextInput(input: unknown): void
  blurTextInput(input: unknown): void
}

const textInputRegistry: (TextInputRegistry & Partial<TextInputCommands>) | null = (() => {
  try {
    // The registry has no public surface: `TextInput.State` exposes the focus
    // commands but not `registerInput`, and registering is the whole point -
    // it is how `ref.focus()`, `Keyboard.dismiss()` and a ScrollView's
    // `keyboardShouldPersistTaps` recognise a text input at all. React Native's
    // Babel preset logs a deprecation for every *literal* `react-native/...`
    // import, in every app that bundles this package, and the guard around
    // this call already is the deprecation policy: a version that moves the
    // module degrades to plain focus rather than throwing. A template literal
    // says the same path; Metro evaluates it, the warning plugin only matches
    // string literals.
    // eslint-disable-next-line @typescript-eslint/no-var-requires
    const mod = require(`react-native/Libraries/Components/TextInput/TextInputState`)
    const state = (mod?.default ?? mod) as Partial<TextInputRegistry> | undefined
    return typeof state?.focusInput === 'function' && typeof state?.blurInput === 'function'
      ? (state as TextInputRegistry & Partial<TextInputCommands>)
      : null
  } catch {
    return null
  }
})()

/** React Native's `inputMode`, the HTML-aligned alias for `keyboardType`. */
export type InputMode =
  | 'none'
  | 'text'
  | 'decimal'
  | 'numeric'
  | 'tel'
  | 'search'
  | 'email'
  | 'url'

/** React Native's `enterKeyHint`, the HTML-aligned alias for `returnKeyType`. */
export type EnterKeyHint = 'enter' | 'done' | 'go' | 'next' | 'previous' | 'search' | 'send'

// Both tables are React Native's own (`TextInput.js`), so an app that swaps a
// `TextInput` for this gets the same keyboard from the same prop.
const INPUT_MODE_TO_KEYBOARD: Record<InputMode, NitroInputKeyboardType> = {
  none: 'default',
  text: 'default',
  decimal: 'decimal-pad',
  numeric: 'number-pad',
  tel: 'phone-pad',
  // RN picks iOS `web-search` here; this component has no such keyboard type,
  // and Android already falls back to `default`.
  search: 'default',
  email: 'email-address',
  url: 'url',
}

const ENTER_KEY_HINT_TO_RETURN_KEY: Record<EnterKeyHint, NitroInputReturnKeyType> = {
  enter: 'default',
  done: 'done',
  go: 'go',
  next: 'next',
  // RN maps `previous` to an Android-only return key this component does not
  // expose, so it falls back to the default on both.
  previous: 'default',
  search: 'search',
  send: 'send',
}

/**
 * The react tag of a host instance, or 0 when there is none. Fabric's
 * `ReactNativeElement` keeps it on `__nativeTag`; the pre-Fabric name was
 * `_nativeTag`. Android's Nitro view hands out no instance at all, so 0.
 */
function reactTagOf(host: unknown): number {
  const instance = host as { _nativeTag?: number; __nativeTag?: number } | null
  const tag = instance?.__nativeTag ?? instance?._nativeTag
  return typeof tag === 'number' ? tag : 0
}

const EMPTY_NOTATIONS: NitroInputNotation[] = []
const EMPTY_STRINGS: string[] = []
const EMPTY_MAPPINGS: NitroInputCharacterMapping[] = []

/** Mounted fields, by the host instance React Native's registry stores. */
const mountedFields = new WeakMap<object, { focus(): void; blur(): void }>()
/** The same fields, iterable: `Keyboard.dismiss()` with nothing focused reaches one through it. */
const liveFields = new Set<{ focus(): void; blur(): void }>()
/**
 * The last field that handed the keyboard off as it unmounted, kept until its
 * hold is over: a screen may have no field left (a tap-only question) when it
 * calls `Keyboard.dismiss()`, and the hold is released through a native blur.
 */
let lastHandoff: { blur(): void } | null = null
/**
 * Which field a native view currently belongs to. A view can change hands:
 * on iOS a hidden <Activity>'s views go back to the pool and another field
 * may be given one; on Android they are kept for the same field.
 */
const viewOwner = new WeakMap<object, object>()
let patchedRegistry = false

/**
 * `TextInputState.focusTextInput` / `blurTextInput` — which is how
 * `Keyboard.dismiss()`, `keyboardShouldPersistTaps` and a ScrollView's
 * auto-blur reach the focused input — dispatch a codegen `focus` / `blur`
 * *view command*. A Nitro view has no such command on Android, so the call
 * would be dropped and the keyboard would stay up. The two functions are
 * wrapped once, on the registry module, to route a NitroInput to its own
 * native focus/blur; every other input is passed straight through untouched.
 *
 * The wrap reaches every caller that reads the two off the module at call
 * time, which `Keyboard.dismiss()` and `ScrollView` do. It does not reach
 * `TextInput.State.focusTextInput` / `blurTextInput`: `TextInput.js` copies
 * those references when it is evaluated, before this runs, so a call through
 * them still dispatches the view command. On iOS `ios/NitroInputCommands.mm`
 * answers that command; on Android it is dropped.
 */
function patchRegistryOnce() {
  if (patchedRegistry || textInputRegistry == null) return
  patchedRegistry = true
  const registry = textInputRegistry
  const originalFocus = registry.focusTextInput
  const originalBlur = registry.blurTextInput
  if (typeof originalFocus === 'function') {
    registry.focusTextInput = (input: unknown) => {
      const field = input != null ? mountedFields.get(input as object) : undefined
      if (field) return field.focus()
      return originalFocus.call(registry, input)
    }
  }
  if (typeof originalBlur === 'function') {
    registry.blurTextInput = (input: unknown) => {
      const field = input != null ? mountedFields.get(input as object) : undefined
      if (field) return field.blur()
      const result = originalBlur.call(registry, input)
      // `Keyboard.dismiss()` with no input focused: a field that just left the
      // screen may still be holding the keyboard for the next one
      // (`keyboardHandoffMs`). A native blur on any field lets that go.
      if (input == null) (liveFields.values().next().value ?? lastHandoff)?.blur()
      return result
    }
  }
}

/**
 * The raw Nitro host component. Prefer {@link NitroInput}, which adds the
 * controlled-value handshake, auto-sizing, color/weight conversion and a
 * convenient handle.
 */
export const NativeNitroInputView = getHostComponent<
  NativeNitroInputProps,
  NitroInputMethods
>('NitroInputView', () => NitroInputViewConfig)

/** The native Nitro `HybridObject` behind a mounted {@link NitroInput}. */
export type NitroInputRef = HybridRef<NativeNitroInputProps, NitroInputMethods>

/**
 * The events this component hands to its callbacks.
 *
 * Each one is a superset of what `TextInput` passes: `nativeEvent` is there
 * with the same fields under the same names, so a handler written against a
 * `TextInput` keeps working when the component is swapped, and the fields are
 * repeated at the top level so new code can destructure them instead of
 * reaching through `nativeEvent`.
 */
export interface NitroInputTextEvent {
  text: string
  /** The host view's react tag, as `TextInput` reports for itself. */
  target: number
  nativeEvent: { text: string; target: number }
}

export interface NitroInputFocusEvent extends NitroInputTextEvent {
  /** The native edit counter, as in `TextInput`. */
  eventCount: number
  nativeEvent: { text: string; target: number; eventCount: number }
}

export interface NitroInputSelectionEvent {
  /** The selection, in code points. */
  selection: NitroInputSelection
  /** The selection's bounds, repeated so `({ start, end }) => …` works. */
  start: number
  end: number
  target: number
  nativeEvent: { selection: NitroInputSelection; target: number }
}

export interface NitroInputKeyPressEvent {
  /** The character, `'Backspace'` or `'Enter'`. */
  key: string
  eventCount: number
  target: number
  nativeEvent: { key: string; eventCount: number; target: number }
}

export interface NitroInputProps extends Omit<ViewProps, 'children' | 'onFocus' | 'onBlur' | 'style'> {
  /**
   * As `TextInput`'s: a view style, and the text styles it reads its
   * typography from (`fontSize`, `fontWeight`, `fontFamily`, `color`,
   * `letterSpacing`, `lineHeight`, `textAlign`, `textAlignVertical`). The props
   * of the same name win over it.
   */
  style?: StyleProp<TextStyle>
  /**
   * The text to show (controlled). The native side formats and shows what the
   * user types on its own; this prop is applied when it changes to something
   * other than what the field already shows, so echoing `onChangeText` back
   * into state never fights the user or shows an unformatted frame.
   */
  value?: string
  /** The initial text (uncontrolled). */
  defaultValue?: string
  /**
   * The field's frame. `'outlined'` strokes a rounded rectangle notched around
   * the floating label - the notch is a real hole in the path, so whatever is
   * behind the field shows through. `'filled'` tints the box instead.
   * Default: `'none'`, leaving the border to `style` as before.
   */
  variant?: NitroInputVariant
  /** Floating label text. Requires a `variant` other than `'none'`. */
  label?: string
  /** Whether the label floats on focus/content or stays floated. Default: `'float'`. */
  labelBehavior?: NitroInputLabelBehavior
  /** Label colour at rest; defaults to `placeholderTextColor`. */
  labelColor?: ColorValue
  /** Label colour while focused; defaults to `focusedStrokeColor`. */
  labelFocusedColor?: ColorValue
  /** Label size when floated, in points; omit to derive it from `fontSize`. */
  labelFontSize?: number
  /** Outline colour; defaults to a platform hairline grey. */
  strokeColor?: ColorValue
  /** Outline colour while focused; defaults to `strokeColor`. */
  focusedStrokeColor?: ColorValue
  /** Outline stroke width in points, doubled while focused. Default: `1`. */
  strokeWidth?: number
  /** Corner radius of the frame. Default: `8`. */
  cornerRadius?: number
  /** `'filled'`: the box tint. */
  fillColor?: ColorValue
  /**
   * What the field holds. `'number'` formats natively as you type: grouping
   * separators, one decimal separator, up to `fractionDigits` decimals, a
   * currency `prefix` / `suffix`. `'mask'` applies a fixed pattern (`mask`).
   * `'text'` is a plain field. Default: `'text'`.
   */
  mode?: NitroInputMode
  /**
   * React Native's alias for `keyboardType`, following the HTML attribute.
   * Ignored when `keyboardType` is given. `'none'` also suppresses the soft
   * keyboard, as it does in `TextInput`.
   */
  inputMode?: InputMode
  /** React Native's alias for `returnKeyType`, following the HTML attribute. Ignored when `returnKeyType` is given. */
  enterKeyHint?: EnterKeyHint
  /**
   * `'mask'`: the pattern, e.g. `'+1 ([000]) [000]-[0000]'`.
   *
   * `[0]` mandatory digit, `[9]` optional digit, `[A]` mandatory letter,
   * `[a]` optional letter, `[_]` mandatory alphanumeric, `[-]` optional
   * alphanumeric, `[…]` an unbounded run of the preceding type. `{…}` is a
   * fixed block whose characters count towards the extracted value; a literal
   * outside brackets is shown but not extracted. `\\` escapes.
   *
   * An invalid pattern leaves the field unmasked rather than breaking it.
   */
  mask?: string
  /** `'mask'`: extra slot characters beyond the built-in ones. */
  maskNotations?: NitroInputNotation[]
  /** `'mask'`: fill in constants as the caret reaches them. Default: `true`. */
  maskAutocomplete?: boolean
  /** `'mask'`: backspace walks back over autocompleted constants. Default: `false`. */
  maskAutoSkip?: boolean
  /**
   * `'mask'`: more patterns the text may take, e.g. a 4-6-5 Amex card beside
   * a 4-4-4-4 `mask`: `['{34}[00] [000000] [00000]', '{37}[00] [000000] [00000]']`.
   * Every edit is masked with each and the best, by `maskAffinityStrategy`, is
   * kept; `mask` wins ties.
   */
  maskAffinityFormats?: string[]
  /**
   * `'mask'`: how the best of `maskAffinityFormats` is chosen. `'wholeString'`
   * the format that accepts the most characters and inserts the fewest,
   * `'prefix'` the one whose output starts most like what was typed,
   * `'capacity'` / `'extractedValueCapacity'` the fullest format that still
   * holds all of the text / all of its value characters. Default: `'wholeString'`.
   */
  maskAffinityStrategy?: NitroInputMaskAffinity
  /** `'mask'`: uppercases or lowercases letters as they are typed or pasted. Default: `'none'`. */
  maskTextCase?: NitroInputTextCase
  /**
   * `'mask'`: characters replaced before masking, one character each:
   * `{ 'С': 'C' }` turns a Cyrillic look-alike into a Latin letter,
   * `{ ',': '.' }` lets a comma through to a dot-decimal mask. An empty
   * replacement drops the character.
   */
  maskCharacterMap?: Record<string, string>
  /**
   * `'mask'`: the character each empty slot shows in the kept placeholder and
   * in `onChangeMask`'s tail. Default: `'_'` with `keepPlaceholder`, otherwise
   * the slot's own notation character.
   */
  maskSlotPlaceholder?: string
  /**
   * `'mask'`: keeps the rest of the placeholder visible after what has been
   * typed: with `placeholder="1234 5678 9012"`, typing "12345" shows
   * "1234 5" and then "678 9012" greyed. Without a `placeholder` the mask
   * itself is shown, its empty slots as `maskSlotPlaceholder`:
   * `+1 (212) ___-____`. Default: `false`.
   */
  keepPlaceholder?: boolean
  /**
   * `'mask'` mode: called whenever the text changes, from a keystroke,
   * `setText` / `clear` or the `value` prop alike, with the masked text, the
   * characters the user contributed, what is still missing, and whether every
   * mandatory slot is filled. A mount with an unchanged text does not report.
   */
  onChangeMask?: (
    formatted: string,
    extracted: string,
    tailPlaceholder: string,
    complete: boolean
  ) => void
  /** `'number'`: most digits allowed after the decimal separator; `0` disables the decimal. Default: `2`. */
  fractionDigits?: number
  /** `'number'`: most integer digits accepted. Default: `15`. */
  maxIntegerDigits?: number
  /** `'number'`: inserted between every three integer digits; `''` disables grouping. Default: `','`. */
  groupingSeparator?: string
  /** `'number'`: placed between integer and fraction digits. Default: `'.'`. */
  decimalSeparator?: string
  /** Static text drawn before the field's text, e.g. `'$'`. */
  prefix?: string
  /** Static text drawn after the field's text, e.g. `' USD'`. */
  suffix?: string
  /** Font size of `prefix`, e.g. a smaller currency symbol. Defaults to `fontSize`. */
  prefixFontSize?: number
  /** Font size of `suffix`. Defaults to `fontSize`. */
  suffixFontSize?: number
  /**
   * How prefix and suffix line up with the text: `'top'` pins glyph tops,
   * `'bottom'` the bottom of the ink, `'baseline'` shares the baseline,
   * `'center'` centres. Default: `'baseline'`.
   */
  affixAlign?: NitroInputAffixAlign
  /**
   * Where a negative amount's sign sits relative to `prefix`. `'beforeAffix'`
   * (the default) reads `-$1,234.56`; `'afterAffix'` reads `$-1,234.56`, which
   * suits a symbol styled as an ornament rather than read as part of the
   * number. Only the reflow honours it - a plain field's affixes are accessory
   * views outside the text, so it is always `'afterAffix'`.
   */
  signPlacement?: NitroInputSignPlacement
  /** Alignment of `prefix` only. Defaults to `affixAlign`. */
  prefixAlign?: NitroInputAffixAlign
  /** Alignment of `suffix` only. Defaults to `affixAlign`. */
  suffixAlign?: NitroInputAffixAlign
  /**
   * Points added after every glyph, like `Text`'s `letterSpacing` (negative
   * tightens). A smaller prefix or suffix gets it in proportion to its size.
   * Default: `0`.
   */
  letterSpacing?: number
  /**
   * Unset (the default): the font's tabular figures, where it has them (the
   * system fonts do), at no cost. `true`: every digit as wide as the widest
   * even in a font without them (Open Runde), laid out that wide and centred,
   * so typing over a `keepPlaceholder` mask never moves what is still to come
   * and an amount keeps its width as its digits change; that layout costs a
   * little on each change. `false`: the font's proportional figures. A
   * style's `fontVariant: ['proportional-nums']` is `false` too, as on a
   * `TextInput`; the prop wins.
   */
  tabularNums?: boolean
  /** Points between the prefix and the text, in place of the letter spacing there. Defaults to the letter spacing. */
  prefixSpacing?: number
  /** Points between the text and the suffix, in place of the letter spacing there. Defaults to the letter spacing. */
  suffixSpacing?: number
  /** Points the prefix is moved down after `prefixAlign` places it (negative: up). Default: `0`. */
  prefixOffset?: number
  /** Points the suffix is moved down after `suffixAlign` places it (negative: up). Default: `0`. */
  suffixOffset?: number
  /**
   * A `NumberFormat` the amount follows: its prefix and suffix (the currency
   * where the locale puts it), grouping and decimal separators, fraction
   * digits and where the sign goes. Sets `mode` to `'number'` unless it is
   * given. The individual props override what it says.
   */
  format?: NumberFormat
  /** Shown while the field is empty and reflowed away by the first character. In `'number'` mode `'0'` reads well. */
  placeholder?: string
  /** Color of the placeholder. Defaults to the platform placeholder color. */
  placeholderTextColor?: ColorValue
  /** Duration in ms of the reflow played on every change. `0` snaps. Default: `400`. */
  duration?: number
  /** Timing curve of the reflow. Default: `'expo'` (Torph's `cubic-bezier(0.19, 1, 0.22, 1)`). */
  easing?: NitroInputEasing
  /** Overshoot of the `'spring'` easing, `0`–`1`. Default: `0.15`. */
  bounce?: number
  /**
   * How characters enter and leave. `'auto'`: digits and separators slide
   * through the line box (digits from above, separators from below), other
   * characters fade and scale. Default: `'auto'`. `transition="numeric"`
   * has its own and ignores this.
   */
  effect?: Exclude<NitroInputEffect, 'numericText'>
  /** Font size in points. Default: `32`. */
  fontSize?: number
  /**
   * Height of the line box in points — the CSS meaning, the total height a
   * line occupies rather than extra leading. Omit to use the font's own.
   *
   * Unlike `TextInput`, a line height *tighter* than the font is centred
   * correctly too, and it applies to single-line and reflowing fields, not only
   * wrapped ones.
   */
  lineHeight?: number
  /** Font weight, like `Text`'s `fontWeight`. Default: `'normal'`. */
  fontWeight?: TextStyle['fontWeight']
  /** Font family name, like `Text`'s `fontFamily`. Defaults to the system font. */
  fontFamily?: string
  /** Text color. Defaults to the platform's primary label color. */
  color?: ColorValue
  /**
   * Where the text sits when the view is wider than it. Default: `'auto'`: the
   * start edge of the layout direction, as `TextInput`. `'left'` and `'right'`
   * are absolute.
   */
  textAlign?: NitroInputTextAlign
  /** Caret color. Defaults to the platform tint. */
  cursorColor?: ColorValue
  /** Selection highlight color. Defaults to the platform tint. */
  selectionColor?: ColorValue
  /** Hides the caret. Default: `false`. */
  caretHidden?: boolean
  /**
   * Scale the text down when it is wider than the view (give the view a fixed
   * `width` in `style`), and back up when it fits again. Default: `false`.
   */
  adjustsFontSizeToFit?: boolean
  /** Smallest scale `adjustsFontSizeToFit` may apply, `0`–`1`. Default: `0.5`. */
  minimumFontScale?: number
  /** Scale the fonts with the system text size, like `Text`. Default: `false`. */
  allowFontScaling?: boolean
  /** Upper bound for `allowFontScaling`, e.g. `1.3`. `0` = no cap. Default: `0`. */
  maxFontSizeMultiplier?: number
  /** Keyboard to show. Defaults to `'decimal-pad'` / `'number-pad'` in `'number'` mode, `'default'` otherwise. */
  keyboardType?: NitroInputKeyboardType
  /** Label of the return key. Default: `'default'`. */
  returnKeyType?: NitroInputReturnKeyType
  /** Auto-capitalisation in `'text'` mode. Default: `'sentences'`. */
  autoCapitalize?: NitroInputAutoCapitalize
  /** Auto-correction in `'text'` mode. Default: `true`. */
  autoCorrect?: boolean
  /** Whether the user can edit the field. Default: `true`. */
  editable?: boolean
  /**
   * Let the text wrap onto more than one line.
   *
   * A multiline field is always drawn by the system view and is always
   * `'text'` mode: the glyph engine lays one run out on one baseline, so it
   * cannot reflow wrapped text, and an amount or a mask is a single-line idea.
   * `transition="reflow"`, `mode="number"`, `mode="mask"` and the `prefix` / `suffix`
   * affixes are ignored alongside it, with one warning each in development.
   * The return key inserts a line break unless `submitBehavior` says otherwise.
   */
  multiline?: boolean
  /** `multiline`: lines tall before it scrolls. Omit to grow with the content. */
  numberOfLines?: number
  /** Alias for {@link numberOfLines}, matching `TextInput`. */
  rows?: number
  /** `multiline`: where the text sits in the box. Default: `'auto'` (top). */
  textAlignVertical?: NitroInputTextAlignVertical
  /** `multiline`: whether it scrolls once the text outgrows it. Default: `true`. */
  scrollEnabled?: boolean
  /** Focus the field when it mounts. Default: `false`. */
  autoFocus?: boolean
  /**
   * What the return key does. `'blurAndSubmit'` fires `onSubmitEditing` and
   * dismisses the keyboard; `'submit'` fires it and keeps focus, so a form can
   * move to the next field itself; `'newline'` inserts a line break instead
   * (`multiline` only). Defaults as `TextInput`'s: `'blurAndSubmit'` for a
   * single-line field, `'newline'` for a multiline one.
   */
  submitBehavior?: NitroInputSubmitBehavior
  /**
   * Deprecated alias of `submitBehavior`, resolved the way `TextInput` resolves
   * it: `false` means `'submit'` on a single-line field, and `true` means
   * `'blurAndSubmit'` on a multiline one (whose return key otherwise inserts a
   * line break). Ignored when `submitBehavior` is given.
   */
  blurOnSubmit?: boolean
  /** Masks the drawn glyphs with bullets and turns off autocorrect. Default: `false`. */
  secureTextEntry?: boolean
  /** Light or dark keyboard (iOS). Default: `'default'`. */
  keyboardAppearance?: NitroInputKeyboardAppearance
  /** iOS `textContentType` — the autofill kind (`'username'`, `'password'`, `'oneTimeCode'`, …). */
  textContentType?: string
  /** Cross-platform autofill hint; used as `textContentType` when that is not set. */
  autoComplete?: string
  /** Disables the return key until the field has text. Default: `false`. */
  enablesReturnKeyAutomatically?: boolean
  /** Show the soft keyboard on focus. `false` keeps focus and caret without it. Default: `true`. */
  showSoftInputOnFocus?: boolean
  /** Select all the text when the field gains focus. Default: `false`. */
  selectTextOnFocus?: boolean
  /** Empty the field when it gains focus. Default: `false`. */
  clearTextOnFocus?: boolean
  /**
   * When this field is popped or unmounted while it has the keyboard, keep the
   * keyboard up this many milliseconds so the next field to focus (the screen
   * you return to, the next step's field) takes it over in place instead of
   * the keyboard dropping and rising again. If no field does, the keyboard
   * hides when the time runs out; `Keyboard.dismiss()` hides it at once.
   * 300-500 covers a stack pop. Default: `0` (off).
   */
  keyboardHandoffMs?: number
  /**
   * iOS: on the number, phone and decimal pads, which have no return key, a
   * bar over the keyboard with the `returnKeyType` key ("Next", "Done"...), as
   * `TextInput` shows. `false` leaves the pad bare - for a screen that has its
   * own button riding the keyboard. Default: `true`.
   */
  returnKeyBar?: boolean
  /** Hides the Cut/Copy/Paste menu. Default: `false`. */
  contextMenuHidden?: boolean
  /** Spell checking in `'text'` mode. Defaults to `autoCorrect`. */
  spellCheck?: boolean
  /** Read-only alias of `editable={false}`, like React Native's. */
  readOnly?: boolean
  /** The caret/selection to apply, in code points. */
  selection?: { start: number; end?: number }
  /**
   * How the text changes. `'none'` (the default) draws it the instant it
   * changes: this is a text field first, and a `TextInput` does not animate
   * its characters. `'reflow'` runs the glyph engine, so characters that stay
   * glide to their new place, new ones slide or fade in and removed ones leave
   * alongside their neighbours, which is what an amount field wants.
   * `'numeric'` is the glyph engine with the effect of SwiftUI's
   * `.contentTransition(.numericText())`, `NitroNumber`'s
   * `transition="numeric"`: each character that changes swaps in place, the
   * new one growing in out of a blur (rising when the value grew, dropping in
   * when it shrank) while the old one shrinks, blurs and leaves the other
   * way, and the rest glide on a springy position. It keeps SwiftUI's own
   * clocks, so `easing`, `bounce` and `effect` do not apply; `duration` is
   * the spring's settling time (default `480`). A multiline field is always
   * `'none'`.
   */
  transition?: NitroInputTransition
  /**
   * Whether the field sizes itself to its content.
   *
   * `false` takes no width of its own, so flexbox stretches it to its parent
   * the way a `TextInput` is stretched — that is what makes this a drop-in.
   * `true` always sizes to content. `'auto'` infers it: on unless `style`
   * gives a `width` or `flex`, which is what lets an amount grow as digits
   * arrive. Default: `'auto'` with `transition="reflow"`, else `false`.
   */
  autoWidth?: boolean | 'auto'
  /** `'text'` mode: most characters accepted. Default: unlimited. */
  maxLength?: number
  /**
   * A worklet that rewrites the text after every edit, synchronously on the UI
   * thread before a frame is drawn (needs `react-native-worklets`): masks,
   * custom formats, anything JS can express. It receives the edited text, the
   * previous text and both selections (code point offsets) and returns the
   * new text and optionally where the caret should go; `null` keeps the edit.
   * In `'number'` mode it runs after the native formatter. Create it once
   * (module scope or `useCallback`): a new function re-registers the worklet.
   */
  transform?: NitroInputTransform
  /**
   * Called after every edit with the field's (formatted) text. Mark it with
   * `'worklet'` (with `react-native-worklets` installed) and it runs
   * synchronously on the UI thread instead, where it can write shared values
   * before the next frame.
   */
  onChangeText?: (text: string) => void
  /**
   * React Native's other change callback, fired alongside `onChangeText` with
   * the same text. `nativeEvent.eventCount` is the native edit counter, as in
   * `TextInput`.
   */
  onChange?: (event: {
    nativeEvent: { text: string; eventCount: number; target: number }
  }) => void
  /** `'number'` mode: called after every edit with the numeric value, `NaN` when empty. A `'worklet'` runs on the UI thread. */
  onChangeValue?: (value: number) => void
  /**
   * Focused. The event is `TextInput`'s, so a handler written for one works
   * here unchanged - and the same fields are repeated at the top level, so
   * `({ text }) => …` reads better than `(e) => e.nativeEvent.text`.
   */
  onFocus?: (event: NitroInputFocusEvent) => void
  /**
   * A shared value (Reanimated's `useSharedValue(false)`) the field keeps equal
   * to whether it has focus, set on the UI thread the moment focus changes.
   * `onFocus` / `onBlur` still run as usual. For focus styling that must not
   * wait for JS: a border around the field and whatever sits beside it, an
   * icon's tint, a label's colour. Needs `react-native-worklets`.
   *
   * ```tsx
   * const focused = useSharedValue(false)
   * const ring = useAnimatedStyle(() => ({ borderColor: focused.value ? '#2563eb' : 'transparent' }))
   * <Animated.View style={[styles.row, ring]}>
   *   <Icon /><NitroInput focusedValue={focused} onFocus={track} /><ClearButton />
   * </Animated.View>
   * ```
   */
  focusedValue?: SharedValueLike<boolean>
  /** Blurred. Same event as {@link NitroInputProps.onFocus}. */
  onBlur?: (event: NitroInputFocusEvent) => void
  /** The return key was pressed. */
  onSubmitEditing?: (event: NitroInputTextEvent) => void
  /** Editing finished (focus lost or keyboard dismissed), like `TextInput`'s `onEndEditing`. */
  onEndEditing?: (event: NitroInputTextEvent) => void
  /** The caret or selection moved, in code points. */
  onSelectionChange?: (event: NitroInputSelectionEvent) => void
  /** A key was pressed, before the text changes: the character, `'Backspace'` or `'Enter'`. */
  onKeyPress?: (event: NitroInputKeyPressEvent) => void
  /** Receives the native Nitro object once the view is mounted. */
  onNativeRef?: (ref: NitroInputRef) => void
}

/** Imperative handle exposed through `ref`. Methods are no-ops before mount. */
export interface NitroInputHandle {
  focus(): void
  blur(): void
  /** Empties the field, reflowing the characters away. */
  clear(): void
  /** Replaces the text (formatted in `'number'` mode), caret at the end. */
  setText(text: string): void
  /** `'number'` mode: shows `value` formatted; `NaN` empties the field. */
  setValue(value: number): void
  /** The field's current (formatted) text. */
  getText(): string
  /** `'number'` mode: the numeric value, `NaN` when empty. */
  getValue(): number
  isFocused(): boolean
  /** Moves the caret / selection; code points into the (formatted) text. */
  setSelection(start: number, end?: number): void
  /** The native Nitro object, or `null` before mount. */
  readonly native: NitroInputRef | null
}

interface Size {
  width: number
  height: number
}

const warnedIncompatible = new Set<string>()
/** Once per offending prop, not once per render. */
function warnIncompatible(what: string): void {
  if (warnedIncompatible.has(what)) return
  warnedIncompatible.add(what)
  console.warn(
    `[NitroInput] \`${what}\` is ignored on a multiline field: a wrapping ` +
      'field is drawn by the system view, and an amount, a mask and their ' +
      'affixes are single-line. Drop one of the two.'
  )
}

/**
 * How a `NitroInput`'s text changes: drawn at once (`'none'`), reflowed by
 * the glyph engine (`'reflow'`), or swapped in place like SwiftUI's numeric
 * text (`'numeric'`).
 */
export type NitroInputTransition = 'none' | 'reflow' | 'numeric'

/**
 * A native text input: a system field (`UITextField` / `EditText`) that owns
 * the keyboard, editing, selection, paste and accessibility, with native
 * formatting (`mode="number"`), native masking (`mode="mask"`), an outlined
 * or filled frame with a floating label, and optionally the glyph engine
 * (`transition="reflow"`), under which characters that stay glide to their new place, new
 * ones slide or fade in and removed ones leave alongside their neighbours.
 * In `'number'` mode every edit is formatted on the native side before a
 * frame is drawn, with the caret kept in place, so there is never an
 * unformatted frame and never a round trip through JS.
 *
 * Like a `TextInput`, it takes its width from its parent; `autoWidth` sizes
 * it to its content instead, and is on by default when the text reflows.
 */
interface Insets {
  left: number
  top: number
  right: number
  bottom: number
}
const NO_INSETS: Insets = { left: 0, top: 0, right: 0, bottom: 0 }

/**
 * The style's padding plus border per edge, resolved the way Yoga does: a
 * start / end edge before left / right, then horizontal / vertical, then all.
 * A size measured for the text gets them added, as `TextInput`'s is, so a
 * padded field grows rather than squeezing its text. Percentages are not
 * resolved here (they need the parent's size) and count as 0.
 */
function styleInsets(flat: Record<string, unknown> | undefined, rightToLeft: boolean): Insets {
  if (flat == null) return NO_INSETS
  const n = (key: string): number | undefined => {
    const value = flat[key]
    return typeof value === 'number' && Number.isFinite(value) ? value : undefined
  }
  const start = rightToLeft ? 'End' : 'Start'
  const end = rightToLeft ? 'Start' : 'End'
  const insets = {
    left:
      (n(`padding${start}`) ?? n('paddingLeft') ?? n('paddingHorizontal') ?? n('padding') ?? 0) +
      (n(`border${start}Width`) ?? n('borderLeftWidth') ?? n('borderWidth') ?? 0),
    right:
      (n(`padding${end}`) ?? n('paddingRight') ?? n('paddingHorizontal') ?? n('padding') ?? 0) +
      (n(`border${end}Width`) ?? n('borderRightWidth') ?? n('borderWidth') ?? 0),
    top:
      (n('paddingTop') ?? n('paddingVertical') ?? n('padding') ?? 0) + (n('borderTopWidth') ?? n('borderWidth') ?? 0),
    bottom:
      (n('paddingBottom') ?? n('paddingVertical') ?? n('padding') ?? 0) +
      (n('borderBottomWidth') ?? n('borderWidth') ?? 0),
  }
  return insets.left === 0 && insets.right === 0 && insets.top === 0 && insets.bottom === 0 ? NO_INSETS : insets
}

function styleTextAlign(value: TextStyle['textAlign'], rightToLeft: boolean): NitroInputTextAlign | undefined {
  switch (value) {
    case undefined:
      return undefined
    // `justify` has no meaning on one line: the start edge, as on a TextInput.
    case 'start':
    case 'justify':
      return 'auto'
    case 'end':
      return rightToLeft ? 'left' : 'right'
    default:
      return value
  }
}

function styleTextAlignVertical(value: TextStyle['textAlignVertical']): NitroInputTextAlignVertical | undefined {
  return value ?? undefined
}

// One per app, made on first use. `null` when the native side has none (an
// app built against an older version, or a test without native modules): the
// field then takes its size from the view's first report, as it used to.
let measurer: NitroInputMeasure | null | undefined
function measureSizing(sizing: NitroInputSizing): Size | null {
  if (measurer === undefined) {
    try {
      const made = NitroModules.createHybridObject<NitroInputMeasure>('NitroInputMeasure')
      measurer = typeof made?.measure === 'function' ? made : null
    } catch {
      measurer = null
    }
  }
  if (measurer === null) return null
  try {
    return measurer.measure(sizing)
  } catch {
    return null
  }
}

export const NitroInput = forwardRef<NitroInputHandle, NitroInputProps>(
  function NitroInput(
    {
      value,
      defaultValue,
      mode,
      fractionDigits,
      maxIntegerDigits,
      groupingSeparator,
      decimalSeparator,
      prefix,
      suffix,
      prefixFontSize,
      suffixFontSize,
      affixAlign,
      signPlacement,
      prefixAlign,
      suffixAlign,
      letterSpacing: letterSpacingProp,
      tabularNums,
      prefixSpacing,
      suffixSpacing,
      prefixOffset,
      suffixOffset,
      format,
      placeholder,
      placeholderTextColor,
      duration,
      easing,
      bounce,
      effect,
      fontSize: fontSizeProp,
      lineHeight: lineHeightProp,
      fontWeight: fontWeightProp,
      fontFamily: fontFamilyProp,
      color: colorProp,
      textAlign: textAlignProp,
      cursorColor,
      selectionColor,
      caretHidden,
      adjustsFontSizeToFit,
      minimumFontScale,
      allowFontScaling,
      maxFontSizeMultiplier,
      variant,
      label,
      labelBehavior,
      labelColor,
      labelFocusedColor,
      labelFontSize,
      strokeColor,
      focusedStrokeColor,
      strokeWidth,
      cornerRadius,
      fillColor,
      keyboardType,
      inputMode,
      enterKeyHint,
      mask,
      maskNotations,
      maskAutocomplete,
      maskAutoSkip,
      maskAffinityFormats,
      maskAffinityStrategy,
      maskTextCase,
      maskCharacterMap,
      maskSlotPlaceholder,
      keepPlaceholder,
      returnKeyType,
      autoCapitalize,
      autoCorrect,
      editable,
      multiline,
      numberOfLines,
      rows,
      textAlignVertical: textAlignVerticalProp,
      scrollEnabled,
      autoFocus,
      transition,
      autoWidth: autoWidthProp,
      submitBehavior,
      blurOnSubmit,
      secureTextEntry,
      keyboardAppearance,
      textContentType,
      autoComplete,
      enablesReturnKeyAutomatically,
      showSoftInputOnFocus,
      selectTextOnFocus,
      clearTextOnFocus,
      keyboardHandoffMs,
      returnKeyBar,
      contextMenuHidden,
      spellCheck,
      readOnly,
      selection,
      onEndEditing,
      onSelectionChange,
      onKeyPress,
      maxLength,
      transform,
      onChangeText,
      onChange,
      onChangeValue,
      onChangeMask,
      onFocus,
      onBlur,
      focusedValue,
      onSubmitEditing,
      onNativeRef,
      style,
      ...viewProps
    },
    ref
  ) {
    const nativeRef = useRef<NitroInputRef | null>(null)
    // `keyboardHandoffMs`: hand the keyboard off while this field still has it.
    // A layout-effect cleanup runs in React's commit, so the native call is
    // queued on the main thread before Fabric's removal of the view - by then
    // UIKit would already have taken first responder away.
    const handoffRef = useRef(keyboardHandoffMs ?? 0)
    handoffRef.current = keyboardHandoffMs ?? 0
    useLayoutEffect(
      () => () => {
        if (handoffRef.current > 0) {
          const native = nativeRef.current
          native?.prepareForUnmount()
          if (native) {
            const handoff = { blur: () => native.blur() }
            lastHandoff = handoff
            setTimeout(() => {
              if (lastHandoff === handoff) lastHandoff = null
            }, handoffRef.current + 100)
          }
        }
      },
      []
    )
    // What React Native's registry stores for this field. The React host
    // instance when there is one (iOS), otherwise a stable per-instance token:
    // on Android the Nitro host component hands out no instance, and the
    // registry only ever compares identity or passes the value back to us.
    const hostRef = useRef<unknown>(null)
    const registryKeyRef = useRef<object | null>(null)
    // The last text and edit counter the native side reported. `focus`, `blur`
    // and `keyPress` carry both but are not themselves edits, so they have
    // nothing of their own to read them from.
    const textRef = useRef(defaultValue ?? '')
    const eventCountRef = useRef(0)
    const latest = useRef({
      onNativeRef,
      onChangeText,
      onChange,
      onChangeValue,
      onChangeMask,
      onFocus,
      onBlur,
      onSubmitEditing,
      onEndEditing,
      onSelectionChange,
      onKeyPress,
    })
    latest.current = {
      onNativeRef,
      onChangeText,
      onChange,
      onChangeValue,
      onChangeMask,
      onFocus,
      onBlur,
      onSubmitEditing,
      onEndEditing,
      onSelectionChange,
      onKeyPress,
    }
    // A controlled field's text is the prop, not the last edit this saw.
    if (value != null) textRef.current = value

    const [size, setSize] = useState<Size | null>(null)
    // The size measured before the view existed (see `measureSizing`), and
    // whether the view has reported its own since.
    const seedRef = useRef<Size | null>(null)
    const seedKeyRef = useRef('')
    const reportedRef = useRef(false)
    // Worklets are registered on the UI runtime and referenced by id; a
    // handler marked 'worklet' runs there instead of on the JS thread.
    const transformId = useWorkletId(transform, registerTransform)
    const onChangeTextWorklet = isWorklet(onChangeText) ? onChangeText : undefined
    const onChangeValueWorklet = isWorklet(onChangeValue) ? onChangeValue : undefined
    const onChangeTextId = useWorkletId(onChangeTextWorklet, registerCallback)
    const onChangeValueId = useWorkletId(onChangeValueWorklet, registerCallback)
    // Marking any of these `'worklet'` moves it to the UI thread; the JS
    // handler is then skipped, exactly as `onChangeText` already worked.
    const onFocusId = useFocusWorkletId(
      isWorklet(onFocus) ? (onFocus as never) : undefined,
      isWorklet(onBlur) ? (onBlur as never) : undefined,
      focusedValue
    )
    const onSelectionChangeId = useWorkletId(
      isWorklet(onSelectionChange) ? (onSelectionChange as never) : undefined,
      registerSelectionChange as never
    )
    const onSubmitEditingId = useWorkletId(
      isWorklet(onSubmitEditing) ? (onSubmitEditing as never) : undefined,
      registerTextEvent as never
    )
    const onEndEditingId = useWorkletId(
      isWorklet(onEndEditing) ? (onEndEditing as never) : undefined,
      registerTextEvent as never
    )
    const onKeyPressId = useWorkletId(
      isWorklet(onKeyPress) ? (onKeyPress as never) : undefined,
      registerKeyPress as never
    )
    // The latest native event count JS has processed: sent back with `text` so
    // native can tell a stale controlled value (the user typed since) from a
    // deliberate change. It lives in `eventCountRef` and is read from there at
    // render; only a controlled field takes the state update that forces one,
    // because only a controlled field's `text` prop can ever change. So an
    // uncontrolled (or worklet-driven) field never re-renders on a keystroke,
    // and a field made controlled later reads the fresh count on that render.
    const [, setEventCountState] = useState(0)
    const controlledRef = useRef(value != null)
    controlledRef.current = value != null
    // An uncontrolled field's text for its native view: its initial text, and
    // what it held when <Activity> last hid it (see the layout effect below).
    const [uncontrolledText, setUncontrolledText] = useState(() => defaultValue ?? '')

    // Nitro callbacks must be wrapped with `callback()` and the wrapper object
    // has to be referentially stable, otherwise every render re-sets the prop.
    // Handlers are read through a ref so inline arrows don't re-set them either.
    // Commands sent before the native view attaches (from a ref callback, a
    // layout effect or an effect on mount) are kept and replayed the moment it
    // does, as React Native queues a `TextInput`'s view commands. Without this
    // the common `useEffect(() => ref.current?.focus(), [])` was a silent no-op.
    const pendingCommands = useRef<Array<(native: NitroInputRef) => void>>([])
    const [owner] = useState(() => ({}))
    const hybridRef = useMemo(
      () =>
        callback((instance: NitroInputRef) => {
          nativeRef.current = instance
          viewOwner.set(instance as object, owner)
          const queued = pendingCommands.current
          pendingCommands.current = []
          for (const command of queued) command(instance)
          latest.current.onNativeRef?.(instance)
        }),
      []
    )
    // React's <Activity> hides a subtree by deleting its native views (they go
    // back to the view pool, and another field may be given one) and creates
    // new ones when it is shown again, running layout-effect cleanups on hide
    // and the effects again on show. So on hide: keep the text for the view the
    // field gets back (an uncontrolled field's text lives only natively), and
    // let go of the old view, or a handle kept from before would read and
    // focus whichever field is given it next. While hidden, focus() and blur()
    // do nothing and text changes wait for the field to be shown.
    const hiddenRef = useRef(false)
    const hiddenViewRef = useRef<NitroInputRef | null>(null)
    useLayoutEffect(() => {
      hiddenRef.current = false
      // Shown again. Android keeps a hidden field's view, and calls no
      // `hybridRef` for it again: take it back, unless another field has been
      // given it (iOS), in which case this field's new view calls `hybridRef`.
      const previous = hiddenViewRef.current
      hiddenViewRef.current = null
      if (nativeRef.current == null && previous != null && viewOwner.get(previous as object) === owner) {
        nativeRef.current = previous
        const queued = pendingCommands.current
        pendingCommands.current = []
        for (const command of queued) command(previous)
      }
      return () => {
        const native = nativeRef.current
        if (native != null) textRef.current = native.currentText()
        hiddenViewRef.current = native
        nativeRef.current = null
        hiddenRef.current = true
        if (!controlledRef.current) setUncontrolledText(textRef.current)
      }
    }, [])
    useEffect(() => {
      if (textInputRegistry == null) return
      const key = (hostRef.current as object | null) ?? { nitroInput: true }
      registryKeyRef.current = key
      patchRegistryOnce()
      const field = {
        focus: () => nativeRef.current?.focus(),
        blur: () => nativeRef.current?.blur(),
      }
      mountedFields.set(key, field)
      liveFields.add(field)
      textInputRegistry.registerInput(key)
      return () => {
        if (textInputRegistry.currentlyFocusedInput() === key) textInputRegistry.blurInput(key)
        textInputRegistry.unregisterInput(key)
        mountedFields.delete(key)
        liveFields.delete(field)
        registryKeyRef.current = null
      }
    }, [])

    // A field with a width of its own (the usual case) never needs a React
    // commit per keystroke: only the height (font-dependent) is taken from native.
    const flat = useMemo(
      () =>
        StyleSheet.flatten(style) as
          | ({ width?: unknown; flex?: unknown; height?: unknown; direction?: unknown } & TextStyle)
          | undefined,
      [style]
    )
    // `TextInput` takes its typography from `style`; so does this, under the
    // props of the same name, which win. (Fabric hands a view its style's keys
    // as props too; the view's own are named so that none can be one of them -
    // see PropNameCollisions.test.)
    const fontSize = fontSizeProp ?? flat?.fontSize
    const lineHeight = lineHeightProp ?? flat?.lineHeight
    const fontWeight = fontWeightProp ?? flat?.fontWeight
    const fontFamily = fontFamilyProp ?? flat?.fontFamily
    const color = colorProp ?? flat?.color
    const letterSpacing = letterSpacingProp ?? flat?.letterSpacing
    const textAlignVertical = textAlignVerticalProp ?? styleTextAlignVertical(flat?.textAlignVertical)
    // The layout direction, resolved the way React Native resolves it for its
    // own views: the field's `style.direction` if it says, else the app's.
    // Fabric does not hand a Hybrid View its resolved direction, so native is
    // told outright.
    const rightToLeft =
      flat?.direction === 'rtl' || (flat?.direction !== 'ltr' && I18nManager.isRTL)
    const textAlign = textAlignProp ?? styleTextAlign(flat?.textAlign, rightToLeft)
    const insets = useMemo(() => styleInsets(flat as Record<string, unknown> | undefined, rightToLeft), [flat, rightToLeft])
    // `TextInput` stretches to its parent; sizing to content is this
    // component's own behaviour, and it is what stops it being a drop-in.
    // `NitroInput` turns it off so flexbox gives it the parent's width, the
    // way a `TextInput` gets one.
    const inferredAutoWidth = flat?.width == null && flat?.flex == null
    const autoWidthSetting =
      autoWidthProp ?? ((transition === 'reflow' || transition === 'numeric') && !multiline ? 'auto' : false)
    const autoWidth =
      autoWidthSetting === 'auto' ? inferredAutoWidth : autoWidthSetting
    const autoWidthRef = useRef(autoWidth)
    autoWidthRef.current = autoWidth
    // When the style pins both axes, the measured size is never used: `style`
    // is applied after `autoSize`, so it wins. Taking the state update anyway
    // costs a React commit per field on mount, which is pure waste for the
    // common "field in a styled box" case.
    const measured = autoWidth || flat?.height == null
    const measuredRef = useRef(measured)
    measuredRef.current = measured
    const onSizeChange = useMemo(
      () =>
        callback((width: number, height: number) => {
          reportedRef.current = true
          if (!measuredRef.current) return
          setSize((previous) => {
            // Until the first report the field shows the seed; a report that
            // matches it leaves `size` as it is, and costs no commit.
            const shown = previous ?? seedRef.current
            if (!autoWidthRef.current) {
              return shown !== null && shown.height === height ? previous : { width: shown?.width ?? width, height }
            }
            return shown !== null && shown.width === width && shown.height === height
              ? previous
              : { width, height }
          })
        }),
      []
    )
    const onChangeTextCallback = useMemo(
      () =>
        callback((text: string, count: number) => {
          textRef.current = text
          eventCountRef.current = count
          if (controlledRef.current) setEventCountState(count)
          const handler = latest.current.onChangeText
          // A worklet handler already ran on the UI thread.
          if (handler && !isWorklet(handler)) handler(text)
          // `onChange` fires alongside it with the same text, as in RN. The
          // target is the host tag when there is one (iOS); Android's Nitro
          // view hands out no instance, so it is 0 there.
          latest.current.onChange?.({
            nativeEvent: { text, eventCount: count, target: reactTagOf(hostRef.current) },
          })
        }),
      []
    )
    const onChangeValueCallback = useMemo(
      () =>
        callback((next: number) => {
          const handler = latest.current.onChangeValue
          if (handler && !isWorklet(handler)) handler(next)
        }),
      []
    )
    const onChangeMaskCallback = useMemo(
      () =>
        callback(
          (formatted: string, extracted: string, tailPlaceholder: string, complete: boolean) => {
            latest.current.onChangeMask?.(formatted, extracted, tailPlaceholder, complete)
          }
        ),
      []
    )
    // Every event below carries `nativeEvent` for a handler written against a
    // `TextInput`, and the same fields at the top level for one written against
    // this. Built here rather than natively: the native side sends the values,
    // and the shape is a JavaScript convention React Native owns.
    const textEvent = (text: string): NitroInputTextEvent => {
      const target = reactTagOf(hostRef.current)
      return { text, target, nativeEvent: { text, target } }
    }
    const onFocusChangeCallback = useMemo(
      () =>
        callback((focused: boolean) => {
          const key = registryKeyRef.current
          if (key != null) {
            if (focused) textInputRegistry?.focusInput(key)
            else textInputRegistry?.blurInput(key)
          }
          const text = textRef.current
          const target = reactTagOf(hostRef.current)
          const count = eventCountRef.current
          const event: NitroInputFocusEvent = {
            text,
            target,
            eventCount: count,
            nativeEvent: { text, target, eventCount: count },
          }
          const handler = focused ? latest.current.onFocus : latest.current.onBlur
          if (handler && !isWorklet(handler)) handler(event)
        }),
      []
    )
    const onSubmitEditingCallback = useMemo(
      () =>
        callback((text: string) => {
          const handler = latest.current.onSubmitEditing
          if (handler && !isWorklet(handler)) handler(textEvent(text))
        }),
      // eslint-disable-next-line react-hooks/exhaustive-deps
      []
    )
    const onEndEditingCallback = useMemo(
      () =>
        callback((text: string) => {
          const handler = latest.current.onEndEditing
          if (handler && !isWorklet(handler)) handler(textEvent(text))
        }),
      // eslint-disable-next-line react-hooks/exhaustive-deps
      []
    )
    const onSelectionChangeCallback = useMemo(
      () =>
        callback((start: number, end: number) => {
          const handler = latest.current.onSelectionChange
          if (!handler || isWorklet(handler)) return
          const selection = { start, end }
          const target = reactTagOf(hostRef.current)
          handler({ selection, start, end, target, nativeEvent: { selection, target } })
        }),
      []
    )
    const onKeyPressCallback = useMemo(
      () =>
        callback((key: string) => {
          const handler = latest.current.onKeyPress
          if (!handler || isWorklet(handler)) return
          const target = reactTagOf(hostRef.current)
          const count = eventCountRef.current
          handler({ key, eventCount: count, target, nativeEvent: { key, eventCount: count, target } })
        }),
      []
    )

    // One handle for the component's lifetime: everything it reads goes
    // through a ref, so a value change never hands the parent a new object.
    useImperativeHandle(
      ref,
      () => {
        const send = (command: (native: NitroInputRef) => void) => {
          const native = nativeRef.current
          if (native != null) command(native)
          else pendingCommands.current.push(command)
        }
        const unlessHidden = (command: (native: NitroInputRef) => void) => {
          if (!hiddenRef.current) send(command)
        }
        return {
          focus: () => unlessHidden((native) => native.focus()),
          blur: () => unlessHidden((native) => native.blur()),
          clear: () => send((native) => native.clear()),
          setText: (text) => send((native) => native.replaceText(text)),
          setValue: (next) => send((native) => native.setValue(next)),
          // Before the native view attaches, `textRef` is a controlled field's
          // `value` and an uncontrolled one's initial text.
          getText: () => nativeRef.current?.currentText() ?? textRef.current,
          getValue: () => nativeRef.current?.getValue() ?? NaN,
          // The native view is the truth once there is one - it knows whether it
          // actually holds first responder. Before it attaches, fall back to the
          // registry this field already keeps up to date, which is the same place
          // `TextInput.isFocused()` reads from.
          isFocused: () =>
            hiddenRef.current ? false :
            nativeRef.current?.isFocused() ??
            (registryKeyRef.current != null &&
              textInputRegistry?.currentlyFocusedInput() === registryKeyRef.current),
          setSelection: (start: number, end?: number) =>
            unlessHidden((native) => native.setSelection(start, end ?? start)),
          get native() {
            return nativeRef.current
          },
        }
      },
      []
    )

    // Every native prop is sent with an explicit value: an optional prop that
    // is *removed* reaches native as `null`, which Nitro's parser rejects and
    // React Native turns into a fatal error. `Infinity` stands for "platform default"
    // where there is no value to express it (colors), `''` for fonts.
    // Not `NaN`: Nitro only calls a native setter when a prop's value changed,
    // and NaN never equals itself, so a NaN sentinel re-applied the whole
    // configuration on every render (every keystroke of a controlled field).
    const processedColor = useMemo(() => toProcessedColor(color) ?? Infinity, [color])
    const processedPlaceholderColor = useMemo(
      () => toProcessedColor(placeholderTextColor) ?? Infinity,
      [placeholderTextColor]
    )
    const processedCursorColor = useMemo(
      () => toProcessedColor(cursorColor) ?? Infinity,
      [cursorColor]
    )
    const processedSelectionColor = useMemo(
      () => toProcessedColor(selectionColor) ?? Infinity,
      [selectionColor]
    )
    const processedLabelColor = useMemo(() => toProcessedColor(labelColor) ?? Infinity, [labelColor])
    const processedLabelFocusedColor = useMemo(
      () => toProcessedColor(labelFocusedColor) ?? Infinity,
      [labelFocusedColor]
    )
    const processedStrokeColor = useMemo(() => toProcessedColor(strokeColor) ?? Infinity, [strokeColor])
    const processedFocusedStrokeColor = useMemo(
      () => toProcessedColor(focusedStrokeColor) ?? Infinity,
      [focusedStrokeColor]
    )
    const processedFillColor = useMemo(() => toProcessedColor(fillColor) ?? Infinity, [fillColor])
    const numericWeight = toNumericWeight(fontWeight) ?? 400
    const resolvedFontSize = fontSize ?? 32
    const resolvedAffixAlign = affixAlign ?? 'baseline'
    // Multiline is drawn by the system view and is always text: the glyph
    // engine lays one run out on one baseline, and an amount or a mask is a
    // single-line idea. Rather than half-honour the combination, drop the part
    // that cannot work and say so.
    const isMultiline = multiline ?? false
    if (__DEV__ && isMultiline) {
      if (mode != null && mode !== 'text') {
        warnIncompatible(`mode="${mode}"`)
      }
      if (transition === 'reflow' || transition === 'numeric') warnIncompatible(`transition="${transition}"`)
      if (prefix) warnIncompatible('prefix')
      if (suffix) warnIncompatible('suffix')
    }
    const derived = format ? formatProps(format) : undefined
    const resolvedMode = isMultiline ? 'text' : (mode ?? (derived ? 'number' : 'text'))
    // Both run the glyph engine; `'numeric'` with its own effect.
    const reflows = !isMultiline && (transition === 'reflow' || transition === 'numeric')
    const numericText = reflows && transition === 'numeric'
    // The affixes are accessory views beside one line of text; a wrapping text
    // view has no slot for them, so they go with the mode rather than being
    // half-drawn on one platform and not the other.
    const resolvedPrefix = isMultiline ? '' : (prefix ?? derived?.prefix ?? '')
    const resolvedSuffix = isMultiline ? '' : (suffix ?? derived?.suffix ?? '')
    // A new `maskNotations` literal each render must not re-set the native
    // prop, so it is keyed on its contents. Always an array (empty = none):
    // removing the prop would reach native as `null`, which Nitro's array
    // parser rejects.
    const notationsKey =
      maskNotations != null && maskNotations.length > 0 ? JSON.stringify(maskNotations) : ''
    const stableNotations = useMemo(
      () => (notationsKey !== '' && maskNotations ? [...maskNotations] : EMPTY_NOTATIONS),
      // eslint-disable-next-line react-hooks/exhaustive-deps
      [notationsKey]
    )
    // The same for the affinity formats and the character map.
    const affinityKey =
      maskAffinityFormats != null && maskAffinityFormats.length > 0 ? JSON.stringify(maskAffinityFormats) : ''
    const stableAffinityFormats = useMemo(
      () => (affinityKey !== '' && maskAffinityFormats ? [...maskAffinityFormats] : EMPTY_STRINGS),
      // eslint-disable-next-line react-hooks/exhaustive-deps
      [affinityKey]
    )
    const characterMapKey =
      maskCharacterMap != null && Object.keys(maskCharacterMap).length > 0 ? JSON.stringify(maskCharacterMap) : ''
    const stableCharacterMap = useMemo<NitroInputCharacterMapping[]>(
      () =>
        characterMapKey !== '' && maskCharacterMap
          ? Object.entries(maskCharacterMap).map(([from, to]) => ({ from, to }))
          : EMPTY_MAPPINGS,
      // eslint-disable-next-line react-hooks/exhaustive-deps
      [characterMapKey]
    )
    const resolvedFractionDigits = fractionDigits ?? derived?.fractionDigits ?? 2
    const resolvedKeyboardType =
      keyboardType ??
      (inputMode != null
        ? INPUT_MODE_TO_KEYBOARD[inputMode]
        : resolvedMode === 'number'
          ? resolvedFractionDigits > 0
            ? 'decimal-pad'
            : 'number-pad'
          : 'default')
    const resolvedReturnKeyType =
      returnKeyType ?? (enterKeyHint != null ? ENTER_KEY_HINT_TO_RETURN_KEY[enterKeyHint] : 'default')
    // `inputMode="none"` means "focus it but show no keyboard", as in RN.
    const resolvedShowSoftInput =
      showSoftInputOnFocus ?? (inputMode != null ? inputMode !== 'none' : true)

    // React Native resolves its HTML-flavoured aliases inside its own
    // components; a Nitro view is handed the raw props, so `aria-label` and
    // `id` would arrive unresolved and be dropped by the C++ parser. Both take
    // precedence over the older spelling, as they do on a `TextInput`.
    //
    // The label goes on the hidden field (below), so leaving it on the host as
    // well would put the same label on two accessibility elements. `testID`
    // stays on the host too: it makes no accessibility element of its own, and
    // a test that already queries the host must keep working.
    const {
      accessibilityLabel,
      'aria-label': ariaLabel,
      'aria-busy': ariaBusy,
      'aria-checked': ariaChecked,
      'aria-disabled': ariaDisabled,
      'aria-expanded': ariaExpanded,
      'aria-selected': ariaSelected,
      'aria-hidden': ariaHidden,
      'aria-labelledby': ariaLabelledBy,
      accessibilityState,
      accessibilityElementsHidden,
      accessibilityLabelledBy,
      importantForAccessibility,
      id,
      nativeID,
      ...restViewProps
    } = viewProps as typeof viewProps & { 'aria-label'?: string }
    const resolvedAccessibilityLabel = ariaLabel ?? accessibilityLabel
    const resolvedNativeID = id ?? nativeID
    // The `aria-*` state, hidden and labelled-by props, folded the way
    // `TextInput` folds them: the aria spelling wins over the older one, and
    // `aria-hidden` becomes the platform's own notion of hidden.
    const hasState =
      accessibilityState != null ||
      ariaBusy != null ||
      ariaChecked != null ||
      ariaDisabled != null ||
      ariaExpanded != null ||
      ariaSelected != null
    const resolvedAccessibilityState = hasState
      ? {
          busy: ariaBusy ?? accessibilityState?.busy,
          checked: ariaChecked ?? accessibilityState?.checked,
          disabled: ariaDisabled ?? accessibilityState?.disabled,
          expanded: ariaExpanded ?? accessibilityState?.expanded,
          selected: ariaSelected ?? accessibilityState?.selected,
        }
      : undefined
    const resolvedElementsHidden = ariaHidden ?? accessibilityElementsHidden
    const resolvedImportance =
      ariaHidden === true ? ('no-hide-descendants' as const) : importantForAccessibility
    const resolvedLabelledBy = ariaLabelledBy ?? accessibilityLabelledBy
    // Added only when there is one: a native prop is never sent `undefined`.
    const hostViewProps: typeof restViewProps & {
      nativeID?: string
      accessibilityState?: typeof resolvedAccessibilityState
      accessibilityElementsHidden?: boolean
      importantForAccessibility?: typeof resolvedImportance
      accessibilityLabelledBy?: typeof resolvedLabelledBy
    } = { ...restViewProps }
    if (resolvedNativeID != null) hostViewProps.nativeID = resolvedNativeID
    if (resolvedAccessibilityState != null) hostViewProps.accessibilityState = resolvedAccessibilityState
    if (resolvedElementsHidden != null) hostViewProps.accessibilityElementsHidden = resolvedElementsHidden
    if (resolvedImportance != null) hostViewProps.importantForAccessibility = resolvedImportance
    if (resolvedLabelledBy != null) hostViewProps.accessibilityLabelledBy = resolvedLabelledBy

    // What the field's size follows. Sent to the view as props and, before
    // the view exists, to `measureSizing`, so the two see the same values.
    const sizing: NitroInputSizing = {
      text: value ?? uncontrolledText,
      mode: resolvedMode,
      plain: !reflows,
      multiline: isMultiline,
      secureTextEntry: secureTextEntry ?? false,
      maxLength: maxLength ?? 0,
      fractionDigits: resolvedFractionDigits,
      maxIntegerDigits: maxIntegerDigits ?? 15,
      groupingSeparator: groupingSeparator ?? derived?.groupingSeparator ?? ',',
      decimalSeparator: decimalSeparator ?? derived?.decimalSeparator ?? '.',
      prefix: resolvedPrefix,
      suffix: resolvedSuffix,
      signPlacement: signPlacement ?? derived?.signPlacement ?? 'beforeAffix',
      placeholder: placeholder ?? '',
      mask: resolvedMode === 'mask' ? (mask ?? '') : '',
      maskNotations: stableNotations,
      maskAutocomplete: maskAutocomplete ?? true,
      maskAutoSkip: maskAutoSkip ?? false,
      maskAffinityFormats: stableAffinityFormats,
      maskAffinityStrategy: maskAffinityStrategy ?? 'wholeString',
      maskTextCase: maskTextCase ?? 'none',
      maskCharacterMap: stableCharacterMap,
      maskSlotPlaceholder: maskSlotPlaceholder ?? (keepPlaceholder ? '_' : ''),
      keepPlaceholder: keepPlaceholder ?? false,
      textSize: resolvedFontSize,
      textLineHeight: Math.max(0, lineHeight ?? 0),
      prefixFontSize: prefixFontSize ?? resolvedFontSize,
      suffixFontSize: suffixFontSize ?? resolvedFontSize,
      textWeight: numericWeight,
      textFamily: fontFamily ?? '',
      textLetterSpacing: letterSpacing ?? 0,
      tabularNums: tabularNums ?? !flat?.fontVariant?.includes('proportional-nums'),
      slotDigits: tabularNums === true,
      prefixSpacing: prefixSpacing ?? Infinity,
      suffixSpacing: suffixSpacing ?? Infinity,
      allowFontScaling: allowFontScaling ?? false,
      maxFontSizeMultiplier: maxFontSizeMultiplier ?? 0,
      variant: variant ?? 'none',
      label: label ?? '',
      labelBehavior: labelBehavior ?? 'float',
      labelFontSize: labelFontSize ?? 0,
      cornerRadius: cornerRadius ?? 8,
    }
    // Until the view reports its size, the field lays out at the size it will
    // report, measured now with the view's own code - as `TextInput` measures
    // in its shadow node - rather than at its parent's width for the commit
    // the report takes. Not for a wrapping field (its height needs the width
    // it will get), a `transform` (a worklet, run on the UI thread) or a
    // style that sets both dimensions. Measured again only when what it
    // follows changes.
    if (!reportedRef.current) {
      const seedKey = measured && !isMultiline && transformId === 0 ? JSON.stringify(sizing) : ''
      if (seedKey !== seedKeyRef.current) {
        seedKeyRef.current = seedKey
        seedRef.current = seedKey === '' ? null : measureSizing(sizing)
      }
    }
    const shownSize = size ?? seedRef.current
    // The size measured for the text, plus the style's padding and border
    // (Yoga's box includes them; `TextInput`'s measured size gets them too).
    const autoSize = useMemo(() => {
      const extraWidth = insets.left + insets.right
      const extraHeight = insets.top + insets.bottom
      return shownSize !== null
        ? autoWidth
          ? { width: shownSize.width + extraWidth, height: shownSize.height + extraHeight }
          : { height: shownSize.height + extraHeight }
        : { height: resolvedFontSize * 1.25 + extraHeight }
    }, [shownSize, resolvedFontSize, autoWidth, insets])

    return (
      <NativeNitroInputView
        {...hostViewProps}
        {...sizing}
        ref={hostRef as React.Ref<never>}
        style={[autoSize, style]}
        hybridRef={hybridRef}
        // An uncontrolled field's `text` is its initial text: a count of 0 is
        // never caught up after the first edit, so native never puts it back.
        mostRecentEventCount={value != null ? eventCountRef.current : 0}
        prefixAlign={prefixAlign ?? resolvedAffixAlign}
        suffixAlign={suffixAlign ?? resolvedAffixAlign}
        prefixOffset={prefixOffset ?? 0}
        suffixOffset={suffixOffset ?? 0}
        placeholderColor={processedPlaceholderColor}
        duration={duration ?? (numericText ? 480 : 400)}
        easing={easing ?? 'expo'}
        bounce={bounce ?? 0.15}
        effect={numericText ? 'numericText' : (effect ?? 'auto')}
        textColor={processedColor}
        textAlignment={textAlign ?? 'auto'}
        rightToLeft={rightToLeft}
        caretColor={processedCursorColor}
        selectionColor={processedSelectionColor}
        caretHidden={caretHidden ?? false}
        adjustsFontSizeToFit={adjustsFontSizeToFit ?? false}
        minimumFontScale={minimumFontScale ?? 0.5}
        labelColor={processedLabelColor}
        labelFocusedColor={processedLabelFocusedColor}
        strokeColor={processedStrokeColor}
        focusedStrokeColor={processedFocusedStrokeColor}
        strokeWidth={strokeWidth ?? 1}
        fillColor={processedFillColor}
        onChangeMask={onChangeMaskCallback}
        keyboardType={resolvedKeyboardType}
        returnKeyType={resolvedReturnKeyType}
        autoCapitalize={autoCapitalize ?? 'sentences'}
        autoCorrect={autoCorrect ?? true}
        editable={(editable ?? true) && !(readOnly ?? false)}
        numberOfLines={Math.max(0, Math.trunc(numberOfLines ?? rows ?? 0))}
        textVerticalAlignment={textAlignVertical ?? 'auto'}
        textInsetLeft={insets.left}
        textInsetTop={insets.top}
        textInsetRight={insets.right}
        textInsetBottom={insets.bottom}
        scrollEnabled={scrollEnabled ?? true}
        autoFocus={autoFocus ?? false}
        fieldTestID={viewProps.testID ?? ''}
        fieldAccessibilityLabel={resolvedAccessibilityLabel ?? ''}
        submitBehavior={
          submitBehavior ??
          // As `TextInput` resolves the legacy `blurOnSubmit`: a multiline
          // field's return key inserts a line break unless told to blur.
          (multiline
            ? blurOnSubmit === true
              ? 'blurAndSubmit'
              : 'newline'
            : blurOnSubmit === false
              ? 'submit'
              : 'blurAndSubmit')
        }
        keyboardAppearance={keyboardAppearance ?? 'default'}
        textContentType={textContentType ?? autoComplete ?? ''}
        enablesReturnKeyAutomatically={enablesReturnKeyAutomatically ?? false}
        showSoftInputOnFocus={resolvedShowSoftInput}
        selectTextOnFocus={selectTextOnFocus ?? false}
        clearTextOnFocus={clearTextOnFocus ?? false}
        keyboardHandoffMs={keyboardHandoffMs ?? 0}
        returnKeyBar={returnKeyBar ?? true}
        contextMenuHidden={contextMenuHidden ?? false}
        spellCheck={spellCheck ?? autoCorrect ?? true}
        selectionStart={selection?.start ?? -1}
        selectionEnd={selection?.end ?? selection?.start ?? -1}
        transformWorklet={transformId}
        onChangeTextWorklet={onChangeTextId}
        onChangeValueWorklet={onChangeValueId}
        onFocusChangeWorklet={onFocusId}
        onSelectionChangeWorklet={onSelectionChangeId}
        onSubmitEditingWorklet={onSubmitEditingId}
        onEndEditingWorklet={onEndEditingId}
        onKeyPressWorklet={onKeyPressId}
        onChangeText={onChangeTextCallback}
        onChangeValue={onChangeValueCallback}
        onFocusChange={onFocusChangeCallback}
        onSubmitEditing={onSubmitEditingCallback}
        onEndEditing={onEndEditingCallback}
        onSelectionChange={onSelectionChangeCallback}
        onKeyPress={onKeyPressCallback}
        onSizeChange={onSizeChange}
      />
    )
  }
)
// The name DevTools and error stacks show, as `TextInput` names itself.
NitroInput.displayName = 'NitroInput'

/**
 * Registers `fn` on the UI runtime for as long as it stays the same function
 * and returns its id (`0` while there is none or worklets are unavailable).
 *
 * The id is reserved during render so the first commit already carries it, but
 * the registration itself happens in the effect: a render React discards (under
 * StrictMode, or a concurrent render that loses) would otherwise leave an entry
 * on the UI runtime that no cleanup ever removes.
 */
function useWorkletId<T extends (...args: never[]) => unknown>(
  fn: T | undefined,
  register: (fn: T, id: number) => void
): number {
  const id = useMemo(() => (fn ? allocateWorkletId() : 0), [fn])
  useEffect(() => {
    if (id === 0 || !fn) return
    register(fn, id)
    return () => unregisterWorklet(id)
  }, [id, fn, register])
  return id
}

/**
 * The same, for focus: native reports one focus change, so the two handlers
 * and `focusedValue` share an id and the wrapper picks between them.
 *
 * Registered while rendering, not in an effect: an `autoFocus` field takes
 * focus as its view attaches, which can come before this component's effects
 * run, and a focus change for an id that is not registered yet is dropped -
 * `focusedValue` would miss the field's first focus. The registration is
 * synchronous on the UI runtime, so it is there before the view is.
 */
function useFocusWorkletId(
  onFocus: ((event: WorkletFocusEvent) => void) | undefined,
  onBlur: ((event: WorkletFocusEvent) => void) | undefined,
  focusedValue: SharedValueLike<boolean> | undefined
): number {
  const id = useMemo(() => {
    if (!onFocus && !onBlur && !focusedValue) return 0
    const allocated = allocateWorkletId()
    registerFocusChange(onFocus, onBlur, allocated, focusedValue)
    return allocated
  }, [onFocus, onBlur, focusedValue])
  useEffect(() => {
    if (id === 0) return
    return () => unregisterWorklet(id)
  }, [id])
  return id
}
