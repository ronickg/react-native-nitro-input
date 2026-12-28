/**
 * A number lays out at its real size in the commit that mounts it.
 *
 * `NitroNumber` measures itself on the JS thread before its view exists
 * (`NitroNumberMeasure`), with the fonts the view then sizes itself with, as
 * React Native's `Text` measures in its shadow node. Before that the first
 * layout had no width: the number's row laid out without it, and jumped a
 * commit later, when the view's first `onSizeChange` came back.
 *
 * Read as in `nitro-input-sizing`: the box's layout in the commit that mounted
 * it, against its layout once the view has reported a size of its own.
 */
import React, { createRef, useLayoutEffect, useRef, useState } from 'react'
import { View } from 'react-native'
import { describe, expect, it } from 'react-native-harness'
import { NitroNumber, NumberFormat, type NitroNumberHandle, type NitroNumberProps } from 'react-native-nitro-input'
import { render, sleep, waitFor } from './test-utils'

/** Long enough for the view to have mounted and reported its own size. */
const SETTLE_MS = 600

// CASES
const usd = new NumberFormat('en-US', { style: 'currency', currency: 'USD' })
const compact = new NumberFormat('en-US', { notation: 'compact', maximumFractionDigits: 1 })
const affixed = { value: 1234.56, fractionDigits: 2, groupingSeparator: ',', prefix: '$ ', suffix: ' USD' }
const ARABIC = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩']

const CASES: [string, NitroNumberProps][] = [
  ['a bare value', { value: 7 }],
  ['affixes, groups and decimals', { ...affixed, value: 1234567.89 }],
  ['a negative amount', { ...affixed, value: -42.5 }],
  ['a sign always shown, with its own glyph', { value: 42, signDisplay: 'always', plusSign: '▲ ' }],
  ['no sign on a negative', { value: -42, signDisplay: 'never' }],
  ['a value that rounds to zero', { ...affixed, value: -0.001 }],
  ['minimum integer digits', { value: 7, minimumIntegerDigits: 6, groupingSeparator: ',' }],
  ['a currency NumberFormat', { value: -9876.5, format: usd }],
  ['a compact NumberFormat', { value: 1234567, format: compact }],
  ['a hidden amount', { ...affixed, value: -1234567.89, hidden: true }],
  ['an amount hidden with its currency', { ...affixed, value: -1234567.89, hidden: 'all' }],
  ['a hidden compact amount', { value: 1234567, format: compact, hidden: true }],
  ['a small fraction', { ...affixed, fontSize: 40, fractionFontSize: 20 }],
  ['affixes in their own sizes and seams', { ...affixed, prefixFontSize: 16, suffixFontSize: 14, prefixSpacing: 4, suffixSpacing: 6 }],
  ['seams of zero', { ...affixed, prefixSpacing: 0, suffixSpacing: 0, letterSpacing: 2 }],
  ['letter spacing over mixed sizes', { ...affixed, letterSpacing: -1.5, fractionFontSize: 18, prefixFontSize: 48 }],
  ['proportional digits', { ...affixed, value: 1171.17, tabularNums: false }],
  ['proportional digits in a custom font', { ...affixed, value: 1171.17, tabularNums: false, fontFamily: 'OpenRunde-Semibold' }],
  ['a custom font', { ...affixed, fontFamily: 'OpenRunde-Semibold', fontSize: 28 }],
  ['a weight', { ...affixed, fontWeight: '800', fontSize: 25 }],
  ['Indian groups', { ...affixed, value: 123456789, groupingSizes: [3, 2] }],
  ['digit glyphs', { value: 1234.5, fractionDigits: 1, digitGlyphs: ARABIC }],
  ['right to left', { ...affixed, value: -1234.56, style: { direction: 'rtl' } }],
  ['right to left with seams', { ...affixed, value: -1234.56, prefixSpacing: 3, suffixSpacing: 9, letterSpacing: 1, style: { direction: 'rtl' } }],
  ['font scaling', { ...affixed, allowFontScaling: true }],
  ['capped font scaling', { ...affixed, allowFontScaling: true, maxFontSizeMultiplier: 1.1 }],
  ['the numeric transition', { ...affixed, transition: 'numeric' }],
  ['a loading number', { ...affixed, loading: true }],
  ['a number waiting for its reveal', { ...affixed, reveal: false }],
  ['a number revealing', { ...affixed, reveal: true }],
  ['a number with no animation', { ...affixed, animated: false }],
]
// END CASES

type Rect = { width: number; height: number }
type Host = React.ComponentRef<typeof View>

function rectOf(view: Host): Rect {
  const r = view.getBoundingClientRect()
  return { width: r.width, height: r.height }
}

/** Holds the number in a box sized by it, and hands out the box's size in the commit that mounted it. */
function boxed(alignSelf: 'flex-start' | 'auto' = 'flex-start') {
  const state: { mounted: Rect | null; view: Host | null } = { mounted: null, view: null }
  function Box({ children }: { children: React.ReactNode }) {
    const ref = useRef<Host>(null)
    useLayoutEffect(() => {
      state.view = ref.current
      state.mounted = rectOf(ref.current!)
    }, [])
    return (
      <View ref={ref} style={{ alignSelf }}>
        {children}
      </View>
    )
  }
  return { state, Box }
}

describe('NitroNumber first layout', () => {
  for (const [name, props] of CASES) {
    it(`is final for ${name}`, async () => {
      const { state, Box } = boxed()
      await render(
        <Box>
          <NitroNumber {...props} />
        </Box>
      )
      await waitFor(() => expect(state.mounted).not.toBeNull())
      expect(state.mounted!.width).toBeGreaterThan(0)
      // By now the view has mounted and reported its own size.
      await sleep(SETTLE_MS)
      expect(state.mounted).toEqual(rectOf(state.view!))
    })
  }

  for (const [name, alignItems, edge] of [
    ['its right edge at the end of a column', 'flex-end', 'right'],
    ['its left edge at the start', 'flex-start', 'left'],
  ] as const) {
    it(`narrows as its first shrink sets off, keeping ${name}`, async () => {
      const { state, Box } = boxed('auto')
      let setValue!: (value: number) => void
      function Shrinking() {
        const [value, set] = useState(1234567)
        setValue = set
        return <NitroNumber value={value} duration={8000} respectReduceMotion={false} />
      }
      await render(
        <View style={{ alignItems }}>
          <Box>
            <Shrinking />
          </Box>
        </View>
      )
      await waitFor(() => expect(state.mounted).not.toBeNull())
      await sleep(SETTLE_MS)
      const before = state.view!.getBoundingClientRect()
      setValue(12)
      // Well before the roll has finished.
      await waitFor(() => expect(rectOf(state.view!).width).toBeLessThan(before.width / 2), { timeout: 3000 })
      expect(state.view!.getBoundingClientRect()[edge]).toBeCloseTo(before[edge], 0)
    })
  }

  it('changes in the commit that changes the value, as a Text does', async () => {
    const { state, Box } = boxed()
    let update!: (props: { value: number; prefix: string; hidden?: boolean }) => void
    let committed = 0
    function Changing() {
      const [props, set] = useState<{ value: number; prefix: string; hidden?: boolean }>({ value: 1234567, prefix: '$' })
      update = set
      useLayoutEffect(() => {
        if (state.view) committed = rectOf(state.view).width
      }, [props])
      return <NitroNumber duration={100} {...props} />
    }
    await render(
      <Box>
        <Changing />
      </Box>
    )
    await waitFor(() => expect(state.mounted).not.toBeNull())
    await sleep(SETTLE_MS)
    let before = rectOf(state.view!).width
    for (const props of [
      { value: 12, prefix: '$' },
      { value: 45678, prefix: '$' },
      { value: 45678, prefix: 'USD ' },
      { value: 45678, prefix: 'USD ', hidden: true },
    ]) {
      committed = 0
      update(props)
      await waitFor(() => expect(committed).toBeGreaterThan(0))
      const atCommit = committed
      await sleep(SETTLE_MS)
      expect(atCommit).not.toBe(before)
      // The view agrees: its own report changed nothing.
      expect(rectOf(state.view!).width).toBe(atCommit)
      before = atCommit
    }
  })

  it('narrows in that commit too where it shrinks to fit a limited box', async () => {
    const { state, Box } = boxed()
    let update!: (value: number) => void
    let committed = 0
    function Fitted() {
      const [value, set] = useState(123456789)
      update = set
      useLayoutEffect(() => {
        if (state.view) committed = rectOf(state.view).width
      }, [value])
      return <NitroNumber value={value} duration={100} adjustsFontSizeToFit minimumFontScale={0.3} style={{ maxWidth: 80 }} />
    }
    await render(
      <Box>
        <Fitted />
      </Box>
    )
    await waitFor(() => expect(state.mounted).not.toBeNull())
    await sleep(SETTLE_MS)
    expect(rectOf(state.view!).width).toBeCloseTo(80, 0)
    committed = 0
    update(12)
    await waitFor(() => expect(committed).toBeGreaterThan(0))
    expect(committed).toBeLessThan(79)
    const atCommit = committed
    await sleep(SETTLE_MS)
    expect(rectOf(state.view!).width).toBe(atCommit)
  })

  it('follows a value driven through the handle, whatever the props say', async () => {
    const { state, Box } = boxed()
    const dotted = boxed()
    const ref = createRef<NitroNumberHandle>()
    let setProps!: (props: NitroNumberProps) => void
    function Driven() {
      const [props, set] = useState<NitroNumberProps>({ value: 7, groupingSeparator: ',' })
      setProps = set
      return <NitroNumber ref={ref} duration={100} {...props} />
    }
    await render(
      <View>
        <Box>
          <Driven />
        </Box>
        <dotted.Box>
          <NitroNumber value={1234567} groupingSeparator="." />
        </dotted.Box>
      </View>
    )
    await waitFor(() => expect(state.mounted).not.toBeNull())
    const one = rectOf(state.view!).width
    ref.current!.animateTo(1234567)
    await waitFor(() => expect(rectOf(state.view!).width).toBeGreaterThan(one * 3))
    await sleep(SETTLE_MS)
    const seven = rectOf(state.view!).width
    // The sign does not show: as wide as before, so the view has nothing to report.
    setProps({ value: 7, groupingSeparator: ',', plusSign: '▲ ' })
    await sleep(SETTLE_MS)
    expect(rectOf(state.view!).width).toBe(seven)
    // Roboto draws a dot wider than a comma, San Francisco does not.
    setProps({ value: 7, groupingSeparator: '.', plusSign: '▲ ' })
    await sleep(SETTLE_MS)
    expect(rectOf(state.view!).width).toBeCloseTo(rectOf(dotted.state.view!).width, 0)
  })

  it('is the same for every hidden amount, and the amount\'s own again once shown', async () => {
    const { state, Box } = boxed()
    let update!: (props: { value: number; hidden: boolean }) => void
    function Hiding() {
      const [props, set] = useState({ value: 1234567, hidden: false })
      update = set
      return <NitroNumber prefix="$" duration={100} {...props} />
    }
    await render(
      <Box>
        <Hiding />
      </Box>
    )
    await waitFor(() => expect(state.mounted).not.toBeNull())
    await sleep(SETTLE_MS)
    const shown = rectOf(state.view!).width
    update({ value: 1234567, hidden: true })
    await waitFor(() => expect(rectOf(state.view!).width).toBeLessThan(shown - 10))
    await sleep(SETTLE_MS)
    const hidden = rectOf(state.view!).width
    for (const value of [7, -98765]) {
      update({ value, hidden: true })
      await sleep(SETTLE_MS)
      expect(rectOf(state.view!).width).toBe(hidden)
    }
    update({ value: 1234567, hidden: false })
    await waitFor(() => expect(rectOf(state.view!).width).toBe(shown))
  })

  it('still follows the view once the value changes', async () => {
    const { state, Box } = boxed()
    let setValue!: (value: number) => void
    function Changing() {
      const [value, set] = useState(12)
      setValue = set
      return <NitroNumber value={value} duration={100} />
    }
    await render(
      <Box>
        <Changing />
      </Box>
    )
    await waitFor(() => expect(state.mounted).not.toBeNull())
    await sleep(SETTLE_MS)
    const before = rectOf(state.view!).width
    setValue(1234567)
    await waitFor(() => expect(rectOf(state.view!).width).toBeGreaterThan(before + 20))
    // And back, to the very size it was measured at.
    setValue(12)
    await waitFor(() => expect(rectOf(state.view!).width).toBe(before))
  })
})
