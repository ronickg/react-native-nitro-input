// Host-side checks for the shared engine and formatter. Build & run with `bun run test:cpp`.
#include "AmountFormatter.hpp"
#include "ReflowEngine.hpp"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

using margelo::nitro::nitroinput::AmountFormatter;
using margelo::nitro::nitroinput::ReflowEngine;

static int failures = 0;

#define CHECK(cond)                                                                   \
  do {                                                                                \
    if (!(cond)) {                                                                    \
      std::printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);                     \
      failures++;                                                                     \
    }                                                                                 \
  } while (0)

#define CHECK_EQ_STR(actual, expected)                                                        \
  do {                                                                                        \
    const std::string a_ = (actual);                                                          \
    const std::string e_ = (expected);                                                        \
    if (a_ != e_) {                                                                           \
      std::printf("FAIL %s:%d: %s == \"%s\", expected \"%s\"\n", __FILE__, __LINE__, #actual, \
                  a_.c_str(), e_.c_str());                                                    \
      failures++;                                                                             \
    }                                                                                         \
  } while (0)

static bool near(double a, double b, double eps = 1e-6) {
  return std::fabs(a - b) < eps;
}

// MARK: - Formatter

static AmountFormatter usFormatter(int fractionDigits = 2, int maxIntegerDigits = 15) {
  AmountFormatter f;
  f.setFormat(fractionDigits, maxIntegerDigits, ",", ".");
  return f;
}

/// Types `keys` one at a time at the caret, like a keyboard.
static AmountFormatter::Edit type(const AmountFormatter& f, std::string text, int caret, const std::string& keys) {
  AmountFormatter::Edit edit{text, caret, true};
  for (char k : keys) {
    edit = f.applyEdit(edit.text, edit.caret, edit.caret, std::string(1, k));
  }
  return edit;
}

static void formatterGroupsAsYouType() {
  const auto f = usFormatter();
  auto e = type(f, "", 0, "1");
  CHECK_EQ_STR(e.text, "1");
  CHECK(e.caret == 1);
  e = type(f, e.text, e.caret, "234");
  CHECK_EQ_STR(e.text, "1,234");
  CHECK(e.caret == 5);
  e = type(f, e.text, e.caret, "5");
  CHECK_EQ_STR(e.text, "12,345");
  CHECK(e.caret == 6);
  e = type(f, e.text, e.caret, "67");
  CHECK_EQ_STR(e.text, "1,234,567");
  CHECK(e.caret == 9);

  // Backspace at the end.
  e = f.applyEdit("1,234", 4, 5, "");
  CHECK_EQ_STR(e.text, "123");
  CHECK(e.caret == 3);
  // Backspace over the comma removes the digit before it.
  e = f.applyEdit("1,234", 1, 2, "");
  CHECK_EQ_STR(e.text, "234");
  CHECK(e.caret == 0);
  // Insert in the middle keeps the caret after the typed digit.
  e = f.applyEdit("1,234", 3, 3, "9");
  CHECK_EQ_STR(e.text, "12,934");
  CHECK(e.caret == 4);
  // Replacing a selection.
  e = f.applyEdit("1,234", 2, 5, "5");
  CHECK_EQ_STR(e.text, "15");
  CHECK(e.caret == 2);
  // Pasting: letters are dropped, the grouping separator groups, the decimal
  // separator is the decimal and the fraction is cut to fit.
  e = f.applyEdit("", 0, 0, "ab12,345.678xyz");
  CHECK_EQ_STR(e.text, "12,345.67");
  CHECK(e.caret == 9);
  // Pasting into the middle of an amount.
  e = f.applyEdit("1,234", 3, 3, "9,9");
  CHECK_EQ_STR(e.text, "129,934");
  CHECK(e.caret == 5);
  // A single typed comma is still the decimal.
  e = f.applyEdit("1,234", 5, 5, ",");
  CHECK_EQ_STR(e.text, "1,234.");
  CHECK(e.caret == 6);
}

static void formatterDecimals() {
  const auto f = usFormatter();
  auto e = type(f, "1,234", 5, ".");
  CHECK_EQ_STR(e.text, "1,234.");
  CHECK(e.caret == 6);
  e = type(f, e.text, e.caret, "5");
  CHECK_EQ_STR(e.text, "1,234.5");
  e = type(f, e.text, e.caret, "6");
  CHECK_EQ_STR(e.text, "1,234.56");
  CHECK(e.caret == 8);
  // A third decimal is rejected, the text and caret stay.
  e = f.applyEdit(e.text, e.caret, e.caret, "7");
  CHECK(!e.accepted);
  CHECK_EQ_STR(e.text, "1,234.56");
  CHECK(e.caret == 8);
  // A second decimal separator typed at the end is dropped.
  e = f.applyEdit("1,234.56", 8, 8, ".");
  CHECK_EQ_STR(e.text, "1,234.56");
  CHECK(e.caret == 8);
  // A decimal typed elsewhere moves the decimal point; the fraction is cut to fit.
  e = f.applyEdit("1,234.5", 2, 2, ".");
  CHECK_EQ_STR(e.text, "1.23");
  CHECK(e.caret == 2);
  // A comma typed on a decimal pad counts as the decimal.
  e = f.applyEdit("12", 2, 2, ",");
  CHECK_EQ_STR(e.text, "12.");
  // A leading decimal stays as typed (no synthesised zero while typing).
  e = type(f, "", 0, ".5");
  CHECK_EQ_STR(e.text, ".5");
  CHECK(e.caret == 2);
  CHECK(near(f.value(".5"), 0.5));
  // A digit typed in front of a lone zero replaces it.
  e = f.applyEdit("0.5", 0, 0, "7");
  CHECK_EQ_STR(e.text, "7.5");
  CHECK(e.caret == 1);
  // Deleting the decimal point merges the fraction into the integer part.
  e = f.applyEdit("1,234.56", 5, 6, "");
  CHECK_EQ_STR(e.text, "123,456");
  CHECK(e.caret == 5);
  // Leading zeros collapse.
  e = type(f, "", 0, "05");
  CHECK_EQ_STR(e.text, "5");
  CHECK(e.caret == 1);
  e = type(f, "", 0, "0");
  CHECK_EQ_STR(e.text, "0");
  // No decimals at all.
  const auto whole = usFormatter(0);
  e = whole.applyEdit("12", 2, 2, ".");
  CHECK_EQ_STR(e.text, "12");
  CHECK(e.caret == 2);
}

static void formatterLimitsAndValues() {
  const auto f = usFormatter(2, 3);
  auto e = f.applyEdit("123", 3, 3, "4");
  CHECK(!e.accepted);
  CHECK_EQ_STR(e.text, "123");
  e = f.normalize("123456.789");
  CHECK_EQ_STR(e.text, "123.78");

  const auto us = usFormatter();
  CHECK(near(us.value("1,234.56"), 1234.56));
  CHECK(near(us.value("0.5"), 0.5));
  CHECK(std::isnan(us.value("")));
  CHECK(std::isnan(us.value(".")));
  CHECK_EQ_STR(us.format(1234.5), "1,234.5");
  CHECK_EQ_STR(us.format(1234), "1,234");
  CHECK_EQ_STR(us.format(0.126), "0.13");
  CHECK_EQ_STR(us.format(std::nan("")), "");
  CHECK_EQ_STR(us.normalize("$ 12,345.678 USD").text, "12,345.67");
  CHECK_EQ_STR(us.normalize(".5").text, "0.5");
  CHECK_EQ_STR(us.format(0.5), "0.5");

  // European separators: '.' groups, ',' is the decimal.
  AmountFormatter eu;
  eu.setFormat(2, 15, ".", ",");
  e = type(eu, "", 0, "1234,5");
  CHECK_EQ_STR(e.text, "1.234,5");
  e = eu.applyEdit("1.234", 5, 5, ".");
  CHECK_EQ_STR(e.text, "1.234,");  // a '.' from a US decimal pad still means the decimal
  CHECK_EQ_STR(eu.format(1234.5), "1.234,5");
  CHECK(near(eu.value("1.234,5"), 1234.5));
  CHECK(eu.kindOf('.') == ReflowEngine::Separator);
  CHECK(eu.kindOf(',') == ReflowEngine::Decimal);
  CHECK(us.kindOf('7') == ReflowEngine::Digit);
  CHECK(us.kindOf('$') == ReflowEngine::Text);

  // Thin-space grouping (UTF-8, multi-byte).
  AmountFormatter fr;
  fr.setFormat(2, 15, " ", ",");
  e = type(fr, "", 0, "1234567");
  CHECK_EQ_STR(e.text, "1 234 567");
  CHECK(e.caret == 9);
  CHECK(AmountFormatter::codePointCount(e.text) == 9);
}

// MARK: - Engine

/// Feeds `text` as body glyphs (US number kinds) after an optional prefix.
static void feed(ReflowEngine& e, const std::string& prefix, const std::string& body, int caret, double now,
                 double digitWidth = 10, double symbolWidth = 4, bool placeholder = false) {
  const auto us = usFormatter();
  e.beginText();
  for (char c : prefix) e.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Prefix, ReflowEngine::Text, 12, false);
  for (char c : body) {
    const int kind = us.kindOf(static_cast<uint32_t>(c));
    e.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Body, kind, kind == ReflowEngine::Digit ? digitWidth : symbolWidth, placeholder);
  }
  e.commitText(caret, now);
}

static std::vector<int64_t> liveIds(const ReflowEngine& e) {
  std::vector<int64_t> ids;
  for (const auto& g : e.glyphs()) if (!g.exiting) ids.push_back(g.id);
  return ids;
}

static int countExiting(const ReflowEngine& e) {
  int n = 0;
  for (const auto& g : e.glyphs()) if (g.exiting) ++n;
  return n;
}

static const ReflowEngine::Glyph* liveGlyph(const ReflowEngine& e, char c) {
  for (const auto& g : e.glyphs()) if (!g.exiting && g.character == static_cast<uint32_t>(c)) return &g;
  return nullptr;
}

static void firstCommitSnaps() {
  ReflowEngine e;
  e.setTiming(0.4, 0, 0.15);
  feed(e, "$", "12", 2, 0);
  CHECK(!e.needsFrames());
  CHECK(e.glyphCount() == 3);
  CHECK(near(e.glyphAt(0).x, 0));
  CHECK(near(e.glyphAt(1).x, 12));
  CHECK(near(e.glyphAt(2).x, 22));
  CHECK(near(e.contentWidth(), 32));
  CHECK(near(e.caretX(0), 12));
  CHECK(near(e.caretX(2), 32));
  CHECK(e.bodyCount() == 2);
}

static void typingAppendsAnEnteringDigit() {
  ReflowEngine e;
  e.setTiming(0.4, 3 /* linear */, 0.15);
  feed(e, "", "12", 2, 0);
  const auto before = liveIds(e);
  feed(e, "", "123", 3, 1);
  CHECK(e.needsFrames());
  const auto after = liveIds(e);
  CHECK(after.size() == 3);
  CHECK(after[0] == before[0] && after[1] == before[1]);
  CHECK(countExiting(e) == 0);
  const auto* three = liveGlyph(e, '3');
  CHECK(three != nullptr);
  CHECK(near(three->opacity, 0));
  CHECK(near(three->y, -1));             // a digit arrives from above
  CHECK(near(three->x, 20));
  CHECK(near(e.contentWidth(), 20));
  e.tick(1.2);                            // half way
  three = liveGlyph(e, '3');
  CHECK(near(three->y, -0.5));
  CHECK(near(three->opacity, 1));         // faded in over the first quarter
  CHECK(near(e.contentWidth(), 25));
  e.tick(1.4);
  three = liveGlyph(e, '3');
  CHECK(!e.needsFrames());
  CHECK(near(three->y, 0));
  CHECK(near(e.contentWidth(), 30));
  CHECK(near(e.caretX(3), 30));
}

static void groupingSeparatorReflows() {
  ReflowEngine e;
  e.setTiming(0.4, 3, 0.15);
  feed(e, "", "123", 3, 0);
  const auto ids = liveIds(e);
  feed(e, "", "1,234", 5, 1);
  // 1, 2, 3 persist; ',' and '4' enter.
  const auto* one = liveGlyph(e, '1');
  const auto* two = liveGlyph(e, '2');
  const auto* comma = liveGlyph(e, ',');
  const auto* four = liveGlyph(e, '4');
  CHECK(one && two && comma && four);
  CHECK(one->id == ids[0] && two->id == ids[1]);
  CHECK(countExiting(e) == 0);
  CHECK(near(comma->y, 1));               // a separator arrives from below
  CHECK(near(four->y, -1));
  CHECK(near(two->x, 10));                // still where it was
  e.tick(1.4);
  two = liveGlyph(e, '2');
  comma = liveGlyph(e, ',');
  four = liveGlyph(e, '4');
  CHECK(near(two->x, 14));                // slid right to make room for the comma
  CHECK(near(comma->x, 10));
  CHECK(near(four->x, 34));

  // Backspace: the comma and the 4 leave, both downwards.
  feed(e, "", "123", 3, 2);
  CHECK(countExiting(e) == 2);
  bool commaDown = false, fourDown = false;
  e.tick(2.2);                            // half way: faded out already (45 % share), half slid
  for (const auto& g : e.glyphs()) {
    if (g.exiting && g.character == ',') commaDown = near(g.y, 0.5) && near(g.opacity, 0);
    if (g.exiting && g.character == '4') fourDown = near(g.y, 0.5) && near(g.opacity, 0);
  }
  CHECK(commaDown && fourDown);
  e.tick(2.4);
  CHECK(countExiting(e) == 0);
  CHECK(liveIds(e).size() == 3);
  CHECK(!e.needsFrames());
}

static void insertInTheMiddleKeepsBothSides() {
  ReflowEngine e;
  e.setTiming(0.4, 3, 0.15);
  feed(e, "", "1,234", 5, 0);
  const auto ids = liveIds(e); // 1 , 2 3 4
  feed(e, "", "12,934", 4, 1); // typed 9 after "12"
  const auto after = liveIds(e);
  CHECK(after.size() == 6);
  CHECK(after[0] == ids[0]);   // 1
  CHECK(after[1] == ids[2]);   // 2
  CHECK(after[4] == ids[3]);   // 3
  CHECK(after[5] == ids[4]);   // 4
  // The integer gained a column, so the comma belongs a group further along —
  // past the 2 that just carried the other way. It leaves and a new one rises
  // rather than gliding through it.
  CHECK(after[2] != ids[1]);
  CHECK(countExiting(e) == 1);
  const auto* comma = liveGlyph(e, ',');
  CHECK(comma && near(comma->y, 1));      // the new one arrives from below
}

static void placeMatchingSwapsChangedColumns() {
  ReflowEngine e;
  e.setTiming(0.4, 3, 0.15);
  feed(e, "$", "1,204", -1, 0);
  const auto ids = liveIds(e); // $ 1 , 2 0 4
  feed(e, "$", "1,318", -1, 1);
  const auto after = liveIds(e);
  CHECK(after.size() == 6);
  CHECK(after[0] == ids[0]);   // $
  CHECK(after[1] == ids[1]);   // 1 (thousands)
  CHECK(after[2] == ids[2]);   // ,
  CHECK(after[3] != ids[3] && after[4] != ids[4] && after[5] != ids[5]);
  CHECK(countExiting(e) == 3);
  // Same value, more digits: 999,999 → 1,000,000 keeps nothing but the affix.
  feed(e, "$", "999,999", -1, 2);
  e.tick(3);
  feed(e, "$", "1,000,000", -1, 3);
  CHECK(liveGlyph(e, '$')->id == ids[0]);
}

static void textMatchesBySubsequence() {
  ReflowEngine e;
  e.setTiming(0.4, 3, 0.15);
  e.setEffect(2);
  e.beginText();
  for (char c : std::string("Continue")) e.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Body, ReflowEngine::Text, 8, false);
  e.commitText(-1, 0);
  const auto ids = liveIds(e);
  e.beginText();
  for (char c : std::string("Confirm")) e.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Body, ReflowEngine::Text, 8, false);
  e.commitText(-1, 1);
  const auto after = liveIds(e);
  CHECK(after.size() == 7);
  CHECK(after[0] == ids[0] && after[1] == ids[1] && after[2] == ids[2]); // "Con"
  // Entering text fades and scales; nothing slides.
  const auto* f = liveGlyph(e, 'f');
  CHECK(f && near(f->y, 0) && near(f->scale, 0.95) && near(f->opacity, 0));
  e.tick(1.2); // opacity ramps over [0.25, 0.75]
  f = liveGlyph(e, 'f');
  CHECK(near(f->opacity, 0.5));
  CHECK(countExiting(e) > 0);
  e.tick(1.4);
  f = liveGlyph(e, 'f');
  CHECK(countExiting(e) == 0);
  CHECK(near(f->scale, 1) && near(f->opacity, 1));
}

static void numericTextSlidesLikeAnAmount() {
  ReflowEngine e;
  e.setTiming(0.4, 3, 0.15);
  // A phone mask in text mode: every character arrives as Text.
  e.beginText();
  for (char c : std::string("(555) 123")) e.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Body, ReflowEngine::Text, 10, false);
  e.commitText(9, 0);
  e.beginText();
  for (char c : std::string("(555) 123-4")) e.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Body, ReflowEngine::Text, 10, false);
  e.commitText(11, 1);
  const auto* four = liveGlyph(e, '4');
  const auto* dash = liveGlyph(e, '-');
  CHECK(four && four->kind == ReflowEngine::Digit && near(four->y, -1));   // digits drop in from above
  CHECK(dash && dash->kind == ReflowEngine::Separator && near(dash->y, 1)); // punctuation rises from below
  CHECK(countExiting(e) == 0);                                              // "(", ")" and the space all persisted
  // Real text keeps fading.
  ReflowEngine t;
  t.setTiming(0.4, 3, 0.15);
  t.beginText();
  for (char c : std::string("Room 12")) t.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Body, ReflowEngine::Text, 10, false);
  t.commitText(7, 0);
  t.beginText();
  for (char c : std::string("Room 123")) t.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Body, ReflowEngine::Text, 10, false);
  t.commitText(8, 1);
  const auto* three = liveGlyph(t, '3');
  CHECK(three && three->kind == ReflowEngine::Text && near(three->y, 0) && near(three->scale, 0.95));
}

/// In a plain field, the one '.' (or ',') of a number is its decimal point. It
/// used to be classified as a grouping separator, and every edit after it
/// re-paired the separators from the units end, so the point left downwards
/// and rose again in the same place on each keystroke.
static void textModeDecimalPointStaysPut() {
  const auto plain = [](ReflowEngine& e, const std::string& body, int caret, double now) {
    e.beginText();
    for (char c : body) e.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Body, ReflowEngine::Text, 10, false);
    e.commitText(caret, now);
  };
  ReflowEngine e;
  e.setTiming(0.4, 3, 0.15);
  plain(e, "23423432.233", 12, 0);
  const auto* dot = liveGlyph(e, '.');
  CHECK(dot && dot->kind == ReflowEngine::Decimal);
  const int64_t dotId = dot->id;
  plain(e, "23423432.23", 11, 1);            // backspace over a fraction digit
  dot = liveGlyph(e, '.');
  CHECK(dot && dot->id == dotId && near(dot->y, 0) && near(dot->opacity, 1)); // never moved, so never animated
  CHECK(countExiting(e) == 1);                // the "3" is the only thing on its way out
  plain(e, "23423432.235", 12, 2);           // type one
  dot = liveGlyph(e, '.');
  CHECK(dot && dot->id == dotId && near(dot->y, 0));
  plain(e, "234234321.235", 9, 3);           // a digit before the point: it glides, it does not re-enter
  dot = liveGlyph(e, '.');
  CHECK(dot && dot->id == dotId && near(dot->y, 0));

  // Grouping stays grouping next to a lone point, and repeated points are structure.
  ReflowEngine g;
  g.setTiming(0.4, 3, 0.15);
  plain(g, "1,234,567.89", 12, 0);
  int commas = 0;
  for (const auto& gl : g.glyphs()) if (gl.character == ',') { CHECK(gl.kind == ReflowEngine::Separator); ++commas; }
  CHECK(commas == 2);
  const auto* point = liveGlyph(g, '.');
  CHECK(point && point->kind == ReflowEngine::Decimal);
  ReflowEngine ip;
  ip.setTiming(0.4, 3, 0.15);
  plain(ip, "192.168.0.1", 11, 0);
  for (const auto& gl : ip.glyphs()) if (gl.character == '.') CHECK(gl.kind == ReflowEngine::Separator);
}

/// A placeholder is what the field shows *instead of* a value, so trading it
/// for one is a change of state and not a reflow: nothing rolls, nothing leaves.
static void replacingThePlaceholderDoesNotAnimate() {
  ReflowEngine e;
  e.setTiming(0.4, 3, 0.15);
  feed(e, "$", "0", 1, 0, 10, 4, true);
  feed(e, "$", "0", 1, 1, 10, 4, false);   // the user typed a real 0
  CHECK(countExiting(e) == 0);             // the placeholder zero does not drop out
  CHECK(!e.needsFrames());                 // and the real one does not roll in
  const auto* zero = liveGlyph(e, '0');
  CHECK(zero && !zero->placeholder && near(zero->y, 0) && near(zero->opacity, 1));

  // The same for a placeholder traded for a different digit.
  ReflowEngine d;
  d.setTiming(0.4, 3, 0.15);
  feed(d, "$", "0", 1, 0, 10, 4, true);
  feed(d, "$", "7", 1, 1, 10, 4, false);
  CHECK(countExiting(d) == 0 && !d.needsFrames());

  // Going the other way is a real change — the value leaves — but the
  // placeholder taking its place fades in rather than dropping from above.
  ReflowEngine c;
  c.setTiming(0.4, 3, 0.15);
  feed(c, "$", "1234", 4, 0);
  feed(c, "$", "0", 1, 1, 10, 4, true);
  CHECK(countExiting(c) > 0);
  const auto* ph = liveGlyph(c, '0');
  CHECK(ph && ph->placeholder && near(ph->y, 0));
}

static void snapsWithoutMotion() {
  ReflowEngine e;
  e.setTiming(0, 0, 0.15);
  feed(e, "", "12", 2, 0);
  feed(e, "", "123", 3, 1);
  CHECK(!e.needsFrames());
  CHECK(countExiting(e) == 0);
  CHECK(near(liveGlyph(e, '3')->opacity, 1));

  ReflowEngine r;
  r.setTiming(0.4, 0, 0.15);
  r.setReduceMotion(true);
  feed(r, "", "12", 2, 0);
  feed(r, "", "1", 1, 1);
  CHECK(!r.needsFrames());
  CHECK(r.glyphCount() == 1);
}

static void interruptedEntryLeavesFromWhereItIs() {
  ReflowEngine e;
  e.setTiming(0.4, 3, 0.15);
  feed(e, "", "1", 1, 0);
  feed(e, "", "12", 2, 1);
  e.tick(1.05);                 // 2 is half way through its fade-in
  const auto* two = liveGlyph(e, '2');
  CHECK(two && near(two->opacity, 0.5));
  feed(e, "", "1", 1, 1.05);    // backspace before it arrived
  CHECK(countExiting(e) == 1);
  const auto& leaving = e.glyphs()[0];
  CHECK(leaving.exiting && leaving.character == '2');
  CHECK(near(leaving.opacity, 0.5));
  e.tick(1.45);
  CHECK(countExiting(e) == 0);
  CHECK(!e.needsFrames());
}

static void exitingGlyphRidesWithItsNeighbour() {
  ReflowEngine e;
  e.setTiming(0.4, 3, 0.15);
  feed(e, "", "12", 2, 0);
  feed(e, "", "2", 0, 1);       // deleted the 1 at the front
  const auto* two = liveGlyph(e, '2');
  CHECK(two && near(two->x, 10));
  e.tick(1.2);
  two = liveGlyph(e, '2');
  CHECK(near(two->x, 5));       // sliding left
  const ReflowEngine::Glyph* one = nullptr;
  for (const auto& g : e.glyphs()) if (g.exiting) one = &g;
  CHECK(one && near(one->x, -5)); // the leaving 1 moves with it
}

/// A run of six or more adjacent glyphs with no survivor inside it stops being
/// characters that moved: it recedes as one shape, about the run's centre.
static void whollyReplacedRunRecedesTogether() {
  ReflowEngine e;
  e.setTiming(0.4, 3, 0);                 // linear, so the half-way scale is exact
  feed(e, "", "1,234.56", -1, 0);
  feed(e, "", "0.00", -1, 1);             // a three-digit jump carries nothing across
  CHECK(countExiting(e) == 8);

  double lo = 0, hi = 0, centre = 0;
  bool first = true;
  for (const auto& g : e.glyphs()) {
    if (!g.exiting) continue;
    CHECK(near(g.y, 0) && near(g.scale, 1));   // it does not fall, and starts full size
    if (first) { lo = g.x; hi = g.x + g.width; first = false; }
    if (g.x < lo) lo = g.x;
    if (g.x + g.width > hi) hi = g.x + g.width;
  }
  const double restSpan = hi - lo;
  centre = (lo + hi) / 2;

  // The arriving four are too few to group, so they still slide in.
  const auto* zero = liveGlyph(e, '0');
  CHECK(zero && !near(zero->y, 0));

  e.tick(1.2);                             // half way
  first = true;
  for (const auto& g : e.glyphs()) {
    if (!g.exiting) continue;
    CHECK(near(g.y, 0));                   // still no slide
    CHECK(near(g.scale, 0.9));             // half way to the group scale
    if (first) { lo = g.x; hi = g.x + g.width; first = false; }
    if (g.x < lo) lo = g.x;
    if (g.x + g.width > hi) hi = g.x + g.width;
  }
  CHECK(hi - lo < restSpan);               // drawn in towards itself
  CHECK(near((lo + hi) / 2, centre));      // about the run's own centre

  // Both sides replaced wholesale: the new run comes forward out of its centre.
  ReflowEngine g2;
  g2.setTiming(0.4, 3, 0);
  feed(g2, "", "100,000", -1, 0);
  feed(g2, "", "100,000,000", -1, 1);
  CHECK(countExiting(g2) == 7);
  for (const auto& g : g2.glyphs()) {
    CHECK(near(g.y, 0));                   // nothing slides, either way
    if (!g.exiting) CHECK(near(g.scale, 0.8));
  }
}

/// A survivor inside the run is an anchor to move against, so the glyphs around
/// it keep sliding as characters.
static void aSurvivorKeepsTheRunSliding() {
  ReflowEngine e;
  e.setTiming(0.4, 3, 0);
  feed(e, "", "100", -1, 0);
  feed(e, "", "101", -1, 1);
  for (const auto& g : e.glyphs()) CHECK(near(g.scale, 1));   // no group scale
  const auto* one = liveGlyph(e, '1');
  CHECK(one && near(one->scale, 1));
}

// Under a right-to-left layout the prefix moves to the right edge and the
// suffix to the left, while the digits stay a left-to-right run.
static void rightToLeftMirrorsTheAffixesNotTheDigits() {
  ReflowEngine e;
  e.setTiming(0.4, 0, 0.15);
  const auto us = usFormatter();
  e.beginText();
  e.addGlyph('$', ReflowEngine::Prefix, ReflowEngine::Text, 12, false);
  for (char c : std::string("1,234")) {
    const int kind = us.kindOf(static_cast<uint32_t>(c));
    e.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Body, kind, kind == ReflowEngine::Digit ? 10 : 4, false);
  }
  for (char c : std::string(" USD")) e.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Suffix, ReflowEngine::Text, 8, false);
  e.commitText(5, 0);
  // Left-to-right: $ [0,12], 1,234 [12,56], " USD" [56,88].
  CHECK(near(e.contentWidth(), 88));
  CHECK(near(liveGlyph(e, '$')->x, 0));
  CHECK(near(liveGlyph(e, 'D')->x, 80));

  e.setRightToLeft(true);
  // Each block at its mirror image, in its own order, and the suffix's space
  // still against the digits: "USD" [0,24], " " [24,32], 1,234 [32,76], $ [76,88].
  CHECK(near(e.contentWidth(), 88));
  CHECK(near(liveGlyph(e, 'U')->x, 0));
  CHECK(near(liveGlyph(e, 'D')->x, 16));
  CHECK(near(liveGlyph(e, ' ')->x, 24));
  CHECK(near(liveGlyph(e, '1')->x, 32));
  CHECK(near(liveGlyph(e, ',')->x, 42));
  CHECK(near(liveGlyph(e, '4')->x, 66));
  CHECK(near(liveGlyph(e, '$')->x, 76));
  // The caret moves with the body: before the first digit is its left edge,
  // after the last its right, between two digits between them.
  CHECK(near(e.caretX(0), 32));
  CHECK(near(e.caretX(1), 42));
  CHECK(near(e.caretX(5), 76));
  // A frame keeps the mirror.
  e.tick(0.2);
  CHECK(near(liveGlyph(e, '$')->x, 76));

  e.setRightToLeft(false);
  CHECK(near(liveGlyph(e, '$')->x, 0));
  CHECK(near(liveGlyph(e, 'D')->x, 80));
  CHECK(near(e.caretX(5), 56));
}

// A sign laid out ahead of the prefix is its own block, and lands at the far
// right - before the prefix, reading right to left - with the digits still
// left-to-right on the other side of it.
static void rightToLeftKeepsTheSignAheadOfThePrefix() {
  ReflowEngine e;
  e.setTiming(0.4, 0, 0.15);
  e.beginText();
  e.addGlyph('-', ReflowEngine::Body, ReflowEngine::Text, 6, false);
  e.addGlyph('$', ReflowEngine::Prefix, ReflowEngine::Text, 12, false);
  e.addGlyph('1', ReflowEngine::Body, ReflowEngine::Digit, 10, false);
  e.addGlyph('2', ReflowEngine::Body, ReflowEngine::Digit, 10, false);
  e.commitText(3, 0);
  // Left-to-right: - [0,6], $ [6,18], 12 [18,38].
  CHECK(near(e.contentWidth(), 38));
  CHECK(near(liveGlyph(e, '-')->x, 0));
  CHECK(near(liveGlyph(e, '1')->x, 18));

  e.setRightToLeft(true);
  // 12 [0,20], $ [20,32], - [32,38].
  CHECK(near(liveGlyph(e, '1')->x, 0));
  CHECK(near(liveGlyph(e, '2')->x, 10));
  CHECK(near(liveGlyph(e, '$')->x, 20));
  CHECK(near(liveGlyph(e, '-')->x, 32));
  CHECK(near(e.caretX(0), 32));
  CHECK(near(e.caretX(1), 0));
  CHECK(near(e.caretX(3), 20));
}

// A prefix that ends in a space keeps that space against the digits too.
static void rightToLeftKeepsThePrefixGapAgainstTheDigits() {
  ReflowEngine e;
  e.setTiming(0.4, 0, 0.15);
  e.beginText();
  for (char c : std::string("CHF ")) e.addGlyph(static_cast<uint32_t>(c), ReflowEngine::Prefix, ReflowEngine::Text, 8, false);
  e.addGlyph('5', ReflowEngine::Body, ReflowEngine::Digit, 10, false);
  e.commitText(1, 0);
  // Left-to-right: CHF [0,24], " " [24,32], 5 [32,42].
  e.setRightToLeft(true);
  // 5 [0,10], " " [10,18], CHF [18,42].
  CHECK(near(liveGlyph(e, '5')->x, 0));
  CHECK(near(liveGlyph(e, ' ')->x, 10));
  CHECK(near(liveGlyph(e, 'C')->x, 18));
  CHECK(near(liveGlyph(e, 'F')->x, 34));
  CHECK(near(e.caretX(1), 10));
}

// An empty body has no block; its caret is a point, and the point mirrors.
static void rightToLeftCaretOfAnEmptyBody() {
  ReflowEngine e;
  e.setTiming(0.4, 0, 0.15);
  e.beginText();
  e.addGlyph('$', ReflowEngine::Prefix, ReflowEngine::Text, 12, false);
  e.commitText(0, 0);
  CHECK(near(e.caretX(0), 12));
  e.setRightToLeft(true);
  CHECK(near(liveGlyph(e, '$')->x, 0));
  CHECK(near(e.caretX(0), 0));
}


// MARK: - Numeric effect

static const ReflowEngine::Glyph* exitingGlyph(const ReflowEngine& e, char c) {
  for (const auto& g : e.glyphs()) if (g.exiting && g.character == static_cast<uint32_t>(c)) return &g;
  return nullptr;
}

static void numericTypingSwapsInFromBelow() {
  ReflowEngine e;
  e.setTiming(0.4, 0, 0.15);
  e.setEffect(ReflowEngine::kEffectNumeric);
  feed(e, "$", "12", 2, 0);
  feed(e, "$", "123", 3, 1);  // the value grew: the new digit rises
  const auto* three = liveGlyph(e, '3');
  CHECK(three != nullptr);
  CHECK(near(three->opacity, 0));
  CHECK(near(three->scale, 0.4));
  CHECK(near(three->blur, 1));
  CHECK(near(three->y, 0.34));           // below the line, kNumericOffset
  CHECK(near(three->x, 32));             // at its place: no slide in from the side
  e.tick(1.2);                           // half the duration
  three = liveGlyph(e, '3');
  CHECK(three->y > -0.1 && three->y < 0.34);
  CHECK(three->opacity > 0.5 && three->opacity < 1);
  CHECK(three->scale > 0.4 && three->scale < 1);
  CHECK(three->blur > 0 && three->blur < 1);
  // The position spring overshoots: some frame before the tail is past 0.
  bool overshot = false;
  for (double t = 1.0; t < 1.0 + 0.4 * 1.45; t += 1.0 / 120) {
    e.tick(t);
    if (liveGlyph(e, '3')->y < -1e-3) overshot = true;
  }
  CHECK(overshot);
  e.tick(1.0 + 0.4 * 1.45);
  three = liveGlyph(e, '3');
  CHECK(!e.needsFrames());
  CHECK(near(three->y, 0) && near(three->opacity, 1) && near(three->scale, 1) && near(three->blur, 0));
  CHECK(near(e.contentWidth(), 42));
}

static void numericDeletingSwapsOutDownwardsAndRises() {
  ReflowEngine e;
  e.setTiming(0.4, 0, 0.15);
  e.setEffect(ReflowEngine::kEffectNumeric);
  feed(e, "", "123", 3, 0);
  feed(e, "", "12", 2, 1);  // the value shrank: the old digit sinks
  const auto* three = exitingGlyph(e, '3');
  CHECK(three != nullptr);
  e.tick(1.2);
  three = exitingGlyph(e, '3');
  CHECK(three != nullptr);
  CHECK(three->y > 0.05);                // travelling down, towards +0.34
  CHECK(three->scale < 1 && three->scale > 0.4);
  CHECK(three->blur > 0);
  CHECK(three->opacity < 1);
  // Still drawn past the duration (the tail), gone after it.
  e.tick(1.45);
  CHECK(exitingGlyph(e, '3') != nullptr);
  e.tick(1.0 + 0.4 * 1.45);
  CHECK(exitingGlyph(e, '3') == nullptr);
  CHECK(!e.needsFrames());
}

static void numericReplacedValueSwapsEachColumn() {
  ReflowEngine e;
  e.setTiming(0.4, 0, 0.15);
  e.setEffect(ReflowEngine::kEffectNumeric);
  feed(e, "", "1,234,567", -1, 0);
  feed(e, "", "9,876,123", -1, 1);  // six or more replaced: no run receding as one
  for (const auto& g : e.glyphs()) {
    if (g.exiting) {
      CHECK(near(g.y, 0));
      CHECK(near(g.scale, 1));
    } else if (g.character != ',') {
      CHECK(near(g.y, 0.34));        // the value grew: from below
      CHECK(near(g.scale, 0.4));
    }
  }
  // Unlike the reflow, the placeholder swaps out like any character.
  ReflowEngine p;
  p.setTiming(0.4, 0, 0.15);
  p.setEffect(ReflowEngine::kEffectNumeric);
  feed(p, "", "0", 1, 0, 10, 4, true);
  feed(p, "", "5", 1, 1);
  CHECK(p.needsFrames());
  CHECK(exitingGlyph(p, '0') != nullptr);
  CHECK(near(liveGlyph(p, '5')->scale, 0.4));
}

static void numericMatchesByColumnAndCascades() {
  // SwiftUI's numeric text keeps what the two texts share at the start and the
  // end and swaps the rest: deleting the 6 of 123,456 swaps every column from
  // the 3 on, one after another, while the 1 and the 2 stay.
  ReflowEngine e;
  e.setTiming(0.48, 0, 0.15);
  e.setEffect(ReflowEngine::kEffectNumeric);
  feed(e, "", "123,456", 7, 0);
  feed(e, "", "12,345", 6, 1);
  int exiting = 0;
  for (const auto& g : e.glyphs()) exiting += g.exiting ? 1 : 0;
  CHECK(exiting == 5);                      // 3 , 4 5 6
  CHECK(exitingGlyph(e, '1') == nullptr && exitingGlyph(e, '2') == nullptr);
  // 60 ms in: the first changed column (the old 3) is under way, the last
  // (the old 6, 150 ms behind it) has not started.
  e.tick(1.06);
  const auto* three = exitingGlyph(e, '3');
  const auto* six = exitingGlyph(e, '6');
  CHECK(three != nullptr && six != nullptr);
  CHECK(three->blur > 0.05);
  CHECK(near(six->blur, 0) && near(six->scale, 1) && near(six->opacity, 1));
  // Its new counterpart in that column (the 5) waits as well, invisible.
  const auto* five = liveGlyph(e, '5');
  CHECK(five != nullptr && near(five->opacity, 0));
  // Everything is gone and settled after the cascade plus the tail.
  e.tick(1.0 + 0.15 + 0.48 * 1.45 + 1e-3);
  CHECK(exitingGlyph(e, '6') == nullptr);
  CHECK(!e.needsFrames());
  // Dropping a leading sign keeps everything after it: only the sign leaves.
  feed(e, "", "-12,345", 7, 3);
  feed(e, "", "12,345", 6, 4);
  CHECK(countExiting(e) == 1 && exitingGlyph(e, '-') != nullptr);
  for (const auto& g : e.glyphs()) {
    if (!g.exiting) CHECK(near(g.scale, 1) && near(g.blur, 0));
  }
}

static void numericLeavingGlyphsStayBetweenTheKeptOnes() {
  // Deleting the last 8 of 8,888 keeps the first 8 and the last two: the
  // comma and the 8 after it leave from between them. They keep their place
  // in the closing gap rather than riding the 88 over the first 8 and the $,
  // and right to left the digits stay against the $ the whole way.
  for (bool rtl : {false, true}) {
    ReflowEngine e;
    e.setTiming(0.48, 0, 0.15);
    e.setEffect(ReflowEngine::kEffectNumeric);
    e.setRightToLeft(rtl);
    feed(e, "$", "8,888", 5, 0);
    feed(e, "$", "888", 3, 1);
    CHECK(countExiting(e) == 2 && exitingGlyph(e, ',') != nullptr);
    for (double t = 1.0; t < 1.8; t += 0.01) {
      e.tick(t);
      const auto* comma = exitingGlyph(e, ',');
      double lo = 1e9, hi = -1e9;
      for (const auto& g : e.glyphs()) {
        if (g.exiting || g.role != ReflowEngine::Body) continue;
        lo = std::min(lo, g.x);
        hi = std::max(hi, g.x + g.width);
      }
      if (comma != nullptr) {
        const double centre = comma->x + comma->width / 2;
        CHECK(centre > lo + 5 - 1e-6 && centre < hi - 5 + 1e-6);  // between the outer 8s' centres
      }
      const auto* dollar = liveGlyph(e, '$');
      if (rtl) CHECK(dollar->x >= hi - 1e-6);
      else CHECK(dollar->x + dollar->width <= lo + 1e-6);
    }
  }
}

static void numericKeepsTheReflowWithoutIt() {
  // effect 0 never blurs.
  ReflowEngine e;
  e.setTiming(0.4, 3, 0.15);
  feed(e, "", "12", 2, 0);
  feed(e, "", "123", 3, 1);
  for (const auto& g : e.glyphs()) CHECK(near(g.blur, 0));
  CHECK(near(liveGlyph(e, '3')->y, -1));
}

int main() {
  formatterGroupsAsYouType();
  formatterDecimals();
  formatterLimitsAndValues();
  firstCommitSnaps();
  typingAppendsAnEnteringDigit();
  groupingSeparatorReflows();
  insertInTheMiddleKeepsBothSides();
  placeMatchingSwapsChangedColumns();
  textMatchesBySubsequence();
  numericTextSlidesLikeAnAmount();
  textModeDecimalPointStaysPut();
  replacingThePlaceholderDoesNotAnimate();
  snapsWithoutMotion();
  rightToLeftMirrorsTheAffixesNotTheDigits();
  rightToLeftKeepsTheSignAheadOfThePrefix();
  rightToLeftKeepsThePrefixGapAgainstTheDigits();
  rightToLeftCaretOfAnEmptyBody();
  interruptedEntryLeavesFromWhereItIs();
  exitingGlyphRidesWithItsNeighbour();
  whollyReplacedRunRecedesTogether();
  aSurvivorKeepsTheRunSliding();
  numericTypingSwapsInFromBelow();
  numericDeletingSwapsOutDownwardsAndRises();
  numericReplacedValueSwapsEachColumn();
  numericMatchesByColumnAndCascades();
  numericLeavingGlyphsStayBetweenTheKeptOnes();
  numericKeepsTheReflowWithoutIt();
  if (failures == 0) {
    std::printf("ReflowEngine: all checks passed\n");
    return 0;
  }
  std::printf("ReflowEngine: %d check(s) failed\n", failures);
  return 1;
}
