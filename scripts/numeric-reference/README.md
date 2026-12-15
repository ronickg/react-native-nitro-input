# SwiftUI numeric-text reference

A one-screen SwiftUI app that plays a scripted series of amount edits through
`.contentTransition(.numericText(value:))`. It is the ground truth for
`NitroInput`'s `transition="numeric"` (and `NitroNumber`'s): record it and
the example app's Demo screen field on the same simulator and compare them
frame by frame.

```bash
cd scripts/numeric-reference
xcodegen generate
xcodebuild -project NumericReference.xcodeproj -scheme NumericReference \
  -destination "id=$UDID" -derivedDataPath /tmp/numref build
xcrun simctl install "$UDID" /tmp/numref/Build/Products/Debug-iphonesimulator/NumericReference.app
xcrun simctl launch "$UDID" com.nitroinput.numericreference
```

**Play** runs the script: one edit every 1.2 s (`script` in
`NumericReferenceApp.swift`), the same edits the comparison types into the
Demo screen's "Reflow input" field with "Transition: numeric". **Next** steps
through it by hand. Launch with `-smooth`, `-snappy` or `-bouncy` to drive the
change with another animation (the default is `.default`), or with `-comma`
to play the grouping separator coming and going (`8,888` <-> `888`) instead.

What it showed, and what the input now does:

- What the old and new text share at the start and at the end stays put
  (and glides if its position changes); everything between them swaps, even
  a character that happens to sit at the same index. Deleting the 6 of
  `123,456` swaps `3,456` for `,345`; dropping the sign of `-1,234.56` only
  removes the sign.
- The swapping columns start one after another from the left, spread evenly
  over about 150 ms however many there are.
- The `0` shown for an empty value swaps like any other character.

`simctl io recordVideo` writes frames only when the screen changes, so time a
comparison from the first changed frame of each recording, not from wall
clock.
