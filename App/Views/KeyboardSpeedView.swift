import SwiftUI

/// How quickly the keyboard's keys respond, as measured by the keyboard on
/// this iPhone. Counts and times only; nothing that was typed is kept.
struct KeyboardSpeedView: View {
    @State private var times: Bridge.Typing?

    private func ms(_ value: Double) -> String {
        value < 10 ? String(format: "%.1f ms", value) : String(format: "%.0f ms", value)
    }

    var body: some View {
        Form {
            if let t = times, t.keys > 0 {
                Section {
                    LabeledContent("Keys typed", value: "\(t.keys)")
                    LabeledContent("Taps between keys", value: "\(t.betweenKeys)")
                        .accessibilityIdentifier("speed-between")
                    LabeledContent("Typed as the next key was touched", value: "\(t.rolledOver)")
                    LabeledContent("Slid to another key", value: "\(t.slid)")
                    LabeledContent("Touches iOS took away", value: t.takenAway == 0 ? "0" : "\(t.takenAway) (\(t.rescued) typed anyway)")
                } header: {
                    Text("Since \(Date(timeIntervalSince1970: t.since).formatted(date: .abbreviated, time: .shortened)), build \(t.build)")
                } footer: {
                    Text("A tap between two keys, or at the edge of the screen, types the nearest key. A quick tap that iOS takes away from the keyboard is typed all the same.")
                }

                Section {
                    LabeledContent("Usual", value: ms(t.reachAverage))
                    LabeledContent("Slowest", value: ms(t.reachWorst))
                    LabeledContent("Slower than \(Int(Bridge.Typing.slowReach)) ms", value: "\(t.reachSlow) of \(t.timed)")
                } header: {
                    Text("Finger to keyboard")
                } footer: {
                    Text("The time from your finger touching the glass to the keyboard being told. Long times here mean the iPhone or the keyboard was busy with something else.")
                }

                Section {
                    LabeledContent("Usual", value: ms(t.typeAverage))
                    LabeledContent("Slowest", value: ms(t.typeWorst))
                    LabeledContent("Slower than \(Int(Bridge.Typing.slowType)) ms", value: "\(t.typeSlow) of \(t.keys)")
                } header: {
                    Text("Keyboard to text")
                } footer: {
                    Text("The time the keyboard takes to hand a letter to the app you are typing in.")
                }
            } else {
                Section {
                    Text("Nothing measured yet. Type a few sentences with the SayLah keyboard in any app, then come back.")
                        .foregroundStyle(Color.secondary)
                } footer: {
                    Text("The keyboard needs Allow Full Access to save its timings.")
                }
            }

            Section {
                Button("Refresh") { times = Bridge.readTyping() }
                Button("Start again", role: .destructive) {
                    Bridge.clearTyping()
                    times = nil
                }
                .accessibilityIdentifier("speed-reset")
            } footer: {
                Text("If typing feels slow, type for a minute, then send a screenshot of this screen.")
            }
        }
        .navigationTitle("Keyboard speed")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { times = Bridge.readTyping() }
    }
}
