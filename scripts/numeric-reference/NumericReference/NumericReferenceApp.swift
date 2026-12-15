//
//  The SwiftUI reference for NitroInput's `transition="numeric"`: the demo
//  field's amount drawn by SwiftUI's own `.contentTransition(.numericText())`.
//  It plays the same edits the comparison types into the example app's field
//  (scripts/numeric-reference/README.md), one every `STEP` seconds after a
//  tap on "Play", so the two recordings line up change for change.
//

import SwiftUI

/// The edits, as the field's formatted text after each one. `-comma` plays
/// the grouping separator coming and going instead (`8,888` <-> `888`).
let script: [String] = ProcessInfo.processInfo.arguments.contains("-comma")
  ? ["8", "88", "888", "8,888", "888", "8,888", "888", "88,888", "8,888", "1,000", "100"]
  : [
    "1", "12", "123", "1,234", "12,345", "123,456", "123,456.", "123,456.7", "123,456.78",
    "123,456.7", "123,456.", "123,456", "12,345", "1,234",
    "98,765", "-1,234.56", "1,234.56", "",
  ]

/// Seconds between edits: long enough for every swap to ring out.
let step: Double = 1.2

@main
struct NumericReferenceApp: App {
  var body: some Scene {
    WindowGroup { ContentView() }
  }
}

struct ContentView: View {
  @State private var text = ""
  @State private var index = -1
  @State private var playing = false
  /// Which animation drives the change (a launch argument can pick another).
  private let animation: Animation = {
    let args = ProcessInfo.processInfo.arguments
    if args.contains("-smooth") { return .smooth }
    if args.contains("-snappy") { return .snappy }
    if args.contains("-bouncy") { return .bouncy }
    return .default
  }()

  private var value: Double {
    Double(text.replacingOccurrences(of: ",", with: "")) ?? 0
  }

  var body: some View {
    VStack(spacing: 24) {
      Text("SwiftUI numericText").font(.headline)
      // The demo field: a 28 pt "$" aligned to the top of 44 pt bold digits, centred.
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text("$")
          .font(.system(size: 28, weight: .bold))
          .baselineOffset(14)
        Text(text.isEmpty ? "0" : text)
          .font(.system(size: 44, weight: .bold))
          .foregroundStyle(text.isEmpty ? Color.secondary : Color.primary)
          .contentTransition(.numericText(value: value))
      }
      .frame(maxWidth: .infinity, minHeight: 60)
      Text(index >= 0 && index < script.count ? "step \(index + 1)/\(script.count)" : "idle")
        .font(.footnote.monospaced())
        .foregroundStyle(.secondary)
      HStack {
        Button("Play") { play() }.buttonStyle(.borderedProminent).disabled(playing)
        Button("Next") { advance() }.buttonStyle(.bordered)
        Button("Reset") { reset() }.buttonStyle(.bordered)
      }
      Spacer()
    }
    .padding(.top, 80)
  }

  private func advance() {
    index = (index + 1) % script.count
    withAnimation(animation) { text = script[index] }
  }

  private func reset() {
    playing = false
    index = -1
    text = ""
  }

  private func play() {
    reset()
    playing = true
    for i in 0..<script.count {
      DispatchQueue.main.asyncAfter(deadline: .now() + step * Double(i + 1)) {
        guard playing else { return }
        advance()
        if i == script.count - 1 { playing = false }
      }
    }
  }
}
