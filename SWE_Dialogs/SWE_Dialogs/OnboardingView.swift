import SwiftUI

/// First launch without an account: a welcome, then an optional placement test
/// (at most five English sentences to translate, graded by the backend's Level
/// assessor) that places the learner at a level and stage. Everything runs on a
/// guest account; signing in lives in Mer. Returning users can still sign in here.
struct OnboardingView: View {
    @EnvironmentObject private var sessionStore: AppSessionStore
    @Environment(\.dismiss) private var dismiss
    var recommendationOnly = false
    /// Set once the learner leaves onboarding; ContentView then shows the tabs.
    @AppStorage(OnboardingKeys.completed) private var onboardingCompleted = false
    /// The placed lesson the Lektioner path should scroll to once progress has synced.
    @AppStorage(OnboardingKeys.pendingLessonID) private var pendingLessonID = ""

    private enum Step: Equatable {
        case welcome
        case question(PlacementSentence, number: Int, max: Int)
        case result(PlacementResult)
    }

    @State private var step: Step = .welcome
    @State private var assessmentID: String?
    @State private var answer = ""
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var showSignIn = false
    @FocusState private var isAnswerFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                SvenskaWordmark(size: 44)
                    .padding(.top, 24)

                switch step {
                case .welcome:
                    if recommendationOnly {
                        if errorMessage != nil {
                            startTestButton("Försök igen")
                        }
                    } else {
                        welcome
                    }
                case let .question(sentence, number, max):
                    question(sentence, number: number, max: max)
                case let .result(result):
                    resultView(result)
                }

                if isBusy {
                    ProgressView().tint(Retro.amber)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Retro.paper)
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .background(Retro.accent.opacity(0.85))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                if recommendationOnly {
                    Button {
                        dismiss()
                    } label: {
                        RetroKeyLabel(title: "Tillbaka till Mer", titleSize: 12)
                    }
                    .buttonStyle(RetroKeyStyle(tint: .bone))
                    .frame(height: 48)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .retroScreenBackground()
        .preferredColorScheme(.dark)
        .task {
            if recommendationOnly, assessmentID == nil, errorMessage == nil {
                await startTest()
            }
        }
        .sheet(isPresented: $showSignIn) {
            SignInView()
                .environmentObject(sessionStore)
        }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 18) {
            SchoolComputerView(width: 320, pages: Self.welcomePages)
                .padding(.vertical, 8)

            startTestButton("Gör nivåtestet")

            Button {
                Task { await startFromBeginning() }
            } label: {
                RetroKeyLabel(title: "Börja från början", titleSize: 13)
            }
            .buttonStyle(RetroKeyStyle(tint: .bone))
            .frame(height: 50)
            .disabled(isBusy)

            HStack(spacing: 12) {
                Text("Har du redan ett konto?")
                    .font(RetroFont.label(12, weight: .medium))
                    .foregroundStyle(Retro.labelOnDarkSoft)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Button {
                    showSignIn = true
                } label: {
                    RetroKeyLabel(title: "Logga in", titleSize: 12)
                }
                .buttonStyle(RetroKeyStyle(tint: .graphite, cornerRadius: 6))
                .frame(width: 120, height: 42)
                .disabled(isBusy)
            }
        }
    }

    private func startTestButton(_ title: String) -> some View {
        Button {
            Task { await startTest() }
        } label: {
            RetroKeyLabel(title: title, titleSize: 14)
        }
        .buttonStyle(RetroKeyStyle(tint: .accent))
        .frame(height: 58)
        .disabled(isBusy)
    }

    private func question(_ sentence: PlacementSentence, number: Int, max: Int) -> some View {
        VStack(spacing: 16) {
            HStack {
                Text("MENING \(number) AV HÖGST \(max)")
                    .font(RetroFont.label(11))
                    .tracking(1)
                    .foregroundStyle(Retro.labelOnDarkSoft)
                Spacer()
            }
            SegmentProgressBar(progress: Double(number - 1) / Double(Swift.max(max, 1)), segments: max * 4)

            PaperSheet {
                VStack(alignment: .leading, spacing: 10) {
                    PaperCaption(text: "Översätt till svenska")
                    Text(sentence.english)
                        .font(RetroFont.reading(.title3, weight: .semibold))
                        .foregroundStyle(Retro.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider().overlay(Retro.inkSoft)
                    TextField("Skriv på svenska …", text: $answer, axis: .vertical)
                        .font(RetroFont.reading())
                        .foregroundStyle(Retro.ink)
                        .lineLimit(2...5)
                        .textInputAutocapitalization(.sentences)
                        .autocorrectionDisabled()
                        .focused($isAnswerFocused)
                        .disabled(isBusy)
                }
            }

            HStack(spacing: 12) {
                Button {
                    Task { await submit(skipped: true) }
                } label: {
                    RetroKeyLabel(title: "Jag vet inte", titleSize: 12)
                }
                .buttonStyle(RetroKeyStyle(tint: .bone))
                .frame(height: 54)

                Button {
                    Task { await submit(skipped: false) }
                } label: {
                    RetroKeyLabel(title: "Svara", titleSize: 14)
                }
                .buttonStyle(RetroKeyStyle(tint: .accent))
                .frame(height: 54)
                .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(isBusy)

            if isBusy {
                Text("Kontrollerar …")
                    .font(RetroFont.label(12, weight: .medium))
                    .foregroundStyle(Retro.amber)
            }
        }
        .onAppear { isAnswerFocused = true }
    }

    private func resultView(_ result: PlacementResult) -> some View {
        VStack(spacing: 18) {
            PaperSheet {
                VStack(alignment: .leading, spacing: 10) {
                    PaperCaption(text: recommendationOnly ? "Rekommendation" : "Resultat")
                    Text(recommendationOnly
                         ? "Vi rekommenderar nivå \(result.level), lektion \(Self.lessonNumber(for: result))."
                         : "Du börjar på nivå \(result.level), lektion \(Self.lessonNumber(for: result)).")
                        .font(RetroFont.reading(.title3, weight: .semibold))
                        .foregroundStyle(Retro.ink)
                    if !recommendationOnly {
                        Text(result.message)
                            .font(RetroFont.reading())
                            .foregroundStyle(Retro.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if result.level != "B1" || Self.lessonNumber(for: result) > 1 {
                            Text("Lektionerna före den markeras som klara. Du kan alltid gå tillbaka till dem.")
                                .font(RetroFont.reading(.footnote))
                                .foregroundStyle(Retro.inkSoft)
                        }
                    }
                }
            }

            if !recommendationOnly {
                Button {
                    Task { await applyPlacement() }
                } label: {
                    RetroKeyLabel(title: "Börja här", titleSize: 14)
                }
                .buttonStyle(RetroKeyStyle(tint: .accent))
                .frame(height: 58)
                .disabled(isBusy)

                Button {
                    Task { await startFromBeginning() }
                } label: {
                    RetroKeyLabel(title: "Börja från början istället", titleSize: 12)
                }
                .buttonStyle(RetroKeyStyle(tint: .bone))
                .frame(height: 48)
                .disabled(isBusy)
            }
        }
    }

    // MARK: Actions

    private func startTest() async {
        await run {
            if !recommendationOnly { try await ensureGuestSession() }
            let response = try await BackendClient.shared.startPlacement(recommendationOnly: recommendationOnly)
            assessmentID = response.assessmentID
            show(response)
        }
    }

    private func submit(skipped: Bool) async {
        guard case let .question(_, number, _) = step, let assessmentID else { return }
        let text = skipped ? "" : answer.trimmingCharacters(in: .whitespacesAndNewlines)
        await run {
            let response = try await BackendClient.shared.answerPlacement(
                assessmentID: assessmentID,
                questionNumber: number,
                answer: text,
                skipped: skipped
            )
            answer = ""
            show(response)
        }
    }

    private func applyPlacement() async {
        guard !recommendationOnly, let assessmentID else { return }
        await run {
            let response = try await BackendClient.shared.applyPlacement(assessmentID: assessmentID)
            pendingLessonID = response.lessonID
            Walkthrough.start()
            onboardingCompleted = true
        }
    }

    private func startFromBeginning() async {
        guard !recommendationOnly else { return }
        await run {
            try await ensureGuestSession()
            pendingLessonID = ""
            Walkthrough.start()
            onboardingCompleted = true
        }
    }

    private func ensureGuestSession() async throws {
        if sessionStore.isAuthenticated, KeychainStore.loadSessionToken() != nil { return }
        try await sessionStore.authenticateGuest()
    }

    private func show(_ response: PlacementResponse) {
        if response.status == "asking", let sentence = response.sentence {
            step = .question(sentence, number: response.questionNumber, max: response.maxQuestions)
        } else if let result = response.result {
            isAnswerFocused = false
            step = .result(result)
        }
    }

    private func run(_ action: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await action()
        } catch {
            if case BackendError.apiError(let status, let detail) = error, status == 429 {
                errorMessage = detail
            } else {
                errorMessage = "Något gick fel. Kontrollera anslutningen och försök igen."
            }
        }
    }

    /// Lesson numbers restart at 1 for each level; each stage has 4 weeks of 7 lessons.
    private static func lessonNumber(for result: PlacementResult) -> Int {
        (result.stage - 1) * 28 + (result.week - 1) * 7 + 1
    }
}

extension OnboardingView {
    /// The welcome text, typed out on the computer's screen (about 20 characters a line, 5 lines a page).
    static let welcomePages: [[String]] = [
        ["> HEJ! VÄLKOMMEN", "> TILL JAHA.", "> VARDAGSSVENSKA", "> B1–B2 MED KORTA", "> DIALOGER."],
        ["> GÖR ETT NIVÅTEST:", "> ÖVERSÄTT HÖGST", "> 5 MENINGAR, SÅ", "> BÖRJAR DU PÅ", "> RÄTT STÄLLE."],
    ]
}

enum OnboardingKeys {
    static let completed = "onboarding_completed"
    static let pendingLessonID = "onboarding_pending_lesson_id"
}
