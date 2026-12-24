import SwiftUI
import UIKit

struct SpeakingPracticeView: View {
    let payload: LessonPayload

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var viewModel: SpeakingPracticeViewModel
    // Taps here keep the tutor's text and the suggested reply open: the talk key,
    // the replay key, the translate key, and the reveal and hint keys (which close their own text).
    @State private var coachQueue: [CoachMark] = []
    @State private var talkKeyFrame: CGRect = .zero
    @State private var revealKeyFrame: CGRect = .zero
    @State private var replayKeyFrame: CGRect = .zero
    @State private var hintKeyFrame: CGRect = .zero
    @State private var translateKeyFrame: CGRect = .zero
    @State private var replyHintTranslateKeyFrame: CGRect = .zero

    private static let screenSpace = "speakingScreen"

    init(
        payload: LessonPayload,
        lessonNumber: Int? = nil,
        generatedLesson: GeneratedLesson,
        isPlanReady: Bool = false,
        sessionStore: LessonSessionStore
    ) {
        self.payload = payload
        _viewModel = StateObject(
            wrappedValue: SpeakingPracticeViewModel(
                lessonID: payload.id,
                lessonNumber: lessonNumber,
                generatedLesson: generatedLesson,
                lessonSynchronizer: sessionStore,
                isPlanReady: isPlanReady
            )
        )
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button {
                    endAndDismiss()
                } label: {
                    RetroKeyLabel(title: usesCloseLabel ? "Stäng" : "Avsluta", titleSize: 12)
                }
                .buttonStyle(RetroKeyStyle(tint: .graphite, cornerRadius: 6))
                .frame(width: 110, height: 48)

                if viewModel.showsRecreatePlan {
                    Button {
                        Task { await viewModel.recreatePlan() }
                    } label: {
                        if viewModel.isRecreatingPlan {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Retro.paper)
                        } else {
                            RetroKeyLabel(systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .buttonStyle(RetroKeyStyle(tint: .graphite, cornerRadius: 6))
                    .frame(width: 56, height: 48)
                    .disabled(!viewModel.canRecreatePlan)
                    .accessibilityLabel("Skapa ny plan")
                }

                Spacer()

                AmberReadout(text: statusTitle.uppercased(), size: 13)
            }

            operatorStage
                .overlay(alignment: .top) { revealedTutorText }

            // A fixed height, so the scene above keeps its size as the hint
            // changes (or shrinks to fit) from phase to phase.
            Text(statusDetail ?? "")
                .font(RetroFont.label(12, weight: .medium))
                .foregroundStyle(Retro.labelOnDarkSoft)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 12)
                .frame(height: 36, alignment: .top)

            // One fixed slot for whichever control the phase needs, so the
            // operator never rescales when it changes.
            controlSlot
                .frame(height: 100)
        }
        .padding(20)
        .contentShape(Rectangle())
        .coordinateSpace(.named(Self.screenSpace))
        // A tap anywhere but the keys closes the tutor's text and the suggested reply; buttons
        // under the tap still work.
        .simultaneousGesture(
            SpatialTapGesture(coordinateSpace: .named(Self.screenSpace)).onEnded { tap in
                hideTutorText(tappedAt: tap.location)
            }
        )
        .retroScreenBackground()
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                viewModel.didEnterBackground()
            case .active:
                viewModel.didBecomeActive()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .coachMarks($coachQueue)
        .task {
            await viewModel.resumePersistedSessionIfAvailable()
            await viewModel.loadPlanStatus()
            // Onboarding walkthrough, second branch: a stored plan starts in
            // seconds, a new one makes the first Starta wait up to a minute.
            guard viewModel.connectionState == .idle else { return }
            $coachQueue.presentPending(Walkthrough.speakingIdle(planReady: viewModel.hasSpeakingPlan))
        }
        .onChange(of: viewModel.connectionState == .active && viewModel.phase == .learnerTurn) { _, isLearnerTurn in
            // The learner's first turn: how to answer, read and get help.
            guard isLearnerTurn else { return }
            $coachQueue.presentPending(Walkthrough.speakingTurn())
        }
        .onDisappear {
            Task { await viewModel.end() }
        }
        .interactiveDismissDisabled()
    }

    private func startKey(_ title: String, tint: RetroKeyTint, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            RetroKeyLabel(title: title, titleSize: 15)
        }
        .buttonStyle(RetroKeyStyle(tint: tint))
        .frame(height: 60)
        .padding(.horizontal, 30)
    }

    private var operatorPose: OperatorSceneView.Pose {
        switch viewModel.connectionState {
        case .preparing:
            return .working
        case .active:
            switch viewModel.phase {
            case .waitingForTutor:
                return .working
            case .tutorSpeaking:
                return .talking
            case .learnerTurn, .recording:
                return .listening
            }
        case .idle, .completed:
            // Welcomes the learner before the call and sees them off after.
            return .listening
        case .ending, .failed:
            return .resting
        }
    }

    private static let talkKeySize: CGFloat = 96

    private var operatorStage: some View {
        OperatorStage(pose: operatorPose) {
            talkButton
        }
    }

    private var talkButton: some View {
        let isRecording = viewModel.connectionState == .active && viewModel.phase == .recording
        let isWaiting = viewModel.connectionState == .active && viewModel.phase == .waitingForTutor
            || viewModel.connectionState == .preparing
        let size = Self.talkKeySize
        return Button {
            viewModel.talkButtonTapped()
        } label: {
            ZStack {
                if let countdown = viewModel.countdown {
                    Text("\(countdown)")
                        .font(RetroFont.digits(40))
                        .foregroundStyle(Retro.paper)
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.easeOut(duration: 0.25), value: countdown)
                } else if isWaiting {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(Retro.paper)
                } else {
                    RetroKeyLabel(title: "Tala", systemImage: statusImage ?? "mic.fill", titleSize: 11, imageSize: 26)
                }
            }
        }
        .buttonStyle(RetroKeyStyle(tint: talkKeyTint, cornerRadius: size / 2, edge: 6))
        .frame(width: size, height: size)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.screenSpace)) } action: { talkKeyFrame = $0 }
        .coachAnchor(.talkKey)
        // The key sits in a lit collar: state colours switch instantly; only
        // the recording ring moves.
        .background {
            let isLit = viewModel.isTalkButtonEnabled || viewModel.countdown != nil
            ZStack {
                Circle()
                    .fill(ringColor.opacity(isLit ? 0.45 : 0.1))
                    .frame(width: size + 34, height: size + 34)
                    .blur(radius: 14)
                Circle()
                    .fill(Retro.inset.shadow(.inner(color: .black.opacity(0.9), radius: 6, y: 4)))
                    .frame(width: size + 16, height: size + 16)
                Circle()
                    .strokeBorder(ringColor.opacity(isLit ? 0.95 : 0.3), lineWidth: 3)
                    .frame(width: size + 16, height: size + 16)
                    .shadow(color: ringColor.opacity(isLit ? 0.8 : 0), radius: 5)
                if isRecording {
                    RecordingBreathRing(color: ringColor, size: CGSize(width: size + 16, height: size + 16))
                }
            }
            .transaction { $0.animation = nil }
        }
        .disabled(!viewModel.isTalkButtonEnabled)
        .accessibilityLabel(statusTitle)
    }

    private var talkKeyTint: RetroKeyTint {
        guard viewModel.connectionState == .active else { return .graphite }
        switch viewModel.phase {
        case .recording:
            return .accent
        case .learnerTurn:
            return .olive
        case .waitingForTutor, .tutorSpeaking:
            return .graphite
        }
    }

    @ViewBuilder
    private var controlSlot: some View {
        if viewModel.connectionState == .idle {
            startKey("Starta", tint: .accent) {
                Task { await viewModel.start() }
            }
            .coachAnchor(.startKey)
        } else if viewModel.microphoneDenied {
            startKey("Öppna inställningar", tint: .graphite) {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            }
        } else if viewModel.canRetry {
            startKey("Försök igen", tint: .graphite) {
                Task { await viewModel.retry() }
            }
        } else if viewModel.isPreparingOpening, let startedAt = viewModel.openingWaitStartedAt {
            EstimatedLoadStrip(startedAt: startedAt, expected: viewModel.expectedOpeningWait) { remaining in
                guard viewModel.hasOpeningEstimate else { return "Ansluter…" }
                return remaining.map { "Läraren förbereder samtalet · ca \($0) s" } ?? "Nästan klart…"
            }
            .padding(.horizontal, 30)
        } else if hasTutorText {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        viewModel.tutorTextKeyTapped()
                    } label: {
                        RetroKeyLabel(title: viewModel.isTutorTextRevealed ? "Dölj texten" : "Visa lärarens ord", titleSize: 11)
                    }
                    .buttonStyle(RetroKeyStyle(tint: .bone, isLatched: viewModel.isTutorTextRevealed))
                    .frame(width: 200, height: 44)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.screenSpace)) } action: { revealKeyFrame = $0 }
                    .coachAnchor(.revealKey)

                    Button {
                        viewModel.replayTutorTapped()
                    } label: {
                        RetroKeyLabel(systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(RetroKeyStyle(tint: .bone))
                    .frame(width: 56, height: 44)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.screenSpace)) } action: { replayKeyFrame = $0 }
                    .coachAnchor(.replayKey)
                    .disabled(!viewModel.canReplayTutor)
                    .accessibilityLabel("Lyssna igen")
                }

                Button {
                    viewModel.replyHintTapped()
                } label: {
                    if viewModel.isLoadingReplyHint {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Retro.ink)
                    } else {
                        RetroKeyLabel(title: viewModel.isReplyHintRevealed ? "Dölj förslaget" : "Hjälp mig svara", titleSize: 11)
                    }
                }
                .buttonStyle(RetroKeyStyle(tint: .bone, isLatched: viewModel.isReplyHintRevealed))
                .frame(width: 268, height: 44)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.screenSpace)) } action: { hintKeyFrame = $0 }
                .coachAnchor(.hintKey)
                .disabled(!viewModel.isReplyHintKeyEnabled)
            }
        }
    }

    private func hideTutorText(tappedAt location: CGPoint) {
        guard viewModel.isTutorTextRevealed || viewModel.isReplyHintRevealed else { return }
        // The talk key's lit collar counts as the key.
        guard !talkKeyFrame.insetBy(dx: -8, dy: -8).contains(location),
              !revealKeyFrame.contains(location),
              !replayKeyFrame.contains(location),
              !hintKeyFrame.contains(location),
              !(viewModel.isTutorTextRevealed && translateKeyFrame.contains(location)),
              !(viewModel.isReplyHintRevealed && replyHintTranslateKeyFrame.contains(location)) else { return }
        viewModel.isTutorTextRevealed = false
        viewModel.isReplyHintRevealed = false
    }

    private var hasTutorText: Bool {
        viewModel.latestTutorText != nil
            && (viewModel.connectionState == .active || viewModel.connectionState == .completed)
    }

    /// The tutor's words and the suggested reply, laid over the top of the
    /// scene rather than pushing it smaller.
    @ViewBuilder
    private var revealedTutorText: some View {
        if hasTutorText {
            let tutorText = viewModel.isTutorTextRevealed ? viewModel.latestTutorText : nil
            let hint = viewModel.isReplyHintRevealed ? viewModel.replyHint : nil
            if tutorText != nil || hint != nil {
                ScrollView {
                    VStack(spacing: 10) {
                        if let tutorText {
                            PaperSheet {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack(alignment: .top, spacing: 10) {
                                        Text(tutorText)
                                            .font(RetroFont.reading())
                                            .foregroundStyle(Retro.ink)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        translateKey
                                    }
                                    if viewModel.isTutorTranslationRevealed, let translation = viewModel.tutorTranslation {
                                        Rectangle()
                                            .fill(Retro.ink.opacity(0.15))
                                            .frame(height: 1)
                                        Text(translation)
                                            .font(RetroFont.reading())
                                            .foregroundStyle(Retro.ink.opacity(0.7))
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                        }
                        if let hint {
                            PaperSheet {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack(alignment: .top, spacing: 10) {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text("Du kan säga:")
                                                .font(RetroFont.label(11, weight: .semibold))
                                                .foregroundStyle(Retro.ink.opacity(0.6))
                                            Text(hint)
                                                .font(RetroFont.reading())
                                                .foregroundStyle(Retro.ink)
                                                .textSelection(.enabled)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        replyHintTranslateKey
                                    }
                                    if viewModel.isReplyHintTranslationRevealed, let translation = viewModel.replyHintTranslation {
                                        Rectangle()
                                            .fill(Retro.ink.opacity(0.15))
                                            .frame(height: 1)
                                        Text(translation)
                                            .font(RetroFont.reading())
                                            .foregroundStyle(Retro.ink.opacity(0.7))
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 300)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Small key in the corner of the tutor's text: translates the whole line to English.
    private var translateKey: some View {
        Button {
            viewModel.tutorTranslationTapped()
        } label: {
            if viewModel.isWaitingForTutorTranslation {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Retro.ink)
            } else {
                RetroKeyLabel(title: "EN", titleSize: 11)
            }
        }
        .buttonStyle(RetroKeyStyle(tint: .bone, isLatched: viewModel.isTutorTranslationRevealed))
        .frame(width: 40, height: 30)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.screenSpace)) } action: { translateKeyFrame = $0 }
        .disabled(viewModel.isWaitingForTutorTranslation)
        .accessibilityLabel(viewModel.isTutorTranslationRevealed ? "Hide the English translation" : "Translate to English")
    }

    /// Small key in the corner of the suggested reply: translates the hint to English.
    private var replyHintTranslateKey: some View {
        Button {
            viewModel.replyHintTranslationTapped()
        } label: {
            if viewModel.isWaitingForReplyHintTranslation {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Retro.ink)
            } else {
                RetroKeyLabel(title: "EN", titleSize: 11)
            }
        }
        .buttonStyle(RetroKeyStyle(tint: .bone, isLatched: viewModel.isReplyHintTranslationRevealed))
        .frame(width: 40, height: 30)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.screenSpace)) } action: { replyHintTranslateKeyFrame = $0 }
        .disabled(viewModel.isWaitingForReplyHintTranslation)
        .accessibilityLabel(viewModel.isReplyHintTranslationRevealed ? "Hide the English translation" : "Translate suggested reply to English")
    }

    /// Light ring: green when it is the learner's turn, rust while recording.
    private var ringColor: Color {
        switch viewModel.connectionState {
        case .failed:
            return Retro.pencilRed
        case .completed:
            return Retro.olive
        case .active:
            switch viewModel.phase {
            case .learnerTurn:
                return Color(red: 0.45, green: 0.62, blue: 0.38)
            case .recording:
                return Retro.accent
            case .tutorSpeaking:
                return Retro.amber
            case .waitingForTutor:
                return Retro.ochre
            }
        default:
            return Retro.brassDark
        }
    }

    private var statusImage: String? {
        switch viewModel.connectionState {
        case .failed:
            return "exclamationmark.triangle.fill"
        case .completed:
            return "checkmark"
        case .active:
            switch viewModel.phase {
            case .learnerTurn:
                return "mic.fill"
            case .recording:
                return "stop.fill"
            case .tutorSpeaking, .waitingForTutor:
                return nil
            }
        case .preparing, .ending, .idle:
            return nil
        }
    }

    private var statusTitle: String {
        switch viewModel.connectionState {
        case .idle:
            return "Redo"
        case .preparing:
            return "Förbereder…"
        case .active:
            if viewModel.countdown != nil {
                return "Gör dig redo"
            }
            if viewModel.isPreparingOpening {
                return "Förbereder…"
            }
            switch viewModel.phase {
            case .learnerTurn:
                return "Din tur"
            case .recording:
                return "Lyssnar…"
            case .waitingForTutor:
                return "Läraren tänker…"
            case .tutorSpeaking:
                return "Läraren talar"
            }
        case .ending:
            return "Avslutar…"
        case .completed:
            return "Klart!"
        case .failed:
            return "Fel"
        }
    }

    private var statusDetail: String? {
        if case .failed(let message) = viewModel.connectionState {
            return message
        }
        if viewModel.connectionState == .active {
            if let notice = viewModel.notice {
                return notice
            }
            switch viewModel.phase {
            case .learnerTurn:
                return "Tryck på TALA, svara på svenska och tryck igen när du är klar."
            case .recording:
                return "Tryck igen när du är klar."
            case .waitingForTutor, .tutorSpeaking:
                return nil
            }
        }
        if viewModel.connectionState == .idle {
            if let planNotice = viewModel.planNotice {
                return planNotice
            }
            if viewModel.isRecreatingPlan {
                return "Skapar en ny plan…"
            }
            if viewModel.planRecreated {
                return "En ny plan skapas. Starta väntar på den."
            }
            return "Mikrofonen startar först när du trycker på Starta."
        }
        if viewModel.connectionState == .completed {
            return "Läraren har avslutat övningen."
        }
        return nil
    }

    private var usesCloseLabel: Bool {
        viewModel.connectionState == .idle || viewModel.connectionState == .completed
    }

    private func endAndDismiss() {
        Task {
            await viewModel.end()
            dismiss()
        }
    }
}

/// A slow, single-colour ring that breathes while the learner is recording.
private struct RecordingBreathRing: View {
    let color: Color
    let size: CGSize
    @State private var expanded = false

    var body: some View {
        Capsule()
            .stroke(color.opacity(0.5), lineWidth: 3)
            .frame(width: size.width, height: size.height)
            .scaleEffect(expanded ? 1.06 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                    expanded = true
                }
            }
    }
}
