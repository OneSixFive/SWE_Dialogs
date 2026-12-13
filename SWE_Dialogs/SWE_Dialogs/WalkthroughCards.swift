import SwiftUI

/// Onboarding step 2: short one-off cards that explain what to do, each shown
/// the first time the learner reaches the thing it explains. Only learners who
/// finished onboarding on this device see them. See docs/android/09-onboarding-walkthrough.md.
enum WalkthroughStep: String, CaseIterable {
    case path
    case newLesson
    case lessonSteps
    case translation
    case speaking
}

struct WalkthroughCard: Identifiable, Equatable {
    let step: WalkthroughStep
    let title: String
    let body: String
    let titleEN: String
    let bodyEN: String

    var id: String { step.rawValue }
}

enum Walkthrough {
    private static let activeKey = "walkthrough_active"
    private static var defaults: UserDefaults { .standard }

    private static func seenKey(_ step: WalkthroughStep) -> String { "walkthrough_seen_\(step.rawValue)" }

    /// Called when a learner finishes onboarding: every card is shown again once.
    static func start() {
        WalkthroughStep.allCases.forEach { defaults.removeObject(forKey: seenKey($0)) }
        defaults.set(true, forKey: activeKey)
    }

    /// Bumped by Mer's "Visa introduktionen igen": Lektioner opens the path at
    /// the learner's next lesson and the cards start over from there.
    static let replayKey = "walkthrough_replay"

    static func replay() {
        start()
        defaults.set(defaults.integer(forKey: replayKey) + 1, forKey: replayKey)
    }

    /// Sign-out: the next learner on this device starts from onboarding again.
    static func reset() {
        WalkthroughStep.allCases.forEach { defaults.removeObject(forKey: seenKey($0)) }
        defaults.removeObject(forKey: activeKey)
    }

    static func isPending(_ step: WalkthroughStep) -> Bool {
        defaults.bool(forKey: activeKey) && !defaults.bool(forKey: seenKey(step))
    }

    static func markSeen(_ step: WalkthroughStep) {
        defaults.set(true, forKey: seenKey(step))
    }

    // MARK: Cards

    static func path() -> WalkthroughCard {
        WalkthroughCard(
            step: .path,
            title: "Din väg",
            body: "Varje ruta är en lektion. Den som lyser är din nästa lektion. Tryck på den för att börja.",
            titleEN: "Your path",
            bodyEN: "Each tile is a lesson. The lit one is your next lesson. Tap it to start."
        )
    }

    static func newLesson(textSeconds: TimeInterval) -> WalkthroughCard {
        let seconds = roundedSeconds(textSeconds)
        return WalkthroughCard(
            step: .newLesson,
            title: "Ny lektion",
            body: "Ingen har gjort den här lektionen än, så den skrivs nu bara för dig. Tryck på Skapa lektion. Texten tar ungefär \(seconds) sekunder, sedan spelas ljudet in.\n\nVill du hoppa över ljudet och bara prata? Välj Bara tal.",
            titleEN: "A new lesson",
            bodyEN: "Nobody has done this lesson yet, so it is written now, just for you. Tap Skapa lektion. The text takes about \(seconds) seconds, then the audio is recorded.\n\nWant to skip the audio and just talk? Choose Bara tal."
        )
    }

    enum LessonAudio {
        case ready
        /// Being recorded now, about this many seconds.
        case recording(TimeInterval)
        /// Nobody has recorded it yet: the learner taps SKAPA LJUD.
        case missing(TimeInterval)
    }

    static func lessonSteps(audio: LessonAudio) -> WalkthroughCard {
        var body = "1. Lyssna på dialogen. Under DIALOG finns texten.\n2. Svara på lärarens frågor i chatten, på svenska. Korta svar räcker, och misstag är okej.\n3. Översätt några meningar.\n4. Tryck på TALA och prata med läraren.\n\nMarkera ett ord för att översätta det."
        var bodyEN = "1. Listen to the dialogue. DIALOG has the text.\n2. Answer the teacher's questions in the chat, in Swedish. Short answers are fine, and mistakes are okay.\n3. Translate a few sentences.\n4. Tap TALA and talk with the teacher.\n\nSelect a word to translate it."
        switch audio {
        case .ready:
            break
        case .recording(let wait):
            let seconds = roundedSeconds(wait)
            body += "\n\nLjudet spelas in just nu, det tar ungefär \(seconds) sekunder."
            bodyEN += "\n\nThe audio is being recorded right now. It takes about \(seconds) seconds."
        case .missing(let wait):
            let seconds = roundedSeconds(wait)
            body += "\n\nDen här dialogen har inget ljud än. Tryck på SKAPA LJUD, det tar ungefär \(seconds) sekunder."
            bodyEN += "\n\nThis dialogue has no audio yet. Tap SKAPA LJUD. It takes about \(seconds) seconds."
        }
        return WalkthroughCard(
            step: .lessonSteps,
            title: "Så går en lektion till",
            body: body,
            titleEN: "How a lesson works",
            bodyEN: bodyEN
        )
    }

    static func translation() -> WalkthroughCard {
        WalkthroughCard(
            step: .translation,
            title: "Översätt",
            body: "Nu får du fem meningar på engelska. Skriv dem på svenska, en i taget. Läraren rättar och förklarar.",
            titleEN: "Translate",
            bodyEN: "Now you get five sentences in English. Write them in Swedish, one at a time. The teacher corrects and explains."
        )
    }

    static func speaking(planReady: Bool) -> WalkthroughCard {
        var body = "Tryck på Starta. Telefonen frågar om mikrofonen, svara Tillåt.\n\nTryck på luren för att svara, och tryck igen när du är klar. Visa lärarens ord visar texten, och Hjälp mig svara ger ett förslag. Övningen är ungefär tio svar."
        var bodyEN = "Tap Starta. Your phone asks about the microphone: choose Allow.\n\nTap the handset to answer, and tap again when you are done. Visa lärarens ord shows the text, and Hjälp mig svara suggests a reply. The practice is about ten replies."
        if !planReady {
            body += "\n\nFörsta gången förbereder läraren samtalet. Det kan ta upp till en minut efter Starta."
            bodyEN += "\n\nThe first time, the teacher prepares the conversation. It can take up to a minute after Starta."
        }
        return WalkthroughCard(
            step: .speaking,
            title: "Prata med läraren",
            body: body,
            titleEN: "Talk with the teacher",
            bodyEN: bodyEN
        )
    }

    private static func roundedSeconds(_ seconds: TimeInterval) -> Int {
        max(5, Int((seconds / 5).rounded()) * 5)
    }
}

/// Paper card over a dimmed screen, with the EN key from Speaking and one Okej key.
private struct WalkthroughCardOverlay: View {
    let card: WalkthroughCard
    let onDismiss: () -> Void
    @State private var showsEnglish = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {}

            PaperSheet {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 10) {
                        Text(card.title)
                            .font(RetroFont.label(17, weight: .semibold))
                            .foregroundStyle(Retro.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { showsEnglish.toggle() }
                        } label: {
                            RetroKeyLabel(title: "EN", titleSize: 11)
                        }
                        .buttonStyle(RetroKeyStyle(tint: .bone, isLatched: showsEnglish))
                        .frame(width: 40, height: 30)
                        .accessibilityLabel(showsEnglish ? "Hide the English translation" : "Translate to English")
                    }

                    ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(card.body)
                                .font(RetroFont.reading())
                                .foregroundStyle(Retro.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if showsEnglish {
                                Rectangle()
                                    .fill(Retro.ink.opacity(0.15))
                                    .frame(height: 1)
                                Text(card.titleEN)
                                    .font(RetroFont.label(13, weight: .semibold))
                                    .foregroundStyle(Retro.ink.opacity(0.7))
                                    .id("english")
                                Text(card.bodyEN)
                                    .font(RetroFont.reading())
                                    .foregroundStyle(Retro.ink.opacity(0.7))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id("englishEnd")
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicators(.visible)
                    .scrollIndicatorsFlash(onAppear: true)
                    .frame(maxHeight: 460)
                    .fixedSize(horizontal: false, vertical: true)
                    // EN shows the English under the Swedish; bring it into view,
                    // since a long card scrolls.
                    .onChange(of: showsEnglish) { _, shows in
                        guard shows else { return }
                        // Wait one layout pass: the English is inserted in this same update.
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(80))
                            withAnimation(.snappy(duration: 0.3)) { proxy.scrollTo("englishEnd", anchor: .bottom) }
                        }
                    }
                    }

                    Button(action: onDismiss) {
                        RetroKeyLabel(title: "Okej", titleSize: 15)
                    }
                    .buttonStyle(RetroKeyStyle(tint: .accent))
                    .frame(height: 50)
                }
            }
            .padding(.horizontal, 24)
        }
        .transition(.opacity)
    }
}

extension View {
    /// Lays the card over this view while `card` is set; Okej marks it seen and clears it.
    func walkthroughCard(_ card: Binding<WalkthroughCard?>) -> some View {
        overlay {
            if let current = card.wrappedValue {
                WalkthroughCardOverlay(card: current) {
                    Walkthrough.markSeen(current.step)
                    withAnimation(.easeOut(duration: 0.2)) { card.wrappedValue = nil }
                }
                .id(current.id)
            }
        }
    }
}

extension Binding where Value == WalkthroughCard? {
    /// Sets the card if the learner has not seen this step yet and no card is up.
    func presentIfPending(_ step: WalkthroughStep, _ make: () -> WalkthroughCard) {
        guard wrappedValue == nil, Walkthrough.isPending(step) else { return }
        withAnimation(.easeIn(duration: 0.2)) { wrappedValue = make() }
    }
}
