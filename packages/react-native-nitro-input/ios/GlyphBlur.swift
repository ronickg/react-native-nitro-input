//
//  GlyphBlur.swift
//  NitroInput
//
//  The software blur of the numeric transition's glyphs, shared by the
//  number view and the input's numeric effect.
//

import Accelerate
import UIKit

enum GlyphBlur {
  /// `cg` blurred by about `sigma` pixels, with `pad` transparent pixels added
  /// on every side for the blur to spread into: a tent convolution on the CPU
  /// with vImage, which is a box blur run twice and reads as a gaussian at this
  /// size, in well under a millisecond for a glyph. Core Image did this before,
  /// and its first render of a session stalled the main thread for longer than
  /// the swap itself, so the spring had finished behind it.
  static func blur(_ cg: CGImage, sigma: CGFloat, pad: Int) -> CGImage? {
    var format = vImage_CGImageFormat(
      bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: nil,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
      version: 0, decode: nil, renderingIntent: .defaultIntent)
    var source = vImage_Buffer()
    guard vImageBuffer_InitWithCGImage(&source, &format, nil, cg, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
    defer { free(source.data) }
    let width = Int(source.width) + 2 * pad
    let height = Int(source.height) + 2 * pad
    var padded = vImage_Buffer()
    guard vImageBuffer_Init(&padded, vImagePixelCount(height), vImagePixelCount(width), 32, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
    defer { free(padded.data) }
    memset(padded.data, 0, padded.rowBytes * height)
    for row in 0..<Int(source.height) {
      memcpy(padded.data.advanced(by: (row + pad) * padded.rowBytes + pad * 4),
             source.data.advanced(by: row * source.rowBytes),
             Int(source.width) * 4)
    }
    var out = vImage_Buffer()
    guard vImageBuffer_Init(&out, vImagePixelCount(height), vImagePixelCount(width), 32, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
    defer { free(out.data) }
    // A tent kernel of half-width h has a standard deviation of h / √6; run
    // twice it is four box passes, a gaussian to the eye, of h / √3.
    let half = max(1, Int((sigma * 1.732).rounded()))
    let kernel = UInt32(half * 2 + 1)
    guard vImageTentConvolve_ARGB8888(&padded, &out, nil, 0, 0, kernel, kernel, nil, vImage_Flags(kvImageEdgeExtend)) == kvImageNoError else { return nil }
    guard vImageTentConvolve_ARGB8888(&out, &padded, nil, 0, 0, kernel, kernel, nil, vImage_Flags(kvImageEdgeExtend)) == kvImageNoError else { return nil }
    return vImageCreateCGImageFromBuffer(&padded, &format, nil, nil, vImage_Flags(kvImageNoFlags), nil)?.takeRetainedValue()
  }
}
