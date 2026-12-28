import React, { useCallback, useEffect, useRef, useState } from 'react'
import { Pressable, ScrollView, StyleSheet, Text, View } from 'react-native'
import Animated, { Easing, LinearTransition } from 'react-native-reanimated'
import { NitroNumber, NumberFormat, type NitroNumberProps, type NitroNumberTransition } from 'react-native-nitro-input'
import type { NativeStackScreenProps } from '@react-navigation/native-stack'
import type { RootStackParamList } from '../navigation'

/**
 * A wallet's home screen, every figure on it a NitroNumber in a box that hugs
 * it: a centred balance with a button right after it, two figures sharing a
 * centred line, and rows whose amounts keep their right edge. The controls
 * hide the figures, switch the currency (symbol, its side, separators,
 * decimals) and change the values, alone or on top of each other, which is
 * where a figure that opens or closes from the wrong edge shows as a jump.
 * One too long for the screen shrinks to fit it. Hidden, the balance loses its
 * currency too (`hidden="all"`); the others keep theirs.
 *
 * "RN Text" draws the same figures with React Native's `Text`, the reference
 * for where a box should be and when: its new width comes with its new text.
 * "Boxes" tints each figure's layout box, "Slow" stretches every change, and
 * "Run all" plays the whole script so it can be recorded without a finger.
 */

const FONT = { semibold: 'OpenRunde-Semibold', medium: 'OpenRunde-Medium', bold: 'OpenRunde-Bold' }

/** What a dollar buys, made up, so a switch changes the digit count too. */
const CURRENCIES = [
  { code: 'USD', locale: 'en-US', rate: 1, digits: 2 },
  { code: 'BRL', locale: 'pt-BR', rate: 5.4, digits: 2 },
  { code: 'EUR', locale: 'de-DE', rate: 0.9, digits: 2 },
  { code: 'JPY', locale: 'ja-JP', rate: 150, digits: 0 },
  { code: 'COP', locale: 'es-CO', rate: 4000, digits: 0 },
  { code: 'INR', locale: 'en-IN', rate: 85, digits: 2 },
].map(c => ({
  ...c,
  exact: new NumberFormat(c.locale, { style: 'currency', currency: c.code, minimumFractionDigits: c.digits, maximumFractionDigits: c.digits }),
  whole: new NumberFormat(c.locale, { style: 'currency', currency: c.code, minimumFractionDigits: 0, maximumFractionDigits: 0 }),
}))

const START = { cash: 1204, credit: 3580 }
const ROWS = [
  { title: 'Corner bakery', when: 'Today', usd: -6.4 },
  { title: 'Paid by Sam', when: 'Yesterday', usd: 120 },
  { title: 'Train tickets', when: 'Yesterday', usd: -1048.75 },
]

type Settings = { hidden: boolean; currency: number; cash: number; loading: boolean }
type Step = { at: number; label: string; set: Partial<Settings> }

/** Every change alone, then the pairs that overlap: `at` is in ms at normal speed. */
const SCRIPT: Step[] = [
  { at: 0, label: 'start', set: { hidden: false, currency: 0, cash: START.cash, loading: false } },
  { at: 1500, label: 'hide', set: { hidden: true } },
  { at: 3000, label: 'show', set: { hidden: false } },
  { at: 4500, label: 'fewer digits', set: { cash: 12 } },
  { at: 6000, label: 'more digits', set: { cash: 98450 } },
  ...CURRENCIES.slice(1).map((c, i) => ({ at: 7500 + i * 1500, label: `to ${c.code}`, set: { currency: i + 1 } })),
  { at: 15000, label: 'back to USD', set: { currency: 0 } },
  { at: 16500, label: 'hide', set: { hidden: true } },
  { at: 18000, label: 'hidden: to EUR', set: { currency: 2 } },
  { at: 19500, label: 'hidden: new value', set: { cash: 7 } },
  { at: 21000, label: 'show', set: { hidden: false } },
  { at: 22500, label: 'new value…', set: { cash: 54321 } },
  { at: 22650, label: '…hide mid-roll', set: { hidden: true } },
  { at: 24000, label: 'show…', set: { hidden: false } },
  { at: 24150, label: '…hide mid-show', set: { hidden: true } },
  { at: 25500, label: 'show and to BRL at once', set: { hidden: false, currency: 1 } },
  { at: 27000, label: 'hide and to USD at once', set: { hidden: true, currency: 0 } },
  { at: 28500, label: 'show', set: { hidden: false } },
]

const SLOW = 6

/** The width of a `numeric` figure: a critically damped spring, settled in 65 % of `duration`. */
const numericEasing = (t: number) => {
  'worklet'
  const k = 5.83 / 0.65
  return 1 - (1 + k * t) * Math.exp(-k * t)
}

const AnimatedPressable = Animated.createAnimatedComponent(Pressable)

export function HomeBalanceScreen({ route }: NativeStackScreenProps<RootStackParamList, 'HomeBalance'>) {
  const [state, setState] = useState<Settings>({ hidden: route.params?.hidden ?? false, currency: 0, cash: START.cash, loading: false })
  const [transition, setTransition] = useState<NitroNumberTransition>(route.params?.transition ?? 'roll')
  const [slow, setSlow] = useState(false)
  const [boxes, setBoxes] = useState(false)
  const [plain, setPlain] = useState(false)
  const [step, setStep] = useState('')
  const timers = useRef<ReturnType<typeof setTimeout>[]>([])

  const change = useCallback((next: Partial<Settings>) => setState(prev => ({ ...prev, ...next })), [])
  const stop = useCallback(() => {
    timers.current.forEach(clearTimeout)
    timers.current = []
    setStep('')
  }, [])
  const run = useCallback(() => {
    stop()
    const pace = slow ? SLOW : 1
    timers.current = SCRIPT.map(s =>
      setTimeout(() => {
        setStep(s.label)
        change(s.set)
      }, s.at * pace)
    )
    timers.current.push(setTimeout(() => setStep(''), (SCRIPT[SCRIPT.length - 1]!.at + 1500) * pace))
  }, [change, slow, stop])

  const autorun = route.params?.autorun ?? false
  const started = useRef(false)
  useEffect(() => {
    if (!autorun || started.current) return
    started.current = true
    run()
  }, [autorun, run])
  useEffect(() => stop, [stop])

  const { hidden, loading, cash } = state
  const currency = CURRENCIES[state.currency]!
  const duration = slow ? 450 * SLOW : 450
  const figure = {
    plain,
    hidden,
    loading,
    transition,
    respectReduceMotion: false,
    duration,
    adjustsFontSizeToFit: true,
    minimumFontScale: 0.3,
    style: [s.figure, boxes && s.box],
  } satisfies Partial<FigureProps>
  // A figure's box takes its new width in one go, as its digits set off. What
  // stands beside it goes there on the digits' own curve, and stays by them.
  const ease = LinearTransition.duration(duration).easing(transition === 'numeric' ? numericEasing : Easing.inOut(Easing.cubic))
  const money = (usd: number) => usd * currency.rate

  return (
    <View style={s.screen}>
      <ScrollView contentContainerStyle={s.content}>
        <View style={s.hero}>
          <View style={s.split}>
            <Animated.Text layout={ease} style={s.splitLabel}>Cash</Animated.Text>
            <Animated.View layout={ease} style={s.shared}>
              <Figure {...figure} testID="hb-cash" value={money(cash)} format={currency.whole} fontSize={15} fontFamily={FONT.semibold} color="#FFFFFF" />
            </Animated.View>
            <Animated.View layout={ease} style={s.divider} />
            <Animated.Text layout={ease} style={s.splitLabel}>Credit</Animated.Text>
            <Animated.View layout={ease} style={s.shared}>
              <Figure {...figure} testID="hb-credit" value={money(START.credit)} format={currency.whole} fontSize={15} fontFamily={FONT.semibold} color="#FFFFFF" />
            </Animated.View>
          </View>
          <View style={s.balance}>
            <Figure
              {...figure}
              testID="hb-balance"
              hidden={hidden && 'all'}
              value={money(cash + START.credit)}
              format={currency.whole}
              fontSize={52}
              prefixFontSize={32}
              suffixFontSize={32}
              fontFamily={FONT.bold}
              color="#FFFFFF"
            />
            <AnimatedPressable
              testID="hb-eye"
              accessibilityRole="button"
              accessibilityLabel={hidden ? 'Show amounts' : 'Hide amounts'}
              layout={ease}
              style={s.round}
              onPress={() => change({ hidden: !hidden })}
            >
              <Text style={s.roundText}>{hidden ? '○' : '●'}</Text>
            </AnimatedPressable>
          </View>
        </View>

        <View style={s.card}>
          {ROWS.map(row => (
            <View key={row.title} style={s.row}>
              <View style={s.avatar}>
                <Text style={s.avatarText}>{row.title[0]}</Text>
              </View>
              <View style={s.rowText}>
                <Text style={s.title}>{row.title}</Text>
                <Text style={s.when}>{row.when}</Text>
              </View>
              <Figure
                {...figure}
                value={money(row.usd)}
                format={currency.exact}
                signDisplay="exceptZero"
                fontSize={17}
                fontFamily={FONT.semibold}
                color={row.usd > 0 ? '#178128' : '#081033'}
              />
            </View>
          ))}
        </View>
      </ScrollView>

      <View style={s.panel}>
        <Text style={s.step} testID="hb-step">{step || `${currency.code}, ${hidden ? 'hidden' : 'shown'}, ${transition}`}</Text>
        <View style={s.controls}>
          <Chip testID="hb-hide" title={hidden ? 'Show' : 'Hide'} on={hidden} onPress={() => change({ hidden: !hidden })} />
          <Chip testID="hb-less" title="Fewer digits" onPress={() => change({ cash: 12 })} />
          <Chip testID="hb-more" title="More digits" onPress={() => change({ cash: 98450 })} />
          <Chip testID="hb-random" title="Any value" onPress={() => change({ cash: Math.round(10 ** (1 + Math.random() * 5)) })} />
          <Chip testID="hb-loading" title="Loading" on={loading} onPress={() => change({ loading: !loading })} />
          <Chip testID="hb-transition" title={transition === 'roll' ? 'Roll' : 'Numeric'} onPress={() => setTransition(t => (t === 'roll' ? 'numeric' : 'roll'))} />
          <Chip testID="hb-plain" title="RN Text" on={plain} onPress={() => setPlain(v => !v)} />
          <Chip testID="hb-slow" title="Slow" on={slow} onPress={() => setSlow(v => !v)} />
          <Chip testID="hb-boxes" title="Boxes" on={boxes} onPress={() => setBoxes(v => !v)} />
          <Chip testID="hb-run" title={step ? 'Stop' : 'Run all'} on={!!step} onPress={step ? stop : run} />
        </View>
        <View style={s.controls}>
          {CURRENCIES.map((c, i) => (
            <Chip key={c.code} testID={`hb-${c.code}`} title={c.code} on={i === state.currency} onPress={() => change({ currency: i })} />
          ))}
        </View>
      </View>
    </View>
  )
}

type FigureProps = NitroNumberProps & { plain: boolean; format: NumberFormat; fontSize: number }

/** The number, or the same figure as a plain `Text`. */
function Figure({ plain, ...props }: FigureProps) {
  if (!plain) return <NitroNumber {...props} />
  const { value, format, hidden, signDisplay, fontSize, prefixFontSize, fontFamily, color, style, testID } = props
  const parts = format.formatToParts(value)
  const symbol = parts.findIndex(part => part.type === 'currency')
  const digits = parts.findIndex(part => part.type === 'integer')
  const lead = symbol < digits
  const ink = parts.map(part => part.value)
  const mark = hidden === 'all' ? '' : hidden ? ink[symbol] : ink.slice(0, digits).join('')
  const rest = hidden ? '••••' : ink.slice(lead ? digits : 0, lead ? undefined : symbol).join('')
  const plus = signDisplay === 'exceptZero' && Number(value) > 0 && !hidden ? '+' : ''
  const affix = <Text style={{ fontSize: prefixFontSize ?? fontSize }}>{lead || hidden ? mark : ink[symbol]}</Text>
  return (
    <Text
      testID={testID}
      numberOfLines={1}
      adjustsFontSizeToFit={props.adjustsFontSizeToFit}
      minimumFontScale={props.minimumFontScale}
      style={[{ fontSize, fontFamily, color, fontVariant: ['tabular-nums'] }, style]}
    >
      {plus}
      {lead ? affix : null}
      {rest}
      {lead ? null : affix}
    </Text>
  )
}

function Chip({ title, on, onPress, testID }: { title: string; on?: boolean; onPress: () => void; testID: string }) {
  return (
    <Pressable testID={testID} onPress={onPress} style={({ pressed }) => [s.chip, on && s.chipOn, pressed && s.pressed]}>
      <Text style={[s.chipText, on && s.chipTextOn]}>{title}</Text>
    </Pressable>
  )
}

const s = StyleSheet.create({
  screen: { flex: 1, backgroundColor: '#F0F2F7' },
  content: { paddingBottom: 24 },
  hero: { backgroundColor: '#1B2A6B', paddingTop: 28, paddingBottom: 56, alignItems: 'center', gap: 6 },
  split: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 6, paddingHorizontal: 24 },
  shared: { flexShrink: 1 },
  splitLabel: { fontFamily: FONT.medium, fontSize: 15, color: '#B9C3EE' },
  divider: { width: 1, height: 14, marginHorizontal: 6, backgroundColor: '#6677BD' },
  balance: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 10, paddingHorizontal: 24 },
  figure: { flexShrink: 1, maxWidth: '100%' },
  round: { width: 32, height: 32, borderRadius: 16, alignItems: 'center', justifyContent: 'center', backgroundColor: '#3A4A94' },
  roundText: { color: '#FFFFFF', fontSize: 13 },
  card: { marginTop: -28, marginHorizontal: 12, borderRadius: 24, backgroundColor: '#FFFFFF', paddingVertical: 8 },
  row: { flexDirection: 'row', alignItems: 'center', gap: 12, paddingHorizontal: 16, paddingVertical: 12 },
  avatar: { width: 40, height: 40, borderRadius: 20, alignItems: 'center', justifyContent: 'center', backgroundColor: '#E4E9FB' },
  avatarText: { fontFamily: FONT.bold, fontSize: 16, color: '#1B2A6B' },
  rowText: { flex: 1 },
  title: { fontFamily: FONT.semibold, fontSize: 16, color: '#081033' },
  when: { fontFamily: FONT.medium, fontSize: 13, color: '#6F7489' },
  box: { backgroundColor: 'rgba(255, 90, 90, 0.35)' },
  panel: { padding: 12, paddingBottom: 32, gap: 8, backgroundColor: '#FFFFFF' },
  step: { fontFamily: FONT.medium, fontSize: 13, color: '#6F7489' },
  controls: { flexDirection: 'row', flexWrap: 'wrap', gap: 6 },
  chip: { paddingHorizontal: 11, paddingVertical: 8, borderRadius: 9, backgroundColor: '#E5E7EB' },
  chipOn: { backgroundColor: '#1B2A6B' },
  chipText: { fontFamily: FONT.semibold, fontSize: 13, color: '#111827' },
  chipTextOn: { color: '#FFFFFF' },
  pressed: { opacity: 0.6 },
})
