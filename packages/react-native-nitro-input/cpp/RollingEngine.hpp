//
//  RollingEngine.hpp
//  NitroInput
//
//  The platform-independent state machine behind the rolling number view.
//  Both native views (NitroNumberView.swift, NitroNumberView.kt) feed it
//  values and time, and draw whatever it reports: one "wheel" per digit with a
//  continuous position on a 0–9 strip (or, in the numeric transition, a glyph
//  swapping in place), the sign factor, the loading fade and the shimmer
//  phase. No rendering, no fonts, no threading in here.
//
//  Time is in seconds on any monotonic clock (CACurrentMediaTime,
//  Choreographer frame time). The API deliberately uses plain ints/doubles so
//  it imports cleanly into Swift (C++ interop) and bridges trivially over JNI.
//

#pragma once

#include <cstdint>
#include <vector>

#include "SwiftNonCopyable.hpp"

namespace margelo::nitro::nitroinput {

class SWIFT_NONCOPYABLE RollingEngine final {
public:
  struct Wheel {
    /// Glyph index on the strip. Interior wheels wrap modulo 10; linear wheels
    /// use -1 for "blank" and never wrap.
    double position;
    /// Horizontal extent, 0…1. Wheels appear/disappear by growing/shrinking.
    double width;
    /// The strip is [blank, 0, 1, …, 9] (appearing/disappearing wheels).
    bool linear;
    /// Glyph 0 is drawn blank (the emerging odometer wheel).
    bool blankZero;

    // The numeric transition (`setTransition(1)`, after SwiftUI's
    // `.contentTransition(.numericText())`): a wheel swaps its glyph in place
    // instead of rolling through the ones between. `blend` runs 0 → 1 from
    // `fromGlyph` to `toGlyph` (a digit, or -1 for blank) and is 1 for a wheel
    // that is settled or not part of the change; while it is below 1 a
    // renderer draws the two glyphs as `kNumeric*` below describes and ignores
    // `position`. `fromAbove`: the new glyph arrives from above and the old one
    // leaves downwards, which is how a value that shrank plays; a value that
    // grew is the mirror image, the glyphs moving up the way an odometer's do
    // (checked frame by frame against SwiftUI's own transition). `focus` is
    // the arriving glyph's blur clock (0 fully blurred, 1 sharp), `blurOut`
    // the leaving glyph's (0 sharp, 1 fully blurred), and `grow` the
    // size-and-opacity clock (0 the arriving glyph small and clear, 1 full
    // size and opaque); see `kNumeric*` below.
    double fromGlyph = -1;
    double toGlyph = -1;
    double blend = 1;
    bool fromAbove = true;
    double focus = 1;
    double grow = 1;
    double blurOut = 1;
    /// The change flash (`setFlash`): 1 from the moment this wheel's glyph
    /// changed until the wheel has landed (its stagger delay and the
    /// transition's duration; a snap lands at once), then fading to 0 over
    /// the flash's duration; a renderer mixes the wheel's ink towards the up
    /// or the down colour by this much. `flashUp`: the value grew.
    double flash = 0;
    bool flashUp = true;
    /// How far this wheel is through its change, 0 → 1: the roll's easing, or
    /// a swap's `grow` clock. 1 while settled or not part of the change. A
    /// renderer that sizes a column by its digit (proportional figures) eases
    /// the width from where it was to the target digit's on this, rather than
    /// following the digits the wheel passes (which made the number pulse).
    double progress = 1;
  };

  // The numeric transition as the renderers draw it, in line heights, so all
  // three (Core Animation, Canvas, the docs' canvas) agree. A changing wheel
  // runs four clocks, each the step response of a damped spring scaled to
  // the wheel's duration D (`damped()`). The figures are SwiftUI's: fitted to
  // its frames at 60 fps (a model of the renderers rendered from the real
  // glyphs and optimised until it reproduced them pixel for pixel), and in
  // agreement with the constants published by react-native-numeric-text.
  // The transaction's easing and bounce are not consulted, as SwiftUI's own
  // transition does not consult its animation:
  //   `blend`   the position: ζ kNumericPositionZeta (about 12 % overshoot, so it
  //             runs past 1 and comes back), settled at D
  //   `grow`    size and opacity: critically damped, settled at kNumericGrowSettle · D
  //   `focus`   the arriving glyph's blur: ζ kNumericFocusZeta, settled at kNumericFocusSettle · D
  //   `blurOut` the leaving glyph's blur: critically damped, settled at kNumericBlurOutSettle · D
  // With b = blend (only the offsets follow it past 1), g = grow, f = focus,
  // o = blurOut and d = +1 when `fromAbove`, else -1:
  //   leaving glyph:  offset d · kNumericOffset · b,        scale 1 → kNumericScale by g, alpha 1 - g, blur o
  //   arriving glyph: offset -d · kNumericOffset · (1 - b), scale kNumericScale → 1 by g, alpha g,     blur 1 - f
  // both scaled about their centre, blur being kNumericBlur line heights of
  // gaussian sigma at 1 (SwiftUI's own; a renderer that cannot blur
  // per frame keeps a ladder of blurred copies and cross-fades the two
  // nearest, never a sharp copy with a blurred one, which reads as a digit
  // inside a glow). The transition runs kNumericTail · D. A wheel is swapping while any clock is below 1. The
  // columns that change start spread evenly over `stagger` seconds from the
  // leftmost, however many there are (delay = stagger · i / (n - 1)).
  static constexpr double kNumericOffset = 0.34;
  static constexpr double kNumericScale = 0.4;
  static constexpr double kNumericBlur = 0.08;
  static constexpr double kNumericPositionZeta = 0.54;
  static constexpr double kNumericGrowSettle = 0.65;
  static constexpr double kNumericFocusZeta = 0.85;
  static constexpr double kNumericFocusSettle = 0.74;
  static constexpr double kNumericBlurOutSettle = 0.46;
  /// The numeric transition lasts this many durations: the position spring
  /// settles to 2 % at D, which is still a pixel at a large size, and
  /// SwiftUI lets it ring out; ended at D the last pixel snapped.
  static constexpr double kNumericTail = 1.45;

  // The scramble (2) is planned like the numeric transition but the wheel
  // shows a different random digit every kScrambleStepSeconds until it locks
  // on its target; `position` is that digit and `blend` stays 1, so a
  // renderer needs nothing new.
  static constexpr double kScrambleStepSeconds = 0.045;

  // Easing: 0 linear, 1 easeIn, 2 easeOut, 3 easeInOut, 4 spring.
  // Direction: 0 auto (sign of the change), 1 up, 2 down, 3 shortest (each
  // interior wheel its own shorter way round; a tie goes with the change).
  // Transition: 0 roll (the odometer), 1 numeric (glyphs swap in place),
  // 2 scramble.

  RollingEngine();
  // Defined in the .cpp (see SwiftNonCopyable.hpp).
  ~RollingEngine();
  RollingEngine(const RollingEngine&);
  RollingEngine& operator=(const RollingEngine&);
  RollingEngine(RollingEngine&&) noexcept;
  RollingEngine& operator=(RollingEngine&&) noexcept;

  // MARK: Configuration

  /// Digits after the decimal separator (0…9) and zero-padding of the integer
  /// part (1…15). Snaps to the current target when they change.
  void setFormat(int fractionDigits, int minimumIntegerDigits);
  /// `setFormat` with the change played: the digits keep their place value,
  /// the decimal columns that go close and the ones that come open blank
  /// (swapping or rolling their digit in), the decimal separator fading with
  /// them (a currency switch: "£9,587.05" to "¥1,856,853"). Snaps as
  /// `setFormat` does during a reveal, before a value has been shown, with a
  /// zero duration or under Reduce Motion.
  void changeFormat(int fractionDigits, int minimumIntegerDigits, double now);
  /// The decimal columns laid out now: `fractionDigits` plus the ones still
  /// closing after `changeFormat` took some away.
  int displayFractionDigits() const { return fractionDigits_ + trailingPad_; }
  /// Opacity and width of the decimal separator, 0…1: 1 while there are
  /// decimals, easing in or out as `changeFormat` adds or removes them.
  double decimalFactor() const { return decimalFactor_; }
  void setTiming(double durationSeconds, int easing, double bounce, double staggerSeconds, int direction);
  /// How a value change plays: 0 rolls every digit through the ones between
  /// (the odometer), 1 swaps each changed glyph in place (the numeric
  /// transition), 2 scrambles each changed digit until it locks. In the
  /// numeric transition the stagger runs from the leftmost digit to the
  /// right, the way the effect cascades on iOS, and the direction decides
  /// which way the glyphs move. Takes effect from the next `animateTo`.
  void setTransition(int transition);
  int transition() const { return transitionStyle_; }
  /// The change flash: every digit whose glyph changes lights up, stays lit
  /// while it moves, and fades back over `seconds` once it has landed
  /// (`Wheel::flash`). 0 turns it off. A jump (`setValue`) never flashes; a
  /// reveal's count never does either.
  void setFlash(double seconds);
  /// A punch of the whole figure on every value change, `overshoot` 0 (none)
  /// to 1, rung out like the reveal's landing pop; part of `revealScale()`.
  void setPopOnChange(double overshoot);
  /// Reduce Motion / "remove animations": rolls snap and the shimmer freezes.
  void setReduceMotion(bool reduceMotion);
  /// A roll turns the wheels below the highest one that changes a full turn
  /// too, in the direction of the change, so the figure seems to pass
  /// through every value between (NumberFlow's `continuous`). Rolls only.
  void setContinuous(bool continuous);
  /// The highest digit the wheel at `power` (0 = the least significant
  /// integer digit) shows before it wraps to 0: 5 for the tens of minutes on
  /// a clock, so 59 → 00 turns the tens one step, 5 → 0. 9 (the default)
  /// clears it. A renderer draws that wheel from a strip 0…max then 0 and
  /// wraps its position modulo `wheelModulus`.
  void setDigitMax(int power, int max);
  void clearDigitMax();
  /// Places each wheel wraps after (10, or max + 1).
  int wheelModulus(int index) const;
  /// Which values carry a sign (ECMA-402's signDisplay): 0 auto (negatives,
  /// -0 included), 1 always, 2 exceptZero (not on a value that rounds to
  /// zero), 3 negative (negatives that do not round to zero), 4 never.
  /// `signFactor` is the sign's presence; `signPositive` which sign it is.
  void setSignDisplay(int mode);
  /// True when the sign shown (or last shown) is a plus.
  bool signPositive() const { return signPositive_; }

  // MARK: Commands

  /// Shows `value` immediately with continuously positioned wheels (odometer
  /// carry rule). Cancels any running roll.
  ///
  /// Both this and `animateTo` work on |value| × 10^fractionDigits, clamped to
  /// `kMaxMagnitude` (10^17, 18 wheels at most); a double only carries exact
  /// integers up to 2^53, so figures beyond that lose their low digits either way.
  void setValue(double value);
  /// Rolls every wheel to `value` (shortest path in the roll direction,
  /// blank↔digit for appearing/disappearing wheels), or, in the numeric
  /// transition, swaps every changed glyph in place. Snaps when nothing has
  /// been shown yet, the duration is 0, or Reduce Motion is on.
  void animateTo(double value, double now);
  /// Toggles the loading glint with a 250 ms cross-fade.
  void setLoading(bool loading, double now);
  /// Advances the roll, the reveal and the loading fade to `now`. Returns `needsFrames()`.
  bool tick(double now);
  /// Back to the pristine state (view recycling).
  void reset();

  // MARK: Jackpot reveal
  //
  // Two casino "you won" presentations, both landing with a pop (a velocity
  // kick on `revealScale()` rung out by a damped spring):
  //
  // - Style 0, count (the win-meter rollup): the figure opens at 0 and
  //   tallies up to the target like a slot's win counter: it takes off at
  //   once, runs at a constant rate and brakes into the total (and into each
  //   milestone, tier by tier, when there are milestones), swelling slightly
  //   as it climbs. Digits swap in place (the count's own speed is the
  //   animation, there is no roll) and leading digits appear as the count
  //   reaches their place; the layout is the target's from the first frame,
  //   so nothing reflows.
  // - Style 1, spin (the jackpot reels): every digit spins like a slot reel,
  //   then the reels brake and lock one at a time from the left, each with a
  //   small mechanical bounce, the last one landing at the duration.

  /// Timing of a reveal: the total duration, the landing pop's peak overshoot
  /// (`0` = no pop), the style (0 count, 1 spin) and, for the spin style, the
  /// delay between reel stops (shortened when the reels don't fit the
  /// duration). Defaults: 2.2 s, 0.12, count, 0.2 s.
  void setRevealTiming(double durationSeconds, double bounce, int style, double staggerSeconds);
  /// Count style: how much smaller the figure opens, as a fraction of its
  /// size, growing to full size over the count (`0` = no growth). Default 0.2.
  void setRevealGrow(double grow);
  /// Shows the opening frame of a reveal for `value`: its layout with the
  /// mandatory digits at 0 and every other digit blank ("$0", "$0.00").
  /// Cancels any roll.
  void holdReveal(double value);
  /// Counts from 0 up to `value`. Snaps when the duration is 0 or Reduce
  /// Motion is on. Called while a reveal is running it re-targets the count.
  void reveal(double value, double now);
  /// True while a reveal counts or its landing pop rings out.
  bool isRevealing() const { return reveal_.active; }
  /// Scale of the figure about its centre: a reveal's growth times its
  /// punches, times the change pop (`setPopOnChange`); 1 when idle.
  /// A hidden figure keeps still, or it would tell that it changed.
  double revealScale() const { return 1 + (revealScale_ * popScale_ - 1) * (1 - hiddenFactor_); }
  /// Wall-clock length of a whole reveal (count, milestone holds, landing pop).
  double revealTotalSeconds() const;

  // Milestones of a count-style reveal: the win tiers of a casino rollup
  // ("Big win" → "Mega win" → "Epic win"). When the count reaches one it
  // punches (a smaller landing pop) and pauses on it for the hold while
  // `revealMilestonesReached()` advances, so the app can slam its banner in
  // on the beat. Values are in the figure's units, ascending; ones at or
  // above the target are ignored. The spin style has no count and ignores them.

  void clearRevealMilestones();
  void addRevealMilestone(double value);
  /// Pause on each milestone, in seconds (0 = punch without stopping).
  void setRevealMilestoneHold(double holdSeconds);
  /// How many milestones the running (or finished) reveal has reached.
  int revealMilestonesReached() const { return reveal_.milestonesReached; }
  /// The value (in the figure's units) of the reveal's `index`-th usable milestone.
  double revealMilestoneValue(int index) const;

  // MARK: Text changes
  //
  // The text around the digits (the prefix, the suffix and the two
  // separators) is laid out by the renderers, but when one of them changes
  // while a value is on screen (a currency switch: "11.459,69 €" becomes
  // "£9,587.05") it plays like SwiftUI's numeric text, the characters being
  // part of its string: the old text softens and fades out while the new one
  // comes into focus, and the slot's width eases from one to the other. The
  // engine runs each slot's clocks so every renderer agrees; a renderer keeps
  // the text that is leaving.

  enum TextSlot : int { PrefixText = 0, SuffixText = 1, GroupingText = 2, DecimalText = 3, SignText = 4 };
  static constexpr int kTextSlots = 5;
  struct TextChange {
    /// Opacity of the arriving text and of the leaving one's complement.
    double grow = 1;
    /// How far the slot's width has gone from the old text's to the new one's.
    double width = 1;
    /// The arriving text's focus (0 fully blurred, 1 sharp).
    double focus = 1;
    /// The leaving text's blur (0 sharp, 1 fully blurred).
    double blurOut = 1;
    bool active = false;
  };
  /// A slot's text changed at `now`: its swap starts over, from the text on
  /// screen. Snaps (no swap) before a value has been shown, with a zero
  /// duration, or under Reduce Motion. Uses the numeric transition's clocks
  /// and the duration of `setTiming`, whatever the transition.
  void changeText(int slot, double now);
  TextChange textChange(int slot) const;

  // MARK: Hiding

  /// Hides the figure (the sign, the digits and the separators) behind a
  /// text of the renderer's that says nothing of it, or shows it again: the
  /// one closes and fades like a leaving column as the other opens, on the
  /// numeric transition's size-and-opacity clock over `setTiming`'s
  /// duration. Values keep rolling underneath, undrawn. Snaps before a value
  /// has been shown, with a zero duration, or under Reduce Motion.
  void setHidden(bool hidden, double now);
  /// 0 the figure is shown, 1 hidden. A renderer scales the width of every
  /// wheel, the sign and the separators by 1 minus this, the text's by this.
  double hiddenFactor() const { return hiddenFactor_; }
  /// The opacity of the figure's glyphs and of the text's. The figure is gone
  /// before its columns have closed enough to pile its digits up.
  double hidingFigureOpacity() const;
  double hiddenTextOpacity() const;
  /// Whether the drawn width is still on its way to the settled one: hiding
  /// or showing, or a roll that is not hidden.
  bool isResizing() const { return hideStart_ >= 0 || (isRolling() && hiddenFactor_ < 1); }

  // MARK: Render state

  const std::vector<Wheel>& wheels() const { return wheels_; }
  int wheelCount() const { return static_cast<int>(wheels_.size()); }
  Wheel wheelAt(int index) const { return wheels_[static_cast<size_t>(index)]; }
  double signFactor() const { return signFactor_; }
  /// 0 = normal, 1 = fully in loading mode.
  double loadingProgress() const { return loadingProgress_; }
  bool loading() const { return loading_; }
  /// Sweep progress 0…1 for a glint with the given period; 0 under Reduce Motion.
  double shimmerPhase(double now, double periodSeconds) const;
  /// Whether anything is still moving (roll, fade, or an active glint).
  bool needsFrames() const;
  /// True while a roll (`animateTo`) or a reveal's count is in progress; false
  /// for the loading fade or a reveal's landing pop alone.
  bool isRolling() const;

  // MARK: Settled target (intrinsic size, accessibility)

  double targetValue() const { return targetValue_; }
  bool hasShownValue() const { return hasShownValue_; }
  int settledPowerCount() const { return settledPowerCount_; }
  bool settledNegative() const { return settledNegative_; }
  /// Digit of the rounded target at 10^power (power 0 = least significant).
  int targetDigit(int power) const;
  int fractionDigits() const { return fractionDigits_; }
  int minimumIntegerDigits() const { return minimumIntegerDigits_; }

private:
  struct Target {
    uint64_t magnitude; // |value| * 10^fractionDigits, rounded
    /// Carries a sign (see `setSignDisplay`); named for the default, where only negatives do.
    bool negative;
    int powerCount;
    int digit(int power) const;
    /// The sign it carries is a plus.
    bool positive = false;
  };
  struct WheelTransition {
    Wheel from;
    Wheel to;
    /// Numeric: the wheel was already swapping to this glyph when the value
    /// was re-targeted, and its swap carries on rather than restarting or
    /// being cut short. `clock` is how far into the swap it was (seconds).
    bool continues = false;
    double clock = 0;
    /// Roll: the wheel was already moving when the value changed, at
    /// `startSpeed` in this roll's own units (its travel per duration); the
    /// spring starts at that speed rather than from rest.
    bool carriesSpeed = false;
    double startSpeed = 0;
  };
  struct Transition {
    bool active = false;
    double start = 0;
    double duration = 0;
    std::vector<double> delays; // per wheel, least significant first
    /// The largest entry of `delays`, so a tick needn't scan them.
    double maxDelay = 0;
    std::vector<WheelTransition> wheels;
    double signFrom = 0;
    double signTo = 0;
    double decimalFrom = 1;
    double decimalTo = 1;
    std::vector<Wheel> finals;
    /// True when this roll re-targeted wheels that were already moving. Such a
    /// roll skips the ease-in half of the curve so rapid updates keep flowing
    /// instead of restarting from rest on every call.
    bool fromMotion = false;
    /// The transition style this was planned with (see `setTransition`).
    int style = 0;
    /// Any glyph-swap style: wheels blend between glyphs instead of rolling.
    bool numeric = false;
  };
  /// One wheel's change flash: when its glyph last changed, how long the
  /// wheel was still moving after that (the tint holds until it lands), and
  /// which way.
  struct Flash {
    double start = -1;
    double hold = 0;
    bool up = true;
  };

  /// One slot reel of a spin-style reveal (index 0 is the leftmost digit).
  struct Reel {
    /// Strip position while free-spinning is `phase + speed * elapsed`.
    double phase;
    /// When the brake engages and when the reel has locked.
    double brakeStart;
    double stop;
    /// Position at `brakeStart` and the distance braked over, ending on the digit.
    double from;
    double travel;
  };
  struct Reveal {
    bool active = false;
    /// True while the count / the reels are still moving (not during the landing pop).
    bool counting = false;
    /// True while the opening frame is held (`holdReveal`), so a format change
    /// re-holds it instead of snapping to the full target.
    bool holding = false;
    double start = 0;
    Target target{0, false, 1};
    std::vector<Reel> reels; // spin style only, leftmost first
    /// Count style: for each usable milestone, its magnitude and the curve
    /// time (seconds into the count) at which the count reaches it.
    std::vector<double> milestoneMagnitudes;
    std::vector<double> milestoneTimes;
    int milestonesReached = 0;
  };

  Target makeTarget(double value) const;
  void snap(const Target& target);
  void settle(const Target& target);
  /// The digit a wheel shows, or is arriving at: -1 for blank.
  static int shownGlyph(const Wheel& wheel);
  void planRoll(Transition& next, const Target& target, bool increasing, int count, int mandatory) const;
  void planNumeric(Transition& next, const Target& target, bool increasing, int count, int mandatory, double now) const;
  void apply(double elapsed);
  /// The flash and the pop follow the clock, not the transition: they keep
  /// fading after a roll has finished or a snap had none.
  void applyEffects(double now);
  void finish();
  void cancelReveal();
  void planReels();
  void planMilestones();
  void applyReveal(double elapsed);
  void applyRevealCount(double elapsed);
  void applyRevealSpin(double elapsed);
  /// A punch `tau` seconds after its kick: one overshoot peaking at `overshoot`, then settling.
  static double punch(double tau, double overshoot);
  /// One tally run: constant-rate count with a ramp in and a brake out.
  static double tally(double t, double rampIn, double rampOut);
  double ease(double t) const;
  /// The curve used when re-targeting mid-roll: the ease-in curves collapse to
  /// their ease-out / linear counterparts so a wheel in motion never stalls.
  double easeFromMotion(double t) const;
  /// The roll's curve for a wheel that was already moving at `startSpeed`
  /// (travel per duration) when the value changed: the spring starts at that
  /// speed, the other curves are `easeFromMotion(t)`.
  double easeFromMotion(double t, double startSpeed) const;
  static double spring(double t, double bounce);
  /// `spring` starting at `startSpeed` (travel per duration) instead of from rest.
  static double springFrom(double t, double bounce, double startSpeed);
  /// Where wheel `index` of a roll stands at `now`.
  double rollPosition(const Transition& tr, size_t index, double now) const;
  /// Step response of a damped spring with damping ratio `zeta`, scaled so it
  /// has settled (within 2 %) at t == `settle`; 0 at t <= 0.
  static double damped(double t, double zeta, double settle);
  /// How far a width that is not a column's (a swapped text, hiding) has gone
  /// `local` seconds in: on the columns' own curve, so that the figure's width
  /// has one, and what stands beside it can be given the same.
  double widthClock(double local) const;
  static double wrap(double x);
  static double wrapTo(double x, int modulus);
  static int digitCount(uint64_t n);

  // configuration
  int fractionDigits_ = 0;
  /// Decimal columns below the format's, closing after `changeFormat` (0 at rest).
  int trailingPad_ = 0;
  double decimalFactor_ = 1;
  int minimumIntegerDigits_ = 1;
  double duration_ = 0.5;
  int easing_ = 3;
  double bounce_ = 0.15;
  double stagger_ = 0;
  int direction_ = 0;
  int transitionStyle_ = 0;
  double flashSeconds_ = 0;
  double popOnChange_ = 0;
  bool reduceMotion_ = false;
  bool continuous_ = false;
  int signDisplay_ = 0;
  bool signPositive_ = false;
  /// Per integer power: the places its wheel wraps after (10 unless `setDigitMax`).
  int modulus_[20] = {10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10};
  int modulusAtPower(int power) const;
  /// Whether `value` carries a sign under `signDisplay_`, and which.
  bool signShown(double value, uint64_t magnitude) const;
  /// Keeps the sign's glyph for a target that shows one (one that shows none keeps the last).
  void noteSign(const Target& target);
  double revealDuration_ = 2.2;
  double revealBounce_ = 0.12;
  int revealStyle_ = 0;
  double revealStagger_ = 0.2;
  double revealGrow_ = 0.2;
  std::vector<double> revealMilestones_;
  double revealMilestoneHold_ = 0;

  // state
  std::vector<Wheel> wheels_;
  double signFactor_ = 0;
  bool hasShownValue_ = false;
  double targetValue_ = 0;
  Target target_{0, false, 1};
  int settledPowerCount_ = 1;
  bool settledNegative_ = false;
  Transition transition_;
  Reveal reveal_;
  double revealScale_ = 1;
  /// Per wheel (least significant first), kept across transitions.
  std::vector<Flash> flashes_;
  double popStart_ = -1;
  double popScale_ = 1;
  struct TextClock {
    double start = -1;
  };
  TextClock textClocks_[kTextSlots];
  TextChange textChanges_[kTextSlots];
  bool textActive_ = false;
  void applyText(double now);
  bool hidden_ = false;
  double hiddenFactor_ = 0;
  double hideFrom_ = 0;
  /// When the running hide or show started, -1 at rest.
  double hideStart_ = -1;
  void applyHidden(double now);
  /// Drops the running transition's layout state, for a path that rebuilds
  /// the wheels itself (a snap, a jump, a reveal): the decimal columns that
  /// were closing go with it.
  void endTransition();
  /// The clock of the last `tick`, for `needsFrames` on the effects.
  double lastNow_ = 0;
  bool effectsActive_ = false;

  bool loading_ = false;
  double loadingProgress_ = 0;
  bool loadingFadeActive_ = false;
  double loadingFadeFrom_ = 0;
  double loadingFadeStart_ = 0;
  double shimmerStart_ = 0;
};

} // namespace margelo::nitro::nitroinput
