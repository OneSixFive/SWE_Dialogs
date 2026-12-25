import SwiftUI

/// Onboarding step 2: short one-off tips, one small sentence each, pointing at
/// the control they explain (a lit cut-out in a dimmed screen), shown in sequence
/// the first time the learner reaches that screen. Only learners who finished
/// onboarding on this device see them. See docs/android/09-onboarding-walkthrough.md.
enum WalkthroughStep: String, CaseIterable {
    case path
    case newLesson
    case speechOnly
    case audioMissing
    case listen
    case readDialogue
    case answer
    case nextStep
    case selectWord
    case speak
    case translation
    case speakingStart
    case speakingMic
    case speakingFirstTime
    case speakingTalk
    case speakingReveal
    case speakingReplay
    case speakingHint
}

/// Controls a tip can point at. Mark one with `.coachAnchor(_:)`.
enum CoachAnchor: Hashable {
    case activeLesson
    case createLesson
    case speechOnly
    case tapeDeck
    case dialogueKey
    case chat
    case chatInput
    case nextKey
    case speakKey
    case startKey
    case talkKey
    case revealKey
    case replayKey
    case hintKey
}

struct CoachMark: Identifiable, Equatable {
    let step: WalkthroughStep
    let anchor: CoachAnchor?
    let text: String
    let textEN: String

    var id: String { step.rawValue }
}

enum Walkthrough {
    private static let activeKey = "walkthrough_active"
    private static var defaults: UserDefaults { .standard }

    private static func seenKey(_ step: WalkthroughStep) -> String { "walkthrough_seen_\(step.rawValue)" }

    /// Called when a learner finishes onboarding: every tip is shown again once.
    static func start() {
        WalkthroughStep.allCases.forEach { defaults.removeObject(forKey: seenKey($0)) }
        defaults.set(true, forKey: activeKey)
    }

    /// Bumped by Mer's "Visa introduktionen igen": Lektioner opens the path at
    /// the learner's next lesson and the tips start over from there.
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

    // MARK: Sequences

    static func path() -> [CoachMark] {
        [CoachMark(step: .path, anchor: .activeLesson,
                   text: "Här är din nästa lektion. Tryck på den för att börja.",
                   textEN: "This is your next lesson. Tap it to start.")]
    }

    /// Nobody has written this lesson yet.
    static func newLesson(textSeconds: TimeInterval) -> [CoachMark] {
        let seconds = roundedSeconds(textSeconds)
        return [
            CoachMark(step: .newLesson, anchor: .createLesson,
                      text: "Den här lektionen är ny. Tryck här så skrivs den åt dig på ca \(seconds) sekunder.",
                      textEN: "This lesson is new. Tap here and it is written for you in about \(seconds) seconds."),
            CoachMark(step: .speechOnly, anchor: .speechOnly,
                      text: "Vill du bara prata? Då hoppar du över ljudet här.",
                      textEN: "Just want to talk? Then skip the audio here."),
        ]
    }

    /// The text is there but nobody has recorded the audio yet.
    static func audioMissing(audioSeconds: TimeInterval) -> [CoachMark] {
        let seconds = roundedSeconds(audioSeconds)
        return [CoachMark(step: .audioMissing, anchor: .tapeDeck,
                          text: "Tryck på SKAPA LJUD här, det tar ca \(seconds) sekunder.",
                          textEN: "Tap SKAPA LJUD here. It takes about \(seconds) seconds.")]
    }

    /// The lesson is ready on the lesson screen: how a lesson is done, in order.
    /// The listening tip waits for a lesson that has audio.
    static func lessonReady(hasAudio: Bool) -> [CoachMark] {
        let listen = CoachMark(step: .listen, anchor: .tapeDeck,
                               text: "Börja med att lyssna på dialogen.",
                               textEN: "Start by listening to the dialogue.")
        return (hasAudio ? [listen] : []) + [
            CoachMark(step: .readDialogue, anchor: .dialogueKey,
                      text: "Här kan du läsa dialogen.",
                      textEN: "Here you can read the dialogue."),
            CoachMark(step: .answer, anchor: .chatInput,
                      text: "Svara på lärarens frågor här, på svenska.",
                      textEN: "Answer the teacher's questions here, in Swedish."),
            CoachMark(step: .selectWord, anchor: .chat,
                      text: "Markera ett ord för att översätta det.",
                      textEN: "Select a word to translate it."),
            CoachMark(step: .speak, anchor: .speakKey,
                      text: "Till sist pratar du med läraren här.",
                      textEN: "Finally, you talk with the teacher here."),
        ]
    }

    static func nextStep() -> [CoachMark] {
        [CoachMark(step: .nextStep, anchor: .nextKey,
                   text: "Tryck på Nästa för att gå vidare. Håll in den om du vill gå tillbaka.",
                   textEN: "Tap Nästa to move on. Press and hold it if you want to go back.")]
    }

    static func translation() -> [CoachMark] {
        [CoachMark(step: .translation, anchor: .chatInput,
                   text: "Skriv de engelska meningarna på svenska, en i taget.",
                   textEN: "Write the English sentences in Swedish, one at a time.")]
    }

    /// Before Starta. Without a stored plan the first opening takes up to a minute.
    static func speakingIdle(planReady: Bool) -> [CoachMark] {
        var marks = [
            CoachMark(step: .speakingStart, anchor: .startKey,
                      text: "Här börjar du samtalet med läraren.",
                      textEN: "Here you start the conversation with the teacher."),
            CoachMark(step: .speakingMic, anchor: .startKey,
                      text: "Telefonen frågar om mikrofonen, svara Tillåt.",
                      textEN: "Your phone asks about the microphone: choose Allow."),
        ]
        if !planReady {
            marks.append(CoachMark(step: .speakingFirstTime, anchor: .startKey,
                                   text: "Första gången tar det upp till en minut innan läraren börjar.",
                                   textEN: "The first time, it takes up to a minute before the teacher starts."))
        }
        return marks
    }

    /// The learner's first turn in a call.
    static func speakingTurn() -> [CoachMark] {
        [
            CoachMark(step: .speakingTalk, anchor: .talkKey,
                      text: "Tryck här för att svara, och igen när du är klar.",
                      textEN: "Tap here to answer, and again when you are done."),
            CoachMark(step: .speakingReveal, anchor: .revealKey,
                      text: "Här ser du vad läraren sa.",
                      textEN: "Here you see what the teacher said."),
            CoachMark(step: .speakingReplay, anchor: .replayKey,
                      text: "Här hör du läraren igen.",
                      textEN: "Here you hear the teacher again."),
            CoachMark(step: .speakingHint, anchor: .hintKey,
                      text: "Här får du ett förslag på svar.",
                      textEN: "Here you get a suggested reply."),
        ]
    }

    private static func roundedSeconds(_ seconds: TimeInterval) -> Int {
        max(5, Int((seconds / 5).rounded()) * 5)
    }
}

// MARK: - Anchors and overlay

private struct CoachAnchorKey: PreferenceKey {
    static var defaultValue: [CoachAnchor: Anchor<CGRect>] = [:]

    static func reduce(value: inout [CoachAnchor: Anchor<CGRect>], nextValue: () -> [CoachAnchor: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Marks this view as the control a tip can point at.
    func coachAnchor(_ anchor: CoachAnchor) -> some View {
        transformAnchorPreference(key: CoachAnchorKey.self, value: .bounds) { value, bounds in
            value[anchor] = bounds
        }
    }

    /// Marks this view as the anchor only while `isOn` (e.g. the lit lesson tile).
    func coachAnchor(_ anchor: CoachAnchor, when isOn: Bool) -> some View {
        transformAnchorPreference(key: CoachAnchorKey.self, value: .bounds) { value, bounds in
            if isOn { value[anchor] = bounds }
        }
    }

    /// Shows the first tip of `queue` over this view, pointing at its anchor
    /// (or centred when the anchor is not on screen). Vidare/Okej marks it seen
    /// and moves on.
    func coachMarks(_ queue: Binding<[CoachMark]>) -> some View {
        overlayPreferenceValue(CoachAnchorKey.self) { anchors in
            GeometryReader { proxy in
                if let mark = queue.wrappedValue.first {
                    CoachMarkOverlay(
                        mark: mark,
                        target: mark.anchor.flatMap { anchors[$0] }.map { proxy[$0] },
                        size: proxy.size,
                        isLast: queue.wrappedValue.count == 1
                    ) {
                        Walkthrough.markSeen(mark.step)
                        // No fade-out: a fading overlay would swallow the learner's next tap.
                        if !queue.wrappedValue.isEmpty { queue.wrappedValue.removeFirst() }
                    }
                    .id(mark.id)
                }
            }
            .ignoresSafeArea()
        }
    }
}

extension Binding where Value == [CoachMark] {
    /// Queues the tips this learner has not seen yet, unless a sequence is already showing.
    func presentPending(_ marks: [CoachMark]) {
        guard wrappedValue.isEmpty else { return }
        let pending = marks.filter { Walkthrough.isPending($0.step) }
        guard !pending.isEmpty else { return }
        withAnimation(.easeIn(duration: 0.2)) { wrappedValue = pending }
    }
}

/// Dimmed screen with a lit cut-out around the control, and a small paper
/// bubble with one sentence, the EN key from Speaking, and Vidare/Okej.
private struct CoachMarkOverlay: View {
    let mark: CoachMark
    let target: CGRect?
    let size: CGSize
    let isLast: Bool
    let onNext: () -> Void
    @State private var showsEnglish = false

    private var hole: CGRect? {
        // Off screen (e.g. scrolled away): show the tip centred instead.
        guard let target, target.width > 0, target.height > 0,
              CGRect(origin: .zero, size: size).contains(CGPoint(x: target.midX, y: target.midY)) else { return nil }
        // Kept inside the screen, so a full-width control still shows all four edges.
        return target.insetBy(dx: -6, dy: -6).intersection(CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4))
    }

    var body: some View {
        ZStack {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                if let hole {
                    path.addRoundedRect(in: hole, cornerSize: CGSize(width: 10, height: 10))
                }
            }
            .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
            .contentShape(Rectangle())
            .onTapGesture {}

            if let hole {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Retro.amber, lineWidth: 2)
                    .shadow(color: Retro.amber.opacity(0.7), radius: 6)
                    .frame(width: hole.width, height: hole.height)
                    .position(x: hole.midX, y: hole.midY)
                    .allowsHitTesting(false)
            }

            bubble
                .frame(maxWidth: 360)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: bubbleAlignment)
                .padding(.top, bubbleTopPadding)
                .padding(.bottom, bubbleBottomPadding)
        }
    }

    /// Below the control when it sits in the top half, above it otherwise.
    private var placesBelow: Bool {
        guard let hole else { return false }
        return hole.midY < size.height / 2
    }

    private var bubbleAlignment: Alignment {
        guard hole != nil else { return .center }
        return placesBelow ? .top : .bottom
    }

    private var bubbleTopPadding: CGFloat {
        guard let hole, placesBelow else { return 0 }
        return hole.maxY + 14
    }

    private var bubbleBottomPadding: CGFloat {
        guard let hole, !placesBelow else { return 0 }
        return max(0, size.height - hole.minY) + 14
    }

    private var bubble: some View {
        PaperSheet {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Text(mark.text)
                        .font(RetroFont.reading())
                        .foregroundStyle(Retro.ink)
                        .fixedSize(horizontal: false, vertical: true)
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
                if showsEnglish {
                    Text(mark.textEN)
                        .font(RetroFont.reading())
                        .foregroundStyle(Retro.ink.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Spacer()
                    Button(action: onNext) {
                        RetroKeyLabel(title: isLast ? "Okej" : "Vidare", titleSize: 13)
                    }
                    .buttonStyle(RetroKeyStyle(tint: .accent))
                    .frame(width: 110, height: 42)
                }
            }
        }
    }
}
