package com.margelo.nitro.nitroinput

import android.animation.ValueAnimator
import android.content.Context
import android.content.res.Configuration
import android.database.ContentObserver
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.Selection
import android.text.TextPaint
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Choreographer
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.animation.PathInterpolator
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout
import android.widget.TextView
import androidx.appcompat.widget.AppCompatEditText
import androidx.core.widget.TextViewCompat
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The reflowing input. A hidden [AppCompatEditText] filling the bounds owns the
 * keyboard, editing, selection, paste and accessibility; an overlay on top
 * draws the glyphs the shared C++ `ReflowEngine` reports (through the
 * [ReflowEngine] JNI handle) plus our own caret. In number mode every edit is
 * run through the shared `AmountFormatter` before it is committed, so the
 * field never shows an unformatted frame.
 *
 * Mirrors `NitroInputView.swift` on iOS.
 */
/** Doubles per glyph in the engine's frame buffer (`ReflowEngine.frameInto`). */
private const val GLYPH_FIELDS = 12
/**
 * The numeric effect's blur at full strength, in line heights of gaussian
 * sigma: SwiftUI's own, as `RollingEngine::kNumericBlur` and NitroNumber's.
 */
private const val NUMERIC_BLUR = 0.08f
/** Blur radii a glyph steps through, so a swap reuses a few mask filters. */
private const val NUMERIC_BLUR_STEPS = 12

class NitroInputView(context: Context) : FrameLayout(context) {

  // region Configuration

  enum class Mode { TEXT, NUMBER, MASK }
  enum class AffixAlign { BASELINE, CENTER, TOP, BOTTOM }
  /** `AUTO` is the start edge of the layout direction, as `TextInput` with no `textAlign`; the rest are absolute. */
  enum class Alignment { AUTO, LEFT, CENTER, RIGHT }
  enum class TextAlignVertical { AUTO, TOP, CENTER, BOTTOM }
  enum class Easing(val raw: Int) { EXPO(0), EASE_OUT(1), EASE_IN_OUT(2), LINEAR(3), SPRING(4) }
  enum class Effect(val raw: Int) { AUTO(0), SLIDE(1), FADE(2), NUMERIC(3) }
  enum class KeyboardType { DEFAULT, NUMBER_PAD, DECIMAL_PAD, NUMERIC, EMAIL_ADDRESS, PHONE_PAD, URL, ASCII_CAPABLE, NUMBERS_AND_PUNCTUATION }
  enum class ReturnKeyType { DEFAULT, DONE, GO, NEXT, SEARCH, SEND }
  enum class AutoCapitalize { NONE, SENTENCES, WORDS, CHARACTERS }
  enum class Variant { NONE, OUTLINED, FILLED }
  enum class LabelBehavior { FLOAT, ALWAYS }
  /**
   * What the return key does, as React Native's `submitBehavior`. On a single
   * line `SUBMIT` and `BLUR_AND_SUBMIT` both fire `onSubmitEditing` (the latter
   * also dismisses the keyboard) and `NEWLINE` does nothing at all; on a
   * wrapping field `NEWLINE` inserts the line break instead.
   */
  enum class SubmitBehavior { SUBMIT, BLUR_AND_SUBMIT, NEWLINE }

  /** A caller-defined slot character for [Format.mask]. */
  data class MaskNotation(val character: String, val characterSet: String, val isOptional: Boolean)

  /** One character replaced by another before masking. */
  data class MaskMapping(val from: String, val to: String)

  /**
   * The frame the view draws for itself: the outline (or fill) and the floating
   * label. Separate from [Format] because it changes independently. Lengths are
   * dp, like the rest of the props; the view scales them by density.
   *
   * Mirrors `Frame` in `NitroInputView.swift`.
   */
  data class Frame(
    val variant: Variant = Variant.NONE,
    val label: String = "",
    val labelBehavior: LabelBehavior = LabelBehavior.FLOAT,
    val labelColor: Int? = null,
    val labelFocusedColor: Int? = null,
    val labelFontSize: Float = 0f,
    val strokeColor: Int? = null,
    val focusedStrokeColor: Int? = null,
    val strokeWidth: Float = 1f,
    val cornerRadius: Float = 8f,
    val fillColor: Int? = null,
  ) {
    val draws: Boolean get() = variant != Variant.NONE
    val hasLabel: Boolean get() = draws && label.isNotEmpty()
  }

  data class Format(
    val mode: Mode = Mode.TEXT,
    /** Mask mode: the pattern, e.g. "+1 ([000]) [000]-[0000]". */
    val mask: String = "",
    val maskNotations: List<MaskNotation> = emptyList(),
    val maskAutocomplete: Boolean = true,
    val maskAutoSkip: Boolean = false,
    /** Mask mode: alternative patterns and how the best is chosen (`NitroInputMaskAffinity.value`). */
    val maskAffinityFormats: List<String> = emptyList(),
    val maskAffinityStrategy: Int = 0,
    /** Mask mode: `NitroInputTextCase.value`. */
    val maskTextCase: Int = 0,
    val maskCharacterMap: List<MaskMapping> = emptyList(),
    /** Mask mode: what an empty slot shows in the tail; empty = its notation. */
    val maskSlotPlaceholder: String = "",
    /** Mask mode: keep the rest of the placeholder after the typed text. */
    val keepPlaceholder: Boolean = false,
    val fractionDigits: Int = 2,
    val maxIntegerDigits: Int = 15,
    val groupingSeparator: String = ",",
    val decimalSeparator: String = ".",
    val prefix: String = "",
    val suffix: String = "",
    /** Where a negative amount's sign sits relative to `prefix`. */
    val signBeforeAffix: Boolean = true,
    val placeholder: String = "",
  )

  data class Typography(
    val fontSize: Float = 32f,
    val prefixFontSize: Float = 32f,
    val suffixFontSize: Float = 32f,
    val fontWeight: Int = 400,
    val fontFamily: String? = null,
    val color: Int? = null,
    val placeholderColor: Int? = null,
    val prefixAlign: AffixAlign = AffixAlign.BASELINE,
    val suffixAlign: AffixAlign = AffixAlign.BASELINE,
    /** Dp added after every glyph, as `Text`'s letterSpacing; an affix gets it in proportion to its size. */
    val letterSpacing: Float = 0f,
    /** The font's tabular figures (`tnum`) rather than its proportional ones. */
    val tabularNums: Boolean = true,
    /** Every digit laid out as wide as the widest, centred ([DigitSlots]): tabular figures for a font without them. */
    val slotDigits: Boolean = false,
    /** Dp between the prefix and the text, and between the text and the suffix, in place of the letter spacing there. */
    val prefixSpacing: Float? = null,
    val suffixSpacing: Float? = null,
    /** Dp an affix is moved down (negative: up) after its alignment. */
    val prefixOffset: Float = 0f,
    val suffixOffset: Float = 0f,
    val adjustsFontSizeToFit: Boolean = false,
    val minimumFontScale: Float = 0.5f,
    val allowFontScaling: Boolean = false,
    val maxFontSizeMultiplier: Float = 0f,
    /** Line box height in px; `0` uses the font's own. */
    val lineHeightPx: Float = 0f
  )

  data class Timing(
    val durationMs: Long = 400,
    val easing: Easing = Easing.EXPO,
    val bounce: Double = 0.15,
    val effect: Effect = Effect.AUTO,
  )

  data class Keyboard(
    val keyboardType: KeyboardType = KeyboardType.DEFAULT,
    val returnKeyType: ReturnKeyType = ReturnKeyType.DEFAULT,
    val autoCapitalize: AutoCapitalize = AutoCapitalize.SENTENCES,
    val autoCorrect: Boolean = true,
    val editable: Boolean = true,
    val autoFocus: Boolean = false,
    /** Text mode only, as on iOS - a mask or a number format sets its own length; 0 = unlimited. */
    val maxLength: Int = 0,
    val submitBehavior: SubmitBehavior = SubmitBehavior.BLUR_AND_SUBMIT,
    val secureTextEntry: Boolean = false,
    /** Android autofill hint, or null for no autofill. */
    val autofillHint: String? = null,
    val showSoftInputOnFocus: Boolean = true,
    val selectTextOnFocus: Boolean = false,
    val clearTextOnFocus: Boolean = false,
    /** How long a focused field leaving the screen keeps the IME up for the next one; 0 is off. */
    val keyboardHandoffMs: Double = 0.0,
    val contextMenuHidden: Boolean = false,
    val spellCheck: Boolean = true,
    /**
     * `testID` and `accessibilityLabel`, forwarded from JS so the hidden
     * EditText — the element TalkBack and e2e tools see — carries them.
     */
    val testID: String? = null,
    val accessibilityLabel: String? = null,
    /** `NitroInput`: the EditText draws its own text and the overlay is off. */
    val plain: Boolean = false,
    /**
     * Wrapping field. Always plain and always text - the JS side drops `transition="reflow"`
     * and any non-text mode before it gets here - so nothing below has to
     * reconcile a wrapped run with the glyph engine.
     */
    val multiline: Boolean = false,
    /** `multiline`: lines before it scrolls; `0` grows with the content. */
    val numberOfLines: Int = 0,
    val textAlignVertical: TextAlignVertical = TextAlignVertical.AUTO,
    val scrollEnabled: Boolean = true,
  )

  data class Caret(
    val color: Int? = null,
    val selectionColor: Int? = null,
    val hidden: Boolean = false,
  )

  /** Ids of worklets registered from JS (0 = none), run synchronously on the UI thread while an edit is handled. */
  data class Worklets(
    val transform: Int = 0,
    val onChangeText: Int = 0,
    val onChangeValue: Int = 0,
    val onFocusChange: Int = 0,
    val onSelectionChange: Int = 0,
    val onSubmitEditing: Int = 0,
    val onEndEditing: Int = 0,
    val onKeyPress: Int = 0,
  )

  var worklets: Worklets = Worklets()

  var format: Format = Format()
    set(value) {
      if (field == value) return
      val old = field
      field = value
      InputText.configure(formatter, maskEngine, old, value)
      if (old.mode != value.mode) {
        rebuildFonts()
        applyKeyboard()
      }
      applyEditTextLayout()
      applyHint()
      if (value.mode == Mode.NUMBER || value.mode == Mode.MASK) {
        // The field's own format changed: what it holds must follow it.
        val next = conform(text)
        if (next != text) {
          setProgrammatic(next, notify = true)
          return
        }
      }
      requestFeed(-1)
    }

  var typography: Typography = Typography()
    set(value) {
      if (field == value) return
      field = value
      rebuildFonts()
      requestFeed(-1)
    }

  var timing: Timing = Timing()
    set(value) {
      field = value
      engine.setTiming(value.durationMs / 1000.0, value.easing.raw, value.bounce)
      engine.setEffect(value.effect.raw)
    }

  var keyboard: Keyboard = Keyboard()
    set(value) {
      if (field == value) return
      val wasMultiline = field.multiline
      val wasLines = field.numberOfLines
      val wasPlain = field.plain
      val wasSecure = field.secureTextEntry
      field = value
      applyKeyboard()
      // `applyPlain` emptied the engine on the way *into* plain mode, so coming
      // back the overlay has nothing to draw until it is fed again. Masking
      // changes what is drawn, not what is stored, so it re-feeds too - as iOS
      // does; without this the real glyphs stayed up until the next edit.
      if ((wasPlain && !value.plain) || wasSecure != value.secureTextEntry) requestFeed(-1)
      // How tall the field wants to be depends on `multiline` and
      // `numberOfLines`, and this prop lands *after* `typography` — whose
      // `rebuildFonts` is the usual reporter. Without this a wrapping field
      // reported a single line and stayed one line tall.
      if (value.multiline != wasMultiline || value.numberOfLines != wasLines) {
        // The padding is `multiline`'s too — a wrapping field pays for both
        // edges — and it is read back below, so it has to be applied first.
        if (value.multiline != wasMultiline) applyEditTextLayout()
        reportIntrinsicSize()
      }
      maybeAutoFocus()
    }

  var caret: Caret = Caret()
    set(value) {
      if (field == value) return
      field = value
      deriveColors()
      applyHighlightColor()
      applyNativeCursor()
      restartBlink()
    }

  var alignment: Alignment = Alignment.AUTO
    set(value) {
      if (field == value) return
      field = value
      applyEditTextLayout()
      // The gravity alone did nothing: the plain field's text alignment, set
      // when it became plain (before `textAlign` arrived in the same commit),
      // overrides it, so a centred or right-aligned field stayed at the start.
      applyTextAlignment()
      overlay.invalidate()
    }

  /**
   * A plain field's own text alignment. `AUTO` is the start edge of the layout
   * direction; `LEFT` and `RIGHT` are absolute, which only
   * `TEXT_ALIGNMENT_GRAVITY` over an absolute gravity gives - `VIEW_START` /
   * `VIEW_END` would flip with the direction. A reflowing field's edit text is
   * hidden behind the overlay and stays at the start.
   */
  private fun applyTextAlignment() {
    editText.textAlignment = if (!keyboard.plain) TEXT_ALIGNMENT_VIEW_START else when (alignment) {
      Alignment.AUTO -> TEXT_ALIGNMENT_VIEW_START
      Alignment.CENTER -> TEXT_ALIGNMENT_CENTER
      Alignment.LEFT, Alignment.RIGHT -> TEXT_ALIGNMENT_GRAVITY
    }
  }

  /**
   * The style's padding and border, in dp. React Native lays an iOS view's
   * content out inside them, but never hands a Nitro view on Android its
   * padding, so the text ran to the field's edges: they inset the edit text,
   * the overlay and the frame here instead (JS sends them; see `NitroInput`).
   */
  var contentInsets: android.graphics.RectF = android.graphics.RectF()
    set(value) {
      if (field == value) return
      field = value
      setPadding(
        (value.left * density).roundToInt(), (value.top * density).roundToInt(),
        (value.right * density).roundToInt(), (value.bottom * density).roundToInt(),
      )
      invalidate()
    }

  /** The outline / fill and floating label this view draws for itself. */
  var inputFrame: Frame = Frame()
    set(value) {
      if (field == value) return
      val wasDrawing = field.draws
      field = value
      // A FrameLayout draws nothing by default; the frame goes in our own
      // onDraw, which runs before the children, so the text stays on top.
      setWillNotDraw(!value.draws)
      rebuildLabelPaint()
      applyEditTextLayout()
      // The label is also the field's accessible name when nothing else gives
      // it one, so a change to it has to reach TalkBack.
      syncAccessibilityFromHost()
      // A label resting inside the field hides the placeholder, and gaining or
      // losing one changes that. `syncLabelProgress` only reports a *change*,
      // and on mount there is none - the label starts resting - so the hint has
      // to be refreshed here or the two draw on top of each other.
      applyHint()
      if (!wasDrawing || !value.draws) {
        labelAnimator?.cancel()
        notchAnimator?.cancel()
        focusAnimator?.cancel()
      }
      syncLabelProgress(animated = false)
      syncFocusProgress(animated = false)
      // A frame changes the padding (`applyEditTextLayout` above), and a
      // wrapping field's height is that padding plus its lines. This prop lands
      // after `keyboard`, so without this the box keeps the height it reported
      // before it had a frame to make room for. `reportIntrinsicSize` compares
      // against the last report, so calling it when nothing moved costs nothing.
      reportIntrinsicSize()
      invalidate()
      overlay.invalidate()
    }

  /** Called after every native-originated change (user edit, clear, setText, setValue) with the text and its value (NaN in text mode / empty). */
  var onTextChange: ((text: String, value: Double) -> Unit)? = null
  /** Mask mode: formatted, extracted, tail placeholder, complete. */
  var onMaskChange: ((formatted: String, extracted: String, tailPlaceholder: String, complete: Boolean) -> Unit)? = null
  var onFocusChange: ((focused: Boolean) -> Unit)? = null
  var onSubmit: ((text: String) -> Unit)? = null
  var onEndEditing: ((text: String) -> Unit)? = null
  var onSelectionChange: ((start: Int, end: Int) -> Unit)? = null
  var onKeyPress: ((key: String) -> Unit)? = null
  /** Last selection handed to `onSelectionChange`, so it only fires on a move. */
  private var lastReportedSelection: Pair<Int, Int>? = 0 to 0
  /** Called with the settled intrinsic size, in dp, whenever it changes. */
  var onIntrinsicSizeChange: ((widthDp: Float, heightDp: Float) -> Unit)? = null

  /** The field's current (formatted) text. */
  var text: String = ""
    private set(value) {
      val wasEmpty = field.isEmpty()
      field = value
      // A label that floats on content follows the field going empty or not.
      if (wasEmpty != value.isEmpty()) syncLabelProgress(animated = true)
    }

  /** The numeric value of [text] in number mode; NaN otherwise or when empty. */
  fun currentValue(): Double = if (format.mode == Mode.NUMBER) formatter.value(text) else Double.NaN

  // endregion

  // region Views

  /** Owns keyboard, editing, selection and accessibility; draws nothing but the selection highlight. */
  private inner class HiddenEditText(context: Context) : AppCompatEditText(context) {
    var ready = false

    // Touch hand-off to scrolling parents (#73). The parent may not intercept
    // until the finger has moved past the touch slop; the touch then goes back
    // to it unless the field can scroll its own text in the direction the
    // finger moves. Holding the whole touch instead (any move but a vertical
    // one) broke paging a horizontal pager from a field.
    //
    // React Native's ReactEditText decides on the first move and keeps the
    // touch whenever the field can scroll in any direction. Two of its bugs
    // stay out of here:
    // - A long-press that fired before the decision keeps the touch: the
    //   Editor then runs a selection drag (and has already disallowed
    //   intercepting) or has just placed the cursor. Handing the touch back
    //   let a ScrollView take a selection drag that drifts a little down, or a
    //   pager one that runs sideways, and the selection stuck on the first
    //   word. A long-press after the hand-back disallows intercepting again
    //   by itself, as does a cursor drag in a focused field.
    // - A field whose single line of text is longer than the field can scroll
    //   only sideways, so a vertical swipe that starts on it is the page's.
    private var detectScrollMovement = false
    private var longPressed = false
    private var downX = 0f
    private var downY = 0f
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop

    override fun onTouchEvent(event: MotionEvent): Boolean {
      when (event.actionMasked) {
        MotionEvent.ACTION_DOWN -> {
          detectScrollMovement = true
          longPressed = false
          downX = event.x
          downY = event.y
          parent?.requestDisallowInterceptTouchEvent(true)
        }
        MotionEvent.ACTION_MOVE -> if (detectScrollMovement) {
          val dx = abs(event.x - downX)
          val dy = abs(event.y - downY)
          if (longPressed) {
            detectScrollMovement = false
          } else if (dx > touchSlop || dy > touchSlop) {
            val scrollsItself = if (dy > dx) {
              canScrollVertically(-1) || canScrollVertically(1)
            } else {
              canScrollHorizontally(-1) || canScrollHorizontally(1)
            }
            if (!scrollsItself) parent?.requestDisallowInterceptTouchEvent(false)
            detectScrollMovement = false
          }
        }
      }
      val handled = super.onTouchEvent(event)
      if (event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL) {
        reassertHiddenCursor()
      }
      return handled
    }

    override fun performLongClick(): Boolean {
      val handled = super.performLongClick()
      if (handled) longPressed = true
      return handled
    }

    override fun getOffsetForPosition(x: Float, y: Float): Int {
      // A plain field draws its own text and the engine holds no glyphs for
      // it, so the EditText's own mapping is the right one. (Going through the
      // engine there found a single boundary and put every tap at index 0.)
      if (!ready || keyboard.plain) return super.getOffsetForPosition(x, y)
      return offsetForTap(x)
    }

    private val ghostPaint = android.text.TextPaint()

    override fun onDraw(canvas: Canvas) {
      super.onDraw(canvas)
      // Plain mode has no overlay, so `keepPlaceholder`'s tail is drawn here:
      // from where the field's own text ends, on its baseline, in its paint
      // and the hint colour. (onDraw's canvas is already scrolled.)
      if (!ready || !keyboard.plain || layoutDirection == LAYOUT_DIRECTION_RTL) return
      val tail = ghostTail
      val textLayout = layout ?: return
      if (tail.isEmpty()) return
      ghostPaint.set(paint)
      ghostPaint.color = currentHintTextColor
      val x = compoundPaddingLeft + textLayout.getPrimaryHorizontal(length())
      // Inside the text area, as the field clips its own text and hint: drawn
      // after super.onDraw has restored the canvas, a tail longer than the
      // room left ran over the padding to the field's edge (a full field, or
      // a long placeholder in a narrow one).
      canvas.save()
      canvas.clipRect(
        (scrollX + compoundPaddingLeft).toFloat(),
        scrollY.toFloat(),
        (scrollX + width - compoundPaddingRight).toFloat(),
        (scrollY + height).toFloat(),
      )
      if (typography.slotDigits) {
        DigitSlots.draw(canvas, tail, x, baseline.toFloat(), ghostPaint)
      } else {
        canvas.drawText(tail, x, baseline.toFloat(), ghostPaint)
      }
      canvas.restore()
    }

    override fun onSelectionChanged(selStart: Int, selEnd: Int) {
      super.onSelectionChanged(selStart, selEnd)
      if (!ready) return
      restartBlink()
      reportSelection(selStart, selEnd)
    }

    override fun clearFocus() {
      // Like React Native's ReactEditText: keep the system from handing focus straight back.
      val wasFocusable = isFocusableInTouchMode
      isFocusableInTouchMode = false
      super.clearFocus()
      isFocusableInTouchMode = wasFocusable
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
      val connection = super.onCreateInputConnection(outAttrs)
      // The platform gives every wrapping field IME_FLAG_NO_ENTER_ACTION, so
      // the IME's return key inserts a line break. One that submits instead
      // has to lose the flag, or the IME never shows the action key nor sends
      // the action - the same fix-up ReactEditText applies.
      if (keyboard.multiline && keyboard.submitBehavior != SubmitBehavior.NEWLINE) {
        outAttrs.imeOptions = outAttrs.imeOptions and EditorInfo.IME_FLAG_NO_ENTER_ACTION.inv()
      }
      return connection
    }
  }

  /// `contextMenuHidden`: an action-mode callback that never creates a menu.
  private object NoSelectionActionMode : android.view.ActionMode.Callback {
    override fun onCreateActionMode(mode: android.view.ActionMode?, menu: android.view.Menu?) = false
    override fun onPrepareActionMode(mode: android.view.ActionMode?, menu: android.view.Menu?) = false
    override fun onActionItemClicked(mode: android.view.ActionMode?, item: android.view.MenuItem?) = false
    override fun onDestroyActionMode(mode: android.view.ActionMode?) {}
  }

  private val editText = HiddenEditText(context).apply {
    // Its id mirrors the host's React tag (see `setId`); saved state would
    // then restore the text by id, which the props own instead.
    isSaveEnabled = false
  }

  /**
   * The React tag, mirrored onto the focusable `EditText`: keyboard-controller
   * identifies the focused input by that view's id, and without it sees none,
   * so its KeyboardAwareScrollView never scrolls to this field.
   */
  override fun setId(id: Int) {
    super.setId(id)
    // `setId` can run from the superclass constructor, before `editText` exists.
    @Suppress("SENSELESS_COMPARISON")
    if (editText != null) editText.id = id
  }
  private val overlay = object : View(context) {
    override fun onDraw(canvas: Canvas) {
      super.onDraw(canvas)
      drawContent(canvas, this)
    }
  }

  // endregion

  // region State

  /** One drawn glyph. The engine also reports an id and an exiting flag per slot; nothing here draws by them, so they are skipped. */
  private class Glyph {
    var character = 0
    var role = 1
    var kind = 0
    var width = 0f
    var placeholder = false
    var x = 0f
    var y = 0f
    var opacity = 1f
    var scale = 1f
    /** 0 sharp to 1, the numeric effect's full blur (see [NUMERIC_BLUR]). */
    var blur = 0f
  }

  private val engine = ReflowEngine()
  private val formatter = AmountFormatter()
  private val maskEngine = MaskEngine()
  private val density = context.resources.displayMetrics.density
  /**
   * The theme's primary text and accent colours. Resolved here, on a
   * configuration change and never per frame: each lookup allocates a
   * `TypedValue`, walks the theme and fetches a `ColorStateList`.
   */
  private var themeTextColor = resolveThemeColor(android.R.attr.textColorPrimary, Color.BLACK)
  private var themeCaretColor = resolveThemeColor(android.R.attr.colorAccent, 0xFF2196F3.toInt())
  /** `typography.color`, or the theme's. Derived whenever the fonts are rebuilt. */
  private var resolvedTextColor = themeTextColor
  /**
   * [resolvedTextColor] at hint strength: what the placeholder, the stroke and
   * the label fall back to. A React Native activity usually runs a bare
   * `AppCompat` theme with no text appearance, so `android.R.attr.textColorHint`
   * comes back as the *primary* text colour — which would draw the placeholder
   * solid black instead of the muted grey every other input on the platform
   * shows. Deriving it from the text colour, the way iOS's `.placeholderText`
   * is derived from `.label`, is theme-independent and still reads correctly
   * on a dark background.
   */
  private var mutedTextColor = muted(themeTextColor)
  /** `typography.placeholderColor`, or [mutedTextColor]. */
  private var resolvedPlaceholderColor = mutedTextColor
  /** `caret.color`, or the theme's accent. */
  private var resolvedCaretColor = themeCaretColor
  private var fonts: InputFonts = makeFonts(Typography())
  private val glyphs = ArrayList<Glyph>()
  /** Reused per frame so the JNI hop never allocates; grown on demand. */
  private var frameBuffer = DoubleArray(3 + GLYPH_FIELDS * 64)
  private var contentWidth = 0f
  private var lastReportedWidth = -1f
  private var lastReportedHeight = -1f
  /** A narrower settled size waiting for the running reflow to finish before it is reported. */
  private var pendingSizeReport = false
  private var frameScheduled = false
  private var applying = false
  /** Clearing a stale focus flag in `focus()`: not a blur anyone should hear of. */
  private var resyncingFocus = false
  /**
   * A `focus()` asked for while the view was off the window (uptime ms it
   * stays good until; 0 = none), as a screen that is navigated back to
   * refocuses its field before react-native-screens puts it back.
   */
  private var pendingFocusUntil = 0L
  /**
   * The pending `focus()` came before the view was ever on a window: a field
   * focused as it mounts (a step swapped in place, keyed by its question), not
   * a screen coming back. It is taken whatever the keyboard is doing, as
   * `autoFocus` is.
   */
  private var pendingFocusOnMount = false
  private var everAttached = false
  private var batchDepth = 0
  private var feedPending = false
  private var feedCaret = -1
  /** False until the engine was fed after construction / recycling: the first batch always feeds. */
  private var fed = false
  private var autoFocused = false
  private var blinkOn = true
  private val defaultHighlightColor: Int
  private val caretPaint = Paint(Paint.ANTI_ALIAS_FLAG)
  private val selectionPaint = Paint()
  /**
   * The edit text's cursor, which it holds on to for good (API 29+). The
   * overlay draws its own caret, and `setCursorVisible(false)` alone does not
   * keep the platform's away: the magnifier of a long-press or a handle drag
   * writes the Editor's flag straight back to visible when it closes, and the
   * cursor then showed, in the theme's accent, at the hidden text's offset
   * beside the drawn one until the next restart. Drawing nothing from here
   * whatever the Editor decides covers every such path.
   */
  private var cursorDrawable: HideableCursor? = null
  private val framePaint = Paint(Paint.ANTI_ALIAS_FLAG)
  private val labelPaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
  private val framePath = Path()
  private val arcOval = RectF()
  private val outlineGeometry = OutlineGeometry()
  /** Reused per draw so tracing the frame never allocates; grown on demand. */
  private var outlineBuffer = DoubleArray(OutlineGeometry.STRIDE * 16)
  private val labelRect = DoubleArray(4)
  /** 0 = label resting inside the field, 1 = floated onto the outline. */
  private var labelProgress = 0f
  private var labelAnimator: ValueAnimator? = null
  /**
   * The notch, on its own clock: it lags the label opening and leads it
   * closing, so the hole is never open under a label that is not there yet.
   */
  private var notchProgress = 0f
  private var notchAnimator: ValueAnimator? = null
  /** 0 = blurred, 1 = focused. Blends the stroke rather than snapping it. */
  private var focusProgress = 0f
  private var focusAnimator: ValueAnimator? = null
  private val charCache = HashMap<Int, String>()

  private val frameCallback = Choreographer.FrameCallback { frameTimeNanos ->
    frameScheduled = false
    engine.tick(frameTimeNanos / 1e9)
    if (pendingSizeReport && !engine.isAnimating()) reportIntrinsicSize()
    overlay.invalidate()
    scheduleFrameIfNeeded()
  }

  private val blink = object : Runnable {
    override fun run() {
      blinkOn = !blinkOn
      overlay.invalidate()
      if (shouldShowCaret()) postDelayed(this, BLINK_MS)
    }
  }

  init {
    val matchParent = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT)
    editText.setTextColor(Color.TRANSPARENT)
    editText.setHintTextColor(Color.TRANSPARENT)
    // `applyPlain()` makes these real again when the overlay is off.
    editText.background = null
    editText.isCursorVisible = false
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
      val cursor = HideableCursor(editText.textCursorDrawable ?: defaultCursorDrawable())
      cursorDrawable = cursor
      editText.textCursorDrawable = cursor
    }
    editText.includeFontPadding = false
    editText.setSingleLine()
    defaultHighlightColor = editText.highlightColor
    editText.addTextChangedListener(Watcher())
    // After it, and on every change, the engine's own writes included.
    editText.addTextChangedListener(object : TextWatcher {
      override fun beforeTextChanged(s: CharSequence, start: Int, count: Int, after: Int) {}

      override fun onTextChanged(s: CharSequence, start: Int, before: Int, count: Int) {}

      override fun afterTextChanged(s: Editable) {
        DigitSlots.apply(s, editText.paint, off = !slotsDigits)
      }
    })
    editText.setOnFocusChangeListener { _, focused ->
      if (resyncingFocus) return@setOnFocusChangeListener
      restartBlink()
      syncLabelProgress(animated = true)
      syncFocusProgress(animated = true)
      if (focused) {
        // This field took the keyboard over from a stand-in, if one held it.
        KeyboardHandoff.claimed()
        if (keyboard.clearTextOnFocus) {
          clear()
        } else if (keyboard.selectTextOnFocus) {
          editText.post { if (editText.hasFocus()) editText.selectAll() }
        }
      }
      // A worklet handler runs on the UI thread, before the JS one hears anything.
      if (worklets.onFocusChange != 0) {
        NitroInputWorklets.runFocusChange(worklets.onFocusChange, focused, text)
      }
      if (!focused && worklets.onEndEditing != 0) {
        NitroInputWorklets.runEndEditing(worklets.onEndEditing, text)
      }
      onFocusChange?.invoke(focused)
      if (!focused) onEndEditing?.invoke(text)
    }
    editText.setOnEditorActionListener { _, actionId, event ->
      val isEnter = event != null && event.keyCode == KeyEvent.KEYCODE_ENTER
      if (isEnter && event.action != KeyEvent.ACTION_DOWN) return@setOnEditorActionListener true
      if (actionId == EditorInfo.IME_ACTION_NONE && !isEnter) return@setOnEditorActionListener false
      // The three-way `submitBehavior`, decided the way ReactEditText decides
      // it: `submit` fires and keeps focus so a form can move on itself,
      // `blurAndSubmit` fires and dismisses the keyboard, `newline` does
      // neither - on a wrapping field it is the line break.
      val behavior = keyboard.submitBehavior
      val submits = behavior != SubmitBehavior.NEWLINE
      val blurs = behavior == SubmitBehavior.BLUR_AND_SUBMIT
      if (submits) {
        if (worklets.onKeyPress != 0) NitroInputWorklets.runKeyPress(worklets.onKeyPress, "Enter")
        if (worklets.onSubmitEditing != 0) {
          NitroInputWorklets.runSubmitEditing(worklets.onSubmitEditing, text)
        }
        onKeyPress?.invoke("Enter")
        onSubmit?.invoke(text)
      }
      if (blurs) blur()
      // Consumed unless a wrapping field is to get its line break. A single
      // line never inserts one, so there `newline` swallows the key, which is
      // what React Native does too.
      if (submits || blurs || !keyboard.multiline) return@setOnEditorActionListener true
      // A full-screen IME (landscape) renders the `returnKeyType` action even
      // on a wrapping field; next / previous must not move focus on their own.
      actionId == EditorInfo.IME_ACTION_NEXT || actionId == EditorInfo.IME_ACTION_PREVIOUS
    }
    addView(editText, matchParent)

    overlay.isClickable = false
    overlay.isFocusable = false
    overlay.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    overlay.setWillNotDraw(false)
    addView(overlay, matchParent)
    // The overlay draws a hair outside its bounds while glyphs slide through the line box.
    clipChildren = false
    clipToPadding = false

    applyKeyboard()
    applyEditTextLayout()
    editText.ready = true
    engine.setTiming(timing.durationMs / 1000.0, timing.easing.raw, timing.bounce)
    engine.setEffect(timing.effect.raw)
  }

  // endregion

  // region Fonts

  private fun resolveThemeColor(attr: Int, fallback: Int): Int {
    val value = TypedValue()
    return if (context.theme.resolveAttribute(attr, value, true)) {
      if (value.resourceId != 0) {
        try {
          context.resources.getColorStateList(value.resourceId, context.theme).defaultColor
        } catch (e: Throwable) {
          fallback
        }
      } else {
        value.data
      }
    } else {
      fallback
    }
  }

  /** [color] at placeholder strength: the same hue, its alpha multiplied down. */
  private fun muted(color: Int): Int = Color.argb(
    (Color.alpha(color) * PLACEHOLDER_ALPHA).toInt(),
    Color.red(color),
    Color.green(color),
    Color.blue(color),
  )

  /** Re-reads the theme (a light / dark switch) and everything derived from it. */
  private fun refreshThemeColors() {
    themeTextColor = resolveThemeColor(android.R.attr.textColorPrimary, Color.BLACK)
    themeCaretColor = resolveThemeColor(android.R.attr.colorAccent, 0xFF2196F3.toInt())
    deriveColors()
  }

  /** The colours the frames draw with, settled once here rather than per frame. */
  private fun deriveColors() {
    resolvedTextColor = typography.color ?: themeTextColor
    mutedTextColor = muted(resolvedTextColor)
    resolvedPlaceholderColor = typography.placeholderColor ?: mutedTextColor
    resolvedCaretColor = caret.color ?: themeCaretColor
  }

  private fun charString(codePoint: Int): String = charCache.getOrPut(codePoint) { String(Character.toChars(codePoint)) }

  private fun makeFonts(t: Typography) =
    InputFonts(t, density, resources.configuration.fontScale, context.assets, themeTextColor)

  private fun rebuildFonts() {
    deriveColors()
    fonts = makeFonts(typography)
    applyEditTextLayout()
    reportIntrinsicSize()
    overlay.invalidate()
  }

  /** Mirrors our typeface, size, alignment and affix room on the hidden edit text so its selection highlight lines up. */
  private fun applyEditTextLayout() {
    val f = fonts
    editText.typeface = f.body.typeface
    // The paints' tabular figures too, which the field's own text, its hint and
    // keepPlaceholder's tail (drawn in a copy of its paint) did not get: with a
    // font whose digits are proportional unless asked (ABC Diatype) every typed
    // "1" was narrower than the "0" of the placeholder it replaced, and the
    // rest of the placeholder slid left by the difference on each keystroke.
    // A font with no tabular figures at all is slotted (applyDigitSlots).
    editText.fontFeatureSettings = f.body.fontFeatureSettings
    // Spaced like the overlay, so the selection highlight lines up with the drawn glyphs.
    editText.letterSpacing = if (f.body.textSize > 0f) f.bodySpacing / f.body.textSize else 0f
    // Not `setTextSize` directly: the platform ignores it while auto-sizing is
    // on, which would leave the auto-size bounds stale after a font change.
    applyAutoSize()
    // TextViewCompat distributes the leading properly (and back-ports
    // `setLineHeight` below API 28), so the plain path needs no nudge of its
    // own - unlike the overlay, which positions its own glyphs.
    if (typography.lineHeightPx > 0f) {
      TextViewCompat.setLineHeight(editText, typography.lineHeightPx.roundToInt())
    } else {
      // `setLineHeight` is line spacing underneath; back to the font's own
      // once the override is gone, or the last value would stick.
      editText.setLineSpacing(0f, 1f)
    }
    // An outlined or filled frame reserves room at the sides for its stroke and
    // at the top for the floated label. A single line is centred in whatever
    // height the caller gives it, so only the top is padded there - that moves
    // the centred text down rather than leaving it put. A wrapping field
    // reports its own height and starts at the top, so nothing else is going to
    // put space between its first line and the stroke: it pays for both edges.
    val side = frameSideInsetPx.roundToInt()
    val framePadding = if (inputFrame.draws && keyboard.multiline) {
      (InputFrame.FRAME_PADDING_DP * density).roundToInt()
    } else {
      0
    }
    // An outlined field's floated label straddles the top stroke, so half of it
    // hangs back into the box. A single line is centred well below it; a
    // wrapping field's first line starts at the top, right where the label is,
    // so it has to be paid for - as it is on iOS, or the same props would give
    // the two platforms different heights.
    val labelOverhang = if (inputFrame.draws && keyboard.multiline &&
      inputFrame.hasLabel && inputFrame.variant != Variant.FILLED
    ) {
      (floatedLabelSizePx / 2f).roundToInt()
    } else {
      0
    }
    // Relative: the prefix sits at the start edge and the suffix at the end,
    // so under a right-to-left layout the room for them swaps sides too.
    editText.setPaddingRelative(
      side + f.affixRoom(format.prefix, InputRole.PREFIX).roundToInt(),
      frameTopInsetPx.roundToInt() + framePadding + labelOverhang,
      side + f.affixRoom(format.suffix, InputRole.SUFFIX).roundToInt(),
      framePadding,
    )
    applyAffixes()
    val vertical = if (!keyboard.multiline) Gravity.CENTER_VERTICAL else when (keyboard.textAlignVertical) {
      TextAlignVertical.CENTER -> Gravity.CENTER_VERTICAL
      TextAlignVertical.BOTTOM -> Gravity.BOTTOM
      else -> Gravity.TOP
    }
    editText.gravity = vertical or when (alignment) {
      Alignment.AUTO -> Gravity.START
      Alignment.LEFT -> Gravity.LEFT
      Alignment.CENTER -> Gravity.CENTER_HORIZONTAL
      Alignment.RIGHT -> Gravity.RIGHT
    }
    applyDigitSlots()
  }

  /**
   * Gives the edit text's digits, and its hint's, the widest digit's advance
   * when the font has no tabular figures ([DigitSlots]), as [InputFonts] does
   * for the overlay and the measure. A secure field's bullets stand where the
   * digits are, so it has none.
   */
  /** Whether the edit text's own digits are slotted: when asked, and not under a secure field's bullets. */
  private val slotsDigits: Boolean
    get() = typography.slotDigits && !keyboard.secureTextEntry

  private fun applyDigitSlots() {
    editText.text?.let { DigitSlots.apply(it, editText.paint, off = !slotsDigits) }
    applyHint(force = true)
  }

  // endregion

  // region Keyboard

  private fun applyKeyboard() {
    val k = keyboard
    val numberMode = format.mode == Mode.NUMBER
    var textType = InputType.TYPE_CLASS_TEXT
    // Number / phone classes are applied as the *raw* input type: `setInputType`
    // would install a DigitsKeyListener that filters every programmatic set too,
    // and "1,234" has to survive it.
    var rawType: Int? = null
    when (k.keyboardType) {
      KeyboardType.DEFAULT, KeyboardType.ASCII_CAPABLE -> {}
      KeyboardType.NUMBER_PAD -> rawType = InputType.TYPE_CLASS_NUMBER
      KeyboardType.DECIMAL_PAD, KeyboardType.NUMERIC -> rawType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL
      KeyboardType.NUMBERS_AND_PUNCTUATION ->
        rawType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL or InputType.TYPE_NUMBER_FLAG_SIGNED
      KeyboardType.EMAIL_ADDRESS -> textType = textType or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS
      KeyboardType.PHONE_PAD -> rawType = InputType.TYPE_CLASS_PHONE
      KeyboardType.URL -> textType = textType or InputType.TYPE_TEXT_VARIATION_URI
    }
    if (!numberMode && rawType == null) {
      textType = textType or when (k.autoCapitalize) {
        AutoCapitalize.NONE -> 0
        AutoCapitalize.SENTENCES -> InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
        AutoCapitalize.WORDS -> InputType.TYPE_TEXT_FLAG_CAP_WORDS
        AutoCapitalize.CHARACTERS -> InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS
      }
      textType = textType or if (k.autoCorrect) InputType.TYPE_TEXT_FLAG_AUTO_CORRECT else InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
      if (!k.spellCheck) textType = textType or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
    }
    // A password variation is what keeps the IME from suggesting, learning or
    // showing the text; the overlay does the masking itself (see `feedEngine`).
    if (k.secureTextEntry) {
      textType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
      rawType = null
    }
    if (k.multiline) {
      // TYPE_TEXT_FLAG_MULTI_LINE is what makes the IME offer a return key that
      // inserts a newline rather than submitting.
      textType = textType or InputType.TYPE_TEXT_FLAG_MULTI_LINE
    }
    // setInputType, setSingleLine and a new transformation each put the caret
    // back at 0: a secureTextEntry toggle on a focused field moved it
    // (react-native#38676). Put it back where it was.
    val selectionStart = editText.selectionStart
    val selectionEnd = editText.selectionEnd
    editText.inputType = textType
    // A password input type switches the field to monospace, so its bullets
    // were wider than the field measures them; React Native's TextInput puts
    // the typeface back the same way.
    if (k.secureTextEntry) {
      editText.typeface = fonts.body.typeface
      editText.fontFeatureSettings = fonts.body.fontFeatureSettings
    }
    if (rawType != null) editText.setRawInputType(rawType)
    if (k.multiline) {
      editText.setSingleLine(false)
      editText.setHorizontallyScrolling(false)
      editText.maxLines = if (k.numberOfLines > 0) k.numberOfLines else Int.MAX_VALUE
      if (k.numberOfLines > 0) editText.minLines = k.numberOfLines
      editText.isVerticalScrollBarEnabled = k.scrollEnabled
      editText.movementMethod = android.text.method.ArrowKeyMovementMethod.getInstance()
    } else {
      editText.setSingleLine()
      editText.maxLines = 1
      editText.minLines = 1
    }
    // setSingleLine swaps the transformation the password input type installed
    // for a single-line one, and a plain field draws the EditText's own text.
    if (k.secureTextEntry) {
      editText.transformationMethod = android.text.method.PasswordTransformationMethod.getInstance()
    }
    applyDigitSlots()
    val length = editText.text?.length ?: 0
    if (selectionStart >= 0 && (editText.selectionStart != selectionStart || editText.selectionEnd != selectionEnd)) {
      editText.setSelection(minOf(selectionStart, length), minOf(maxOf(selectionStart, selectionEnd), length))
    }
    editText.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or when (k.returnKeyType) {
      ReturnKeyType.DEFAULT -> EditorInfo.IME_ACTION_UNSPECIFIED
      ReturnKeyType.DONE -> EditorInfo.IME_ACTION_DONE
      ReturnKeyType.GO -> EditorInfo.IME_ACTION_GO
      ReturnKeyType.NEXT -> EditorInfo.IME_ACTION_NEXT
      ReturnKeyType.SEARCH -> EditorInfo.IME_ACTION_SEARCH
      ReturnKeyType.SEND -> EditorInfo.IME_ACTION_SEND
    }
    // Text mode only, as on iOS. A mask's pattern is its own length, and
    // `setEditable` replaces through the `Editable`, which re-runs the filters:
    // a length filter there clipped the mask's punctuation off the end.
    editText.filters = if (format.mode == Mode.TEXT && k.maxLength > 0) {
      arrayOf<InputFilter>(CodePointLengthFilter(k.maxLength))
    } else {
      emptyArray<InputFilter>()
    }
    editText.isEnabled = k.editable
    editText.isFocusable = k.editable
    editText.isFocusableInTouchMode = k.editable
    applyPlain()
    syncAccessibilityFromHost()
    editText.showSoftInputOnFocus = k.showSoftInputOnFocus
    editText.setTextIsSelectable(false)
    editText.isLongClickable = !k.contextMenuHidden
    editText.customSelectionActionModeCallback = if (k.contextMenuHidden) NoSelectionActionMode else null
    if (k.autofillHint != null) {
      editText.setAutofillHints(k.autofillHint)
      editText.importantForAutofill = IMPORTANT_FOR_AUTOFILL_YES
    } else {
      editText.setAutofillHints(null)
      editText.importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO
    }
    if (!k.editable && editText.hasFocus()) blur()
    if (editText.hasFocus()) inputMethodManager()?.restartInput(editText)
  }

  /**
   * React Native applies `testID` and `accessibilityLabel` to the *host* view
   * that contains this one, but the EditText is the element e2e tools and
   * TalkBack interact with, so they are copied down.
   */
  private fun syncAccessibilityFromHost() {
    // The props carry the identity explicitly; the host view's own tag is the
    // fallback for a caller that set it natively.
    val testId = keyboard.testID ?: (parent as? android.view.View)?.tag as? String
    if (editText.tag != testId) editText.tag = testId
    // React Native also keys the testID under its own id, which is what e2e
    // tooling reads; mirror both.
    runCatching { editText.setTag(com.facebook.react.R.id.react_test_id, testId) }
    // A floating label is the field's visible name, but it is drawn on the
    // canvas - TalkBack cannot see it. Without this a field whose only name is
    // its `label` is announced as an unnamed edit box. An explicit
    // `accessibilityLabel` still wins.
    val label: CharSequence? = keyboard.accessibilityLabel
      ?: (parent as? android.view.View)?.contentDescription
      ?: inputFrame.label.ifEmpty { null }
    if (editText.contentDescription != label) editText.contentDescription = label
  }

  /**
   * `adjustsFontSizeToFit` in plain mode. The overlay implements it by scaling
   * the glyphs it draws, which is no help once the EditText is drawing itself,
   * so the platform's own auto-sizing has to take over - iOS uses
   * `adjustsFontSizeToFitWidth` for the same reason. Without this the prop was
   * a silent no-op on Android for every `NitroInput`.
   */
  private var prefixView: TextView? = null
  private var suffixView: TextView? = null

  /**
   * Prefix and suffix in plain mode. The overlay draws them as glyphs while it
   * is up, which is no help once the EditText draws itself - iOS uses real
   * `leftView` / `rightView` accessories for the same reason. Without these the
   * EditText's padding reserved the space (see `applyEditTextLayout`) and
   * nothing filled it, so a currency symbol was simply a gap.
   */
  private fun applyAffixes() {
    prefixView = affixView(prefixView, format.prefix, InputRole.PREFIX, Gravity.START)
    suffixView = affixView(suffixView, format.suffix, InputRole.SUFFIX, Gravity.END)
  }

  private fun affixView(existing: TextView?, affix: String, role: InputRole, edge: Int): TextView? {
    if (!keyboard.plain || affix.isEmpty()) {
      existing?.let { removeView(it) }
      return null
    }
    val paint = fonts.paint(role)
    val view = existing ?: TextView(context).also {
      it.isClickable = false
      it.isFocusable = false
      it.includeFontPadding = false
      it.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
      addView(it, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.MATCH_PARENT))
    }
    val side = frameSideInsetPx.roundToInt()
    (view.layoutParams as LayoutParams).gravity = edge or Gravity.CENTER_VERTICAL
    view.setPaddingRelative(if (edge == Gravity.START) side else 0, frameTopInsetPx.roundToInt(),
                            if (edge == Gravity.END) side else 0, 0)
    view.gravity = Gravity.CENTER_VERTICAL
    view.typeface = paint.typeface
    view.fontFeatureSettings = paint.fontFeatureSettings
    view.setTextSize(TypedValue.COMPLEX_UNIT_PX, paint.textSize)
    view.letterSpacing = if (paint.textSize > 0f) fonts.spacing(role) / paint.textSize else 0f
    // The seam against the text, and the affix's own offset.
    val seam = fonts.affixRoom(affix, role) - fonts.width(affix, role) - fonts.spacing(role) * affix.codePointCount(0, affix.length)
    val extra = seam.roundToInt().coerceAtLeast(0)
    view.setPaddingRelative(view.paddingStart + if (edge == Gravity.END) extra else 0, view.paddingTop,
                            view.paddingEnd + if (edge == Gravity.START) extra else 0, view.paddingBottom)
    view.translationY = if (role == InputRole.PREFIX) fonts.prefixOffset else fonts.suffixOffset
    view.setTextColor(resolvedTextColor)
    if (view.text?.toString() != affix) view.text = affix
    return view
  }

  private fun applyAutoSize() {
    // The size (and, from applyEditTextLayout, the padding) is the edit
    // text's own again; the next frame lays it under the overlay once more.
    if (followedGeometry != null) {
      followedGeometry = null
      overlay.invalidate()
    }
    val t = typography
    // Only in plain mode: with the overlay up it scales the glyphs itself (see
    // `contentLayout`), and the two would fight.
    if (!keyboard.plain || !t.adjustsFontSizeToFit) {
      TextViewCompat.setAutoSizeTextTypeWithDefaults(editText, TextViewCompat.AUTO_SIZE_TEXT_TYPE_NONE)
      editText.setTextSize(TypedValue.COMPLEX_UNIT_PX, fonts.body.textSize)
      return
    }
    val max = fonts.body.textSize.roundToInt().coerceAtLeast(2)
    val min = (fonts.body.textSize * t.minimumFontScale).roundToInt().coerceIn(1, max - 1)
    TextViewCompat.setAutoSizeTextTypeUniformWithConfiguration(
      editText, min, max, 1, TypedValue.COMPLEX_UNIT_PX,
    )
  }

  /** Switches between "hidden EditText + overlay" and "the EditText draws itself". */
  private fun applyPlain() {
    if (keyboard.plain) {
      overlay.visibility = GONE
      stopAnimation()
      engine.reset()
      editText.setTextColor(resolvedTextColor)
      editText.setHintTextColor(resolvedPlaceholderColor)
      applyHighlightColor()
      applyNativeCursor()
      applyAutoSize()
      applyAffixes()
      applyTextAlignment()
      releaseEditTextGeometry()
      // The width now comes from the field, not the engine.
      reportIntrinsicSize()
    } else {
      overlay.visibility = VISIBLE
      editText.setTextColor(Color.TRANSPARENT)
      editText.setHintTextColor(Color.TRANSPARENT)
      applyHighlightColor()
      applyNativeCursor()
      applyAutoSize()
      applyAffixes()
      editText.textAlignment = TEXT_ALIGNMENT_VIEW_START
    }
  }

  /**
   * The overlay draws its own caret, so the `EditText`'s is switched off for it.
   * In `plain` mode there is no overlay and the system caret is the caret —
   * tinted with `cursorColor` where the platform allows it.
   */
  private fun applyNativeCursor() {
    val visible = wantsNativeCursor
    cursorDrawable?.let {
      it.hidden = !visible
      if (visible) caret.color?.let { color -> it.setTint(color) } ?: it.setTintList(null)
      editText.invalidate()
    }
    val flag = wantsCursorFlag
    if (editText.isCursorVisible != flag) editText.isCursorVisible = flag
  }

  /** The system cursor is drawn: plain mode only. */
  private val wantsNativeCursor: Boolean
    get() = keyboard.plain && !caret.hidden

  /**
   * The Editor's cursor flag. It also gates the insertion handle (the
   * teardrop under the caret), so the overlay modes keep it on and hide the
   * cursor with [cursorDrawable] instead - from API 29, where the drawable can
   * be set. Below that the flag is the only way to hide the cursor, and the
   * overlay field goes without the handle, as before. Right-to-left as well:
   * the edit text does not follow the drawn glyphs there (see
   * [followOverlayGeometry]), so the handle would sit at the hidden text, away
   * from the drawn caret. `caretHidden` turns both off, like a plain
   * `TextInput`'s.
   */
  private val wantsCursorFlag: Boolean
    get() = !caret.hidden && (keyboard.plain || (cursorDrawable != null && !isRtl))

  /**
   * Puts the Editor's own cursor flag back to hidden after a touch. Its
   * magnifier sets that flag to visible when it closes, without going through
   * `setCursorVisible`, so `isCursorVisible` still reads false and setting it
   * again would be a no-op: going through true resyncs it. Only where the
   * flag is meant to be off (below API 29, and `caretHidden`); elsewhere the
   * hidden [cursorDrawable] keeps the cursor from drawing.
   */
  private fun reassertHiddenCursor() {
    if (wantsCursorFlag) return
    editText.isCursorVisible = true
    editText.isCursorVisible = false
  }

  /**
   * With the overlay up the selection is drawn under its glyphs (see
   * `drawContent`): the edit text's own highlight sat at the hidden text's
   * geometry, beside them. In plain mode the field draws it.
   */
  private fun applyHighlightColor() {
    editText.highlightColor = if (keyboard.plain) caret.selectionColor ?: defaultHighlightColor else Color.TRANSPARENT
  }

  /** A 2 dp bar in the text colour, for a theme with no `textCursorDrawable`. */
  private fun defaultCursorDrawable(): android.graphics.drawable.Drawable =
    android.graphics.drawable.GradientDrawable().apply {
      setColor(editText.currentTextColor)
      setSize((2 * density).roundToInt(), 1)
    }

  /** A cursor drawable that can draw nothing; see [cursorDrawable]. */
  private class HideableCursor(base: android.graphics.drawable.Drawable) :
    android.graphics.drawable.DrawableWrapper(base) {
    var hidden = false
    override fun draw(canvas: Canvas) {
      if (!hidden) super.draw(canvas)
    }
  }

  /** The edit text's padding start and text size while it follows the overlay; null while it does not. */
  private var followedGeometry: Pair<Int, Float>? = null

  /**
   * Lays the hidden edit text's text out under the overlay's body glyphs at
   * rest: from where the first one is drawn, at the shrunk size. The Editor
   * places the selection handles, the Cut/Copy/Paste toolbar and the magnifier
   * from the edit text's layout, which otherwise sat at the start of the
   * field at full size while the overlay drew the text centred, or shrunk.
   * Only for a single left-to-right line that is not scrolled; the rest keeps
   * the edit text's own layout, as before.
   */
  private fun followOverlayGeometry(side: Float) {
    val layout = restingLayout(side)
    if (keyboard.plain || keyboard.multiline || isRtl || layout.originX < 0f) {
      if (followedGeometry != null) post { releaseEditTextGeometry() }
      return
    }
    val start = (side + layout.originX + engine.restingCaretX(0).toFloat() * layout.fit).roundToInt()
    val size = fonts.body.textSize * layout.fit
    val wanted = start to size
    if (wanted == followedGeometry) return
    followedGeometry = wanted
    // Not from inside a draw: both relayout the edit text.
    post {
      if (followedGeometry != wanted) return@post
      editText.setPadding(start, editText.paddingTop, side.roundToInt(), editText.paddingBottom)
      editText.setTextSize(TypedValue.COMPLEX_UNIT_PX, size)
    }
  }

  /**
   * Where the content sits once the current animation settles, in the frame's
   * box. Shares [contentLayout]'s scratch: read it before the next call.
   */
  private fun restingLayout(side: Float): ContentLayout {
    val boxWidth = max(0, (overlay.width - side * 2f).roundToInt())
    val boxHeight = max(0, (overlay.height - frameTopInsetPx).roundToInt())
    return contentLayout(boxWidth, boxHeight, engine.targetWidth().toFloat())
  }

  /** Back to the edit text's own layout (`applyEditTextLayout`). */
  private fun releaseEditTextGeometry() {
    if (followedGeometry == null) return
    followedGeometry = null
    applyEditTextLayout()
  }

  private fun inputMethodManager(): InputMethodManager? =
    context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager

  private fun maybeAutoFocus() {
    if (!keyboard.autoFocus || autoFocused || !isAttachedToWindow) return
    autoFocused = true
    post { focus() }
  }

  // endregion

  // region Public API

  fun focus() {
    if (!keyboard.editable) return
    if (!isAttachedToWindow || !isShown) {
      // Off the window, or on it but hidden (a hidden <Activity>, or a
      // subtree shown in the same commit that asks for focus): an invisible
      // view cannot take focus. Honour it once the view is attached and shown.
      pendingFocusUntil = SystemClock.uptimeMillis() + 1000
      pendingFocusOnMount = !everAttached
      return
    }
    pendingFocusUntil = 0
    editText.isFocusableInTouchMode = true
    val focusedInWindow = editText.rootView?.findFocus()
    if (editText.isFocused && focusedInWindow !== editText) {
      // Flagged focused while another view has the window's focus: a screen
      // container (react-native-screens' ScreensFrameLayout) skips
      // `clearFocus()` while a screen is invisible mid-transition, so a field
      // on a screen that was covered comes back still flagged. `requestFocus()`
      // is a no-op on it then, and the IME ignores it. The view that really
      // has focus lets go first (clearing ours alone would cut its focus chain
      // and leave it flagged in turn), then the stale flag is dropped quietly.
      focusedInWindow?.clearFocus()
      resyncingFocus = true
      try {
        editText.clearFocus()
      } finally {
        resyncingFocus = false
      }
    }
    if (!editText.hasFocus()) editText.requestFocus()
    // `showSoftInputOnFocus: false` keeps focus and the caret but no keyboard;
    // the EditText honours it on its own, so only the explicit ask is guarded.
    // No flags, as ReactEditText asks: `SHOW_IMPLICIT` is deprecated and only
    // ever let the platform decline to show the keyboard.
    if (keyboard.showSoftInputOnFocus) {
      inputMethodManager()?.showSoftInput(editText, 0)
    }
  }

  /// Moves the caret/selection to `start`..`end`, in code points.
  fun setSelection(start: Int, end: Int) {
    val count = text.codePointCount(0, text.length)
    val lower = start.coerceIn(0, count)
    val upper = end.coerceIn(lower, count)
    val from = text.offsetByCodePoints(0, lower)
    val to = text.offsetByCodePoints(0, upper)
    if (editText.selectionStart == from && editText.selectionEnd == to) return
    editText.setSelection(from, to)
  }

  /// Reports the caret/selection in code points, and only when it moved.
  private fun reportSelection(selStart: Int, selEnd: Int) {
    // A worklet handler counts as a listener too - returning on the JS one
    // alone would make a field with only a worklet report nothing.
    val handler = onSelectionChange
    if (handler == null && worklets.onSelectionChange == 0) return
    if (selStart < 0 || selEnd < 0) return
    val current = text
    val start = current.codePointCount(0, selStart.coerceIn(0, current.length))
    val end = current.codePointCount(0, selEnd.coerceIn(0, current.length))
    if (lastReportedSelection?.first == start && lastReportedSelection?.second == end) return
    lastReportedSelection = start to end
    if (worklets.onSelectionChange != 0) {
      NitroInputWorklets.runSelectionChange(worklets.onSelectionChange, start, end)
    }
    handler?.invoke(start, end)
  }

  fun blur() {
    pendingFocusUntil = 0
    if (!editText.hasFocus()) {
      // `Keyboard.dismiss()` while a field that just left the screen holds the
      // keyboard for the next one: nothing is focused, so let it go now.
      KeyboardHandoff.letGo()
      return
    }
    editText.clearFocus()
    inputMethodManager()?.hideSoftInputFromWindow(editText.windowToken, 0)
  }

  /**
   * About to be unmounted (`NitroInput` calls this before the view is removed):
   * hand the IME to a stand-in so it stays up for the next field to focus.
   */
  fun handOffKeyboardIfFocused() {
    if (keyboard.keyboardHandoffMs <= 0 || !keyboard.showSoftInputOnFocus || !editText.hasFocus()) return
    KeyboardHandoff.hold(editText, keyboard.keyboardHandoffMs)
  }

  /** Empties the field, reflowing the characters away. */
  fun clear() = setProgrammatic("", notify = true)

  /** Replaces the text (formatted in number mode), caret at the end. */
  fun replaceText(value: String) = setProgrammatic(conform(value), notify = true)

  /** Number mode: shows [value] formatted; NaN empties the field. */
  fun setValue(value: Double) = setProgrammatic(formatter.format(value), notify = true)

  /** Applies the `text` prop: like [replaceText], but silently (JS already knows). */
  fun applyText(value: String) = setProgrammatic(conform(value), notify = false)

  /** Runs [block] with engine feeds coalesced into one commit at the end. */
  fun batch(block: () -> Unit) {
    batchDepth++
    try {
      block()
    } finally {
      batchDepth--
      if (batchDepth == 0 && (feedPending || !fed)) {
        feedPending = false
        val caret = feedCaret
        feedCaret = -1
        feedEngine(caret)
      }
    }
  }

  /** Re-sends the last reported intrinsic size (e.g. after a listener was attached). */
  fun resendIntrinsicSize() {
    if (lastReportedWidth < 0f) return
    onIntrinsicSizeChange?.invoke(lastReportedWidth, lastReportedHeight)
  }

  fun stopAnimation() {
    if (frameScheduled) {
      Choreographer.getInstance().removeFrameCallback(frameCallback)
      frameScheduled = false
    }
    labelAnimator?.cancel()
    labelAnimator = null
    notchAnimator?.cancel()
    notchAnimator = null
    focusAnimator?.cancel()
    focusAnimator = null
  }

  /**
   * Returns the view to its pristine state so Fabric can reuse it for a new
   * element (RecyclableView). Props are re-applied by Nitro afterwards.
   */
  fun resetForRecycle() {
    worklets = Worklets()
    pendingFocusUntil = 0
    pendingFocusOnMount = false
    everAttached = false
    inputFrame = Frame()
    labelProgress = 0f
    notchProgress = 0f
    focusProgress = 0f
    stopAnimation()
    removeCallbacks(blink)
    blur()
    applying = true
    editText.setText("")
    applying = false
    text = ""
    engine.reset()
    glyphs.clear()
    contentWidth = 0f
    lastReportedWidth = -1f
    lastReportedHeight = -1f
    pendingSizeReport = false
    feedPending = false
    feedCaret = -1
    fed = false
    autoFocused = false
    batch {
      format = Format()
      typography = Typography()
      timing = Timing()
      keyboard = Keyboard()
      caret = Caret()
      alignment = Alignment.AUTO
    }
    // Last: the defaults above fed the engine an empty text, which it would
    // take for its first, so the next element's text slid in instead of
    // showing as it is (the engine snaps only its first text).
    engine.reset()
    glyphs.clear()
    contentWidth = 0f
    fed = false
    // onTextChange, onFocusChange, onSubmit and onIntrinsicSizeChange are the
    // hybrid's wiring, not the element's props: they stay across recycling
    // (the hybrid clears its own callback props).
    overlay.invalidate()
  }

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    everAttached = true
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
      animatorScale = -1f
      context.contentResolver.registerContentObserver(
        Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE), false, animatorScaleObserver,
      )
    }
    scheduleFrameIfNeeded()
    restartBlink()
    syncAccessibilityFromHost()
    maybeAutoFocus()
    focusIfPending()
  }

  override fun onVisibilityChanged(changedView: View, visibility: Int) {
    super.onVisibilityChanged(changedView, visibility)
    if (isShown) focusIfPending()
  }

  /** A `focus()` asked for while the view was off the window or hidden. */
  private fun focusIfPending() {
    if (pendingFocusUntil <= 0 || !isAttachedToWindow || !isShown) return
    // A screen coming back takes it only while the keyboard is still up (held
    // for this field, or another field has it): a keyboard dismissed during
    // the transition stays down. A field focused as it mounts takes it anyway.
    val wanted = SystemClock.uptimeMillis() < pendingFocusUntil &&
      (pendingFocusOnMount || KeyboardHandoff.isHolding || imeVisible())
    pendingFocusUntil = 0
    pendingFocusOnMount = false
    if (wanted) post { focus() }
  }

  private fun imeVisible(): Boolean =
    androidx.core.view.ViewCompat.getRootWindowInsets(this)
      ?.isVisible(androidx.core.view.WindowInsetsCompat.Type.ime()) == true

  override fun onDetachedFromWindow() {
    stopAnimation()
    removeCallbacks(blink)
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
      context.contentResolver.unregisterContentObserver(animatorScaleObserver)
    }
    super.onDetachedFromWindow()
  }

  override fun onConfigurationChanged(newConfig: Configuration?) {
    super.onConfigurationChanged(newConfig)
    // The paints resolve the theme's colours and the system font scale when
    // they are built; a light / dark switch or a text-size change rebuilds
    // them, and a plain field's own text colour follows.
    refreshThemeColors()
    rebuildFonts()
    applyPlain()
    invalidate()
  }

  override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
    super.onSizeChanged(w, h, oldw, oldh)
    overlay.invalidate()
    // Props land after the view is attached, so the host's testID is only
    // reliable once it has been measured.
    syncAccessibilityFromHost()
  }

  // endregion

  // region Text flow

  /** Text mode truncates to `maxLength`; number mode formats. */
  private fun conform(value: String): String =
    InputText.conform(value, format, formatter, maskEngine, keyboard.maxLength)

  private fun setProgrammatic(value: String, notify: Boolean) {
    var next = value
    if (worklets.transform != 0) {
      val count = next.codePointCount(0, next.length)
      val transformed = NitroInputWorklets.runTransform(
        worklets.transform, next, text, count, count,
        codePointIndex(text, editText.selectionStart), codePointIndex(text, editText.selectionEnd),
      )
      if (transformed != null) next = transformed
    }
    if (next == text && next == editText.text.toString()) return
    applying = true
    editText.setText(next)
    editText.text?.let { Selection.setSelection(it, it.length) }
    applying = false
    val changed = next != text
    text = next
    requestFeed(-1)
    if (!changed) return
    // A wrapping field's height follows its text, whichever way it arrived.
    if (keyboard.multiline) post { reportIntrinsicSize() }
    if (notify) {
      notifyChange()
    } else {
      // The `text` prop is silent for `onChangeText`, as it is for a
      // TextInput, but a mask reports what the new text fills in on every
      // route (iOS does the same), so the app learns `complete` for a value it set.
      reportMaskChange()
    }
  }

  /** Worklet callbacks first (synchronously, on this thread), then the JS ones. */
  private fun notifyChange() {
    if (worklets.onChangeText != 0) NitroInputWorklets.runChangeText(worklets.onChangeText, text)
    if (worklets.onChangeValue != 0 && format.mode == Mode.NUMBER) NitroInputWorklets.runChangeValue(worklets.onChangeValue, currentValue())
    reportMaskChange()
    onTextChange?.invoke(text, currentValue())
  }

  /** `onChangeMask`, derived from the settled text so every route reports the same thing. */
  private fun reportMaskChange() {
    if (format.mode != Mode.MASK) return
    maskEngine.applyAll(text, text.codePointCount(0, text.length), true, format.maskAutocomplete, false)
    onMaskChange?.invoke(text, maskEngine.lastExtracted(), maskEngine.lastTailPlaceholder(), maskEngine.lastComplete())
  }

  /** Every change to the edit text (typing, backspace, paste, IME) lands here and goes through the engine. */
  private inner class Watcher : TextWatcher {
    private var previous = ""
    private var start = 0
    private var count = 0
    private var replacement = ""
    private var previousSelectionStart = 0
    private var previousSelectionEnd = 0

    override fun beforeTextChanged(s: CharSequence, start: Int, count: Int, after: Int) {
      if (applying) return
      previous = s.toString()
      this.start = start
      this.count = count
      previousSelectionStart = codePointIndex(previous, editText.selectionStart)
      previousSelectionEnd = codePointIndex(previous, editText.selectionEnd)
    }

    override fun onTextChanged(s: CharSequence, start: Int, before: Int, count: Int) {
      if (applying) return
      replacement = s.subSequence(start, min(s.length, start + count)).toString()
      // Like React Native's `onKeyPress`: the inserted text, or 'Backspace'.
      // Only for real key events — the watcher also runs for the initial set.
      if (editText.hasFocus()) {
        // A wrapping field's IME commits the line break as text; React Native
        // reports that as the Enter key, and so does the single-line path.
        val key = when (replacement) {
          "" -> "Backspace"
          "\n" -> "Enter"
          else -> replacement
        }
        if (worklets.onKeyPress != 0) NitroInputWorklets.runKeyPress(worklets.onKeyPress, key)
        onKeyPress?.invoke(key)
      }
    }

    override fun afterTextChanged(s: Editable) {
      if (applying) return
      handleUserEdit(s, previous, start, count, replacement, previousSelectionStart, previousSelectionEnd)
    }
  }

  private fun handleUserEdit(
    editable: Editable,
    previous: String,
    start: Int,
    count: Int,
    replacement: String,
    previousSelectionStart: Int,
    previousSelectionEnd: Int,
  ) {
    var caretCodePoints: Int
    if (format.mode == Mode.MASK) {
      val cpStart = codePointIndex(previous, start)
      val cpEnd = codePointIndex(previous, start + count)
      val next = maskEngine.applyEdit(
        previous, cpStart, cpEnd, replacement, format.maskAutocomplete, format.maskAutoSkip,
      )
      val caret = maskEngine.lastCaret()
      if (next != editable.toString()) {
        setEditable(editable, next, caret)
      } else {
        val sel = utf16Index(next, caret)
        if (editText.selectionStart != sel || editText.selectionEnd != sel) {
          applying = true
          Selection.setSelection(editable, sel)
          applying = false
        }
      }
      caretCodePoints = caret
    } else if (format.mode == Mode.NUMBER) {
      val cpStart = codePointIndex(previous, start)
      val cpEnd = codePointIndex(previous, start + count)
      val next = formatter.applyEdit(previous, cpStart, cpEnd, replacement)
      val caret = formatter.lastCaret()
      if (!formatter.lastAccepted()) {
        // Too many digits: the keystroke never shows.
        setEditable(editable, previous, caret)
        return
      }
      if (next != editable.toString()) {
        setEditable(editable, next, caret)
      } else {
        val sel = utf16Index(next, caret)
        if (editText.selectionStart != sel || editText.selectionEnd != sel) {
          applying = true
          Selection.setSelection(editable, sel)
          applying = false
        }
      }
      caretCodePoints = caret
    } else {
      caretCodePoints = codePointIndex(editable.toString(), start + replacement.length)
    }
    if (worklets.transform != 0) {
      val current = editable.toString()
      val transformed = NitroInputWorklets.runTransform(
        worklets.transform, current, previous, caretCodePoints, caretCodePoints, previousSelectionStart, previousSelectionEnd,
      )
      if (transformed != null) {
        val length = transformed.codePointCount(0, transformed.length)
        val selStart = NitroInputWorklets.lastSelectionStart().let { if (it < 0) length else min(it, length) }
        val selEnd = NitroInputWorklets.lastSelectionEnd().coerceIn(selStart, length)
        setEditable(editable, transformed, selStart, selEnd)
        caretCodePoints = selStart
      }
    }
    val updated = editable.toString()
    if (updated == text) return
    text = updated
    requestFeed(caretCodePoints)
    // A wrapping field's height follows its text; the glyph engine is off, so
    // nothing else would ask.
    if (keyboard.multiline) post { reportIntrinsicSize() }
    notifyChange()
  }

  /** Replaces only the span that differs (a comma that appeared, a mask's punctuation), not the whole editable. */
  private fun setEditable(editable: Editable, value: String, caretCodePoints: Int, selectionEndCodePoints: Int = caretCodePoints) {
    applying = true
    val current = editable.toString()
    var prefix = 0
    while (prefix < current.length && prefix < value.length && current[prefix] == value[prefix]) prefix++
    var suffix = 0
    while (suffix < current.length - prefix && suffix < value.length - prefix &&
      current[current.length - 1 - suffix] == value[value.length - 1 - suffix]) suffix++
    if (prefix + suffix < current.length || prefix + suffix < value.length) {
      editable.replace(prefix, current.length - suffix, value, prefix, value.length - suffix)
    }
    Selection.setSelection(editable, utf16Index(value, caretCodePoints), utf16Index(value, selectionEndCodePoints))
    applying = false
  }

  /** Feeds now, or once at the end of the enclosing [batch] (-1 wins over a caret). */
  private fun requestFeed(caret: Int) {
    if (batchDepth > 0) {
      feedCaret = if (feedPending && feedCaret == -1) -1 else caret
      feedPending = true
    } else {
      feedEngine(caret)
    }
  }

  /** Hands the engine the prefix, body (or placeholder) and suffix as glyphs and commits. */
  private fun feedEngine(caret: Int) {
    // A plain field draws its own text and never feeds the engine, but its
    // width still has to reach React for `autoWidth`; every text, font, affix
    // and hint change comes through here.
    if (keyboard.plain) {
      // The EditText draws the kept placeholder's tail itself (HiddenEditText.onDraw).
      editText.invalidate()
      reportIntrinsicSize()
      return
    }
    engine.setReduceMotion(animationsDisabled())
    engine.beginText()
    val hint = effectivePlaceholder
    val showPlaceholder = text.isEmpty() && hint.isNotEmpty()
    // `secureTextEntry` masks what the overlay draws: the EditText keeps the
    // real text (the IME and autofill need it), every drawn glyph is a bullet.
    val body = if (keyboard.secureTextEntry) InputText.bullets(text) else text
    val numberKinds = format.mode == Mode.NUMBER
    // The same walk sizes the field before it mounts (InputSizing).
    InputGlyphs.walk(fonts, format, if (showPlaceholder) hint else body, showPlaceholder, ghostTail) { cp, role, placeholder, advance ->
      val kind = if (numberKinds && role == InputRole.BODY) formatter.kindOf(cp) else 0
      engine.addGlyph(cp, role.ordinal, kind, advance.toDouble(), placeholder)
    }
    engine.commitText(caret, now())
    fed = true
    reportIntrinsicSize()
    scheduleFrameIfNeeded()
    overlay.invalidate()
  }

  /** Nearest glyph boundary to a tap, as a UTF-16 offset into the edit text. */
  private fun offsetForTap(x: Float): Int {
    // On the settled layout: a tap while the glyphs are still moving lands on
    // the glyph that will be there, as the caret and the handles do.
    val side = frameSideInsetPx
    val layout = restingLayout(side)
    val contentX = (x - side - layout.originX) / layout.fit
    val bodyCount = engine.bodyCount()
    val current = editText.text?.toString() ?: ""
    val limit = min(bodyCount, current.codePointCount(0, current.length))
    var best = 0
    var bestDistance = Float.MAX_VALUE
    for (index in 0..limit) {
      val distance = abs(engine.restingCaretX(index).toFloat() - contentX)
      if (distance < bestDistance) {
        bestDistance = distance
        best = index
      }
    }
    return utf16Index(current, best)
  }

  private fun codePointIndex(s: String, utf16: Int): Int = s.codePointCount(0, utf16.coerceIn(0, s.length))

  private fun utf16Index(s: String, codePoints: Int): Int {
    val total = s.codePointCount(0, s.length)
    return s.offsetByCodePoints(0, codePoints.coerceIn(0, total))
  }

  // endregion

  // region Frame loop

  private fun now(): Double = SystemClock.uptimeMillis() / 1000.0

  private fun scheduleFrameIfNeeded() {
    if (!frameScheduled && engine.needsFrames()) {
      frameScheduled = true
      Choreographer.getInstance().postFrameCallback(frameCallback)
    }
  }

  /**
   * The animator duration scale on API < 33, read once and refreshed by
   * [animatorScaleObserver] (a settings query per keystroke was a binder call
   * on every edit). -1 = not read yet.
   */
  private var animatorScale = -1f
  private val animatorScaleObserver = object : ContentObserver(Handler(Looper.getMainLooper())) {
    override fun onChange(selfChange: Boolean) {
      animatorScale = -1f
    }
  }

  /** True when the user removed animations (Android's animator scale is 0), the equivalent of Reduce Motion. */
  private fun animationsDisabled(): Boolean {
    val scale = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
      ValueAnimator.getDurationScale()
    } else {
      if (animatorScale < 0f) {
        animatorScale = Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
      }
      animatorScale
    }
    return scale <= 0f
  }

  /** Pulls the engine's render state into reusable [Glyph] objects (no per-frame allocation once warm). */
  private fun syncFromEngine() {
    var written = engine.frameInto(frameBuffer)
    if (written < 0) {
      frameBuffer = DoubleArray(3 + GLYPH_FIELDS * (engine.glyphCount() + 32))
      written = engine.frameInto(frameBuffer)
      if (written < 0) return
    }
    val f = frameBuffer
    val count = f[0].toInt()
    contentWidth = f[1].toFloat()
    while (glyphs.size < count) glyphs.add(Glyph())
    while (glyphs.size > count) glyphs.removeAt(glyphs.size - 1)
    for (i in 0 until count) {
      // Slot 0 is the engine's glyph id and slot 10 its exiting flag; neither
      // is needed to draw, so they are left in the buffer.
      val base = 3 + i * GLYPH_FIELDS
      val g = glyphs[i]
      g.character = f[base + 1].toInt()
      g.role = f[base + 2].toInt()
      g.kind = f[base + 3].toInt()
      g.width = f[base + 4].toFloat()
      g.placeholder = f[base + 5] != 0.0
      g.x = f[base + 6].toFloat()
      g.y = f[base + 7].toFloat()
      g.opacity = f[base + 8].toFloat()
      g.scale = f[base + 9].toFloat()
      g.blur = f[base + 11].toFloat()
    }
  }

  // endregion

  // region Intrinsic size

  /**
   * One line, or - wrapping - as tall as the text actually is. `maxLines` caps
   * it, so a field with `numberOfLines` stops growing and scrolls instead;
   * without one it keeps growing and React follows through `onSizeChange`.
   */
  /** The height one line occupies: an explicit `lineHeight`, or the font's own. */
  private val lineBoxPx: Float
    get() = if (typography.lineHeightPx > 0f) typography.lineHeightPx else fonts.lineHeight

  private fun intrinsicHeightPx(): Float {
    // A single line is centred in its height; a frame adds its padding (and a filled label's line).
    if (!keyboard.multiline) return InputFrame.singleLineHeightPx(fonts.lineHeight, inputFrame, fonts, density)
    // The frame's padding counts on both paths. Leaving it off this one was
    // enough to lose it entirely: at mount there is no layout yet, so this
    // branch answered, and by the time the frame arrived and set the padding
    // the answer had not changed - so the report deduplicated itself away and
    // the box kept a height with no room for its own stroke.
    val padding = (editText.paddingTop + editText.paddingBottom).toFloat()
    val layout = editText.layout ?: return fonts.lineHeight * maxOf(1, keyboard.numberOfLines) + padding
    val lines = if (keyboard.numberOfLines > 0) {
      layout.lineCount.coerceAtMost(keyboard.numberOfLines).coerceAtLeast(keyboard.numberOfLines)
    } else {
      layout.lineCount.coerceAtLeast(1)
    }
    // With an explicit line height, compute the box rather than trusting
    // `layout.height`: StaticLayout does not add the extra leading after the
    // final line, so three lines at 34 measured 97.7dp instead of 102. Asking
    // for `numberOfLines` x `lineHeight` and getting it is the contract worth
    // having, and it keeps the two platforms agreeing.
    val text = when {
      typography.lineHeightPx > 0f -> fonts.lineHeight * lines
      lines == layout.lineCount -> layout.height.toFloat()
      else -> fonts.lineHeight * lines
    }
    return text + padding
  }

  /**
   * The width the content asks for: the engine's layout in reflow mode; in plain
   * mode, which never feeds the engine, the text (or the hint) and the affixes
   * measured with the paints the field draws them in.
   */
  private fun contentWidthPx(): Float {
    if (!keyboard.plain) return engine.targetWidth().toFloat()
    return InputSizing.plainWidthPx(fonts, format, InputSizing.plainBody(text, effectivePlaceholder, ghostTail, keyboard.secureTextEntry))
  }

  private fun reportIntrinsicSize() {
    // The reported size is always the full-size one: with shrink-to-fit the view
    // keeps its height and the scaled text is centred inside it when drawing.
    // The same rounding as the measure that sized the field before it mounted.
    val size = InputSizing.reported(InputFrame.widthPx(contentWidthPx(), inputFrame, fonts, density), intrinsicHeightPx(), density)
    val widthDp = size.width.toFloat()
    val heightDp = size.height.toFloat()
    if (abs(widthDp - lastReportedWidth) <= 0.01f && abs(heightDp - lastReportedHeight) <= 0.01f) {
      pendingSizeReport = false
      return
    }
    // Growing: report right away so React widens the box before the new glyph
    // has arrived. Shrinking mid-reflow: keep the wider box until the reflow has
    // finished, otherwise adjustsFontSizeToFit would squeeze the leaving glyphs.
    if (lastReportedWidth > 0f && widthDp < lastReportedWidth && engine.isAnimating()) {
      pendingSizeReport = true
      return
    }
    pendingSizeReport = false
    lastReportedWidth = widthDp
    lastReportedHeight = heightDp
    onIntrinsicSizeChange?.invoke(widthDp, heightDp)
  }

  // endregion

  // region Drawing

  private class ContentLayout(var originX: Float = 0f, var originY: Float = 0f, var fit: Float = 1f)

  private val layoutScratch = ContentLayout()

  /** Horizontal offset (px) when the content is wider than the view; follows the caret like an EditText scrolls. */
  private var scrollX = 0f

  /**
   * Where the (possibly shrunk) content box sits inside a `width` x `height` view.
   * With [trackCaret] the scroll offset is updated to keep the caret in view
   * (drawing); without it the current offset is only read (hit testing).
   */
  /** Whether this view is laid out right-to-left. Fabric sets it from Yoga's resolved direction. */
  val isRtl: Boolean get() = layoutDirection == LAYOUT_DIRECTION_RTL

  /** `AUTO` resolved against the layout direction; the rest are already absolute. */
  private val resolvedAlignment: Alignment
    get() = if (alignment == Alignment.AUTO) (if (isRtl) Alignment.RIGHT else Alignment.LEFT) else alignment

  override fun onRtlPropertiesChanged(layoutDirection: Int) {
    super.onRtlPropertiesChanged(layoutDirection)
    // The overlay resolves `AUTO` at draw time, and the engine mirrors the
    // affixes; the frame's label and the plain affixes resolve themselves.
    engine.setRightToLeft(layoutDirection == LAYOUT_DIRECTION_RTL)
    // The insertion handle is off for right-to-left (`wantsCursorFlag`).
    applyNativeCursor()
    overlay.invalidate()
    invalidate()
  }

  private fun contentLayout(width: Int, height: Int, contentWidth: Float, trackCaret: Boolean = false): ContentLayout {
    val t = typography
    var fit = 1f
    if (t.adjustsFontSizeToFit && width > 0 && contentWidth > width) {
      fit = max(min(1f, t.minimumFontScale), width / contentWidth)
    }
    val out = layoutScratch
    out.fit = fit
    val shown = contentWidth * fit
    if (width > 0 && shown > width + 0.5f) {
      // Wider than the view (no shrink-to-fit, or its floor reached): scroll so
      // the caret stays visible while editing; at rest show the start (the end
      // for right-aligned content).
      val maxScroll = shown - width
      if (trackCaret) {
        if (editText.hasFocus()) {
          val margin = 2f * density
          val index = codePointIndex(text, editText.selectionStart).coerceIn(0, engine.bodyCount())
          val caretOnScreen = engine.caretX(index).toFloat() * fit - scrollX
          if (caretOnScreen > width - margin) scrollX += caretOnScreen - (width - margin)
          else if (caretOnScreen < margin) scrollX -= margin - caretOnScreen
        } else {
          scrollX = if (resolvedAlignment == Alignment.RIGHT) maxScroll else 0f
        }
      }
      scrollX = scrollX.coerceIn(0f, maxScroll)
      out.originX = -scrollX
    } else {
      scrollX = 0f
      out.originX = when (resolvedAlignment) {
        Alignment.AUTO, Alignment.LEFT -> 0f
        Alignment.CENTER -> (width - shown) / 2f
        Alignment.RIGHT -> width - shown
      }
    }
    out.originY = (height - fonts.lineHeight * fit) / 2f
    return out
  }

  /** Scratch for [ShapedText.draw], grown on demand. */
  private var glyphPositions = FloatArray(8)

  /** The numeric effect's mask filters, one per blur step, for [blurFiltersLineHeight]. */
  private val blurFilters = arrayOfNulls<BlurMaskFilter>(NUMERIC_BLUR_STEPS + 1)
  private var blurFiltersLineHeight = -1f

  /**
   * A blur of [amount] (0…1 of [NUMERIC_BLUR] line heights of gaussian sigma)
   * for a glyph, rounded up to one of [NUMERIC_BLUR_STEPS] steps so a swap
   * makes a dozen filters once rather than one a frame. Drawn in the
   * canvas's units, so it scales with the content as the glyph does. The
   * radius is the sigma times √3, Skia's own conversion the other way round.
   */
  private fun numericBlurFilter(amount: Float, lineHeight: Float): BlurMaskFilter? {
    if (lineHeight != blurFiltersLineHeight) {
      blurFilters.fill(null)
      blurFiltersLineHeight = lineHeight
    }
    val step = kotlin.math.ceil(amount.coerceIn(0f, 1f) * NUMERIC_BLUR_STEPS).toInt()
    if (step <= 0) return null
    blurFilters[step]?.let { return it }
    val sigma = lineHeight * NUMERIC_BLUR * step / NUMERIC_BLUR_STEPS
    val radius = sigma * 1.732f
    if (radius < 0.5f) return null
    return BlurMaskFilter(radius, BlurMaskFilter.Blur.NORMAL).also { blurFilters[step] = it }
  }

  private fun drawContent(canvas: Canvas, view: View) {
    syncFromEngine()
    val f = fonts
    val side = frameSideInsetPx
    val top = frameTopInsetPx
    val boxWidth = max(0, (view.width - side * 2f).roundToInt())
    val boxHeight = max(0, (view.height - top).roundToInt())
    followOverlayGeometry(side)
    val layout = contentLayout(boxWidth, boxHeight, contentWidth, trackCaret = true)
    val lineHeight = f.lineHeight
    val textColor = resolvedTextColor
    val placeholderColor = resolvedPlaceholderColor
    val effect = timing.effect

    val outer = canvas.save()
    // Content wider than the view is scrolled and clipped to the view's edges
    // (like an EditText); otherwise glyphs may overhang while they move.
    if (layout.originX < 0f || contentWidth * layout.fit > boxWidth + 0.5f) {
      canvas.clipRect(side, -1e5f, side + boxWidth, 1e5f)
    }
    canvas.translate(side + layout.originX, top + layout.originY)
    canvas.scale(layout.fit, layout.fit)

    // The selection, under the glyphs it covers.
    val selStart = min(editText.selectionStart, editText.selectionEnd)
    val selEnd = max(editText.selectionStart, editText.selectionEnd)
    if (editText.hasFocus() && selStart >= 0 && selStart != selEnd) {
      val bodyCount = engine.bodyCount()
      val from = engine.caretX(codePointIndex(text, selStart).coerceIn(0, bodyCount)).toFloat()
      val to = engine.caretX(codePointIndex(text, selEnd).coerceIn(0, bodyCount)).toFloat()
      selectionPaint.color = caret.selectionColor ?: defaultHighlightColor
      canvas.drawRect(min(from, to), 0f, max(from, to), lineHeight, selectionPaint)
    }

    for (g in glyphs) {
      if (g.opacity <= 0f) continue
      val role = ROLES[g.role.coerceIn(0, 2)]
      val paint = f.paint(role)
      val base = if (g.placeholder) placeholderColor else textColor
      paint.color = base
      // The hint colour carries its own alpha — the platform's is translucent
      // black, not grey. Multiply the reflow's opacity into it rather than
      // replacing it, or the placeholder is drawn solid.
      val alpha = (Color.alpha(base) * g.opacity).roundToInt().coerceIn(0, 255)
      if (alpha == 0) continue
      paint.alpha = alpha
      val str = charString(g.character)
      // The numeric effect is not clipped: SwiftUI's numeric text is not,
      // and its glyphs only travel a third of a line, shrinking as they go.
      val slides = effect == Effect.SLIDE || (effect == Effect.AUTO && g.kind != 0)
      paint.maskFilter = if (g.blur > 0.001f) numericBlurFilter(g.blur, lineHeight) else null
      canvas.save()
      // Sliding glyphs pass through the line box: clip so they appear from its
      // edges, with a 0.15 em margin so a comma's tail is never cut at rest.
      if (slides) {
        val band = min(lineHeight / 3f, 0.15f * f.paint(InputRole.BODY).textSize)
        canvas.clipRect(-1e5f, -band, 1e5f, lineHeight + band)
      }
      if (g.scale != 1f) canvas.scale(g.scale, g.scale, g.x + g.width / 2f, lineHeight / 2f)
      val baseline = f.baseline(role, str, 0f) + g.y * lineHeight
      // A digit in a font without tabular figures, centred in its slot.
      val inset = f.inset(g.character, role)
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        glyphPositions = f.shaped(g.character, role).draw(canvas, g.x + inset, baseline, paint, glyphPositions)
      } else {
        canvas.drawText(str, g.x + inset, baseline, paint)
      }
      canvas.restore()
      paint.maskFilter = null
    }

    if (shouldShowCaret() && blinkOn) {
      val index = codePointIndex(text, editText.selectionStart).coerceIn(0, engine.bodyCount())
      val x = engine.caretX(index).toFloat()
      val w = CARET_WIDTH_DP * density
      val h = lineHeight * (1f - CARET_INSET)
      val top = (lineHeight - h) / 2f
      caretPaint.color = resolvedCaretColor
      canvas.drawRoundRect(x, top, x + w, top + h, w / 2f, w / 2f, caretPaint)
    }
    canvas.restoreToCount(outer)
  }

  // endregion

  // region Outlined / filled frame

  /**
   * How far in the label - and so the text under it - starts. Far enough past
   * the corner that the notch never opens onto the arc itself.
   */
  private val labelInsetPx: Float
    get() = InputFrame.labelInsetPx(inputFrame, density)

  private val frameSideInsetPx: Float
    get() = InputFrame.sideInsetPx(inputFrame, density)

  /**
   * Room at the top for the floated label - which only the filled variant
   * needs. Its label floats inside the box, on its own line above the text. An
   * outlined field's label sits *on* the stroke, outside the content box: it
   * intrudes into the top of the frame but never onto the text's line, so the
   * text stays centred the way it would with no label at all.
   */
  private val frameTopInsetPx: Float
    get() = InputFrame.topInsetPx(inputFrame, restingLabelSizePx, density)

  private val restingLabelSizePx: Float get() = fonts.paint(InputRole.BODY).textSize

  private val floatedLabelSizePx: Float
    get() = InputFrame.floatedLabelSizePx(inputFrame, restingLabelSizePx, density)

  /** The label floats once focused or holding text - or always, if asked. */
  private val labelShouldFloat: Boolean
    get() {
      if (!inputFrame.hasLabel) return false
      if (inputFrame.labelBehavior == LabelBehavior.ALWAYS) return true
      return editText.hasFocus() || text.isNotEmpty()
    }

  /**
   * A label resting inside the field already labels it, so the placeholder
   * waits until the label has floated clear rather than printing over it.
   */
  private val effectivePlaceholder: String
    get() = if (inputFrame.hasLabel && !labelShouldFloat) "" else basePlaceholder

  /**
   * `keepPlaceholder` without a `placeholder` shows the mask itself, empty
   * slots as `maskSlotPlaceholder`: "+1 (___) ___-____".
   */
  private val basePlaceholder: String
    get() = InputText.basePlaceholder(format, maskEngine)

  /** `keepPlaceholder`: what is still to come after the typed text ([InputText.ghostTail]). */
  private val ghostTail: String
    get() = InputText.ghostTail(text, format, maskEngine, keyboard.secureTextEntry)

  private fun resolvedStrokeColor(): Int {
    val base = inputFrame.strokeColor ?: mutedTextColor
    return blend(base, inputFrame.focusedStrokeColor ?: base, focusProgress)
  }

  private fun resolvedLabelColor(): Int {
    val resting = inputFrame.labelColor ?: mutedTextColor
    val focused = inputFrame.labelFocusedColor ?: inputFrame.focusedStrokeColor ?: resting
    return blend(resting, focused, focusProgress)
  }

  /** Doubles while focused, the way the iOS frame thickens its stroke. */
  private val strokeWidthPx: Float
    get() = inputFrame.strokeWidth * density * (1f + focusProgress)

  private fun blend(from: Int, to: Int, t: Float): Int {
    if (t <= 0f || from == to) return from
    if (t >= 1f) return to
    fun mix(shift: Int): Int {
      val a = (from shr shift) and 0xff
      val b = (to shr shift) and 0xff
      return (a + (b - a) * t).roundToInt().coerceIn(0, 255)
    }
    return Color.argb(mix(24), mix(16), mix(8), mix(0))
  }

  /**
   * Runs the stroke to its focused colour and weight. Separate from the label:
   * a field that already holds text does not move its label on focus, but the
   * stroke still travels.
   */
  private fun syncFocusProgress(animated: Boolean) {
    if (!inputFrame.draws) {
      focusAnimator?.cancel()
      focusAnimator = null
      focusProgress = if (editText.hasFocus()) 1f else 0f
      return
    }
    val target = if (editText.hasFocus()) 1f else 0f
    if (focusAnimator == null && focusProgress == target) return
    focusAnimator?.cancel()
    focusAnimator = null
    if (!animated || !isAttachedToWindow) {
      focusProgress = target
      invalidate()
      return
    }
    focusAnimator = run(focusProgress, target, FRAME_ANIM_MS, 0L) { focusProgress = it }
  }

  private fun rebuildLabelPaint() {
    val body = fonts.paint(InputRole.BODY)
    labelPaint.typeface = body.typeface
    labelPaint.textSize = restingLabelSizePx
  }

  /**
   * Runs the label to where it belongs. The reflow glyphs are laid out against
   * the insets, and the placeholder appears only once the label is clear of it,
   * so a change re-feeds the engine as well as redrawing.
   */
  private fun syncLabelProgress(animated: Boolean) {
    if (!inputFrame.hasLabel) {
      labelAnimator?.cancel()
      labelAnimator = null
      notchAnimator?.cancel()
      notchAnimator = null
      labelProgress = 0f
      notchProgress = 0f
      return
    }
    val target = if (labelShouldFloat) 1f else 0f
    if (labelAnimator == null && labelProgress == target && notchProgress == target) return
    labelAnimator?.cancel()
    labelAnimator = null
    notchAnimator?.cancel()
    notchAnimator = null
    if (!animated || !isAttachedToWindow) {
      labelProgress = target
      notchProgress = target
      onLabelFloatChanged()
      invalidate()
      return
    }
    // The placeholder swaps at the start of the run, not the end: it is the
    // floated label that frees the line for it.
    onLabelFloatChanged()
    labelAnimator = run(labelProgress, target, FRAME_ANIM_MS, 0L) { labelProgress = it }
    // Staggered behind the label opening, ahead of it closing - the same shape
    // MUI gives its notched outline. See the timing note in the companion.
    val opening = target == 1f
    notchAnimator = run(
      notchProgress,
      target,
      if (opening) NOTCH_OPEN_MS else NOTCH_CLOSE_MS,
      if (opening) NOTCH_OPEN_DELAY_MS else 0L,
    ) { notchProgress = it }
  }

  /** One eased float animator, invalidating as it goes. */
  private inline fun run(
    from: Float,
    to: Float,
    durationMs: Long,
    delayMs: Long,
    crossinline apply: (Float) -> Unit,
  ): ValueAnimator = ValueAnimator.ofFloat(from, to).apply {
    duration = durationMs
    startDelay = delayMs
    interpolator = DECELERATE
    addUpdateListener {
      apply(it.animatedValue as Float)
      invalidate()
    }
    start()
  }

  /** The placeholder waits for a resting label to float clear of the line. */
  private fun applyHint(force: Boolean = false) {
    val hint = effectivePlaceholder
    if (!force && editText.hint?.toString() == hint) return
    val spanned = android.text.SpannableString(hint)
    DigitSlots.apply(spanned, editText.paint, off = !typography.slotDigits)
    editText.hint = spanned
  }

  /** Re-feeds the engine so the placeholder follows the label. */
  private fun onLabelFloatChanged() {
    applyHint()
    requestFeed(-1)
    overlay.invalidate()
  }

  override fun onDraw(canvas: Canvas) {
    super.onDraw(canvas)
    // Inside the style's padding and border, as React Native lays the frame
    // out on iOS (see [contentInsets]).
    val boxWidth = width - paddingLeft - paddingRight
    val boxHeight = height - paddingTop - paddingBottom
    if (!inputFrame.draws || boxWidth <= 0 || boxHeight <= 0) return
    val saved = canvas.save()
    canvas.translate(paddingLeft.toFloat(), paddingTop.toFloat())
    drawFrame(canvas, boxWidth, boxHeight)
    canvas.restoreToCount(saved)
  }

  private fun drawFrame(canvas: Canvas, width: Int, height: Int) {

    val filled = inputFrame.variant == Variant.FILLED
    val stroke = strokeWidthPx
    val label = inputFrame.label
    val floatedSize = floatedLabelSizePx
    val restingSize = restingLabelSizePx

    // The notch has to match the label at its floated size whatever the
    // progress, so the two paths we tween between describe the same shape.
    labelPaint.textSize = floatedSize
    val floatedWidth = if (inputFrame.hasLabel) labelPaint.measureText(label) else 0f
    labelPaint.textSize = restingSize
    val restingWidth = if (inputFrame.hasLabel) labelPaint.measureText(label) else 0f

    val inset = labelInsetPx
    // The label sits at the start edge: `inset` from the left, or the same
    // distance from the right under a right-to-left layout. The notch is cut
    // where the floated label is, so it follows.
    val restingX = if (isRtl) width - inset - restingWidth else inset
    val floatedX = if (isRtl) width - inset - floatedWidth else inset
    val floatedCentreY = if (filled) floatedSize * 0.9f else 0f
    // Resting: on the text's own line. A single line is centred in the box, so
    // that is the middle; a wrapping one starts at the top, and the label
    // belongs where the first character will appear rather than halfway down
    // an empty field.
    val restingCentreY = if (keyboard.multiline) {
      editText.paddingTop + lineBoxPx / 2f
    } else {
      height / 2f
    }

    outlineGeometry.lerp(
      restingX.toDouble(), restingCentreY.toDouble(), restingWidth.toDouble(), restingSize.toDouble(),
      floatedX.toDouble(), floatedCentreY.toDouble(), floatedWidth.toDouble(), floatedSize.toDouble(),
      labelProgress.toDouble(), labelRect,
    )

    // Filled is not stroked, so its path is the fill's own edge rather than the
    // centre line of a stroke, and its bottom is square: that is the edge the
    // indicator rule sits flush against. Only the outlined variant is notched.
    val gapWidth = if (inputFrame.hasLabel && !filled) floatedWidth.toDouble() else 0.0
    if (!buildOutlinePath(
          width.toDouble(), height.toDouble(), inputFrame.cornerRadius * density.toDouble(),
          if (filled) 0.0 else stroke.toDouble(), if (filled) 0.0 else -1.0,
          floatedX.toDouble(), gapWidth, (LABEL_GAP_PADDING_DP * density).toDouble(), notchProgress.toDouble(),
        )
    ) {
      return
    }

    if (filled) {
      framePaint.style = Paint.Style.FILL
      framePaint.color = inputFrame.fillColor ?: defaultFillColor()
      canvas.drawPath(framePath, framePaint)
      // The active indicator, along the square bottom edge.
      framePaint.style = Paint.Style.FILL
      framePaint.color = resolvedStrokeColor()
      canvas.drawRect(0f, height - stroke, width.toFloat(), height.toFloat(), framePaint)
    } else {
      framePaint.style = Paint.Style.STROKE
      framePaint.strokeWidth = stroke
      framePaint.color = resolvedStrokeColor()
      canvas.drawPath(framePath, framePaint)
    }

    if (!inputFrame.hasLabel) return
    labelPaint.textSize = restingSize + (floatedSize - restingSize) * labelProgress
    labelPaint.color = resolvedLabelColor()
    val metrics = labelPaint.fontMetrics
    // The rect's y is the label's vertical centre, as it is on iOS.
    val baseline = labelRect[1].toFloat() - (metrics.ascent + metrics.descent) / 2f
    canvas.drawText(label, labelRect[0].toFloat(), baseline, labelPaint)
  }

  /**
   * Traces the shared geometry into [framePath]. False when the box is too
   * small to have an outline at all.
   */
  private fun buildOutlinePath(
    boxWidth: Double,
    boxHeight: Double,
    radius: Double,
    stroke: Double,
    bottomRadius: Double,
    gapLeft: Double,
    gapWidth: Double,
    gapPadding: Double,
    progress: Double,
  ): Boolean {
    var count = outlineGeometry.outline(
      boxWidth, boxHeight, radius, stroke, bottomRadius, gapLeft, gapWidth, gapPadding, progress, outlineBuffer,
    )
    if (count < 0) {
      // Only ever a handful of segments, but grow rather than guess.
      outlineBuffer = DoubleArray(outlineBuffer.size * 2)
      count = outlineGeometry.outline(
        boxWidth, boxHeight, radius, stroke, bottomRadius, gapLeft, gapWidth, gapPadding, progress, outlineBuffer,
      )
    }
    if (count <= 0) return false

    framePath.rewind()
    for (i in 0 until count) {
      val base = i * OutlineGeometry.STRIDE
      val x = outlineBuffer[base + 1].toFloat()
      val y = outlineBuffer[base + 2].toFloat()
      when (outlineBuffer[base].toInt()) {
        OutlineGeometry.MOVE -> framePath.moveTo(x, y)
        OutlineGeometry.LINE -> framePath.lineTo(x, y)
        else -> {
          // x/y is the arc's centre; the angles are the degrees `arcTo` takes.
          val r = outlineBuffer[base + 3].toFloat()
          arcOval.set(x - r, y - r, x + r, y + r)
          framePath.arcTo(arcOval, outlineBuffer[base + 4].toFloat(), outlineBuffer[base + 5].toFloat())
        }
      }
    }
    return true
  }

  /** Matches iOS's `.secondarySystemFill`, which the filled variant defaults to. */
  private fun defaultFillColor(): Int = Color.argb(0x1f, 0x78, 0x78, 0x80)

  // endregion

  // region Drawing

  private fun shouldShowCaret(): Boolean =
    isAttachedToWindow && editText.hasFocus() && !caret.hidden && editText.selectionStart == editText.selectionEnd

  private fun restartBlink() {
    removeCallbacks(blink)
    blinkOn = true
    overlay.invalidate()
    if (shouldShowCaret()) postDelayed(blink, BLINK_MS)
  }

  // endregion

  companion object {
    /** Matches iOS's `.placeholderText`, which is the label colour at 30-40%. */
    private const val PLACEHOLDER_ALPHA = 0.38f
    private const val BLINK_MS = 500L
    private const val CARET_WIDTH_DP = 2f
    /** Fraction of the line height the caret leaves free (split between top and bottom). */
    private const val CARET_INSET = 0.1f
    /** Breathing room the notch leaves on each side of the label. */
    private const val LABEL_GAP_PADDING_DP = 4f
    /**
     * Taken from Material's own text fields. MUI's OutlinedInput runs the label
     * 200ms on the standard decelerate curve and the legend's width 100ms after
     * a 50ms delay when notching, 50ms flat when un-notching. Material
     * Components Android runs label and cutout off one animator instead (167ms,
     * or 400ms `motionDurationMedium4` under an M3 theme) and snaps the stroke;
     * we animate the stroke with the label.
     */
    private const val FRAME_ANIM_MS = 200L
    private const val NOTCH_OPEN_DELAY_MS = 50L
    private const val NOTCH_OPEN_MS = 100L
    private const val NOTCH_CLOSE_MS = 50L
    /** Material's standard decelerate, the same curve the iOS side uses. */
    private val DECELERATE = PathInterpolator(0f, 0f, 0.2f, 1f)
    private val ROLES = InputRole.values()
  }
}

/**
 * Keeps the IME up while a focused field is removed (its screen popped or its
 * element unmounted), for the next field to take over.
 *
 * Android hides the IME when the focused editor is removed from the window,
 * and shows it again when the next field asks: a pop from one field's screen
 * back to another's drops the keyboard and raises it. Moving focus to another
 * editor keeps it up instead, so a 1x1 stand-in `EditText` configured like the
 * leaving field takes focus first; the next field to focus takes the IME from
 * it in place. If none does within the hold, the stand-in hides the IME.
 * It has no id, which keyboard-controller reads as "no focused input".
 */
internal object KeyboardHandoff {
  private val handler = Handler(Looper.getMainLooper())
  private var holder: android.widget.EditText? = null
  private val timeout = Runnable { letGo() }

  val isHolding: Boolean get() = holder != null

  fun hold(from: android.widget.EditText, milliseconds: Double) {
    val content = from.rootView?.findViewById<android.view.ViewGroup>(android.R.id.content) ?: return
    drop()
    val field = android.widget.EditText(from.context).apply {
      inputType = from.inputType
      imeOptions = from.imeOptions
      alpha = 0f
      translationX = -10000f
      background = null
      isSaveEnabled = false
      isFocusableInTouchMode = true
      importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    content.addView(field, FrameLayout.LayoutParams(1, 1))
    if (!field.requestFocus()) {
      content.removeView(field)
      return
    }
    holder = field
    handler.postDelayed(timeout, milliseconds.toLong())
  }

  /** A field took the IME over: the stand-in can go, without hiding it. */
  fun claimed() {
    val field = holder ?: return
    if (field.hasFocus()) return
    handler.removeCallbacks(timeout)
    holder = null
    // Not in the middle of the focus change that got us here.
    handler.post { (field.parent as? android.view.ViewGroup)?.removeView(field) }
  }

  /** Nothing claimed the IME in time, or `Keyboard.dismiss()`: hide it. */
  fun letGo() {
    handler.removeCallbacks(timeout)
    val field = holder ?: return
    holder = null
    if (field.hasFocus()) {
      val imm = field.context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
      imm?.hideSoftInputFromWindow(field.windowToken, 0)
      field.clearFocus()
    }
    (field.parent as? android.view.ViewGroup)?.removeView(field)
  }

  private fun drop() {
    handler.removeCallbacks(timeout)
    val field = holder ?: return
    holder = null
    (field.parent as? android.view.ViewGroup)?.removeView(field)
  }
}

/**
 * `maxLength` in characters (code points), as everywhere else in the field and
 * as iOS counts it: `InputFilter.LengthFilter` counts UTF-16 units, so an emoji
 * took two of the places when typed and one when set by the program. Never
 * splits a surrogate pair.
 */
internal class CodePointLengthFilter(private val max: Int) : InputFilter {
  override fun filter(source: CharSequence, start: Int, end: Int, dest: android.text.Spanned, dstart: Int, dend: Int): CharSequence? {
    val kept = Character.codePointCount(dest, 0, dstart) + Character.codePointCount(dest, dend, dest.length)
    val room = max - kept
    if (room <= 0) return if (start == end) null else ""
    if (Character.codePointCount(source, start, end) <= room) return null
    return source.subSequence(start, Character.offsetByCodePoints(source, start, room))
  }
}
