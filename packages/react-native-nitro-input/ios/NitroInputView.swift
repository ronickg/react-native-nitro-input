//
//  NitroInputView.swift
//  NitroInput
//
//  A single-line input whose text reflows as it changes. The behaviour (which
//  glyph is which across an edit, where every glyph is on its way, opacity,
//  slide, scale) lives in the shared C++ `ReflowEngine`; the number formatting
//  in `AmountFormatter`. This view owns:
//
//  - a hidden system `UITextField` filling the bounds that provides keyboard,
//    editing, selection, the paste menu and accessibility. Its text is drawn
//    invisible and its caret hidden; its font, insets (prefix / suffix widths)
//    and alignment mirror ours so its selection geometry matches ours at rest,
//    and taps map through the engine's glyph positions (`closestPosition(to:)`).
//  - an overlay of CALayers: one pre-rasterized image per engine glyph, moved
//    by a display link while the engine says something is animating, plus our
//    own blinking caret that follows the engine's caret position.
//

import CoreText
import UIKit

final class NitroInputView: UIView {

  private typealias Engine = margelo.nitro.nitroinput.ReflowEngine
  typealias AmountFormatter = margelo.nitro.nitroinput.AmountFormatter
  typealias MaskEngine = margelo.nitro.nitroinput.MaskEngine
  private typealias Outline = margelo.nitro.nitroinput.OutlineGeometry

  // Engine roles / kinds (plain ints so the unscoped C++ enums need no bridging).
  private enum Role { static let prefix: Int32 = 0, body: Int32 = 1, suffix: Int32 = 2 }
  private static func engineRole(_ role: GlyphRole) -> Int32 {
    switch role {
    case .prefix: return Role.prefix
    case .body: return Role.body
    case .suffix: return Role.suffix
    }
  }
  private enum Kind { static let text: Int32 = 0 }

  // MARK: - Configuration

  enum Mode: Equatable {
    case text, number, mask
  }

  /// A caller-defined slot character for `mask`.
  struct MaskNotation: Equatable {
    var character: String
    var characterSet: String
    var isOptional: Bool
  }

  /// One character replaced by another before masking.
  struct MaskMapping: Equatable {
    var from: String
    var to: String
  }

  struct Format: Equatable {
    var mode: Mode = .text
    /// Mask mode: the pattern, e.g. "+1 ([000]) [000]-[0000]".
    var mask: String = ""
    var maskNotations: [MaskNotation] = []
    var maskAutocomplete: Bool = true
    var maskAutoSkip: Bool = false
    /// Mask mode: alternative patterns and how the best is chosen (MaskEngine's
    /// `kAffinity…` constants).
    var maskAffinityFormats: [String] = []
    var maskAffinityStrategy: Int = 0
    /// Mask mode: MaskEngine's `kTextCase…` constants.
    var maskTextCase: Int = 0
    var maskCharacterMap: [MaskMapping] = []
    /// Mask mode: what an empty slot shows in the tail; empty = its notation.
    var maskSlotPlaceholder: String = ""
    /// Mask mode: keep the rest of the placeholder after the typed text.
    var keepPlaceholder: Bool = false
    var fractionDigits: Int = 2
    var maxIntegerDigits: Int = 15
    var groupingSeparator: String = ","
    var decimalSeparator: String = "."
    var prefix: String = ""
    var suffix: String = ""
    /// Where a negative amount's sign sits relative to `prefix`.
    var signPlacement: SignPlacement = .beforeAffix
    var placeholder: String = ""
    /// Text mode only; 0 = unlimited.
    var maxLength: Int = 0
  }

  enum TextAlignVertical: Equatable { case auto, top, center, bottom }

  enum AffixAlign {
    case baseline, center, top, bottom
  }

  /// Where a negative amount's sign sits relative to the prefix.
  enum SignPlacement: Equatable { case beforeAffix, afterAffix }

  /// What the return key does, as React Native's `TextInput` has it on iOS.
  enum SubmitBehavior: Equatable {
    /// Fires `onSubmitEditing` and keeps focus, so a form can move on itself.
    case submit
    /// Fires `onSubmitEditing` and dismisses the keyboard.
    case blurAndSubmit
    /// Inserts a line break on a wrapping field; on a single line it neither
    /// submits nor blurs.
    case newline
  }

  enum Variant: Equatable { case none, outlined, filled }
  enum LabelBehavior: Equatable { case float, always }

  /// The frame the view draws for itself: the outline (or fill) and the
  /// floating label. Separate from `Format` because it changes independently.
  struct Frame: Equatable {
    var variant: Variant = .none
    var label: String = ""
    var labelBehavior: LabelBehavior = .float
    var labelColor: UIColor? = nil
    var labelFocusedColor: UIColor? = nil
    var labelFontSize: CGFloat = 0
    var strokeColor: UIColor? = nil
    var focusedStrokeColor: UIColor? = nil
    var strokeWidth: CGFloat = 1
    var cornerRadius: CGFloat = 8
    var fillColor: UIColor? = nil

    var draws: Bool { variant != .none }
    var hasLabel: Bool { draws && !label.isEmpty }
  }

  struct Typography: Hashable {
    var fontSize: CGFloat = 32
    /// Line box height in points; 0 uses the font's own.
    var lineHeight: CGFloat = 0
    var prefixFontSize: CGFloat? = nil
    var suffixFontSize: CGFloat? = nil
    var fontWeight: CGFloat = 400
    var fontFamily: String? = nil
    var color: UIColor = .label
    var placeholderColor: UIColor = .placeholderText
    var prefixAlign: AffixAlign = .baseline
    var suffixAlign: AffixAlign = .baseline
    /// Points added after every glyph, as `Text`'s letterSpacing; an affix gets it in proportion to its size.
    var letterSpacing: CGFloat = 0
    /// The font's tabular figures rather than its proportional ones.
    var tabularNums = true
    /// Every digit laid out as wide as the widest, centred (`InputMetrics.bodyDigitWidths`): tabular figures for a font without them.
    var slotDigits = false
    /// Points between the prefix and the text, and between the text and the suffix, in place of the letter spacing there.
    var prefixSpacing: CGFloat? = nil
    var suffixSpacing: CGFloat? = nil
    /// Points an affix is moved down (negative: up) after its alignment.
    var prefixOffset: CGFloat = 0
    var suffixOffset: CGFloat = 0
    var adjustsFontSizeToFit: Bool = false
    var minimumFontScale: CGFloat = 0.5
    var allowFontScaling: Bool = false
    var maxFontSizeMultiplier: CGFloat = 0
  }

  struct Timing: Equatable {
    var duration: TimeInterval = 0.4
    /// 0 expo, 1 easeOut, 2 easeInOut, 3 linear, 4 spring.
    var easing: Int32 = 0
    var bounce: Double = 0.15
    /// 0 auto, 1 slide, 2 fade, 3 numeric (`ReflowEngine::kEffectNumeric`).
    var effect: Int32 = 0
  }

  /// Everything the hidden system field is configured with.
  struct Traits: Equatable {
    var keyboardType: UIKeyboardType = .default
    var returnKeyType: UIReturnKeyType = .default
    var autocapitalization: UITextAutocapitalizationType = .sentences
    var autocorrect: Bool = true
    var editable: Bool = true
    var autoFocus: Bool = false
    /// Wrapping field. Always plain and always text - the JS side drops
    /// `transition="reflow"` and any non-text mode first - so the glyph engine, which lays
    /// one run out on one baseline, never has to deal with a wrapped one.
    var multiline: Bool = false
    /// Lines before it scrolls; 0 grows with the content.
    var numberOfLines: Int = 0
    var textAlignVertical: TextAlignVertical = .auto
    var scrollEnabled: Bool = true
    var caretHidden: Bool = false
    var caretColor: UIColor? = nil
    var selectionColor: UIColor? = nil
    var submitBehavior: SubmitBehavior = .blurAndSubmit
    var secureTextEntry: Bool = false
    var keyboardAppearance: UIKeyboardAppearance = .default
    var textContentType: UITextContentType? = nil
    var enablesReturnKeyAutomatically: Bool = false
    var showSoftInputOnFocus: Bool = true
    var selectTextOnFocus: Bool = false
    var clearTextOnFocus: Bool = false
    /// How long a focused field that is leaving its window keeps the keyboard
    /// up for the next field (see `KeyboardHandoff`); 0 is off.
    var keyboardHandoffMs: Double = 0
    /// The return key bar over the number pads (see `applyReturnAccessory`).
    var returnKeyBar: Bool = true
    var contextMenuHidden: Bool = false
    var spellCheck: Bool = true
    /// `testID` and `accessibilityLabel`, forwarded from JS so the hidden
    /// field — the element VoiceOver and e2e tools see — carries them.
    var testID: String? = nil
    var accessibilityLabel: String? = nil
    /// `NitroInput`: let the system field draw its own text and skip the
    /// overlay, the glyph engine and the custom caret entirely.
    var plain: Bool = false
  }

  enum Alignment {
    /// The start edge of the layout direction: left in a left-to-right app,
    /// right in a right-to-left one. What `TextInput` does with no `textAlign`.
    case auto
    /// Absolute, whatever the layout direction.
    case left, center, right
  }

  /// Why the text changed; decides which JS callbacks fire.
  enum ChangeReason {
    /// The user typed, pasted or deleted.
    case user
    /// `clear()`, `setText()`, `setValue()`.
    case method
    /// The `text` prop.
    case prop
  }

  var format = Format() {
    didSet {
      guard format != oldValue else { return }
      applyFormat(previous: oldValue)
    }
  }

  var inputFrame = Frame() {
    didSet {
      guard inputFrame != oldValue else { return }
      applyFrame()
    }
  }

  var typography = Typography() {
    didSet {
      guard typography != oldValue else { return }
      rebuildFonts()
      if inputFrame.draws { layoutFrame(animated: false) }
      // A multiline box is `lineHeight` tall per line, so its height follows
      // the line box even when the text itself has not changed.
      if typography.lineHeight != oldValue.lineHeight { reportIntrinsicSize() }
    }
  }

  var timing = Timing() {
    didSet {
      guard timing != oldValue else { return }
      engine.setTiming(max(0, timing.duration), timing.easing, timing.bounce)
      engine.setEffect(timing.effect)
    }
  }

  var traits = Traits() {
    didSet {
      guard traits != oldValue else { return }
      applyTraits(previous: oldValue)
      // Nothing else re-measures when a field turns multiline or changes how
      // many lines it may be: the text is unchanged, so no edit comes through
      // to carry a new height out with it.
      if traits.multiline != oldValue.multiline
        || traits.numberOfLines != oldValue.numberOfLines
        || traits.scrollEnabled != oldValue.scrollEnabled {
        reportIntrinsicSize()
      }
    }
  }

  /// Ids of worklets registered from JS (0 = none), run synchronously on the
  /// UI thread through `NitroInputWorkletsBridge` while an edit is handled.
  struct Worklets: Equatable {
    var transform = 0
    var onChangeText = 0
    var onChangeValue = 0
    var onFocusChange = 0
    var onSelectionChange = 0
    var onSubmitEditing = 0
    var onEndEditing = 0
    var onKeyPress = 0
  }

  var worklets = Worklets()

  var alignment: Alignment = .auto {
    didSet {
      guard alignment != oldValue else { return }
      field.textAlignment = textAlignment(for: alignment)
      // The new alignment is the field's paragraph style, which the slots' indent rides on.
      applyDigitSlots()
      syncAccessibilityPlaceholder()
      render()
    }
  }

  /// The layout direction this view is in. Fabric sets the host view's
  /// `semanticContentAttribute` from Yoga's resolved direction, and
  /// `effectiveUserInterfaceLayoutDirection` walks up the superview chain to it.
  var isRTL: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }

  /// `.auto` resolved against the layout direction; the rest are already absolute.
  private var resolvedAlignment: Alignment {
    alignment == .auto ? (isRTL ? .right : .left) : alignment
  }

  /// The direction the alignment was last resolved against. It is only knowable
  /// with a superview chain, and a view moved into a subtree with the other
  /// direction has to re-resolve.
  private var resolvedForRTL = false

  /// Called after every text change with the text, its numeric value (NaN in
  /// text mode / when empty), the native event count and why it changed.
  var onTextChange: ((String, Double, Int, ChangeReason) -> Void)?
  /// Mask mode: formatted, extracted, tail placeholder, complete.
  var onMaskChange: ((String, String, String, Bool) -> Void)?
  var onFocusChange: ((Bool) -> Void)?
  var onSubmit: ((String) -> Void)?
  var onEndEditing: ((String) -> Void)?
  var onSelectionChange: ((Int, Int) -> Void)?
  var onKeyPress: ((String) -> Void)?
  /// Called with the settled (target) intrinsic size whenever it changes.
  var onIntrinsicSizeChange: ((CGSize) -> Void)?

  /// The field's current (formatted) text.
  /// Whichever backing view is currently the editor: the text view when the
  /// field wraps, the text field otherwise.
  fileprivate var editor: UIView {
    if traits.multiline, didBuildTextView { return textView }
    return field
  }

  /// The text, from whichever backing view is showing. A multiline field is
  /// drawn by the text view, so that is where its text lives.
  var text: String {
    if traits.multiline, didBuildTextView { return textView.text ?? "" }
    return field.text ?? ""
  }
  /// Numeric value of the text: NaN in text mode or when there are no digits.
  var value: Double {
    guard format.mode == .number else { return .nan }
    return formatter.value(std.string(text))
  }
  /// Incremented on every native text change JS has not caused itself.
  private(set) var eventCount = 0

  // MARK: - Fonts

  enum GlyphRole {
    case body, prefix, suffix
  }

  /// One glyph in one role, as the caches key it. A value type rather than a
  /// concatenated string: a lookup on the frame path must not allocate.
  fileprivate struct GlyphKey: Hashable {
    let text: String
    let role: GlyphRole
    let placeholder: Bool
  }

  /// Body / prefix / suffix fonts with per-glyph caches (advance widths, ink
  /// metrics and pre-rasterized images in the text or placeholder colour).
  fileprivate final class FontSet {
    /// The fonts, spacing and advance widths, shared with the measure that
    /// sizes a field before it mounts (InputSizing.swift).
    let metrics: InputMetrics
    let body: UIFont
    let prefix: UIFont
    let suffix: UIFont
    /// The text and placeholder colours resolved for the view's traits: the
    /// glyph images bake them in, and `.label` / `.placeholderText` are
    /// dynamic (see `traitCollectionDidChange`).
    let color: UIColor
    let placeholderColor: UIColor
    let prefixAlign: AffixAlign
    let suffixAlign: AffixAlign
    /// Letter spacing after a body / prefix / suffix glyph, the spacing at the affix seams (nil: the letter spacing) and the affix offsets, scaled with the fonts.
    let bodySpacing: CGFloat
    let prefixLetterSpacing: CGFloat
    let suffixLetterSpacing: CGFloat
    let prefixSeam: CGFloat?
    let suffixSeam: CGFloat?
    let prefixOffset: CGFloat
    let suffixOffset: CGFloat
    /// Height of the line box (the body font's line height).
    let lineHeight: CGFloat
    /// Pixel density the glyph images are rendered at.
    let renderScale: CGFloat
    private var glyphCache: [GlyphKey: NSAttributedString] = [:]
    private var imageCache: [GlyphKey: UIImage] = [:]
    private var inkDescentCache: [GlyphKey: CGFloat] = [:]
    private struct BlurKey: Hashable {
      let glyph: GlyphKey
      let step: Int
    }
    private var blurCache: [BlurKey: UIImage] = [:]

    /// The numeric effect's blur at full strength, in line heights of
    /// gaussian sigma: SwiftUI's own (`RollingEngine::kNumericBlur`).
    static let numericBlur: CGFloat = 0.08
    /// Blur steps a swapping glyph goes through, each made once per glyph.
    static let numericBlurSteps = 12

    /// `image` blurred to `step` of `numericBlurSteps`, padded evenly (the
    /// full blur's tail on every side, so every step shares the sharp
    /// image's centre). nil for step 0, or when it cannot be made.
    func blurredImage(_ text: String, role: GlyphRole, placeholder: Bool, step: Int) -> UIImage? {
      guard step > 0 else { return nil }
      let key = BlurKey(glyph: GlyphKey(text: text, role: role, placeholder: placeholder), step: step)
      if let cached = blurCache[key] { return cached }
      guard let sharp = image(text, role: role, placeholder: placeholder), let cg = sharp.cgImage else { return nil }
      let full = lineHeight * Self.numericBlur * renderScale
      let sigma = full * CGFloat(step) / CGFloat(Self.numericBlurSteps)
      guard let blurred = GlyphBlur.blur(cg, sigma: sigma, pad: Int(ceil(full * 3))) else { return nil }
      let image = UIImage(cgImage: blurred, scale: renderScale, orientation: .up)
      blurCache[key] = image
      return image
    }

    /// What a shared font set is a pure function of: the typography, the
    /// colours it resolves to under the view's appearance, and the display
    /// density. Two views that look alike under the same appearance on the
    /// same kind of screen share one; a light one and a dark one do not.
    private struct SharedKey: Hashable {
      let typography: Typography
      let color: UIColor
      let placeholderColor: UIColor
      let scale: CGFloat
    }

    /// Font sets are immutable for a given key and their caches are pure
    /// functions of it, so views that look alike share one. Without this every
    /// field builds its own three `UIFont`s and re-rasterizes the same glyphs:
    /// 20 identical fields did the work 20 times, and each field did it twice
    /// over (once for the defaults in `init`, once when the real typography
    /// arrived). Main-thread only, like the rest of the view.
    private static var shared: [SharedKey: FontSet] = [:]
    private static var sharedOrder: [SharedKey] = []

    static func shared(for t: Typography, traits: UITraitCollection) -> FontSet {
      let key = SharedKey(typography: t,
                          color: t.color.resolvedColor(with: traits),
                          placeholderColor: t.placeholderColor.resolvedColor(with: traits),
                          scale: max(1, traits.displayScale))
      if let hit = shared[key] { return hit }
      let made = FontSet(t, traits: traits)
      shared[key] = made
      sharedOrder.append(key)
      // A screen rarely uses many distinct typographies; keep the newest few
      // so the caches cannot grow without bound. The sets an appearance switch
      // leaves behind age out the same way.
      if sharedOrder.count > 12 {
        let evicted = sharedOrder.removeFirst()
        shared.removeValue(forKey: evicted)
      }
      return made
    }

    init(_ t: Typography, traits: UITraitCollection) {
      // The view's own display, not the main screen's (deprecated, and absent on visionOS).
      renderScale = max(1, traits.displayScale)
      metrics = InputMetrics(t)
      body = metrics.body
      prefix = metrics.prefix
      suffix = metrics.suffix
      color = t.color.resolvedColor(with: traits)
      placeholderColor = t.placeholderColor.resolvedColor(with: traits)
      prefixAlign = t.prefixAlign
      suffixAlign = t.suffixAlign
      bodySpacing = metrics.bodySpacing
      prefixLetterSpacing = metrics.prefixLetterSpacing
      suffixLetterSpacing = metrics.suffixLetterSpacing
      prefixSeam = metrics.prefixSeam
      suffixSeam = metrics.suffixSeam
      prefixOffset = metrics.prefixOffset
      suffixOffset = metrics.suffixOffset
      lineHeight = metrics.lineHeight
    }

    /// Letter spacing after a glyph of `role`.
    func spacing(for role: GlyphRole) -> CGFloat { metrics.spacing(for: role) }

    /// The room an affix takes beside the text: its glyphs, their spacing and the seam.
    func affixRoom(_ affix: String, role: GlyphRole) -> CGFloat { metrics.affixRoom(affix, role: role) }

    func font(for role: GlyphRole) -> UIFont {
      switch role {
      case .body: return body
      case .prefix: return prefix
      case .suffix: return suffix
      }
    }

    func attributed(_ text: String, role: GlyphRole, placeholder: Bool = false) -> NSAttributedString {
      let key = GlyphKey(text: text, role: role, placeholder: placeholder)
      if let cached = glyphCache[key] { return cached }
      let string = NSAttributedString(string: text, attributes: [
        .font: font(for: role),
        .foregroundColor: placeholder ? placeholderColor : color,
        .kern: 0,
      ])
      glyphCache[key] = string
      return string
    }

    /// Advance width of `text` in the role's font, in points.
    func width(of text: String, role: GlyphRole) -> CGFloat { metrics.width(of: text, role: role) }

    /// The glyph rasterized once (colour baked in, at screen density): a frame
    /// only moves layers, the main thread never redraws a bitmap.
    func image(_ text: String, role: GlyphRole, placeholder: Bool) -> UIImage? {
      let key = GlyphKey(text: text, role: role, placeholder: placeholder)
      if let cached = imageCache[key] { return cached }
      let string = attributed(text, role: role, placeholder: placeholder)
      let size = string.size()
      guard size.width > 0, size.height > 0 else { return nil }
      let format = UIGraphicsImageRendererFormat()
      format.scale = renderScale
      format.opaque = false
      let bounds = CGSize(width: ceil(size.width), height: ceil(size.height))
      let image = UIGraphicsImageRenderer(size: bounds, format: format).image { _ in
        string.draw(at: .zero)
      }
      imageCache[key] = image
      return image
    }

    /// How far `text`'s ink hangs below the baseline (0 for digits and capitals).
    func inkDescent(_ text: String, role: GlyphRole) -> CGFloat {
      let key = GlyphKey(text: text, role: role, placeholder: false)
      if let cached = inkDescentCache[key] { return cached }
      let line = CTLineCreateWithAttributedString(attributed(text, role: role))
      let bounds = CTLineGetImageBounds(line, nil)
      let descent = bounds.isNull ? 0 : max(0, -bounds.minY)
      inkDescentCache[key] = descent
      return descent
    }

    /// Top of the glyph's line box for `role` drawing `text`, given the top of the body line box.
    func top(for role: GlyphRole, text: String, lineTop: CGFloat) -> CGFloat {
      guard role != .body else { return lineTop }
      return alignedTop(for: role, text: text, lineTop: lineTop) + (role == .prefix ? prefixOffset : suffixOffset)
    }

    private func alignedTop(for role: GlyphRole, text: String, lineTop: CGFloat) -> CGFloat {
      let f = font(for: role)
      switch role == .prefix ? prefixAlign : suffixAlign {
      case .baseline:
        return lineTop + (body.ascender - f.ascender)
      case .center:
        return lineTop + (body.lineHeight - f.lineHeight) / 2
      case .top:
        return lineTop + (body.ascender - body.capHeight) - (f.ascender - f.capHeight)
      case .bottom:
        // Pin the bottom of the ink, not of the line boxes: the digits' ink ends
        // on the baseline, so "USD" sits on it too instead of hanging down to
        // where a comma's tail reaches.
        let affixBaseline = lineTop + body.ascender + inkDescent("0123456789", role: .body) - inkDescent(text, role: role)
        return affixBaseline - f.ascender
      }
    }
  }

  // MARK: - State

  private var engine = Engine()
  /// Configured through `InputText` (InputSizing.swift), as a measure's are.
  var formatter = AmountFormatter()
  var maskEngine = MaskEngine()
  /// The outline / fill. Stroke-only, so the notch is a hole rather than a mask.
  private lazy var frameLayer: CAShapeLayer = {
    let shape = CAShapeLayer()
    shape.fillColor = nil
    shape.lineCap = .round
    layer.insertSublayer(shape, at: 0)
    return shape
  }()
  /// `filled`: the bottom rule. A plain layer - it is a rectangle, so it needs
  /// no path, and Core Animation can tween its frame and colour directly.
  private lazy var underlineLayer: CALayer = {
    let rule = CALayer()
    layer.insertSublayer(rule, at: 1)
    return rule
  }()
  private lazy var labelLayer: CATextLayer = {
    let text = CATextLayer()
    text.contentsScale = max(1, traitCollection.displayScale)
    text.anchorPoint = CGPoint(x: 0, y: 0.5)
    text.alignmentMode = .left
    layer.addSublayer(text)
    return text
  }()
  private var didBuildFrameLayers = false
  /// False until the frame has been laid out once, so the first pass settles
  /// into place rather than animating from nothing.
  private var didLayOutFrame = false
  /// 0 = label resting inside the field, 1 = floated into the notch.
  fileprivate var labelProgress: CGFloat = 0
  /// What the frame layers were last built from. Laying out mutates sublayers,
  /// which marks the view for layout again; without this the pass repeats
  /// forever. It also keeps text measurement off the common layout path.
  fileprivate struct FrameSnapshot: Equatable {
    var bounds: CGRect = .null
    var progress: CGFloat = -1
    var stroke: CGFloat = -1
    var focused = false
    var label = ""
    var fontSize: CGFloat = 0
    var frame = Frame()
  }
  fileprivate var lastFrameSnapshot = FrameSnapshot()
  fileprivate lazy var fonts = FontSet.shared(for: Typography(), traits: traitCollection)
  private var fontScale: CGFloat = 1
  /// Horizontal offset (in view points) when the content is wider than the
  /// view: it follows the caret like a UITextField's own scrolling does.
  private var scrollX: CGFloat = 0
  private var displayLink: CADisplayLink?
  private var lastReportedSize: CGSize = .zero
  /// A narrower settled size waiting for the current reflow to finish before it is reported.
  private var pendingSizeReport = false
  private var didAutoFocus = false
  /// `focus()` arrived while the view had no window (a screen coming back on a
  /// pop is re-added only as the transition starts): taken the moment the view
  /// is back, unless it has gone stale.
  private var pendingFocusUntil: CFTimeInterval = 0
  /// The pending `focus()` came before the view was ever in a window: a field
  /// focused as it mounts (a step swapped in place, keyed by its question), not
  /// a screen coming back. It is taken whatever the keyboard is doing, as
  /// `autoFocus` is.
  private var pendingFocusOnMount = false
  /// A selection set while the field was not editing, applied once it is.
  private var selectionForFocus: (Int, Int)?
  /// Editing began while the screen was still in a transition.
  private var beganInTransition = false
  /// A blur held back until the transition that caused it has finished (see
  /// `textFieldDidEndEditing`).
  private var withheldBlur = false
  /// Focused as its screen comes in, until that transition has finished: the
  /// push's own `endEditing` does not take the focus away (see
  /// `keepsFocusThroughTransition`).
  private var holdsFocusThroughTransition = false
  /// Set while `blur()` resigns the field.
  private var blurring = false
  /// An IME composition (Japanese, Chinese, Korean...) is under way in text
  /// mode: the text and caret before it, and where it started, for applying
  /// `maxLength` and the transform once it is committed.
  private var composition: (base: String, start: Int)?
  /// Set while a NitroInput (or the keyboard handoff's stand-in) takes first
  /// responder, which must never be refused.
  fileprivate static var claimInProgress = false
  /// Every live field, to ask whether one is about to take the keyboard.
  private static let liveFields = NSHashTable<NitroInputView>.weakObjects()
  private var everInWindow = false
  /// When the field last stopped editing while on screen (media time; 0 = never).
  private var endedEditingAt: CFTimeInterval = 0
  /// Had the keyboard when its screen was covered: take it back on return.
  private var restoreOnReturn = false
  /// Set while this view asks for focus itself (focus(), autoFocus, a return
  /// after a handoff): those go through at once, even mid-transition.
  private var claimingFocus = false
  /// A restore deferred to the end of the running transition is waiting.
  private var focusAfterTransition = false
  /// Set while this view writes the field's text itself, so the change handler
  /// can tell a programmatic set from a user edit.
  private var isSettingText = false

  fileprivate let field = HiddenTextField()
  /// Built the first time `multiline` is set, so a single-line field never
  /// pays for it.
  fileprivate lazy var textView: HiddenTextView = {
    let view = HiddenTextView()
    view.owner = self
    view.delegate = self
    view.backgroundColor = .clear
    view.textContainer.lineFragmentPadding = 0
    view.textContainerInset = .zero
    view.contentInsetAdjustmentBehavior = .never
    view.isHidden = true
    insertSubview(view, aboveSubview: field)
    return view
  }()
  /// True once `textView` has been built; reading the lazy var would build it.
  private var didBuildTextView = false
  /// The return key the number-pad bar shows, or nil when there is no bar.
  private var returnAccessoryKey: UIReturnKeyType?
  /// The width the multiline height was last measured against.
  private var lastMeasuredWidth: CGFloat = 0
  /// Scaled and aligned container for the content (font space).
  private let contentLayer = QuietLayer()
  /// Clips glyphs to the line box, extended sideways so glyphs sliding in the
  /// margins are not cut; its mask fades the top and bottom edges.
  private let clipLayer = QuietLayer()
  private let edgeMask = QuietGradientLayer()
  /// The fade the mask's stops were last set for (-1: not yet).
  private var edgeFade: CGFloat = -1
  private let caretLayer = QuietLayer()
  /// One layer per live engine glyph id, with what it was rasterized for.
  /// `topOffset` is the affix's baseline correction (`FontSet.top` with the
  /// line top at 0), a pure function of the role and text, so a frame neither
  /// rebuilds the text from the code point nor measures ink.
  private struct GlyphEntry {
    let layer: CALayer
    let topOffset: CGFloat
    /// A slotted digit's offset into its advance (`InputMetrics.inset`).
    let leftInset: CGFloat
    /// The render pass that last saw this glyph; one a pass missed has left.
    var generation: UInt
    /// What the layer was last given, so a frame only sets what moved: most
    /// glyphs are at rest while one reflows in.
    var position = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    var opacity: Float = -1
    var scale: CGFloat = -1
    /// The sharp image's size: a blurred one is padded about the same centre.
    var size: CGSize = .zero
    /// The blur step the layer shows (0 sharp), and what it would rasterize.
    var blurStep = 0
    let text: String
    let role: GlyphRole
    let placeholder: Bool
  }
  private var glyphLayers: [Int64: GlyphEntry] = [:]
  private var renderGeneration: UInt = 0
  /// Where the content box sits in the bounds, as of the last render.
  private var placement: (origin: CGPoint, scale: CGFloat) = (.zero, 1)
  /// Last selection handed to `onSelectionChange`, so it only fires on a move.
  private var lastReportedSelection: (Int, Int)?

  // MARK: - Lifecycle

  override init(frame: CGRect) {
    super.init(frame: frame)
    // Starts it tracking the keyboard before any field needs to ask.
    _ = KeyboardHandoff.shared
    Self.liveFields.add(self)
    isOpaque = false
    backgroundColor = .clear
    clipsToBounds = false

    field.owner = self
    field.delegate = self
    field.borderStyle = .none
    field.backgroundColor = .clear
    field.textColor = .clear
    field.adjustsFontSizeToFitWidth = false
    field.clearButtonMode = .never
    field.addTarget(self, action: #selector(fieldEditingChanged), for: .editingChanged)
    addSubview(field)

    contentLayer.anchorPoint = .zero
    contentLayer.contentsScale = fonts.renderScale
    layer.addSublayer(contentLayer)

    clipLayer.anchorPoint = .zero
    clipLayer.masksToBounds = true
    edgeMask.startPoint = CGPoint(x: 0.5, y: 0)
    edgeMask.endPoint = CGPoint(x: 0.5, y: 1)
    edgeMask.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
    clipLayer.mask = edgeMask
    contentLayer.addSublayer(clipLayer)

    caretLayer.cornerRadius = 1
    caretLayer.isHidden = true
    contentLayer.addSublayer(caretLayer)

    engine.setTiming(timing.duration, timing.easing, timing.bounce)
    engine.setEffect(timing.effect)
    formatter.setFormat(Int32(format.fractionDigits), Int32(format.maxIntegerDigits),
                        std.string(format.groupingSeparator), std.string(format.decimalSeparator))
    applyFonts()
    applyTraits(previous: traits)

    NotificationCenter.default.addObserver(
      self, selector: #selector(contentSizeCategoryDidChange),
      name: UIContentSizeCategory.didChangeNotification, object: nil
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  deinit {
    displayLink?.invalidate()
    NotificationCenter.default.removeObserver(self)
  }

  /// React Native's `testID` lands on this view; the field is what tools and
  /// VoiceOver interact with, so it carries the identifier.
  override var accessibilityIdentifier: String? {
    didSet { field.accessibilityIdentifier = accessibilityIdentifier }
  }

  /// Fabric applies `testID`, `accessibilityLabel` and the react tag to the
  /// *component view* that hosts this one, not to this view, so they are copied
  /// down to the hidden field — it is the element VoiceOver and e2e tools see.
  /// The react tag also has to sit on this view: react-native-keyboard-controller
  /// reports the focused input as `firstResponder.superview.tag`, and this view
  /// is the field's superview.
  private func syncAccessibilityFromHost() {
    guard let host = superview else { return }
    if tag != host.tag { tag = host.tag }
    // `traits.testID` is the explicit prop; the host's own identifier is the
    // fallback for a caller that set it natively.
    let identifier = traits.testID ?? accessibilityIdentifier ?? host.accessibilityIdentifier
    if field.accessibilityIdentifier != identifier { field.accessibilityIdentifier = identifier }
    // A floating label is the field's visible name, but it is drawn in a layer
    // - VoiceOver cannot see it. Without this a field whose only name is its
    // `label` is announced as an unnamed text field. An explicit
    // `accessibilityLabel` still wins.
    let label = traits.accessibilityLabel ?? host.accessibilityLabel
      ?? (inputFrame.hasLabel ? inputFrame.label : nil)
    if field.accessibilityLabel != label { field.accessibilityLabel = label }
    let hint = host.accessibilityHint
    if field.accessibilityHint != hint { field.accessibilityHint = hint }
  }

  /// Gives the field UIKit's own placeholder so an *empty* field still has an
  /// accessibility value (VoiceOver reads it, e2e tools can find it). It is
  /// drawn in clear: the overlay already draws the placeholder glyphs itself.
  fileprivate func syncAccessibilityPlaceholder() {
    let placeholder = effectivePlaceholder
    // Drawn for real in plain mode; in reflow mode the overlay draws it and the
    // field's own copy exists only so an empty field still has an
    // accessibility value, hence clear.
    let color = traits.plain ? typography.placeholderColor : UIColor.clear
    // Its digits slotted like the text's, or the placeholder is narrower than
    // the field measures it, and a typed digit moves the rest along. In the
    // field's own attributes, which carry its alignment.
    var slotAttributes = field.defaultTextAttributes
    slotAttributes[.foregroundColor] = color
    let next = placeholder.isEmpty
      ? nil
      : fonts.metrics.slotted(placeholder, attributes: slotAttributes, lead: false)?.string
        ?? NSAttributedString(string: placeholder, attributes: [.foregroundColor: color])
    if let current = field.attributedPlaceholder, let next, current.isEqual(to: next) { return }
    if field.attributedPlaceholder == nil, next == nil { return }
    field.attributedPlaceholder = next
  }

  override func didMoveToSuperview() {
    super.didMoveToSuperview()
    syncAccessibilityFromHost()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // `.auto` alignment is resolved against the layout direction, which is only
    // known once there is a superview chain to walk.
    if isRTL != resolvedForRTL {
      resolvedForRTL = isRTL
      applyLayoutDirection()
    }
    field.frame = bounds
    if didBuildTextView { textView.frame = bounds }
    updateGhostLabel()
    // Where the text wraps - and so how tall the box is - depends on the width,
    // and layout is the first thing to know it. Measuring from inside the pass
    // would re-enter it, so the report goes out after this one lands.
    if traits.multiline, bounds.width != lastMeasuredWidth {
      lastMeasuredWidth = bounds.width
      DispatchQueue.main.async { [weak self] in self?.reportIntrinsicSize() }
    }
    // UIKit makes the field first responder - and lays us out for the keyboard
    // - before it calls the delegate, so this pass is usually the first to see
    // the label needing to float. If it committed the move without animating,
    // `textFieldDidBeginEditing` would arrive to find nothing left to change
    // and the label would snap. Layout animates a progress change too; an
    // ordinary layout does not change progress, so nothing animates then. Only
    // the very first pass is silent, so a field mounted focused starts settled.
    if wantsFrameDrawing { layoutFrame(animated: didLayOutFrame) }
    // Props are applied after the view is mounted, so the host's identifier and
    // tag are only reliable once it has been laid out.
    syncAccessibilityFromHost()
    // The shrink-to-fit scale and alignment depend on the bounds.
    render()
  }

  /// Re-applies everything that was resolved against the layout direction:
  /// `.auto` alignment, which edge the affixes sit at (the engine mirrors them
  /// in the overlay, `leftView` / `rightView` swap in a plain field), and the
  /// frame's label, which `layoutFrame` places at the start edge.
  private func applyLayoutDirection() {
    engine.setRightToLeft(isRTL)
    field.textAlignment = traits.plain ? textAlignment(for: alignment) : .left
    applyDigitSlots()
    syncAccessibilityPlaceholder()
    if didBuildTextView {
      textView.textAlignment = textAlignment(for: alignment)
      applyTextViewTypography()
    }
    updateFieldInsets()
    render()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    syncAccessibilityFromHost()
    // The fonts were built against whatever traits the view had when it was
    // made; the window's are the ones that count.
    if window != nil { syncWithTraits(appearanceChanged: false) }
    if window != nil, restoreOnReturn {
      // Back on screen after its screen was covered while it had the keyboard.
      // UIKit gives the keyboard back itself when nothing else has it - but a
      // field on the covering screen with `keyboardHandoffMs` hands it to its
      // stand-in as it leaves, and UIKit then sees a first responder and gives
      // nothing back. So while the keyboard is still up (a field on the
      // leaving screen, or its stand-in, has it), this field takes it, at the
      // start of the way back as UIKit would. Down, UIKit's own restore runs.
      restoreOnReturn = false
      let handoff = KeyboardHandoff.shared
      if traits.editable, !editor.isFirstResponder, handoff.isHolding || handoff.keyboardVisible {
        // As UIKit's own restore: once the screen has settled (see
        // `deferFocusWhileTransitioning`), or now when nothing is moving.
        if !deferFocusWhileTransitioning() { claimFirstResponder() }
      }
    }
    if window != nil, pendingFocusUntil > 0 {
      // A screen coming back takes it only while the keyboard is still up
      // (held for this field, or another field has it): a keyboard dismissed
      // during the transition stays down. A field focused as it mounts takes
      // it anyway.
      let handoff = KeyboardHandoff.shared
      let wanted = CACurrentMediaTime() < pendingFocusUntil
        && (pendingFocusOnMount || handoff.isHolding || handoff.keyboardVisible)
      pendingFocusUntil = 0
      pendingFocusOnMount = false
      if wanted, traits.editable { claimFirstResponder() }
    }
    if window != nil { everInWindow = true }
    maybeAutoFocus()
  }

  override func willMove(toWindow newWindow: UIWindow?) {
    if newWindow == nil { holdsFocusThroughTransition = false }
    // Before UIKit resigns the field on its way out, so the keyboard never
    // starts to hide.
    if newWindow == nil {
      // Covered while it had the keyboard: UIKit resigns a field as the
      // transition starts, a moment before its view leaves the window.
      restoreOnReturn = editor.isFirstResponder || CACurrentMediaTime() - endedEditingAt < 1
      handOffKeyboardIfFocused()
    }
    super.willMove(toWindow: newWindow)
  }

  /// A focused field leaving the screen hands the keyboard to a stand-in field
  /// instead of dropping it, so the next field to focus takes it over in place.
  func handOffKeyboardIfFocused() {
    guard traits.keyboardHandoffMs > 0, traits.showSoftInputOnFocus,
          let window, editor.isFirstResponder else { return }
    let hold = KeyboardHandoff.shared.hold(like: editor, in: window, for: traits.keyboardHandoffMs)
    if let hold, let host = hostViewController {
      Self.letGo(hold, ifLeaving: host, until: CACurrentMediaTime() + traits.keyboardHandoffMs / 1000)
    }
  }

  /// Ends a hold as soon as the leaving field's screen turns out to be going
  /// itself (back, a sheet closing) with no field waiting to take the
  /// keyboard: held on, it only stays up over a screen that has no use for it
  /// until the time runs out. React unmounts a popped screen's fields before
  /// react-native-screens starts the pop, so at the handoff a pop still looks
  /// like a view swapped in place; the screen starts leaving a moment later.
  /// A field on the screen underneath that takes the keyboard back ends the
  /// hold itself.
  private static func letGo(_ hold: Int, ifLeaving host: UIViewController, until deadline: CFTimeInterval) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak host] in
      let handoff = KeyboardHandoff.shared
      guard let host, handoff.isHolding, handoff.currentHold == hold else { return }
      if isLeaving(host) {
        // Once more a moment later: the screen underneath comes back into the
        // window as the pop starts, and a field there that had the keyboard
        // asks for it back only then.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
          guard handoff.isHolding, handoff.currentHold == hold, !fieldWaitsForKeyboard() else { return }
          handoff.letGo()
        }
        return
      }
      if CACurrentMediaTime() < deadline { letGo(hold, ifLeaving: host, until: deadline) }
    }
  }

  /// `controller`'s screen is being popped or dismissed. react-native-screens
  /// takes a popped screen out of its navigation controller as the pop
  /// starts, while its views are still on screen: a controller in no
  /// container, presented by nothing and not the window's root is on its way
  /// out.
  private static func isLeaving(_ controller: UIViewController) -> Bool {
    var current: UIViewController? = controller
    while let each = current {
      if each.isMovingFromParent || each.isBeingDismissed { return true }
      if each.parent == nil, each.presentingViewController == nil,
         each.viewIfLoaded?.window?.rootViewController !== each { return true }
      current = each.parent
    }
    return false
  }

  /// A field is about to take first responder: a return waiting for the
  /// transition to end, or a focus() held until its view is back in a window.
  private static func fieldWaitsForKeyboard() -> Bool {
    let now = CACurrentMediaTime()
    return liveFields.allObjects.contains { field in
      (field.focusAfterTransition && field.window != nil) || field.pendingFocusUntil > now
    }
  }

  /// `becomeFirstResponder`, retried next turn if UIKit declines because the
  /// view is in a window but not ready to accept it yet.
  private func claimFirstResponder() {
    if claimOnce() { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.window != nil else { return }
      self.claimOnce()
    }
  }

  @discardableResult
  private func claimOnce() -> Bool {
    claimingFocus = true
    Self.claimInProgress = true
    defer {
      claimingFocus = false
      Self.claimInProgress = false
    }
    return editor.becomeFirstResponder()
  }

  /// Whether a resign now should be declined: the field took focus as its
  /// screen came in, and the push has no slide (`animation: 'none'`, 'fade',
  /// 'simple_push'), so UINavigationController ends editing in the incoming
  /// view mid-transition and hands first responder back as it completes. The
  /// keyboard would start to close and come back (react-navigation#11626),
  /// and the field would blur and refocus (#11643). `blur()`, another field
  /// taking the focus and the view leaving the window still resign it.
  fileprivate func keepsFocusThroughTransition() -> Bool {
    holdsFocusThroughTransition && !blurring && !Self.claimInProgress && window != nil
      && hostViewController?.transitionCoordinator != nil
  }

  /// Sends the current selection to a delegate someone put in front of ours
  /// (see `textFieldDidBeginEditing`). Ours reports selections itself.
  private func announceSelectionToDelegate() {
    guard editor.isFirstResponder else { return }
    if let field = editor as? UITextField, let delegate = field.delegate, delegate !== self {
      delegate.textFieldDidChangeSelection?(field)
    } else if let view = editor as? UITextView, let delegate = view.delegate, delegate !== self {
      delegate.textViewDidChangeSelection?(view)
    }
  }

  /// The view controller this field's screen belongs to.
  private var hostViewController: UIViewController? {
    var responder: UIResponder? = self
    while let next = responder?.next {
      if let controller = next as? UIViewController { return controller }
      responder = next
    }
    return nil
  }

  /// UIKit gives a field its focus back when you return to its screen (back,
  /// swipe-back, a sheet closing), and does it as the transition starts. On
  /// iOS 26 the keyboard then travels in with the sliding screen as a flat
  /// dark snapshot of itself, and only turns into the real keyboard once the
  /// screen has settled. The platform apps give focus back after the
  /// transition, so the real keyboard rises from the bottom (Contacts'
  /// search): this does the same. Returns true when the focus was deferred.
  /// Focus this view asks for itself (`claimingFocus`) is never deferred:
  /// that is `focus()` and `autoFocus`, which keep the keyboard up across a
  /// push to a screen that focuses its own field.
  fileprivate func deferFocusWhileTransitioning() -> Bool {
    guard !claimingFocus, let coordinator = hostViewController?.transitionCoordinator else { return false }
    if focusAfterTransition { return true }
    focusAfterTransition = true
    coordinator.animate(alongsideTransition: nil) { [weak self] context in
      // Cancelled meanwhile by blur() / Keyboard.dismiss() or a recycle.
      guard let self, self.focusAfterTransition else { return }
      self.focusAfterTransition = false
      guard !context.isCancelled, self.window != nil, self.traits.editable else { return }
      self.claimFirstResponder()
    }
    return true
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    let appearanceChanged = previousTraitCollection.map { traitCollection.hasDifferentColorAppearance(comparedTo: $0) } ?? true
    syncWithTraits(appearanceChanged: appearanceChanged)
  }

  /// Everything drawn through Core Animation bakes the view's traits in: the
  /// glyph images carry the resolved text colour and the pixel density, and
  /// the frame's stroke, fill and label are `CGColor`s. A light/dark switch
  /// (`.label`, `.separator` and the rest are dynamic) or a move to another
  /// display rebuilds them, settled rather than animated: the field has not
  /// changed, only what it is drawn with.
  private func syncWithTraits(appearanceChanged: Bool) {
    let scale = max(1, traitCollection.displayScale)
    let fontsStale = scale != fonts.renderScale
      || typography.color.resolvedColor(with: traitCollection) != fonts.color
      || typography.placeholderColor.resolvedColor(with: traitCollection) != fonts.placeholderColor
    guard fontsStale || appearanceChanged else { return }
    if scale != contentLayer.contentsScale {
      contentLayer.contentsScale = scale
      if didBuildFrameLayers { labelLayer.contentsScale = scale }
    }
    if fontsStale { rebuildFonts() }
    // The frame's colours are resolved as it is laid out, and an unchanged
    // geometry would be skipped: forget the last one so this pass redraws.
    lastFrameSnapshot = FrameSnapshot()
    if wantsFrameDrawing { layoutFrame(animated: false) }
    updateCaret()
  }

  /// `autoFocus`, taken **synchronously** as soon as the view has a window and
  /// the prop has arrived — whichever of the two happens last.
  ///
  /// Pushing a screen blurs the field on the screen being covered, and iOS
  /// starts animating the keyboard away as soon as nothing is first responder.
  /// Claiming it in the same runloop turn beats that: UIKit swaps the keyboard
  /// in place, so a different keyboard type appears with no dismiss and
  /// re-present. That is what React Native's own `TextInput` does. Deferring by
  /// even one turn loses the race and costs a full hide plus show animation.
  /// If UIKit declines — the view is in a window but not ready to accept first
  /// responder yet — retry next turn, which is correct, just not seamless.
  private func maybeAutoFocus() {
    guard window != nil, traits.autoFocus, traits.editable, !didAutoFocus else { return }
    didAutoFocus = true
    claimFirstResponder()
  }

  @objc private func contentSizeCategoryDidChange() {
    guard typography.allowFontScaling else { return }
    rebuildFonts()
  }

  func stopAnimation() {
    stopDisplayLink()
    stopBlink()
  }

  /// Returns the view to its pristine state so Fabric can reuse it for a new
  /// element (`RecyclableView`). Props are re-applied by Nitro afterwards.
  func resetForRecycle() {
    worklets = Worklets()
    if editor.isFirstResponder { editor.resignFirstResponder() }
    pendingFocusUntil = 0
    pendingFocusOnMount = false
    everInWindow = false
    selectionForFocus = nil
    beganInTransition = false
    withheldBlur = false
    holdsFocusThroughTransition = false
    composition = nil
    restoreOnReturn = false
    endedEditingAt = 0
    focusAfterTransition = false
    stopDisplayLink()
    stopBlink()
    engine.reset()
    fontScale = 1
    lastReportedSize = .zero
    lastReportedSelection = nil
    pendingSizeReport = false
    didAutoFocus = false
    eventCount = 0
    isSettingText = true
    field.text = ""
    isSettingText = false
    inputFrame = Frame()
    labelProgress = 0
    lastFrameSnapshot = FrameSnapshot()
    format = Format()
    typography = Typography()
    timing = Timing()
    traits = Traits()
    alignment = .auto
    // Last: the defaults above fed the engine an empty text (turning `plain`
    // off feeds it), which it would take for its first, so the next element's
    // text slid in instead of showing as it is (the engine snaps only its
    // first text).
    engine.reset()
    // `onTextChange`, `onFocusChange`, `onSubmit` and `onIntrinsicSizeChange`
    // are the hybrid's wiring, not the element's props: they stay across
    // recycling (the hybrid clears its own callback props).
    clearGlyphLayers()
    caretLayer.isHidden = true
  }

  // MARK: - Public API

  @objc(nitroFocus) func focus() {
    guard traits.editable else { return }
    // Not in a window: nothing can take first responder there. A screen being
    // popped back to is re-added only as its transition starts, so hold the
    // request for that moment - claiming it the same turn the view arrives is
    // what swaps the keyboard in place rather than hiding and showing it.
    guard window != nil else {
      pendingFocusUntil = CACurrentMediaTime() + 1
      pendingFocusOnMount = !everInWindow
      return
    }
    pendingFocusUntil = 0
    claimFirstResponder()
  }

  @objc(nitroBlur) func blur() {
    pendingFocusUntil = 0
    restoreOnReturn = false
    endedEditingAt = 0
    focusAfterTransition = false
    if editor.isFirstResponder {
      blurring = true
      editor.resignFirstResponder()
      blurring = false
    } else {
      // `Keyboard.dismiss()` while a field that just left the screen holds the
      // keyboard for the next one: nothing is focused, so let it go now.
      KeyboardHandoff.shared.letGo()
    }
  }

  /// Moves the caret/selection to `start`..`end`, in code points.
  func setSelection(start: Int, end: Int) {
    let count = text.unicodeScalars.count
    let lower = min(max(0, start), count)
    let upper = min(max(lower, end), count)
    // UIKit puts the caret at the end when a field starts editing, so a
    // selection given while it is not is kept for then (react-native#46943).
    selectionForFocus = editor.isFirstResponder ? nil : (lower, upper)
    guard let from = field.position(from: field.beginningOfDocument, offset: utf16Offset(ofCodePoint: lower)),
          let to = field.position(from: field.beginningOfDocument, offset: utf16Offset(ofCodePoint: upper)),
          let range = field.textRange(from: from, to: to) else { return }
    guard field.selectedTextRange != range else { return }
    field.selectedTextRange = range
  }

  /// UITextField works in UTF-16; the props and callbacks speak code points.
  private func utf16Offset(ofCodePoint index: Int) -> Int {
    guard index > 0 else { return 0 }
    let scalars = Array(text.unicodeScalars)
    let slice = scalars.prefix(min(index, scalars.count))
    return String(String.UnicodeScalarView(slice)).utf16.count
  }

  /// Replaces the text (formatted in number mode, truncated to `maxLength` in
  /// text mode), caret at the end. Returns false when nothing changed.
  @discardableResult
  func setText(_ newText: String, reason: ChangeReason) -> Bool {
    // A controlled parent echoing a composition back mid-way (a Japanese,
    // Chinese or Korean IME): it is what the field shows, but cut to
    // `maxLength` or run through the transform it would replace the marked
    // text and end the composition. It is conformed once committed.
    if reason == .prop, newText == text, (editor as? UITextInput)?.markedTextRange != nil { return false }
    var normalized = normalized(newText)
    if worklets.transform != 0 {
      let count = normalized.unicodeScalars.count
      let (selStart, selEnd) = selectionCodePoints()
      let result = margelo.nitro.nitroinput.nitroinputworklets.runTransform(
        Int32(worklets.transform), std.string(normalized), std.string(text), Int32(count), Int32(count), Int32(selStart), Int32(selEnd))
      if result.applied { normalized = String(result.text) }
    }
    // The first application always commits so the engine has the (possibly
    // empty) text and its placeholder to draw.
    let changed = normalized != text
    guard changed || !engine.hasText() else { return false }
    isSettingText = true
    if traits.multiline, didBuildTextView {
      // Multiline holds its own text; the formatter is single-line by
      // definition, so `normalized` is just the text itself here.
      if textView.text != normalized { textView.text = normalized }
      applyTextViewTypography()
    }
    field.text = normalized
    field.selectedTextRange = field.textRange(from: field.endOfDocument, to: field.endOfDocument)
    isSettingText = false
    textDidChange(caret: -1, reason: reason, changed: changed)
    return true
  }

  func setValue(_ value: Double, reason: ChangeReason) {
    let formatted = value.isFinite ? String(formatter.format(value)) : ""
    setText(formatted, reason: reason)
  }

  func clear(reason: ChangeReason) {
    setText("", reason: reason)
  }

  /// Re-sends the last reported intrinsic size (e.g. after a listener was attached).
  func resendIntrinsicSize() {
    guard lastReportedSize != .zero else { return }
    onIntrinsicSizeChange?(lastReportedSize)
  }

  private func normalized(_ raw: String) -> String { normalizedText(raw) }

  private static func truncated(_ text: String, to maxLength: Int) -> String { InputText.truncated(text, to: maxLength) }

  // MARK: - Configuration application

  private func applyFormat(previous: Format) {
    let maskChanged = configureEngines(previous: previous)
    updateFieldInsets()
    syncAccessibilityPlaceholder()
    // A changed formatter or mode reformats what is in the field.
    let formatChanged = format.mode != previous.mode || format.fractionDigits != previous.fractionDigits
      || format.maxIntegerDigits != previous.maxIntegerDigits || format.groupingSeparator != previous.groupingSeparator
      || format.decimalSeparator != previous.decimalSeparator || format.maxLength != previous.maxLength
      || maskChanged
    var reformatted = false
    if formatChanged {
      let normalizedText = normalized(text)
      if normalizedText != text {
        isSettingText = true
        field.text = normalizedText
        isSettingText = false
        reformatted = true
      }
    }
    applyKeyboardTraitsForMode()
    if reformatted {
      // The text itself changed ("123-456" is "12 34 56" under a new mask), so
      // it is reported like `setText`, as Android does: without that, JS -
      // getText(), onChangeText, onChangeMask and a controlled parent - kept
      // the old text while the field showed the new one.
      textDidChange(caret: text.unicodeScalars.count, reason: .method)
    } else if engine.hasText() || traits.plain {
      // A plain field has nothing in the engine and still has a width to report.
      feedEngine(caret: -1)
    }
  }

  private func rebuildFonts() {
    fonts = FontSet.shared(for: typography, traits: traitCollection)
    fontScale = 1
    // Every cached glyph image belongs to the old font set.
    clearGlyphLayers()
    applyFonts()
    if engine.hasText() || traits.plain {
      feedEngine(caret: -1)
    } else {
      render()
    }
  }

  private func applyFonts() {
    field.font = fonts.body
    var attributes = field.defaultTextAttributes
    // The hidden field spaces its glyphs like the overlay, so the caret and the selection line up with them.
    attributes[.kern] = fonts.bodySpacing
    attributes[.font] = fonts.body
    attributes[.foregroundColor] = traits.plain ? typography.color : UIColor.clear
    field.defaultTextAttributes = attributes
    fieldSlotted = false
    applyDigitSlots()
    syncAccessibilityPlaceholder()
    updateFieldInsets()
    applyTextViewTypography()
  }

  /// Whether the field's text carries `applyDigitSlots`' kerning.
  private var fieldSlotted = false

  /// Lays the field's own digits out in the slots the overlay and the measure
  /// give them when the font has no tabular figures (`InputMetrics.slotted`):
  /// plain mode draws that text, and otherwise the caret and the selection
  /// follow it. Setting `attributedText` moves the selection, so it is put
  /// back; a composition in progress is left alone until it is committed.
  private func applyDigitSlots() {
    guard field.markedTextRange == nil else { return }
    let current = field.text ?? ""
    guard !traits.secureTextEntry, !current.isEmpty,
          let slotted = fonts.metrics.slotted(current, attributes: field.defaultTextAttributes, lead: false)?.string else {
      if fieldSlotted {
        // Back to one kerning for the whole text: re-setting the attributes applies them throughout.
        fieldSlotted = false
        let attributes = field.defaultTextAttributes
        field.defaultTextAttributes = attributes
      }
      return
    }
    if let existing = field.attributedText, existing.isEqual(to: slotted) { return }
    let start = field.beginningOfDocument
    let selection = field.selectedTextRange.map { (field.offset(from: start, to: $0.start), field.offset(from: start, to: $0.end)) }
    let wasSetting = isSettingText
    isSettingText = true
    field.attributedText = slotted
    if let (from, to) = selection,
       let fromPosition = field.position(from: field.beginningOfDocument, offset: from),
       let toPosition = field.position(from: field.beginningOfDocument, offset: to) {
      field.selectedTextRange = field.textRange(from: fromPosition, to: toPosition)
    }
    isSettingText = wasSetting
    fieldSlotted = true
  }

  /// In reflow mode the overlay draws the prefix and suffix, so the field only
  /// has to reserve the space. In `plain` mode nothing is drawing them, so the
  /// field carries them itself as its left/right accessory views — UIKit insets
  /// the text for those on its own.
  private func updateFieldInsets() {
    // A floated label sits half above the top edge, so the text starts lower.
    field.topInset = frameTopInset
    let side = frameSideInset
    // The prefix sits at the start edge and the suffix at the end. UIKit never
    // mirrors `leftView` / `rightView`, so under a right-to-left layout the
    // two accessories - and the room the overlay keeps for them - swap sides.
    let rtl = isRTL
    if traits.plain {
      field.leftInset = side
      field.rightInset = side
      let prefixLabel = affixLabel(format.prefix, role: .prefix,
                                   reusing: (rtl ? field.rightView : field.leftView) as? UILabel)
      let suffixLabel = affixLabel(format.suffix, role: .suffix,
                                   reusing: (rtl ? field.leftView : field.rightView) as? UILabel)
      field.leftView = rtl ? suffixLabel : prefixLabel
      field.rightView = rtl ? prefixLabel : suffixLabel
      field.leftViewMode = field.leftView == nil ? .never : .always
      field.rightViewMode = field.rightView == nil ? .never : .always
    } else {
      field.leftView = nil
      field.rightView = nil
      field.leftViewMode = .never
      field.rightViewMode = .never
      let prefixRoom = fonts.affixRoom(format.prefix, role: .prefix)
      let suffixRoom = fonts.affixRoom(format.suffix, role: .suffix)
      field.leftInset = side + (rtl ? suffixRoom : prefixRoom)
      field.rightInset = side + (rtl ? prefixRoom : suffixRoom)
    }
    field.setNeedsLayout()
  }

  private func affixLabel(_ affix: String, role: GlyphRole, reusing existing: UILabel?) -> UILabel? {
    guard !affix.isEmpty else { return nil }
    let label = existing ?? UILabel()
    let text = NSAttributedString(string: affix, attributes: [
      .font: fonts.font(for: role),
      .foregroundColor: typography.color,
      .kern: fonts.spacing(for: role),
    ])
    if label.attributedText != text { label.attributedText = text }
    label.sizeToFit()
    // The seam against the text: after a prefix, before a suffix (the label hugs the text's side).
    let room = fonts.affixRoom(affix, role: role)
    label.frame.size.width = room
    label.textAlignment = role == .prefix ? .left : .right
    let offset = role == .prefix ? fonts.prefixOffset : fonts.suffixOffset
    label.transform = offset == 0 ? .identity : CGAffineTransform(translationX: 0, y: offset)
    return label
  }

  /// Swaps which backing view is showing, and mirrors onto the text view the
  /// settings that matter to it. Everything the single-line path does is left
  /// alone: a field that never sets `multiline` never builds the text view and
  /// never takes this branch.
  private func applyMultiline() {
    guard traits.multiline || didBuildTextView else { return }
    didBuildTextView = true
    let on = traits.multiline
    textView.isHidden = !on
    textView.isUserInteractionEnabled = on && traits.editable
    field.isHidden = on
    field.isUserInteractionEnabled = !on && traits.editable
    // The hidden twin must not count as an input: keyboard-controller's
    // next/previous and its toolbar walk every enabled field and editable view.
    field.isEnabled = !on && traits.editable
    guard on else {
      textView.isEditable = false
      return
    }

    textView.frame = bounds
    textView.keyboardType = traits.keyboardType
    textView.returnKeyType = traits.returnKeyType
    textView.autocapitalizationType = traits.autocapitalization
    textView.autocorrectionType = traits.autocorrect ? .yes : .no
    textView.spellCheckingType = traits.spellCheck ? .yes : .no
    textView.isEditable = traits.editable
    textView.isSelectable = true
    textView.keyboardAppearance = traits.keyboardAppearance
    textView.textContentType = traits.textContentType
    textView.isSecureTextEntry = traits.secureTextEntry
    textView.showSoftInputOnFocus = traits.showSoftInputOnFocus
    textView.tintColor = traits.caretColor ?? traits.selectionColor
    textView.hidesNativeCaret = traits.caretHidden
    textView.isScrollEnabled = traits.scrollEnabled
    textView.textAlignment = textAlignment(for: alignment)
    textView.inputAccessoryView = field.inputAccessoryView
    applyTextViewTypography()
    // `multiline` forces plain on the JS side, so the overlay is already off;
    // the text view carries the real text from here on.
    if textView.text != text { textView.text = text }
  }

  /// Font, colour, and the line box. `UITextView` stacks any extra leading
  /// above the line, so the glyphs are pushed back down by half of it -
  /// including when the line box is *tighter* than the font, which is the case
  /// `RCTApplyBaselineOffsetForRange` returns early on.
  private func applyTextViewTypography() {
    guard didBuildTextView else { return }
    let font = fonts.font(for: .body)
    textView.font = font
    textView.textColor = typography.color
    textView.placeholder = effectivePlaceholder
    textView.placeholderColor = typography.placeholderColor

    var attributes: [NSAttributedString.Key: Any] = [.font: font]
    attributes[.foregroundColor] = typography.color
    let style = NSMutableParagraphStyle()
    style.alignment = textAlignment(for: alignment)
    if typography.lineHeight > 0 {
      // TextKit gives a line fragment one ascent, and it is the font's however
      // tall the fragment is told to be, so neither direction centres itself.
      let extra = typography.lineHeight - font.lineHeight
      if extra >= 0 {
        // Looser: `maximumLineHeight` would make the fragment taller and leave
        // the glyphs sitting at the top of it. Putting the room *between* the
        // lines instead keeps the pitch exactly `lineHeight`, and half of it
        // above the first line (`lineBoxPadding`) centres every glyph in its
        // own box.
        style.lineSpacing = extra
      } else {
        // Tighter - the case `RCTApplyBaselineOffsetForRange` returns early on,
        // which is why a compressed `lineHeight` rides off-centre on a
        // `TextInput`. Compressing the fragment clips it from the top (TextKit
        // keeps the descender and drops the baseline to `lineHeight` less it),
        // so the text rides high by half of what was taken away. `.baselineOffset`
        // is the wrong lever for it: it comes out of the fragment TextKit just
        // sized, which drags the pitch down with it - 14 measured 12 - so the
        // correction goes on the container inset, where the pitch cannot see it.
        style.minimumLineHeight = typography.lineHeight
        style.maximumLineHeight = typography.lineHeight
      }
    }
    attributes[.paragraphStyle] = style
    textView.typingAttributes = attributes
    if !textView.text.isEmpty {
      let selected = textView.selectedRange
      textView.attributedText = NSAttributedString(string: textView.text, attributes: attributes)
      textView.selectedRange = selected
    }
    applyTextViewInsets()
    textView.setNeedsDisplay()
  }

  /// How far the text as a whole has to come down to sit in the middle of its
  /// line boxes. Loose: the first line needs the room the others got below them
  /// as `lineSpacing`. Tight: it has to make up what compressing the fragment
  /// clipped off the top. Both are the same for every line, so one inset does
  /// it - and both are half the difference, which is why the sign does not
  /// reach this far. What differs is where the other half goes, which is
  /// `lineBoxTrailing`.
  private var lineBoxPadding: CGFloat {
    guard typography.lineHeight > 0 else { return 0 }
    return abs(typography.lineHeight - fonts.font(for: .body).lineHeight) / 2
  }

  /// The other half: room *added* below a loose box, room *taken back* from a
  /// tight one - so the text view's content is exactly the height the field
  /// reports either way, and a box showing all its lines cannot be scrolled.
  private var lineBoxTrailing: CGFloat {
    guard typography.lineHeight > 0 else { return 0 }
    return typography.lineHeight >= fonts.font(for: .body).lineHeight ? lineBoxPadding : -lineBoxPadding
  }

  /// The room a framed multiline field keeps above and below its text. It has
  /// to carry its own: the single-line path is centred inside whatever height
  /// the caller gives it, whereas this one reports its own height, so nothing
  /// else is going to put space between the text and the stroke.
  private var frameVerticalInset: (top: CGFloat, bottom: CGFloat) {
    guard inputFrame.draws else { return (0, 0) }
    // Not `frameSideInset`: that is `max(16, cornerRadius + 8)` because the
    // *label* has to clear the corner curve, which is a horizontal problem.
    // The text sits in the middle of the box, nowhere near a corner, so a
    // rounder frame must not make the field taller. Material's outlined field
    // pads 16 either way whatever its radius.
    let side = Self.framePadding
    // An outlined field's floated label straddles the top stroke, so half of it
    // hangs back into the box. `frameTopInset` discounts that on purpose - a
    // single line is centred, far below it - but a multiline field's first line
    // starts at the top, exactly where the label is, so here it has to be paid.
    let overhang = inputFrame.hasLabel && inputFrame.variant != .filled ? floatedLabelSize / 2 : 0
    return (side + frameTopInset + overhang, side)
  }

  /// A framed multiline field has to carry its own padding. The single-line
  /// path never needed one: it is centred inside whatever height the caller
  /// gives it, whereas this one reports its own height, so nothing else is
  /// going to put room between the text and the stroke.
  private func applyTextViewInsets() {
    guard didBuildTextView else { return }
    let frame = frameVerticalInset
    textView.textContainerInset = UIEdgeInsets(top: frame.top + lineBoxPadding,
                                               left: frameSideInset,
                                               bottom: frame.bottom + lineBoxTrailing,
                                               right: frameSideInset)
  }

  private func applyTraits(previous: Traits) {
    applyMultiline()
    field.keyboardType = traits.keyboardType
    field.returnKeyType = traits.returnKeyType
    applyReturnAccessory()
    field.isEnabled = traits.editable && !traits.multiline
    field.isUserInteractionEnabled = traits.editable
    // `tintColor` is both the caret and the selection on a UITextField. The
    // overlay draws its own caret, so only `plain` has a caret colour to honour
    // here — and `caretColor` wins over `selectionColor` when both are set.
    field.tintColor = traits.plain ? (traits.caretColor ?? traits.selectionColor) : traits.selectionColor
    field.keyboardAppearance = traits.keyboardAppearance
    field.enablesReturnKeyAutomatically = traits.enablesReturnKeyAutomatically
    field.textContentType = traits.textContentType
    // UIKit would draw its own bullets; the overlay masks the glyphs instead
    // (see `glyphs()`), so the field itself only needs the secure *behaviour*
    // — no autocorrect, no dictation, no screenshot of the text.
    if field.isSecureTextEntry != traits.secureTextEntry {
      field.isSecureTextEntry = traits.secureTextEntry
      // The mask changes what is drawn, not what is stored.
      if engine.hasText() || traits.plain { feedEngine(caret: -1) }
    }
    applyPlain(wasPlain: previous.plain)
    syncAccessibilityFromHost()
    field.showSoftInputOnFocus = traits.showSoftInputOnFocus
    field.contextMenuHidden = traits.contextMenuHidden
    if !traits.editable, editor.isFirstResponder {
      editor.resignFirstResponder()
    }
    applyKeyboardTraitsForMode()
    maybeAutoFocus()
    updateCaret()
  }

  /// Switches between "hidden field + overlay" and "the field draws itself".
  private func applyPlain(wasPlain: Bool) {
    let plain = traits.plain
    defer { syncAccessibilityPlaceholder() }
    field.hidesNativeCaret = !plain || traits.caretHidden
    if plain {
      stopDisplayLink()
      stopBlink()
      caretLayer.isHidden = true
      if contentLayer.superlayer != nil { contentLayer.removeFromSuperlayer() }
      clearGlyphLayers()
      engine.reset()
      field.textColor = typography.color
      field.textAlignment = textAlignment(for: alignment)
      field.adjustsFontSizeToFitWidth = typography.adjustsFontSizeToFit
      field.minimumFontSize = typography.adjustsFontSizeToFit
        ? typography.fontSize * typography.minimumFontScale
        : 0
    } else {
      if contentLayer.superlayer == nil { layer.addSublayer(contentLayer) }
      field.textColor = .clear
      field.textAlignment = .left
      field.adjustsFontSizeToFitWidth = false
    }
    // The overlay used to paint the glyphs in the text colour; the field's own
    // attributes carry it now, so they have to be re-applied either way.
    var attributes = field.defaultTextAttributes
    attributes[.foregroundColor] = plain ? typography.color : UIColor.clear
    field.defaultTextAttributes = attributes
    fieldSlotted = false
    applyDigitSlots()
    updateFieldInsets()
    // Turning plain on tore the overlay down and reset the engine, so on the
    // way back it has nothing to draw until the next edit: hand it the text.
    if wasPlain, !plain, !engine.hasText() {
      feedEngine(caret: -1)
    }
    // Turning it on: the width now comes from the field, not the engine.
    if plain { reportIntrinsicSize() }
  }

  private func textAlignment(for alignment: Alignment) -> NSTextAlignment {
    switch alignment {
    case .auto: return isRTL ? .right : .left
    case .left: return .left
    case .center: return .center
    case .right: return .right
    }
  }

  /// The number pads (number, phone, decimal) have no return key, so a form
  /// chained with `returnKeyType="next"` would stop at its first numeric field.
  /// As React Native's `TextInput` does, a field on one of them with a return
  /// key type set gets a bar above the keyboard with that key: "Next", "Go",
  /// "Done"... It is the return key, submit behaviour and all.
  private func applyReturnAccessory() {
    let pads: [UIKeyboardType] = [.numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad]
    let returnKey = traits.returnKeyType
    let wanted = traits.returnKeyBar && pads.contains(traits.keyboardType) && returnKey != .default
    if !wanted {
      guard returnAccessoryKey != nil else { return }
      returnAccessoryKey = nil
      field.inputAccessoryView = nil
    } else {
      guard returnAccessoryKey != returnKey else { return }
      returnAccessoryKey = returnKey
      let bar = UIToolbar()
      bar.sizeToFit()
      let button = returnKey == .done
        ? UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(returnAccessoryTapped))
        : UIBarButtonItem(title: Self.returnKeyTitle(returnKey), style: .plain, target: self, action: #selector(returnAccessoryTapped))
      bar.items = [UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil), button]
      field.inputAccessoryView = bar
    }
    if didBuildTextView { textView.inputAccessoryView = field.inputAccessoryView }
    if editor.isFirstResponder { editor.reloadInputViews() }
  }

  @objc private func returnAccessoryTapped() {
    handleReturnKey()
  }

  /// The return key's own label, as React Native names it for the same bar.
  private static func returnKeyTitle(_ key: UIReturnKeyType) -> String {
    switch key {
    case .go: return "Go"
    case .next: return "Next"
    case .search: return "Search"
    case .send: return "Send"
    case .route: return "Route"
    case .join: return "Join"
    case .emergencyCall: return "Emergency Call"
    case .continue: return "Continue"
    default: return "Done"
    }
  }

  private func applyKeyboardTraitsForMode() {
    // A mask decides every character, so the keyboard must not second-guess it:
    // autocorrect would fight `shouldChangeCharactersIn` over the replacement.
    if format.mode == .number || format.mode == .mask {
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.spellCheckingType = .no
      field.smartInsertDeleteType = .no
      field.smartQuotesType = .no
      field.smartDashesType = .no
    } else {
      field.autocapitalizationType = traits.autocapitalization
      field.autocorrectionType = traits.autocorrect ? .default : .no
      field.spellCheckingType = traits.spellCheck ? .default : .no
      field.smartInsertDeleteType = .default
      field.smartQuotesType = .default
      field.smartDashesType = .default
    }
    if editor.isFirstResponder {
      editor.reloadInputViews()
    }
  }

  // MARK: - Text flow

  /// Every change to the field's text ends up here: the engine is fed the new
  /// glyph list and the change is reported.
  /// `changed` is false only for the first, unchanged application of the
  /// `text` prop (the engine still needs feeding); a keystroke always changes.
  private func textDidChange(caret: Int, reason: ChangeReason, changed: Bool = true) {
    applyDigitSlots()
    feedEngine(caret: caret)
    if reason != .prop {
      eventCount += 1
      // Worklet callbacks run synchronously on the UI thread, before JS hears of the change.
      if worklets.onChangeText != 0 {
        margelo.nitro.nitroinput.nitroinputworklets.runChangeText(Int32(worklets.onChangeText), std.string(text))
      }
      if worklets.onChangeValue != 0, format.mode == .number {
        margelo.nitro.nitroinput.nitroinputworklets.runChangeValue(Int32(worklets.onChangeValue), value)
      }
    }
    if format.mode == .mask, changed, let onMaskChange {
      // Derived from the settled text so every route reports the same thing:
      // a keystroke, `setText`, a prop change or a transform worklet. Not the
      // untouched text at mount, which Android doesn't report either.
      let result = maskEngine.apply(std.string(text), Int32(text.unicodeScalars.count), true,
                                    format.maskAutocomplete, false)
      onMaskChange(text, String(result.extractedValue), String(result.tailPlaceholder), result.complete)
    }
    if wantsFrameDrawing { layoutFrame(animated: reason != .prop) }
    onTextChange?(text, value, eventCount, reason)
  }

  /// The current selection as code point offsets.
  private func selectionCodePoints() -> (Int, Int) {
    let count = text.unicodeScalars.count
    guard let range = field.selectedTextRange else { return (count, count) }
    let start = Self.codePointOffset(in: text, utf16: field.offset(from: field.beginningOfDocument, to: range.start))
    let end = Self.codePointOffset(in: text, utf16: field.offset(from: field.beginningOfDocument, to: range.end))
    return (start, end)
  }

  private var batchDepth = 0
  private var feedPending = false
  private var feedCaret = -1

  /// Runs `block` with engine feeds coalesced into one at the end, as Android's
  /// `batch` does. A prop commit applies the config and then the text; fed in
  /// between (turning `plain` off feeds the engine), the engine took the still
  /// empty field for its first text, which it shows as is, and animated the
  /// real one in: every reflowing amount slid in on mount.
  func batch(_ block: () -> Void) {
    batchDepth += 1
    block()
    batchDepth -= 1
    if batchDepth == 0, feedPending {
      feedPending = false
      let caret = feedCaret
      feedCaret = -1
      feedEngine(caret: caret)
    }
  }

  /// Hands the engine the current text as glyphs (prefix, body or placeholder,
  /// suffix) with their advance widths and commits it.
  fileprivate func feedEngine(caret: Int) {
    if batchDepth > 0 {
      feedCaret = feedPending && feedCaret == -1 ? -1 : caret
      feedPending = true
      return
    }
    // Plain mode has no overlay to feed: the field draws its own text. Its
    // width still has to reach React for `autoWidth`, and this is the one
    // place every text, font, affix and placeholder change comes through.
    updateGhostLabel()
    guard !traits.plain else { reportIntrinsicSize(); return }
    engine.setReduceMotion(UIAccessibility.isReduceMotionEnabled)
    engine.beginText()
    // `secureTextEntry` masks what the overlay draws: the hidden field keeps
    // the real text (UIKit needs it for editing and autofill), but every glyph
    // the user sees is a bullet.
    let body = traits.secureTextEntry ? InputText.bullets(text) : text
    let showPlaceholder = body.isEmpty && !effectivePlaceholder.isEmpty
    let numberKinds = format.mode == .number
    // The same walk sizes the field before it mounts (InputSizing.swift).
    InputGlyphs.walk(fonts.metrics, format: format, shown: showPlaceholder ? effectivePlaceholder : body,
                     showPlaceholder: showPlaceholder, tail: ghostTail) { scalar, role, placeholder, advance in
      // Number kinds for the text (or the placeholder in its place), never for the kept tail.
      let kind = numberKinds && role == .body && (showPlaceholder || !placeholder) ? formatter.kindOf(scalar.value) : Kind.text
      engine.addGlyph(scalar.value, Self.engineRole(role), kind, Double(advance), placeholder)
    }
    engine.commitText(Int32(caret), CACurrentMediaTime())
    reportIntrinsicSize()
    updateDisplayLinkNeed()
    render()
    updateCaret(restartBlink: true)
  }

  @objc private func fieldEditingChanged() {
    guard !isSettingText else { return }
    if let composition, field.markedTextRange == nil {
      self.composition = nil
      conformCommittedComposition(base: composition.base, start: composition.start)
    }
    // Text mode: the field edited itself; number mode edits never reach here
    // (the delegate applies them and returns false).
    textDidChange(caret: caretCodePointIndex(), reason: .user)
  }

  /// A text-mode composition was committed: cut it to `maxLength` and run the
  /// transform over it now, as a typed edit would have been, keeping the caret
  /// after what was committed.
  private func conformCommittedComposition(base: String, start: Int) {
    guard format.mode == .text else { return }
    let committed = text
    var caret = caretCodePointIndex()
    var newText = Self.truncated(committed, to: format.maxLength)
    caret = min(caret, newText.unicodeScalars.count)
    var selectionEnd = caret
    if worklets.transform != 0 {
      let result = margelo.nitro.nitroinput.nitroinputworklets.runTransform(
        Int32(worklets.transform), std.string(newText), std.string(base), Int32(caret), Int32(caret), Int32(start), Int32(start))
      if result.applied {
        newText = String(result.text)
        let count = newText.unicodeScalars.count
        caret = Int(result.selectionStart) < 0 ? count : min(Int(result.selectionStart), count)
        selectionEnd = min(max(caret, Int(result.selectionEnd)), count)
      }
    }
    guard newText != committed else { return }
    isSettingText = true
    replaceMinimally(in: field, with: newText)
    let from = Self.utf16Offset(in: newText, codePoint: caret)
    let to = Self.utf16Offset(in: newText, codePoint: selectionEnd)
    if let fromPosition = field.position(from: field.beginningOfDocument, offset: from),
       let toPosition = field.position(from: field.beginningOfDocument, offset: to) {
      field.selectedTextRange = field.textRange(from: fromPosition, to: toPosition)
    }
    isSettingText = false
  }

  /// The selection start in code points (the engine's caret index).
  private func caretCodePointIndex() -> Int {
    guard let range = field.selectedTextRange else { return text.unicodeScalars.count }
    let utf16 = field.offset(from: field.beginningOfDocument, to: range.start)
    return Self.codePointOffset(in: text, utf16: utf16)
  }

  // MARK: - Offsets (UTF-16 ↔ code points)

  /// A leading minus, in either the keyboard's spelling or the typographic one.
  static func isSign(_ scalar: Unicode.Scalar) -> Bool { InputText.isSign(scalar) }

  static func codePointOffset(in string: String, utf16 offset: Int) -> Int {
    CodePointOffsets.codePoint(in: string, utf16: offset)
  }

  static func utf16Offset(in string: String, codePoint offset: Int) -> Int {
    CodePointOffsets.utf16(in: string, codePoint: offset)
  }

  // MARK: - Display link

  fileprivate func step(_ link: CADisplayLink) {
    _ = engine.tick(CACurrentMediaTime())
    if pendingSizeReport, !engine.needsFrames() {
      reportIntrinsicSize()
    }
    updateDisplayLinkNeed()
    // `render()` places the caret along with the glyphs; whether it shows is
    // decided by the focus and selection callbacks, never by a frame.
    render()
  }

  private func updateDisplayLinkNeed() {
    if engine.needsFrames() {
      startDisplayLink()
    } else {
      stopDisplayLink()
    }
  }

  private func startDisplayLink() {
    guard displayLink == nil else { return }
    let proxy = DisplayLinkProxy(target: self)
    let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  private func stopDisplayLink() {
    displayLink?.invalidate()
    displayLink = nil
  }

  private final class DisplayLinkProxy: NSObject {
    weak var target: NitroInputView?
    init(target: NitroInputView) { self.target = target }
    @objc func tick(_ link: CADisplayLink) { target?.step(link) }
  }

  // MARK: - Typography helpers

  private func updateFontScale(contentWidth: CGFloat) {
    var scale: CGFloat = 1
    if typography.adjustsFontSizeToFit, bounds.width > 0, contentWidth > bounds.width {
      scale = max(min(1, typography.minimumFontScale), bounds.width / contentWidth)
    }
    fontScale = scale
  }

  /// Dynamic Type multiplier for `allowFontScaling`, capped by `maxFontSizeMultiplier`.
  static func systemFontMultiplier(_ t: Typography) -> CGFloat {
    guard t.allowFontScaling else { return 1 }
    let multiplier = UIFontMetrics(forTextStyle: .body).scaledValue(for: 100) / 100
    if t.maxFontSizeMultiplier > 0 {
      return min(multiplier, t.maxFontSizeMultiplier)
    }
    return multiplier
  }

  static func makeFont(size: CGFloat, weight: CGFloat, family: String?, tabular: Bool = true) -> UIFont {
    let uiWeight = uiWeight(weight)
    let traits: [UIFontDescriptor.TraitKey: Any] = [.weight: uiWeight]
    var base: UIFont
    if let family, !family.isEmpty, let named = UIFont(name: family, size: size) {
      let descriptor = named.fontDescriptor.addingAttributes([.traits: traits])
      base = UIFont(descriptor: descriptor, size: size)
    } else if let family, !family.isEmpty, !UIFont.fontNames(forFamilyName: family).isEmpty {
      let descriptor = UIFontDescriptor(fontAttributes: [.family: family, .traits: traits])
      base = UIFont(descriptor: descriptor, size: size)
    } else {
      base = UIFont.systemFont(ofSize: size, weight: uiWeight)
    }
    // Tabular digits, so a column keeps its width while its digit reflows, unless asked for the font's own.
    let feature: [UIFontDescriptor.FeatureKey: Int] = [
      .type: kNumberSpacingType,
      .selector: tabular ? kMonospacedNumbersSelector : kProportionalNumbersSelector,
    ]
    let descriptor = base.fontDescriptor.addingAttributes([.featureSettings: [feature]])
    return UIFont(descriptor: descriptor, size: size)
  }

  static func uiWeight(_ w: CGFloat) -> UIFont.Weight {
    switch w {
    case ..<150: return .ultraLight
    case ..<250: return .thin
    case ..<350: return .light
    case ..<450: return .regular
    case ..<550: return .medium
    case ..<650: return .semibold
    case ..<750: return .bold
    case ..<850: return .heavy
    default: return .black
    }
  }


  // MARK: - Intrinsic size

  /// One line, or - wrapping - as tall as the text is, capped by
  /// `numberOfLines`. Asking for `numberOfLines` x the line box and getting
  /// exactly that is the contract; the platforms differ on what they measure,
  /// so neither is trusted with it.
  /// The height one line occupies: the explicit `lineHeight` when there is one,
  /// the font's own otherwise.
  private var lineBoxHeight: CGFloat {
    typography.lineHeight > 0 ? typography.lineHeight : fonts.lineHeight
  }

  private func intrinsicHeight() -> CGFloat {
    // A single line is centred in its height; a frame adds its padding (and a filled label's line).
    // `lineHeight` sets a single line's height too, as on Android; it was the
    // font's own line box here whatever the prop said.
    guard traits.multiline else {
      return InputFrameMetrics.singleLineHeight(fonts.metrics.lineBoxHeight, frame: inputFrame, metrics: fonts.metrics)
    }
    let line = lineBoxHeight
    // Only the frame's room is on top of the text. The rest of the text view's
    // inset is `lineBoxPadding`, which is the *first* line's share of the
    // leading - already inside the `lineHeight` each line is billed for.
    let framePadding = frameVerticalInset.top + frameVerticalInset.bottom
    // Before the first layout pass the width is 0, and `sizeThatFits` against
    // it wraps every word onto its own line. `numberOfLines` is the better
    // answer until there is a real width to wrap against.
    guard didBuildTextView, bounds.width > 1 else {
      return framePadding + line * CGFloat(max(1, traits.numberOfLines))
    }
    // `sizeThatFits` reports the insets too, and a loose line box spends its
    // last line's leading on the bottom inset rather than on the line - so the
    // count comes from the text alone, and the height is rebuilt from it.
    let inset = textView.textContainerInset
    let used = textView.sizeThatFits(CGSize(width: max(1, bounds.width),
                                            height: .greatestFiniteMagnitude)).height
      - inset.top - inset.bottom
    let lines = max(1, Int((used / line).rounded(.up)))
    // `numberOfLines` pins the box, it does not cap a growing one: asking for
    // n lines and getting exactly n is the contract, and it is what Android's
    // `intrinsicHeightPx` reports.
    let capped = traits.numberOfLines > 0 ? traits.numberOfLines : lines
    return framePadding + line * CGFloat(capped)
  }

  /// The width the content asks for: the engine's layout in reflow mode; in
  /// plain mode, which never feeds the engine, the text (or the placeholder)
  /// and the affixes measured with the same fonts the field draws them in.
  /// Plain mode has no overlay to draw `keepPlaceholder`'s tail, so it is a
  /// label pinned inside the field to where the field's own text ends, in the
  /// same font and kerning and the placeholder colour.
  private lazy var ghostLabel: UILabel = {
    let label = UILabel()
    label.isUserInteractionEnabled = false
    label.isAccessibilityElement = false
    label.lineBreakMode = .byClipping
    return label
  }()

  private func updateGhostLabel() {
    let tail = traits.plain ? ghostTail : ""
    guard !tail.isEmpty, !isRTL else {
      if ghostLabel.superview != nil { ghostLabel.isHidden = true }
      return
    }
    if ghostLabel.superview !== field { field.addSubview(ghostLabel) }
    var attributes = field.defaultTextAttributes
    attributes[.foregroundColor] = typography.placeholderColor.resolvedColor(with: traitCollection)
    // A first slotted digit's half-room before it moves the label instead (`InputMetrics.slotted`).
    let slotted = fonts.metrics.slotted(tail, attributes: attributes, lead: true)
    ghostLabel.attributedText = slotted?.string ?? NSAttributedString(string: tail, attributes: attributes)
    let lead = slotted?.lead ?? 0
    let box = field.textRect(forBounds: field.bounds)
    let typed = fonts.width(of: text, role: .body) + fonts.bodySpacing * CGFloat(text.unicodeScalars.count)
    let tailWidth = fonts.width(of: tail, role: .body) + fonts.bodySpacing * CGFloat(tail.unicodeScalars.count)
    // Where UIKit starts the text: the box's leading edge, or centred / right
    // aligned without the tail - the tail then trails off the typed text.
    let start: CGFloat
    switch field.textAlignment {
    case .center: start = box.midX - typed / 2
    case .right: start = box.maxX - typed
    default: start = box.minX
    }
    let end = start + typed
    // Text wider than the box scrolls inside the field; the tail has no place then.
    ghostLabel.isHidden = typed > box.width
    ghostLabel.frame = CGRect(x: end + lead, y: box.minY, width: min(tailWidth - lead + 1, max(0, box.maxX - end - lead)),
                              height: box.height)
  }

  private func contentWidth() -> CGFloat {
    guard traits.plain else { return CGFloat(engine.targetWidth()) }
    return InputSizing.plainWidth(fonts.metrics, format: format, text: text, hint: effectivePlaceholder, tail: ghostTail,
                                  secure: traits.secureTextEntry)
  }

  private func reportIntrinsicSize() {
    // The same rounding as the measure that sized the field before it mounted.
    let size = InputSizing.reported(width: InputFrameMetrics.width(content: contentWidth(), frame: inputFrame, metrics: fonts.metrics),
                                    height: intrinsicHeight())
    guard abs(size.width - lastReportedSize.width) > 0.01 || abs(size.height - lastReportedSize.height) > 0.01 else {
      pendingSizeReport = false
      return
    }
    // Growing: report right away so React widens the box before the new glyph
    // has fully arrived (the view is not clipped meanwhile). Shrinking mid-reflow:
    // keep the wider box until the reflow has finished, otherwise
    // adjustsFontSizeToFit would squeeze the moving glyphs into the smaller box.
    if lastReportedSize != .zero, size.width < lastReportedSize.width, engine.isAnimating() {
      pendingSizeReport = true
      return
    }
    pendingSizeReport = false
    lastReportedSize = size
    onIntrinsicSizeChange?(size)
  }

  // MARK: - Rendering

  private func clearGlyphLayers() {
    for entry in glyphLayers.values {
      entry.layer.removeFromSuperlayer()
    }
    glyphLayers = [:]
  }

  private static func glyphRole(_ role: Int32) -> GlyphRole {
    switch role {
    case Role.prefix: return .prefix
    case Role.suffix: return .suffix
    default: return .body
    }
  }

  private static func glyphText(_ character: UInt32) -> String {
    guard let scalar = Unicode.Scalar(character) else { return " " }
    return String(scalar)
  }

  private func contentPlacement(total: CGFloat, lineHeight: CGFloat) -> (origin: CGPoint, scale: CGFloat) {
    let fit = fontScale
    let shown = total * fit
    // An outlined or filled frame reserves room at the sides for its stroke
    // and at the top for the floated label; the glyphs lay out inside that.
    let side = frameSideInset
    let top = frameTopInset
    let boxWidth = max(0, bounds.width - side * 2)
    let originX: CGFloat
    if boxWidth > 0, shown > boxWidth + 0.5 {
      // Wider than the view (no shrink-to-fit, or its floor reached): scroll
      // horizontally so the caret stays in view while editing; at rest show
      // the start (the end for right-aligned content).
      let maxScroll = shown - boxWidth
      if field.isFirstResponder {
        let margin: CGFloat = 2
        let caretOnScreen = CGFloat(engine.caretX(caretBodyIndex())) * fit - scrollX
        if caretOnScreen > boxWidth - margin {
          scrollX += caretOnScreen - (boxWidth - margin)
        } else if caretOnScreen < margin {
          scrollX -= margin - caretOnScreen
        }
      } else {
        scrollX = resolvedAlignment == .right ? maxScroll : 0
      }
      scrollX = min(max(0, scrollX), maxScroll)
      originX = side - scrollX
    } else {
      scrollX = 0
      switch resolvedAlignment {
      case .auto, .left: originX = side
      case .center: originX = side + (boxWidth - shown) / 2
      case .right: originX = side + boxWidth - shown
      }
    }
    let originY = top + (bounds.height - top - lineHeight * fit) / 2
    return (CGPoint(x: originX, y: originY), fit)
  }

  /// Whether the content is wider than the view, so a caret move may need to scroll it.
  private var contentOverflows: Bool {
    bounds.width > 0 && CGFloat(engine.contentWidth()) * fontScale > bounds.width + 0.5
  }

  private func render() {
    guard !traits.plain else { return }
    let fonts = self.fonts
    let lineHeight = fonts.lineHeight
    let contentWidth = CGFloat(engine.contentWidth())
    updateFontScale(contentWidth: contentWidth)
    placement = contentPlacement(total: contentWidth, lineHeight: lineHeight)

    // No explicit transaction: the layers are quiet (no implicit animations),
    // and one of its own was a commit to the render server per frame.
    let contentBounds = CGRect(x: 0, y: 0, width: max(contentWidth, 1), height: lineHeight)
    if contentLayer.bounds != contentBounds { contentLayer.bounds = contentBounds }
    if contentLayer.position != placement.origin { contentLayer.position = placement.origin }
    let contentTransform = placement.scale == 1 ? CATransform3DIdentity : CATransform3DMakeScale(placement.scale, placement.scale, 1)
    if !CATransform3DEqualToTransform(contentLayer.transform, contentTransform) { contentLayer.transform = contentTransform }

    // The clip box extends one line height to each side so glyphs at the edges
    // are not cut while they slide, and a soft band (0.15 em, Torph's) above and
    // below the line box: the box itself stays fully opaque (a comma's tail
    // reaches its bottom edge), glyphs dissolve in the bands as they pass through.
    // When the content is wider than the view it is clipped to the view's
    // edges instead (scrolled like a UITextField), in content coordinates.
    // The numeric effect's glyphs are not cut at all, as SwiftUI's are not: a
    // swap travels and blurs past the line box, and the characters leaving a
    // shrinking value fade where they stood, well past its new width. The box
    // reaches every glyph and the swap's offset plus its blur, with no band.
    let numericSwap = timing.effect == 3
    let band = numericSwap
      ? lineHeight * CGFloat(0.34 + 3 * FontSet.numericBlur) + 1
      : min(lineHeight / 3, 0.15 * fonts.body.pointSize)
    var clipLeft: CGFloat
    var clipRight: CGFloat
    if scrollX > 0 || (bounds.width > 0 && contentWidth * placement.scale > bounds.width + 0.5) {
      clipLeft = scrollX / max(placement.scale, 0.0001)
      clipRight = (scrollX + bounds.width) / max(placement.scale, 0.0001)
    } else {
      clipLeft = -lineHeight
      clipRight = max(contentWidth, 1) + lineHeight
      if numericSwap {
        for i in 0..<Int(engine.glyphCount()) {
          let g = engine.glyphAt(Int32(i))
          clipLeft = min(clipLeft, CGFloat(g.x) - lineHeight)
          clipRight = max(clipRight, CGFloat(g.x + g.width) + lineHeight)
        }
      }
    }
    let pad = -clipLeft
    let clipFrame = CGRect(x: clipLeft, y: -band, width: max(clipRight - clipLeft, 1), height: lineHeight + 2 * band)
    if clipLayer.frame != clipFrame {
      clipLayer.frame = clipFrame
      edgeMask.frame = clipLayer.bounds
    }
    let fade = numericSwap ? 0 : band / max(lineHeight + 2 * band, 1)
    if fade != edgeFade {
      edgeMask.locations = [0, NSNumber(value: Double(fade)), NSNumber(value: Double(1 - fade)), 1]
      edgeFade = fade
    }

    // A frame allocates nothing once every glyph has its layer: each entry is
    // stamped with this pass's generation rather than collected into a set,
    // and only a pass that has more layers than the engine has glyphs goes
    // looking for the ones that left.
    renderGeneration &+= 1
    let generation = renderGeneration
    let count = Int(engine.glyphCount())
    for i in 0..<count {
      let g = engine.glyphAt(Int32(i))
      let index: Dictionary<Int64, GlyphEntry>.Index
      if let existing = glyphLayers.index(forKey: g.id) {
        index = existing
        glyphLayers.values[index].generation = generation
      } else {
        let role = Self.glyphRole(g.role)
        let text = Self.glyphText(g.character)
        let glyphLayer = QuietLayer()
        glyphLayer.contentsScale = fonts.renderScale
        var size = CGSize.zero
        if let image = fonts.image(text, role: role, placeholder: g.placeholder) {
          glyphLayer.contents = image.cgImage
          glyphLayer.bounds = CGRect(origin: .zero, size: image.size)
          size = image.size
        }
        clipLayer.addSublayer(glyphLayer)
        glyphLayers[g.id] = GlyphEntry(layer: glyphLayer, topOffset: fonts.top(for: role, text: text, lineTop: 0),
                                       leftInset: fonts.metrics.inset(of: text, role: role), generation: generation,
                                       size: size, text: text, role: role, placeholder: g.placeholder)
        index = glyphLayers.index(forKey: g.id)!
      }
      let entry = glyphLayers.values[index]
      let glyphLayer = entry.layer
      let size = entry.size
      // The numeric effect's blur, stepped: each step is rasterized once.
      let blurStep = g.blur > 0.001 ? min(FontSet.numericBlurSteps, Int(ceil(g.blur * Double(FontSet.numericBlurSteps)))) : 0
      if blurStep != entry.blurStep {
        let image = blurStep > 0
          ? fonts.blurredImage(entry.text, role: entry.role, placeholder: entry.placeholder, step: blurStep)
          : fonts.image(entry.text, role: entry.role, placeholder: entry.placeholder)
        if let image {
          glyphLayer.contents = image.cgImage
          glyphLayer.bounds = CGRect(origin: .zero, size: image.size)
        }
        glyphLayers.values[index].blurStep = blurStep
      }
      let top = band + entry.topOffset + CGFloat(g.y) * lineHeight
      let position = CGPoint(x: pad + CGFloat(g.x) + entry.leftInset + size.width / 2, y: top + size.height / 2)
      if position != entry.position {
        glyphLayer.position = position
        glyphLayers.values[index].position = position
      }
      let opacity = Float(min(1, max(0, g.opacity)))
      if opacity != entry.opacity {
        glyphLayer.opacity = opacity
        glyphLayers.values[index].opacity = opacity
      }
      let scale = abs(CGFloat(g.scale) - 1) < 0.0001 ? 1 : CGFloat(g.scale)
      if scale != entry.scale {
        glyphLayer.transform = scale == 1 ? CATransform3DIdentity : CATransform3DMakeScale(scale, scale, 1)
        glyphLayers.values[index].scale = scale
      }
    }
    if glyphLayers.count != count {
      // Collecting the leavers allocates, but only on the frame they leave.
      let gone = glyphLayers.filter { $0.value.generation != generation }
      for (id, entry) in gone {
        entry.layer.removeFromSuperlayer()
        glyphLayers[id] = nil
      }
    }
    positionCaret()
  }

  // MARK: - Caret

  /// Whether our caret should be drawn: focused, not hidden, empty selection.
  private var wantsCaret: Bool {
    guard field.isFirstResponder, !traits.caretHidden else { return false }
    guard let range = field.selectedTextRange else { return false }
    return range.isEmpty
  }

  private func caretBodyIndex() -> Int32 {
    let index = caretCodePointIndex()
    return Int32(min(max(0, index), Int(engine.bodyCount())))
  }

  private func positionCaret() {
    let lineHeight = fonts.lineHeight
    let height = lineHeight * 0.9
    let x = CGFloat(engine.caretX(caretBodyIndex()))
    let caretBounds = CGRect(x: 0, y: 0, width: 2, height: height)
    if caretLayer.bounds != caretBounds { caretLayer.bounds = caretBounds }
    let caretPosition = CGPoint(x: x, y: lineHeight / 2)
    if caretLayer.position != caretPosition { caretLayer.position = caretPosition }
  }

  fileprivate func updateCaret(restartBlink: Bool = false) {
    // The system caret is the real one in plain mode.
    guard !traits.plain else { return }
    let visible = wantsCaret
    caretLayer.backgroundColor = (traits.caretColor ?? tintColor ?? .systemBlue).resolvedColor(with: traitCollection).cgColor
    positionCaret()
    caretLayer.isHidden = !visible
    if visible {
      if restartBlink || caretLayer.animation(forKey: "blink") == nil {
        startBlink()
      }
    } else {
      stopBlink()
    }
  }

  private func startBlink() {
    caretLayer.removeAnimation(forKey: "blink")
    let blink = CAKeyframeAnimation(keyPath: "opacity")
    blink.values = [1, 1, 0, 0]
    blink.keyTimes = [0, 0.5, 0.5, 1]
    blink.duration = 1
    blink.repeatCount = .infinity
    blink.calculationMode = .discrete
    // Stay solid for a moment after the caret moved, like the system caret.
    blink.beginTime = CACurrentMediaTime() + 0.35
    blink.fillMode = .backwards
    caretLayer.add(blink, forKey: "blink")
  }

  private func stopBlink() {
    caretLayer.removeAnimation(forKey: "blink")
  }

  // MARK: - Tap → caret

  /// The text position nearest to `point` (in this view's coordinates), going
  /// through the engine's glyph boundaries so taps stay right while the content
  /// is scaled or mid-reflow. `nil` when there is no overlay: a plain field
  /// draws its own text, and the engine holds no glyphs for it, so UIKit's own
  /// mapping is the right one. (Going through the engine there found a single
  /// boundary and put every tap at index 0.)
  fileprivate func closestTextPosition(to point: CGPoint) -> UITextPosition? {
    guard !traits.plain, engine.hasText() else { return nil }
    let bodyCount = Int(engine.bodyCount())
    let textCount = text.unicodeScalars.count
    let resting = restingPlacement()
    let contentX = (point.x - resting.origin.x) / max(resting.scale, 0.0001)
    var best = 0
    var bestDistance = CGFloat.greatestFiniteMagnitude
    for index in 0...bodyCount {
      let distance = abs(CGFloat(engine.restingCaretX(Int32(index))) - contentX)
      if distance < bestDistance {
        bestDistance = distance
        best = index
      }
    }
    let codePoint = min(best, textCount)
    let utf16 = Self.utf16Offset(in: text, codePoint: codePoint)
    return field.position(from: field.beginningOfDocument, offset: utf16)
  }

  /// The line box between two text offsets (UTF-16, as `UITextInput` counts
  /// them) where the overlay draws them, in this view's coordinates: a
  /// selection's highlight, a caret's rect, the edit menu's anchor. `nil`
  /// without the overlay, where the field's own geometry is the drawn one.
  ///
  /// The hidden field lays its text out at the full font size, from its own
  /// edge; the overlay may shrink it (`shrinkToFit`), centre it, or reflow it.
  /// Selection drawn from the field's geometry sat beside the glyphs.
  fileprivate func overlayRect(fromUTF16 start: Int, toUTF16 end: Int) -> CGRect? {
    guard !traits.plain, engine.hasText() else { return nil }
    let bodyCount = Int(engine.bodyCount())
    let resting = restingPlacement()
    func x(_ utf16: Int) -> CGFloat {
      let index = min(max(0, Self.codePointOffset(in: text, utf16: utf16)), bodyCount)
      return resting.origin.x + CGFloat(engine.restingCaretX(Int32(index))) * resting.scale
    }
    let x0 = x(start)
    let x1 = x(end)
    return CGRect(
      x: min(x0, x1), y: resting.origin.y,
      width: abs(x1 - x0), height: fonts.lineHeight * resting.scale
    )
  }

  /// Where the content sits once the current reflow settles: what a tap, the
  /// caret rect and the selection go by, so a tap while the glyphs are still
  /// moving lands on the glyph that will be there (`placement` follows the
  /// animation). Content wider than the view keeps its current scroll.
  private func restingPlacement() -> (origin: CGPoint, scale: CGFloat) {
    let total = CGFloat(engine.targetWidth())
    var fit: CGFloat = 1
    if typography.adjustsFontSizeToFit, bounds.width > 0, total > bounds.width {
      fit = max(min(1, typography.minimumFontScale), bounds.width / total)
    }
    let shown = total * fit
    let side = frameSideInset
    let top = frameTopInset
    let boxWidth = max(0, bounds.width - side * 2)
    let originX: CGFloat
    if boxWidth > 0, shown > boxWidth + 0.5 {
      originX = side - scrollX
    } else {
      switch resolvedAlignment {
      case .auto, .left: originX = side
      case .center: originX = side + (boxWidth - shown) / 2
      case .right: originX = side + boxWidth - shown
      }
    }
    let originY = top + (bounds.height - top - fonts.lineHeight * fit) / 2
    return (CGPoint(x: originX, y: originY), fit)
  }

  // MARK: - Hidden field

  /// The system field: invisible text, no caret, our insets, our hit mapping.
  /**
   A `UITextField` cannot wrap - there is no flag for it - so a multiline field
   is a `UITextView` instead, the same split React Native makes between
   `RCTUITextField` and `RCTUITextView`. It is created only when it is needed
   and the single-line path is left exactly as it was.

   `UITextView` has no placeholder of its own, so this draws one.
   */
  fileprivate final class HiddenTextView: UITextView {
    weak var owner: NitroInputView?

    override func becomeFirstResponder() -> Bool {
      if owner?.deferFocusWhileTransitioning() == true { return false }
      if let other = delegate as? NitroInputView, other !== owner { delegate = owner }
      return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
      if owner?.keepsFocusThroughTransition() == true { return false }
      return super.resignFirstResponder()
    }
    var placeholder: String = "" { didSet { setNeedsDisplay() } }
    var placeholderColor: UIColor = .placeholderText { didSet { setNeedsDisplay() } }

    var showSoftInputOnFocus: Bool = true {
      didSet {
        guard showSoftInputOnFocus != oldValue else { return }
        inputView = showSoftInputOnFocus ? nil : UIView(frame: .zero)
        if isFirstResponder { reloadInputViews() }
      }
    }

    override var text: String! {
      didSet { setNeedsDisplay() }
    }

    override func caretRect(for position: UITextPosition) -> CGRect {
      let rect = super.caretRect(for: position)
      guard hidesNativeCaret else { return rect }
      // Zero width hides it; the full height is what keyboard-controller
      // scrolls to (the caret's bottom edge), so the whole line clears the
      // keyboard rather than only its top.
      return CGRect(x: rect.minX, y: rect.minY, width: 0, height: rect.height)
    }

    var hidesNativeCaret = false {
      didSet {
        guard hidesNativeCaret != oldValue else { return }
        setNeedsDisplay()
        SystemCaret.apply(hidden: hidesNativeCaret, in: self)
      }
    }

    // UIKit builds the selection display when the view first takes focus, and
    // can rebuild it; hide its caret again whenever it may be new.
    override func layoutSubviews() {
      super.layoutSubviews()
      if hidesNativeCaret { SystemCaret.apply(hidden: true, in: self) }
    }

    /// Set while a paste is applied: a pasted line break is text and goes in,
    /// only the return key's is taken as one (`shouldChangeTextIn`).
    private(set) var isPasting = false

    override func paste(_ sender: Any?) {
      isPasting = true
      super.paste(sender)
      isPasting = false
    }

    /// The placeholder sits exactly where the first line of text will, so it
    /// has to respect the same container inset and line fragment padding.
    override func draw(_ rect: CGRect) {
      super.draw(rect)
      guard text.isEmpty, !placeholder.isEmpty else { return }
      var attributes: [NSAttributedString.Key: Any] = [
        .font: font ?? UIFont.systemFont(ofSize: UIFont.systemFontSize),
        .foregroundColor: placeholderColor,
      ]
      if let style = typingAttributes[.paragraphStyle] { attributes[.paragraphStyle] = style }
      if let offset = typingAttributes[.baselineOffset] { attributes[.baselineOffset] = offset }
      let origin = CGPoint(
        x: textContainerInset.left + textContainer.lineFragmentPadding,
        y: textContainerInset.top
      )
      let width = bounds.width - origin.x - textContainerInset.right - textContainer.lineFragmentPadding
      (placeholder as NSString).draw(
        in: CGRect(x: origin.x, y: origin.y, width: max(0, width), height: bounds.height - origin.y),
        withAttributes: attributes
      )
    }
  }

  fileprivate final class HiddenTextField: UITextField {
    weak var owner: NitroInputView?

    /// keyboard-controller swaps a proxy delegate into the focused field and
    /// writes the "original" back when focus moves on. When one field takes the
    /// keyboard from another and loses it again within the same transition (an
    /// `autoFocus` field on a pushed screen, which the push's own `endEditing`
    /// then resigns), it can write the other field's delegate back into this
    /// one. Every edit then goes to the other field - a number field rejects the
    /// letters - and this field, focused, takes no typing. A field is only ever
    /// its own owner's, so put that back before editing starts.
    override func becomeFirstResponder() -> Bool {
      if owner?.deferFocusWhileTransitioning() == true { return false }
      if let other = delegate as? NitroInputView, other !== owner { delegate = owner }
      return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
      if owner?.keepsFocusThroughTransition() == true { return false }
      return super.resignFirstResponder()
    }
    var leftInset: CGFloat = 0
    var rightInset: CGFloat = 0
    /// Room for a floated label sitting on the top edge.
    var topInset: CGFloat = 0
    /// `showSoftInputOnFocus: false` keeps focus and the caret but shows no
    /// keyboard, for a field driven by an in-app keypad.
    var showSoftInputOnFocus: Bool = true {
      didSet {
        guard showSoftInputOnFocus != oldValue else { return }
        // An empty input view is how UIKit is told "no keyboard".
        inputView = showSoftInputOnFocus ? nil : UIView(frame: .zero)
        if isFirstResponder { reloadInputViews() }
      }
    }
    /// `contextMenuHidden`: suppresses the Cut/Copy/Paste menu.
    var contextMenuHidden: Bool = false
    /// The reflow overlay draws its own caret, so the field's is collapsed away.
    /// In `plain` mode there is no overlay and the system caret is the caret.
    var hidesNativeCaret: Bool = true {
      didSet {
        guard hidesNativeCaret != oldValue else { return }
        SystemCaret.apply(hidden: hidesNativeCaret, in: self)
      }
    }

    // UIKit builds the selection display when the field first takes focus, and
    // can rebuild it; hide its caret again whenever it may be new.
    override func layoutSubviews() {
      super.layoutSubviews()
      if hidesNativeCaret { SystemCaret.apply(hidden: true, in: self) }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
      if contextMenuHidden { return false }
      return super.canPerformAction(action, withSender: sender)
    }

    /// UIKit's paste controller puts the selection back where the pasted text
    /// would have ended *if it had inserted it*, which after a declined
    /// (formatted, transformed) edit is the pre-paste caret. Apply pasted
    /// text through the same path as a keystroke instead.
    override func paste(_ sender: Any?) {
      guard let owner, let string = UIPasteboard.general.string, let range = selectedTextRange else {
        return super.paste(sender)
      }
      let location = offset(from: beginningOfDocument, to: range.start)
      let length = offset(from: range.start, to: range.end)
      let nsRange = NSRange(location: location, length: length)
      if owner.textField(self, shouldChangeCharactersIn: nsRange, replacementString: string) {
        replace(range, withText: string)
      }
    }

    override func caretRect(for position: UITextPosition) -> CGRect {
      var rect = super.caretRect(for: position)
      // Where the overlay draws the caret, so the loupe, the edit menu (a tap
      // on the caret) and a handle drag start from the drawn glyphs.
      if let drawn = overlayRect(from: position, to: position) {
        rect = CGRect(x: drawn.minX, y: drawn.minY, width: rect.width, height: drawn.height)
      }
      // From iOS 17 the caret is hidden by its cursor view (`SystemCaret`), and
      // UIKit decides whether a tap is on the caret (which opens the edit
      // menu) from this rect: it keeps its width there.
      guard hidesNativeCaret, !SystemCaret.hidesCursorView else { return rect }
      // Zero width hides it; the full height is what keyboard-controller
      // scrolls to (the caret's bottom edge), so the whole line clears the
      // keyboard rather than only its top.
      return CGRect(x: rect.minX, y: rect.minY, width: 0, height: rect.height)
    }

    // The selection highlight, its handles and the edit menu are placed from
    // these: on the overlay's glyphs, not the hidden text.
    override func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
      guard let drawn = overlayRect(from: range.start, to: range.end) else {
        return super.selectionRects(for: range)
      }
      return [OverlaySelectionRect(rect: drawn)]
    }

    override func firstRect(for range: UITextRange) -> CGRect {
      overlayRect(from: range.start, to: range.end) ?? super.firstRect(for: range)
    }

    /// `owner.overlayRect` for two positions, in `textInputView`'s coordinates
    /// (the internal text canvas, which scrolls on its own), as `UITextInput`
    /// geometry is.
    private func overlayRect(from start: UITextPosition, to end: UITextPosition) -> CGRect? {
      guard let owner,
            let rect = owner.overlayRect(
              fromUTF16: offset(from: beginningOfDocument, to: start),
              toUTF16: offset(from: beginningOfDocument, to: end)
            ) else { return nil }
      return owner.convert(rect, to: textInputView)
    }

    override func textRect(forBounds bounds: CGRect) -> CGRect {
      insetRect(super.textRect(forBounds: bounds))
    }

    override func editingRect(forBounds bounds: CGRect) -> CGRect {
      insetRect(super.editingRect(forBounds: bounds))
    }

    override func placeholderRect(forBounds bounds: CGRect) -> CGRect {
      // NOT `super.placeholderRect` - UIKit derives that from `textRect`,
      // which is overridden above and has already applied the insets, so
      // insetting its result applies them a second time. The placeholder was
      // landing at twice the left inset (and, on the filled variant, twice the
      // top one). It belongs in the text's own rect.
      insetRect(super.textRect(forBounds: bounds))
    }

    // The affix accessories are laid out by UIKit, which knows nothing about
    // our insets - so a prefix sat on top of the frame's stroke instead of
    // starting where the text does. `insetRect` cannot be reused here: it also
    // trims the width, and these are sized to their own content.
    override func leftViewRect(forBounds bounds: CGRect) -> CGRect {
      var r = super.leftViewRect(forBounds: bounds)
      r.origin.x += leftInset
      // `insetRect` moves the text's centre by half the top inset; the affix
      // has to travel with it or it sits above its own text.
      r.origin.y += topInset / 2
      return r
    }

    override func rightViewRect(forBounds bounds: CGRect) -> CGRect {
      var r = super.rightViewRect(forBounds: bounds)
      r.origin.x -= rightInset
      r.origin.y += topInset / 2
      return r
    }

    private func insetRect(_ rect: CGRect) -> CGRect {
      var r = rect
      // UIKit lays the text rect out *after* the accessories, using
      // `leftViewRect` / `rightViewRect` - which are overridden above and
      // already apply the insets. Adding them again on this side would double
      // them, which is exactly what `placeholderRect` used to do. So the inset
      // is ours to apply only on the edges with no accessory.
      let leading = leftView == nil ? leftInset : 0
      let trailing = rightView == nil ? rightInset : 0
      r.origin.x += leading
      r.size.width = max(0, r.size.width - leading - trailing)
      r.origin.y += topInset
      r.size.height = max(0, r.size.height - topInset)
      return r
    }

    // UITextInput geometry is in `textInputView`'s coordinates: for a
    // UITextField that is its internal text canvas, which scrolls on its own
    // once the text is wider than the field, so convert from there.
    override func closestPosition(to point: CGPoint) -> UITextPosition? {
      if let owner, let position = owner.closestTextPosition(to: textInputView.convert(point, to: owner)) {
        return position
      }
      return super.closestPosition(to: point)
    }

    override func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
      guard let owner, let position = owner.closestTextPosition(to: textInputView.convert(point, to: owner)) else {
        return super.closestPosition(to: point, within: range)
      }
      if compare(position, to: range.start) == .orderedAscending { return range.start }
      if compare(position, to: range.end) == .orderedDescending { return range.end }
      return position
    }
  }
}

// MARK: - Overlay selection

/// One line of selection, where the overlay draws it (see `overlayRect`).
private final class OverlaySelectionRect: UITextSelectionRect {
  private let drawn: CGRect
  init(rect: CGRect) { drawn = rect }
  override var rect: CGRect { drawn }
  override var writingDirection: NSWritingDirection { .natural }
  override var containsStart: Bool { true }
  override var containsEnd: Bool { true }
  override var isVertical: Bool { false }
}

// MARK: - System caret

/// Hides UIKit's own caret on a text input while keeping its selection.
///
/// Before iOS 17 a zero-width `caretRect(for:)` was enough. From iOS 17 UIKit
/// draws the caret with `UITextSelectionDisplayInteraction.cursorView`, which
/// right after an edit is laid out at the new caret position before (or without)
/// asking `caretRect(for:)`: for about 0.1 s after every keystroke the system
/// caret showed in the field's `tintColor`, beside the overlay's own caret.
/// Swapping the interaction's cursor view for one that draws nothing hides the
/// caret on every path, and leaves the highlight and handles (the selection)
/// alone - unlike clearing `tintColor`, which would hide those too.
fileprivate enum SystemCaret {
  /// Whether `apply` can hide the caret (iOS 17+, where UIKit draws it with a cursor view).
  static var hidesCursorView: Bool {
    if #available(iOS 17.0, *) { return true }
    return false
  }

  static func apply(hidden: Bool, in view: UIView) {
    guard #available(iOS 17.0, *) else { return }
    guard let interaction = displayInteraction(in: view, depth: 0) else { return }
    let current = interaction.cursorView
    if hidden {
      guard !(current is NoCursorView) else { return }
      interaction.cursorView = NoCursorView(original: current)
    } else if let blank = current as? NoCursorView {
      interaction.cursorView = blank.original
    }
  }

  @available(iOS 17.0, *)
  private static func displayInteraction(in view: UIView, depth: Int) -> UITextSelectionDisplayInteraction? {
    for interaction in view.interactions {
      if let display = interaction as? UITextSelectionDisplayInteraction { return display }
    }
    // It can sit on an internal subview rather than the input itself.
    guard depth < 3 else { return nil }
    for subview in view.subviews {
      if let found = displayInteraction(in: subview, depth: depth + 1) { return found }
    }
    return nil
  }

  /// A cursor view with nothing to draw. Keeps the real one to hand back when
  /// the system caret is wanted again (`plain`, `caretHidden` off).
  @available(iOS 17.0, *)
  private final class NoCursorView: UIView, UITextCursorView {
    let original: UIView & UITextCursorView
    var isBlinking = false

    init(original: UIView & UITextCursorView) {
      self.original = original
      super.init(frame: .zero)
      // Not hidden: UIKit reads a hidden cursor as no caret at all (no edit
      // menu from a tap on it). It has no background and no content, so there
      // is nothing to see.
      isUserInteractionEnabled = false
      backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func resetBlinkAnimation() {}
  }
}

// MARK: - Misrouted delegate callbacks

extension NitroInputView {
  /// The view a delegate callback really belongs to, when it is not this one.
  ///
  /// react-native-keyboard-controller wraps the focused field's delegate in one
  /// composite it shares between every input, and that composite forwards to
  /// whichever delegate it stored last. When focus moves on faster than it
  /// re-wraps (an `autoFocus` field on a pushed screen), a field's callbacks
  /// can arrive here, at another field's view
  /// (kirillzyusko/react-native-keyboard-controller#1588). Answering them as
  /// ours would filter the typing through this field's rules and apply it to
  /// this field's text: the focused field would take no typing at all. So
  /// they go to the field's own view instead.
  fileprivate func rightfulOwner(of input: UIView) -> NitroInputView? {
    if input === field || input === editor { return nil }
    let owner = (input as? HiddenTextField)?.owner ?? (input as? HiddenTextView)?.owner
    return owner === self ? nil : owner
  }
}

// MARK: - UITextViewDelegate

extension NitroInputView: UITextViewDelegate {
  func textViewDidBeginEditing(_ textView: UITextView) {
    if let owner = rightfulOwner(of: textView) { return owner.textViewDidBeginEditing(textView) }
    textFieldDidBeginEditing(field)
  }

  func textViewDidEndEditing(_ textView: UITextView) {
    if let owner = rightfulOwner(of: textView) { return owner.textViewDidEndEditing(textView) }
    textFieldDidEndEditing(field)
  }

  func textViewDidChange(_ textView: UITextView) {
    if let owner = rightfulOwner(of: textView) { return owner.textViewDidChange(textView) }
    // Typing does not go through `text`'s setter, so the drawn placeholder
    // would stay under the first characters typed.
    textView.setNeedsDisplay()
    // The text view owns the text here. `setText` runs it through the
    // formatter, which is single-line by definition, so the multiline path
    // reports what the view already holds instead.
    guard !isSettingText else { return }
    eventCount += 1
    // Typing changes how many lines there are, so the height follows it.
    reportIntrinsicSize()
    if wantsFrameDrawing { layoutFrame(animated: true) }
    onTextChange?(text, Double.nan, eventCount, .user)
  }

  func textViewDidChangeSelection(_ textView: UITextView) {
    if let owner = rightfulOwner(of: textView) { return owner.textViewDidChangeSelection(textView) }
    guard !isSettingText else { return }
    reportSelection()
  }

  func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
    if let owner = rightfulOwner(of: textView) {
      return owner.textView(textView, shouldChangeTextIn: range, replacementText: text)
    }
    // The return key arrives as a lone line break. Only that one is the key:
    // a pasted line break is text, and goes in whatever the submit behaviour.
    guard text == "\n", (textView as? HiddenTextView)?.isPasting != true else { return true }
    // `newline` is the one behaviour that inserts it.
    return !handleReturnKey()
  }
}

// MARK: - UITextFieldDelegate

extension NitroInputView: UITextFieldDelegate {

  func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
    if let owner = rightfulOwner(of: textField) {
      return owner.textField(textField, shouldChangeCharactersIn: range, replacementString: string)
    }
    // Like React Native's `onKeyPress`: fires before the text changes, with
    // 'Backspace' for a deletion and the inserted string otherwise.
    if worklets.onKeyPress != 0 {
      margelo.nitro.nitroinput.nitroinputworklets.runKeyPress(Int32(worklets.onKeyPress), std.string(string.isEmpty ? "Backspace" : string))
    }
    if let onKeyPress {
      onKeyPress(string.isEmpty ? "Backspace" : string)
    }
    let current = text
    let start = Self.codePointOffset(in: current, utf16: range.location)
    let end = Self.codePointOffset(in: current, utf16: range.location + range.length)
    var newText: String
    var caret: Int
    switch format.mode {
    case .number:
      // Run the edit through the formatter and apply the result ourselves, so
      // the field never shows an unformatted frame.
      let edit = formatter.applyEdit(std.string(current), Int32(start), Int32(end), std.string(string))
      guard edit.accepted else { return false }
      newText = String(edit.text)
      caret = Int(edit.caret)
    case .mask:
      // The mask owns the whole edit: it decides what the text and caret become.
      let result = maskEngine.applyEdit(std.string(current), Int32(start), Int32(end), std.string(string),
                                        format.maskAutocomplete, format.maskAutoSkip)
      newText = String(result.formattedText)
      caret = Int(result.caret)
    case .text:
      // Without a transform or a length limit the field edits itself (keeps
      // marked text / autocorrect intact); `fieldEditingChanged` reports it.
      guard worklets.transform != 0 || format.maxLength > 0, let swiftRange = Range(range, in: current) else { return true }
      // Mid-composition the marked text is the IME's: replacing it, or holding
      // its unconverted letters against `maxLength`, loses the composition
      // (react-native#56463, #52552). Both apply once it is committed.
      if let marked = textField.markedTextRange {
        if composition == nil {
          let from = textField.offset(from: textField.beginningOfDocument, to: marked.start)
          let to = textField.offset(from: textField.beginningOfDocument, to: marked.end)
          var base = current
          if let markedRange = Range(NSRange(location: from, length: to - from), in: base) { base.removeSubrange(markedRange) }
          composition = (base, Self.codePointOffset(in: current, utf16: from))
        }
        return true
      }
      var replacement = string
      if format.maxLength > 0 {
        // Keep as much of the replacement as fits (a paste), or nothing.
        let room = format.maxLength - (current.unicodeScalars.count - (end - start))
        if !string.isEmpty && room <= 0 { return false }
        if string.unicodeScalars.count > room {
          var view = String.UnicodeScalarView()
          view.append(contentsOf: string.unicodeScalars.prefix(max(0, room)))
          replacement = String(view)
        }
      }
      newText = current
      newText.replaceSubrange(swiftRange, with: replacement)
      caret = start + replacement.unicodeScalars.count
    }
    var selectionEnd = caret
    if worklets.transform != 0 {
      let result = margelo.nitro.nitroinput.nitroinputworklets.runTransform(
        Int32(worklets.transform), std.string(newText), std.string(current), Int32(caret), Int32(caret), Int32(start), Int32(end))
      if result.applied {
        newText = String(result.text)
        let count = newText.unicodeScalars.count
        caret = Int(result.selectionStart) < 0 ? count : min(Int(result.selectionStart), count)
        selectionEnd = min(max(caret, Int(result.selectionEnd)), count)
      }
    }
    // The common keystroke: the formatter and transform changed nothing beyond
    // the typed characters, and the caret lands where UIKit would put it. Let
    // the field apply the edit itself (its incremental path is far cheaper than
    // replacing the text); `fieldEditingChanged` then reports it.
    if let swiftRange = Range(range, in: current), selectionEnd == caret,
       caret == start + string.unicodeScalars.count {
      var plain = current
      plain.replaceSubrange(swiftRange, with: string)
      if plain == newText { return true }
    }
    isSettingText = true
    replaceMinimally(in: textField, with: newText)
    let from = Self.utf16Offset(in: newText, codePoint: caret)
    let to = Self.utf16Offset(in: newText, codePoint: selectionEnd)
    if let fromPosition = textField.position(from: textField.beginningOfDocument, offset: from),
       let toPosition = textField.position(from: textField.beginningOfDocument, offset: to) {
      textField.selectedTextRange = textField.textRange(from: fromPosition, to: toPosition)
    }
    isSettingText = false
    textDidChange(caret: caret, reason: .user)
    return false
  }

  /// Replaces only the span that differs between the field's text and `newText`
  /// (a comma that appeared, a mask's punctuation): `UITextField.text = ...`
  /// rebuilds the whole text storage and was the bulk of a keystroke's cost.
  private func replaceMinimally(in textField: UITextField, with newText: String) {
    let current = Array((textField.text ?? "").utf16)
    let next = Array(newText.utf16)
    var prefix = 0
    while prefix < current.count, prefix < next.count, current[prefix] == next[prefix] { prefix += 1 }
    var suffix = 0
    while suffix < current.count - prefix, suffix < next.count - prefix,
          current[current.count - 1 - suffix] == next[next.count - 1 - suffix] { suffix += 1 }
    guard prefix + suffix < current.count || prefix + suffix < next.count else { return }
    let replacement = String(utf16CodeUnits: Array(next[prefix..<(next.count - suffix)]), count: next.count - suffix - prefix)
    if let from = textField.position(from: textField.beginningOfDocument, offset: prefix),
       let to = textField.position(from: textField.beginningOfDocument, offset: current.count - suffix),
       let textRange = textField.textRange(from: from, to: to) {
      textField.replace(textRange, withText: replacement)
    } else {
      textField.text = newText
    }
  }

  func textFieldDidBeginEditing(_ textField: UITextField) {
    if let owner = rightfulOwner(of: textField) { return owner.textFieldDidBeginEditing(textField) }
    let resumed = withheldBlur
    withheldBlur = false
    beganInTransition = hostViewController?.transitionCoordinator != nil
    if !resumed, let coordinator = hostViewController?.transitionCoordinator {
      holdsFocusThroughTransition = true
      coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.holdsFocusThroughTransition = false }
    }
    if resumed {
      // UIKit giving the focus back that its own transition took away a moment
      // ago: to JS the field never lost it, so nothing is sent.
      DispatchQueue.main.async { [weak self] in self?.announceSelectionToDelegate() }
      if contentOverflows { render() }
      updateCaret(restartBlink: true)
      if wantsFrameDrawing { layoutFrame(animated: false) }
      return
    }
    // keyboard-controller puts its own delegate in front of ours a turn after
    // editing begins, and its KeyboardAwareScrollView waits for a selection
    // event from the newly focused field before it scrolls. A tap or Next
    // moves the caret and sends one; a field given its focus back with the
    // caret where it was sends none, and the form never scrolls it into view.
    // So once that delegate is in place, tell it where the selection is.
    DispatchQueue.main.async {
      DispatchQueue.main.async { [weak self] in self?.announceSelectionToDelegate() }
    }
    if traits.clearTextOnFocus {
      selectionForFocus = nil
      setText("", reason: .user)
    } else if let (start, end) = selectionForFocus, !traits.selectTextOnFocus {
      // In the next runloop turn, after UIKit has put its own caret down.
      selectionForFocus = nil
      DispatchQueue.main.async { [weak self] in
        guard let self, self.editor.isFirstResponder else { return }
        self.setSelection(start: start, end: end)
      }
    } else if traits.selectTextOnFocus {
      // In the next runloop turn: UIKit sets its own selection as it begins.
      DispatchQueue.main.async { [weak self] in
        guard let self, self.editor.isFirstResponder else { return }
        self.editor.selectAll(nil)
      }
    }
    if contentOverflows { render() }
    updateCaret(restartBlink: true)
    if worklets.onFocusChange != 0 {
      margelo.nitro.nitroinput.nitroinputworklets.runFocusChange(Int32(worklets.onFocusChange), true, std.string(text))
    }
    onFocusChange?(true)
    if wantsFrameDrawing { layoutFrame(animated: true) }
  }

  func textFieldDidEndEditing(_ textField: UITextField) {
    if let owner = rightfulOwner(of: textField) { return owner.textFieldDidEndEditing(textField) }
    if window != nil { endedEditingAt = CACurrentMediaTime() }
    if contentOverflows { render() }
    updateCaret()
    // A field that took focus as its screen came in (`autoFocus`) is resigned
    // by the push itself when it has no slide (`animation: 'none'`, 'fade',
    // 'simple_push': UINavigationController ends editing in the incoming view)
    // and handed first responder back as the push completes. Sent as it
    // happens, that is an onBlur and a second onFocus for a field the user
    // never left (react-navigation#11643). So the blur waits for the
    // transition: gone for good by then, it is sent; given back, it never was.
    if beganInTransition, let window, let coordinator = hostViewController?.transitionCoordinator {
      withheldBlur = true
      // Keep the keyboard up across the gap, or it starts to close and comes
      // back when the push hands the focus back (react-navigation#11626).
      if traits.showSoftInputOnFocus, KeyboardHandoff.shared.keyboardVisible {
        KeyboardHandoff.shared.hold(like: editor, in: window, for: 1000)
      }
      coordinator.animate(alongsideTransition: nil) { [weak self] _ in
        DispatchQueue.main.async { self?.releaseWithheldBlur() }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.releaseWithheldBlur() }
      if wantsFrameDrawing { layoutFrame(animated: true) }
      return
    }
    beganInTransition = false
    emitBlur()
    if wantsFrameDrawing { layoutFrame(animated: true) }
  }

  /// Sends a blur held back during a transition, unless the field has the
  /// focus again.
  private func releaseWithheldBlur() {
    guard withheldBlur else { return }
    withheldBlur = false
    beganInTransition = false
    guard !editor.isFirstResponder else { return }
    // Nothing took the focus back: let a keyboard held for it go.
    if KeyboardHandoff.shared.isHolding { KeyboardHandoff.shared.letGo() }
    emitBlur()
  }

  private func emitBlur() {
    if worklets.onFocusChange != 0 {
      margelo.nitro.nitroinput.nitroinputworklets.runFocusChange(Int32(worklets.onFocusChange), false, std.string(text))
    }
    if worklets.onEndEditing != 0 {
      margelo.nitro.nitroinput.nitroinputworklets.runEndEditing(Int32(worklets.onEndEditing), std.string(text))
    }
    onFocusChange?(false)
    onEndEditing?(text)
  }

  func textFieldDidChangeSelection(_ textField: UITextField) {
    if let owner = rightfulOwner(of: textField) { return owner.textFieldDidChangeSelection(textField) }
    guard !isSettingText else { return }
    // A caret move alone does not re-render; when the content is wider than
    // the view the scroll offset has to follow it.
    if contentOverflows { render() }
    updateCaret(restartBlink: true)
    reportSelection()
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    if let owner = rightfulOwner(of: textField) { return owner.textFieldShouldReturn(textField) }
    handleReturnKey()
    return false
  }

  /// The return key, as React Native's `TextInput` takes it on iOS:
  /// `blurAndSubmit` submits and dismisses the keyboard, `submit` submits and
  /// keeps focus so a form can move on itself, and `newline` does neither (a
  /// wrapping field inserts the line break instead; a single line does
  /// nothing). Returns whether the press was taken as a submit.
  @discardableResult
  private func handleReturnKey() -> Bool {
    let submits = traits.submitBehavior != .newline
    if worklets.onKeyPress != 0 {
      margelo.nitro.nitroinput.nitroinputworklets.runKeyPress(Int32(worklets.onKeyPress), std.string("Enter"))
    }
    if submits, worklets.onSubmitEditing != 0 {
      margelo.nitro.nitroinput.nitroinputworklets.runSubmitEditing(Int32(worklets.onSubmitEditing), std.string(text))
    }
    onKeyPress?("Enter")
    if submits { onSubmit?(text) }
    if traits.submitBehavior == .blurAndSubmit {
      editor.resignFirstResponder()
    }
    return submits
  }

  /// Reports the caret/selection in code points, and only when it moved.
  private func reportSelection() {
    // A worklet handler counts as a listener too - guarding on the JS one
    // alone would make a field with only a worklet report nothing.
    guard onSelectionChange != nil || worklets.onSelectionChange != 0 else { return }
    guard field.selectedTextRange != nil else { return }
    let (start, end) = selectionCodePoints()
    guard lastReportedSelection == nil || lastReportedSelection! != (start, end) else { return }
    lastReportedSelection = (start, end)
    if worklets.onSelectionChange != 0 {
      margelo.nitro.nitroinput.nitroinputworklets.runSelectionChange(Int32(worklets.onSelectionChange), Int32(start), Int32(end))
    }
    onSelectionChange?(start, end)
  }
}

// MARK: - Outlined / filled frame

extension NitroInputView {

  /// Breathing room either side of the label inside the notch.
  private static let labelGapPadding: CGFloat = 4
  /// Inset of the label (and the text below it) from the leading edge.
  /// Material uses 16; a large corner radius needs more, or the notch opens
  /// flush against the corner arc and the run of line before it disappears.
  private var labelInset: CGFloat { InputFrameMetrics.labelInset(inputFrame) }
  // Timings taken from Material's own text fields. The label runs the whole
  // duration on the standard decelerate curve; the notch is staggered behind
  // it, because the label has to travel most of the way to the top edge before
  // there is anything for a hole to be under. Closing is quicker than opening -
  // the gap should be gone before the label lands back inside the box.
  //
  // MUI's OutlinedInput: label 200ms cubic-bezier(0,0,0.2,1); legend max-width
  // 100ms after a 50ms delay when notching, 50ms flat when un-notching.
  // Material Components Android runs both off one animator instead (167ms, or
  // 400ms `motionDurationMedium4` under an M3 theme) and snaps the stroke.
  private static let frameAnimationDuration: CFTimeInterval = 0.2
  private static let notchOpenDelay: CFTimeInterval = 0.05
  private static let notchOpenDuration: CFTimeInterval = 0.1
  private static var notchOpenTotal: CFTimeInterval { notchOpenDelay + notchOpenDuration }
  private static let notchCloseDuration: CFTimeInterval = 0.05
  /// Material's standard decelerate. UIKit's named `.easeOut` is much weaker
  /// (0, 0, 0.58, 1), which is what made the move read as abrupt.
  private static func decelerate() -> CAMediaTimingFunction {
    CAMediaTimingFunction(controlPoints: 0, 0, 0.2, 1)
  }

  var wantsFrameDrawing: Bool { inputFrame.draws }

  /// A label resting inside the field already labels it, so the placeholder
  /// waits until the label has floated clear rather than printing over it.
  var effectivePlaceholder: String {
    guard inputFrame.hasLabel, !labelShouldFloat else { return basePlaceholder }
    return ""
  }

  /// `keepPlaceholder` without a `placeholder` shows the mask itself, empty
  /// slots as `maskSlotPlaceholder`: "+1 (___) ___-____".
  private var basePlaceholder: String { sharedBasePlaceholder }

  /// `keepPlaceholder`: what is still to come after the typed text (`InputText.ghostTail`).
  var ghostTail: String { sharedGhostTail(secure: traits.secureTextEntry) }

  /// The label floats once the field is focused or holds text - or always, if
  /// the caller asked for that.
  private var labelShouldFloat: Bool {
    guard inputFrame.hasLabel else { return false }
    if inputFrame.labelBehavior == .always { return true }
    return editor.isFirstResponder || !text.isEmpty
  }

  private var restingLabelFont: UIFont { fonts.font(for: .body) }

  private var floatedLabelSize: CGFloat {
    InputFrameMetrics.floatedLabelSize(inputFrame, restingSize: restingLabelFont.pointSize)
  }

  // The frame is drawn in `CGColor`s, which have no appearance of their own:
  // each is resolved against the view's traits here, and an appearance change
  // lays the frame out again (`syncWithTraits`).
  private var resolvedOutlineColor: UIColor {
    let base = inputFrame.strokeColor ?? UIColor.separator
    let color = editor.isFirstResponder ? (inputFrame.focusedStrokeColor ?? base) : base
    return color.resolvedColor(with: traitCollection)
  }

  private var resolvedLabelColor: UIColor {
    let color = editor.isFirstResponder
      ? inputFrame.labelFocusedColor ?? inputFrame.focusedStrokeColor ?? typography.placeholderColor
      : inputFrame.labelColor ?? typography.placeholderColor
    return color.resolvedColor(with: traitCollection)
  }

  private var resolvedFillColor: UIColor {
    (inputFrame.fillColor ?? UIColor.secondarySystemFill).resolvedColor(with: traitCollection)
  }

  /// Applies everything that does not depend on the bounds, then lays out.
  func applyFrame() {
    guard inputFrame.draws else {
      if didBuildFrameLayers {
        frameLayer.isHidden = true
        labelLayer.isHidden = true
        underlineLayer.isHidden = true
      }
      syncAccessibilityFromHost()
      updateFieldInsets()
      return
    }
    didBuildFrameLayers = true
    frameLayer.isHidden = false
    labelLayer.isHidden = !inputFrame.hasLabel
    labelLayer.string = inputFrame.label
    // The label is also the field's accessible name when nothing else gives it
    // one, so a change to it has to reach VoiceOver.
    syncAccessibilityFromHost()
    updateFieldInsets()
    layoutFrame(animated: false)
  }

  /// The top inset the label needs when it is floated onto the outline: half of
  /// it sits above the line, so the text below has to start lower.
  var frameTopInset: CGFloat {
    // Only the filled variant needs the room (see `InputFrameMetrics.topInset`):
    // an outlined field's floated label sits on the stroke, and reserving space
    // for it left the text sitting half an inset low.
    InputFrameMetrics.topInset(inputFrame, restingSize: restingLabelFont.pointSize)
  }

  /// The room a framed field keeps above and below its text (`InputFrameMetrics`).
  static let framePadding = InputFrameMetrics.framePadding

  /// Horizontal room for the frame, so the text lines up under the label
  /// instead of running into the stroke.
  var frameSideInset: CGFloat {
    InputFrameMetrics.sideInset(inputFrame)
  }

  func layoutFrame(animated: Bool) {
    guard inputFrame.draws, bounds.width > 0, bounds.height > 0 else { return }

    let target: CGFloat = labelShouldFloat ? 1 : 0
    var snapshot = FrameSnapshot()
    snapshot.bounds = bounds
    snapshot.progress = target
    snapshot.stroke = strokeWidthNow
    snapshot.focused = editor.isFirstResponder
    snapshot.label = inputFrame.label
    snapshot.fontSize = restingLabelFont.pointSize
    snapshot.frame = inputFrame
    guard snapshot != lastFrameSnapshot else { return }

    let changed = target != labelProgress
    // Focusing a field that already holds text does not move the label, but the
    // stroke still has to travel to its focused colour and weight rather than
    // snapping to it.
    let focusChanged = lastFrameSnapshot.focused != snapshot.focused
    labelProgress = target
    lastFrameSnapshot = snapshot
    defer { didLayOutFrame = true }
    if changed {
      // The placeholder is hidden behind a resting label and revealed once it
      // floats, so it has to follow the same transition.
      syncAccessibilityPlaceholder()
      feedEngine(caret: -1)
    }

    let floatedSize = floatedLabelSize
    let labelText = inputFrame.label as NSString
    let restingFont = restingLabelFont
    let floatedFont = restingFont.withSize(floatedSize)
    let restingWidth = labelText.size(withAttributes: [.font: restingFont]).width
    let floatedWidth = labelText.size(withAttributes: [.font: floatedFont]).width

    // Resting: on the text's own line. A single line is centred in the box, so
    // that is `midY`; a wrapping one starts at the top, and the label belongs
    // where the first character will appear rather than halfway down an empty
    // field.
    let restingCentreY = traits.multiline
      ? frameVerticalInset.top + lineBoxHeight / 2
      : bounds.midY
    let floatedCentreY = inputFrame.variant == .outlined ? 0 : floatedSize * 0.9
    // The label sits at the start edge: `labelInset` from the left, or the same
    // distance from the right under a right-to-left layout. The notch is cut
    // where the floated label is, so it follows.
    let restingX = isRTL ? bounds.width - labelInset - restingWidth : labelInset
    let floatedX = isRTL ? bounds.width - labelInset - floatedWidth : labelInset
    let resting = Outline.Rect(x: Double(restingX), y: Double(restingCentreY),
                               width: Double(restingWidth), height: Double(restingFont.lineHeight))
    let floated = Outline.Rect(x: Double(floatedX), y: Double(floatedCentreY),
                               width: Double(floatedWidth), height: Double(floatedFont.lineHeight))

    let filled = inputFrame.variant == .filled
    var box = Outline.Box()
    box.width = Double(bounds.width)
    box.height = Double(bounds.height)
    box.radius = Double(inputFrame.cornerRadius)
    // Filled is not stroked, so the path is the fill's own edge rather than the
    // centre line of a stroke, and its bottom is square: that is the edge the
    // indicator rule below sits flush against. Rounding it would leave the rule
    // overhanging the curve at both ends.
    box.strokeWidth = filled ? 0 : Double(strokeWidthNow)
    box.bottomRadius = filled ? 0 : -1

    // The notch follows the floated label whatever the progress, so the two
    // paths we animate between describe the same shape.
    let gap = inputFrame.hasLabel && !filled
      ? Outline.gapFor(floated, Double(Self.labelGapPadding))
      : Outline.Gap()
    let path = Self.cgPath(from: Outline.outline(box, gap, Double(target)))

    let placement = Outline.lerp(resting, floated, Double(target))
    let scale = floatedWidth > 0 && restingWidth > 0
      ? (target == 1 ? floatedSize / restingFont.pointSize : 1)
      : 1

    let animating = animated && (changed || focusChanged)
    CATransaction.begin()
    if animating {
      CATransaction.setAnimationDuration(Self.frameAnimationDuration)
      CATransaction.setAnimationTimingFunction(Self.decelerate())
    } else {
      CATransaction.setDisableActions(true)
    }
    frameLayer.frame = bounds
    // `path` is the one animatable CAShapeLayer property with no implicit
    // animation (UIKit documents the exception), so setting it inside an
    // animated transaction still snaps. The notch jumping open a frame before
    // the label reaches it was exactly that. Driving it explicitly hands the
    // interpolation to Core Animation - the render server tweens it off the
    // main thread, with no display link and nothing in JS - and the stroke
    // travels with it. The two paths always have the same verbs, which is what
    // makes them interpolable at all; see `OutlineGeometry.hpp`.
    animateShape(
      path: path,
      lineWidth: strokeWidthNow,
      strokeColor: filled ? nil : resolvedOutlineColor.cgColor,
      fillColor: filled ? resolvedFillColor.cgColor : nil,
      animated: animating,
      opening: target == 1,
    )

    if filled {
      underlineLayer.isHidden = false
      let thickness = strokeWidthNow
      underlineLayer.frame = CGRect(x: 0, y: bounds.height - thickness, width: bounds.width, height: thickness)
      underlineLayer.backgroundColor = resolvedOutlineColor.cgColor
    } else if didBuildFrameLayers {
      underlineLayer.isHidden = true
    }

    labelLayer.fontSize = restingFont.pointSize
    labelLayer.font = CGFont(restingFont.fontName as CFString)
    labelLayer.foregroundColor = resolvedLabelColor.cgColor
    labelLayer.bounds = CGRect(x: 0, y: 0, width: restingWidth + 1, height: restingFont.lineHeight)
    labelLayer.position = CGPoint(x: CGFloat(placement.x), y: CGFloat(placement.y))
    labelLayer.transform = CATransform3DMakeScale(scale, scale, 1)
    CATransaction.commit()
  }

  /// A focused outlined field draws a heavier line, as Material does.
  private var strokeWidthNow: CGFloat {
    guard inputFrame.draws else { return inputFrame.strokeWidth }
    return editor.isFirstResponder ? inputFrame.strokeWidth * 2 : inputFrame.strokeWidth
  }

  /// Replays the shared geometry into a CGPath. The arcs are the same centre /
  /// radius / angles Android's `Path.arcTo` takes, so both platforms trace it
  /// identically.
  /// Moves the frame layer to a new shape, explicitly rather than relying on
  /// implicit actions. The stroke keeps pace with the path so the outline never
  /// changes colour or weight ahead of its own geometry.
  private func animateShape(path: CGPath, lineWidth: CGFloat, strokeColor: CGColor?, fillColor: CGColor?,
                            animated: Bool, opening: Bool) {
    // Read the presentation layer first: an interrupted run continues from
    // wherever it had got to rather than snapping back to its target.
    let live = frameLayer.presentation()
    let fromPath = live?.path ?? frameLayer.path
    let fromWidth = live?.lineWidth ?? frameLayer.lineWidth
    let fromStroke = live?.strokeColor ?? frameLayer.strokeColor
    let fromFill = live?.fillColor ?? frameLayer.fillColor

    frameLayer.removeAnimation(forKey: Self.shapeAnimationKey)
    frameLayer.path = path
    frameLayer.lineWidth = lineWidth
    frameLayer.strokeColor = strokeColor
    frameLayer.fillColor = fillColor
    guard animated, let fromPath else { return }

    func basic(_ keyPath: String, _ from: Any?, _ to: Any?) -> CABasicAnimation? {
      guard from != nil || to != nil else { return nil }
      let animation = CABasicAnimation(keyPath: keyPath)
      animation.fromValue = from
      animation.toValue = to
      // Set on every child rather than only on the group: a group's timing
      // function governs the group's own clock, not its children's, so the
      // children would otherwise run linear.
      animation.timingFunction = Self.decelerate()
      return animation
    }

    // The notch's delay is a keyframe hold, not a `beginTime`. A delayed
    // animation is a thing that has not started yet, and any of the layout
    // passes that follow a focus change will pre-empt it before it does - the
    // gap then jumped open in a single frame. A keyframe is running from the
    // first frame; it just has not moved yet.
    let notch = CAKeyframeAnimation(keyPath: "path")
    notch.calculationMode = .linear
    if opening {
      notch.values = [fromPath, fromPath, path]
      notch.keyTimes = [0, NSNumber(value: Self.notchOpenDelay / Self.notchOpenTotal), 1]
      notch.duration = Self.notchOpenTotal
      notch.timingFunctions = [CAMediaTimingFunction(name: .linear), Self.decelerate()]
    } else {
      notch.values = [fromPath, path]
      notch.keyTimes = [0, 1]
      notch.duration = Self.notchCloseDuration
      notch.timingFunctions = [Self.decelerate()]
    }

    // The stroke travels with the label, over the full duration.
    let group = CAAnimationGroup()
    group.duration = Self.frameAnimationDuration
    group.animations = [
      notch,
      basic("lineWidth", fromWidth, lineWidth),
      basic("strokeColor", fromStroke, strokeColor),
      basic("fillColor", fromFill, fillColor),
    ].compactMap { $0 }
    frameLayer.add(group, forKey: Self.shapeAnimationKey)
  }

  private static let shapeAnimationKey = "nitroFrameShape"

  private static func cgPath<S: Sequence>(from segments: S) -> CGPath where S.Element == Outline.Segment {
    let path = CGMutablePath()
    for segment in segments {
      let point = CGPoint(x: CGFloat(segment.point.x), y: CGFloat(segment.point.y))
      switch segment.verb {
      case .Move:
        path.move(to: point)
      case .Line:
        path.addLine(to: point)
      case .Arc:
        // `addRelativeArc` takes a signed sweep, so there is no `clockwise`
        // flag to get the wrong way round under the y-down flip - which drew
        // 270-degree arcs. It is also the exact shape of Android's
        // `Path.arcTo(oval, start, sweep)`, so both platforms trace the same
        // geometry from the same numbers.
        path.addRelativeArc(center: point,
                            radius: CGFloat(segment.radius),
                            startAngle: CGFloat(segment.startAngle) * .pi / 180,
                            delta: CGFloat(segment.sweepAngle) * .pi / 180)
      @unknown default:
        break
      }
    }
    return path
  }
}



/// Keeps the keyboard up while a focused field is taken off screen (its screen
/// popped or unmounted), for the next field to take over.
///
/// UIKit hides the keyboard as soon as nothing is first responder and shows it
/// again when a field claims it, even a moment later: a pop from one field's
/// screen back to another's drops the keyboard and raises it again. A hidden
/// stand-in field configured like the leaving one takes first responder in the
/// same turn, so the keyboard stays; the next field to focus takes it from the
/// stand-in in place. If none does within the hold, the stand-in lets it go.
///
/// The stand-in must stay invisible to anything tracking the focused input:
/// keyboard-controller reads the first responder's superview `tag` as the
/// focused input and swaps its own delegate into that field. So each hold
/// builds a fresh field with no delegate inside a 1x1 container tagged `-1`,
/// which keyboard-controller reads as "no focused input", and throws both away
/// as soon as the stand-in stops being first responder.
final class KeyboardHandoff {
  static let shared = KeyboardHandoff()

  private var container: UIView?
  private var holder: UITextField?
  private var release: DispatchWorkItem?
  private var endObserver: NSObjectProtocol?
  /// Which hold is running, so a check on an older one leaves this one alone.
  private(set) var currentHold = 0
  /// Whether the system keyboard is up or on its way up.
  private(set) var keyboardVisible = false

  var isHolding: Bool { holder?.isFirstResponder == true }

  private init() {
    let center = NotificationCenter.default
    center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in
      self?.keyboardVisible = true
    }
    center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
      self?.keyboardVisible = false
    }
  }

  /// Takes the keyboard from `editor` (the leaving field's system field) for up
  /// to `milliseconds`.
  @discardableResult
  func hold(like editor: UIView, in window: UIWindow, for milliseconds: Double) -> Int? {
    letGo()
    let box = UIView(frame: CGRect(x: -1000, y: -1000, width: 1, height: 1))
    box.tag = -1
    box.isUserInteractionEnabled = false
    box.accessibilityElementsHidden = true
    let field = UITextField(frame: box.bounds)
    field.alpha = 0.01
    field.isAccessibilityElement = false
    // The leaving field's own keyboard, as configured for its mode (a number
    // or mask field turns autocorrect and suggestions off): any difference
    // would re-lay the keyboard, and a suggestion bar that comes or goes
    // changes its height mid-hold.
    if let source = editor as? UITextInputTraits {
      field.keyboardType = source.keyboardType ?? .default
      field.keyboardAppearance = source.keyboardAppearance ?? .default
      field.returnKeyType = source.returnKeyType ?? .default
      field.autocapitalizationType = source.autocapitalizationType ?? .sentences
      field.autocorrectionType = source.autocorrectionType ?? .default
      field.spellCheckingType = source.spellCheckingType ?? .default
      field.smartQuotesType = source.smartQuotesType ?? .default
      field.smartDashesType = source.smartDashesType ?? .default
      field.smartInsertDeleteType = source.smartInsertDeleteType ?? .default
      field.textContentType = source.textContentType ?? nil
      field.isSecureTextEntry = source.isSecureTextEntry ?? false
      if #available(iOS 17.0, *) { field.inlinePredictionType = source.inlinePredictionType ?? .default }
    }
    field.inputAccessoryView = editor.inputAccessoryView
    box.addSubview(field)
    window.addSubview(box)
    NitroInputView.claimInProgress = true
    let held = field.becomeFirstResponder()
    NitroInputView.claimInProgress = false
    guard held else {
      box.removeFromSuperview()
      return nil
    }
    currentHold += 1
    container = box
    holder = field
    // Another field took the keyboard: the hold is over.
    endObserver = NotificationCenter.default.addObserver(
      forName: UITextField.textDidEndEditingNotification, object: field, queue: .main
    ) { [weak self, weak field] _ in
      guard let self, let field, self.holder === field else { return }
      self.drop()
    }
    let item = DispatchWorkItem { [weak self] in self?.letGo() }
    release = item
    DispatchQueue.main.asyncAfter(deadline: .now() + milliseconds / 1000, execute: item)
    return currentHold
  }

  /// Nothing claimed the keyboard in time, or `Keyboard.dismiss()`: let it hide.
  func letGo() {
    if let holder, holder.isFirstResponder { holder.resignFirstResponder() }
    drop()
  }

  private func drop() {
    release?.cancel()
    release = nil
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    endObserver = nil
    holder = nil
    container?.removeFromSuperview()
    container = nil
  }
}
