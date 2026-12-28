/**
 * `NitroNumber` lays out at the size `NitroNumberMeasure` works out before the
 * view exists, and the view's own report, when it agrees, costs nothing.
 * (That the two agree on a device is `example/__tests__/nitro-number-sizing`.)
 */
import React, { Profiler } from 'react'
import { PixelRatio } from 'react-native'
import { act, create, type ReactTestRenderer } from 'react-test-renderer'

// `mock`-prefixed so the hoisted factory below may close over it.
const mockMeasure = jest.fn((_sizing: Record<string, unknown>) => ({ width: 87, height: 29 }))
let mockHasMeasure = true
jest.mock('react-native-nitro-modules', () => ({
  getHostComponent: (name: string) => name,
  callback: <T,>(f: T) => (typeof f === 'function' ? { f } : f),
  NitroModules: {
    createHybridObject: (name: string) =>
      name === 'NitroNumberMeasure' && mockHasMeasure ? { measure: mockMeasure } : { isAvailable: false, install: () => false },
  },
}))

/* eslint-disable @typescript-eslint/no-var-requires */
const { NitroNumber } = require('../NitroNumber') as typeof import('../NitroNumber')
/* eslint-enable @typescript-eslint/no-var-requires */

function render(element: React.ReactElement): ReactTestRenderer {
  let renderer: ReactTestRenderer | undefined
  act(() => {
    renderer = create(element)
  })
  return renderer!
}

function nativeProps(renderer: ReactTestRenderer): Record<string, unknown> {
  return renderer.root.findByType('NitroNumberView' as never).props as Record<string, unknown>
}

const sizeStyle = (renderer: ReactTestRenderer) => (nativeProps(renderer).style as unknown[])[0]
const report = (renderer: ReactTestRenderer, width: number, height: number) =>
  act(() => (nativeProps(renderer).onSizeChange as { f: (w: number, h: number) => void }).f(width, height))

beforeEach(() => {
  mockMeasure.mockClear()
  mockMeasure.mockImplementation(() => ({ width: 87, height: 29 }))
  mockHasMeasure = true
})

describe('the size before the view reports', () => {
  it('is the measured one from the first render', () => {
    const renderer = render(<NitroNumber value={1234.5} fractionDigits={2} prefix="$" fontSize={24} fontWeight="600" />)
    expect(sizeStyle(renderer)).toEqual({ width: 87, height: 29 })
    // The measure sees what the view will: the same resolved props.
    const sizing = mockMeasure.mock.calls[0]![0]
    const native = nativeProps(renderer)
    expect(sizing).toMatchObject({ value: 1234.5, fractionDigits: 2, prefix: '$', textSize: 24, textWeight: 600 })
    for (const [key, value] of Object.entries(sizing)) expect([key, native[key]]).toEqual([key, value])
  })

  it('costs no commit when the view reports the same size, and follows it when it differs', () => {
    let commits = 0
    const renderer = render(
      <Profiler id="number" onRender={() => void commits++}>
        <NitroNumber value={12} />
      </Profiler>
    )
    const mounted = commits
    report(renderer, 87, 29)
    expect(commits).toBe(mounted)
    report(renderer, 120, 29)
    expect(commits).toBe(mounted + 1)
    expect(sizeStyle(renderer)).toEqual({ width: 120, height: 29 })
    // Back to the measured size is a change like any other.
    report(renderer, 87, 29)
    expect(sizeStyle(renderer)).toEqual({ width: 87, height: 29 })
  })

  it('is rounded up to the pixel, measured and reported alike', () => {
    const ratio = jest.spyOn(PixelRatio, 'get').mockReturnValue(3)
    let commits = 0
    mockMeasure.mockImplementation(() => ({ width: 87.1, height: 29 }))
    const renderer = render(
      <Profiler id="number" onRender={() => void commits++}>
        <NitroNumber value={12} />
      </Profiler>
    )
    expect(sizeStyle(renderer)).toEqual({ width: 262 / 3, height: 29 })
    // The view adds the same widths up in its own order: a hair apart is the same pixel.
    const mounted = commits
    report(renderer, 87.1000001, 29)
    expect(commits).toBe(mounted)
    // Just past a whole pixel is that pixel, not the next.
    report(renderer, 90.0000001, 29)
    expect(sizeStyle(renderer)).toEqual({ width: 90, height: 29 })
    ratio.mockRestore()
  })

  it('is measured again when the width can change, and only then', () => {
    const renderer = render(<NitroNumber value={12} />)
    mockMeasure.mockImplementation(() => ({ width: 140, height: 29 }))
    act(() => renderer.update(<NitroNumber value={1200} />))
    expect(sizeStyle(renderer)).toEqual({ width: 140, height: 29 })
    report(renderer, 140, 29)
    mockMeasure.mockClear()
    // As many digits, all as wide: nothing to measure.
    act(() => renderer.update(<NitroNumber value={1201} />))
    expect(mockMeasure).not.toHaveBeenCalled()
    // Fewer: the commit that brings the value brings the width.
    mockMeasure.mockImplementation(() => ({ width: 40, height: 29 }))
    act(() => renderer.update(<NitroNumber value={1} />))
    expect(mockMeasure).toHaveBeenCalledTimes(1)
    expect(sizeStyle(renderer)).toEqual({ width: 40, height: 29 })
  })

  it('falls back to the line guess without a native measure, or when it throws', () => {
    // A fresh module, so the measurer is made again under the case below.
    const firstSize = () => {
      let style: unknown
      jest.isolateModules(() => {
        /* eslint-disable @typescript-eslint/no-var-requires */
        const renderer = require('react-test-renderer') as typeof import('react-test-renderer')
        const fresh = require('../NitroNumber') as typeof import('../NitroNumber')
        /* eslint-enable @typescript-eslint/no-var-requires */
        let tree: ReactTestRenderer | undefined
        renderer.act(() => {
          tree = renderer.create(<fresh.NitroNumber value={1} fontSize={20} />)
        })
        style = sizeStyle(tree!)
      })
      return style
    }
    mockHasMeasure = false
    expect(firstSize()).toEqual({ height: 25 })
    mockHasMeasure = true
    mockMeasure.mockImplementation(() => {
      throw new Error('no context')
    })
    expect(firstSize()).toEqual({ height: 25 })
  })
})
