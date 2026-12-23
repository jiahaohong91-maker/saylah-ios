import SayLahCore
import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var dictation: DictationController

    var body: some View {
        Group {
            if model.settings.onboardingDone {
                TabView(selection: $model.selectedTab) {
                    HomeView()
                        .tabItem { Label("Home", systemImage: "mic.fill") }
                        .tag(0)
                    VoiceTrainingView()
                        .tabItem { Label("Voice", systemImage: "waveform") }
                        .tag(1)
                    HistoryView()
                        .tabItem { Label("History", systemImage: "clock") }
                        .tag(2)
                    WordsView()
                        .tabItem { Label("My words", systemImage: "character.book.closed") }
                        .tag(3)
                    SettingsView()
                        .tabItem { Label("Settings", systemImage: "gearshape") }
                        .tag(4)
                }
            } else {
                OnboardingView()
            }
        }
        .fullScreenCover(isPresented: $model.showListening) {
            ListeningView()
                .environmentObject(model)
                .environmentObject(dictation)
        }
        .modifier(ToastOverlay(bottomSpace: 70))
    }
}

/// The short confirmation message ("Saved", "Copied"). Sheets need their own
/// copy, because a sheet covers the one on the main screen.
struct ToastOverlay: ViewModifier {
    @EnvironmentObject private var model: AppModel
    var bottomSpace: CGFloat = 24

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let toast = model.toast {
                    Text(toast)
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.thinMaterial, in: Capsule())
                        .padding(.bottom, bottomSpace)
                        .transition(.opacity)
                        .accessibilityAddTraits(.isStaticText)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: model.toast)
    }
}

/// A problem shown right beside the control that caused it.
struct ProblemText: View {
    var message: String

    init(_ message: String) {
        self.message = message
    }

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.footnote)
            .foregroundStyle(Color.red)
            .accessibilityLabel("Problem: \(message)")
    }
}

/// Shared look for the level bars shown while listening.
struct LevelBars: View {
    var level: Float
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            ForEach(0..<9, id: \.self) { i in
                let centre = 1 - abs(Double(i) - 4) / 5
                let h = active ? max(6, CGFloat(Double(level) * 46 * centre + 6)) : 6
                Capsule()
                    .frame(width: 5, height: h)
            }
        }
        .frame(height: 54)
        .animation(reduceMotion ? nil : .linear(duration: 0.08), value: level)
        .accessibilityHidden(true)
    }
}

/// Puts the on-screen keyboard away.
@MainActor
func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

func timeText(_ seconds: Double) -> String {
    let s = Int(seconds)
    return "\(s / 60):" + String(format: "%02d", s % 60)
}

func percent(_ rate: Double) -> String {
    String(format: "%.1f%%", rate * 100)
}
