import AuthenticationServices
import SwiftUI

extension Notification.Name {
    static let lessonCompletionsDidReset = Notification.Name("lessonCompletionsDidReset")
}

struct ContentView: View {
    @StateObject private var sessionStore = AppSessionStore()
    @State private var selectedTab: RetroTab = .lessons
    @AppStorage(OnboardingKeys.completed) private var onboardingCompleted = false

    var body: some View {
        Group {
            // No login wall: a new learner goes through onboarding on a guest account;
            // signed-in accounts (and guests past onboarding) open the tabs.
            if sessionStore.isAuthenticated, !sessionStore.isGuest || onboardingCompleted {
                TabView(selection: $selectedTab) {
                    LessonsHomeView()
                        .tag(RetroTab.lessons)

                    VocabularyHomeView()
                        .tag(RetroTab.words)

                    MoreView()
                        .tag(RetroTab.more)
                }
                .environment(\.retroTabSelection, $selectedTab)
            } else {
                OnboardingView()
            }
        }
        .onChange(of: onboardingCompleted) { _, completed in
            if completed { selectedTab = .lessons }
        }
        .environmentObject(sessionStore)
        .preferredColorScheme(.dark)
        .tint(Retro.ochre)
    }
}

private struct MoreView: View {
    @EnvironmentObject private var sessionStore: AppSessionStore
    @State private var showSignOutConfirmation = false
    @State private var isSignOutGuardOpen = false
    @State private var showPlacementRetake = false
    @State private var showResetCompletedConfirmation = false
    @State private var isResettingCompleted = false
    @State private var resetCompletedMessage: String?
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Environment(\.retroTabSelection) private var tabSelection

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    SvenskaWordmark(size: 40)
                        .padding(.top, 8)

                    accountPlate

                    linkedAccounts

                    replayIntroduction

                    Button {
                        showPlacementRetake = true
                    } label: {
                        RetroKeyLabel(title: "Gör nivåtestet igen", titleSize: 14)
                    }
                    .buttonStyle(RetroKeyStyle(tint: .bone))
                    .frame(height: 52)

                    Button {
                        showResetCompletedConfirmation = true
                    } label: {
                        RetroKeyLabel(
                            title: isResettingCompleted ? "Nollställer …" : "Nollställ klara lektioner",
                            titleSize: 14
                        )
                    }
                    .buttonStyle(RetroKeyStyle(tint: .bone))
                    .frame(height: 52)
                    .disabled(isResettingCompleted)

                    if let resetCompletedMessage {
                        Text(resetCompletedMessage)
                            .font(RetroFont.label(11, weight: .medium))
                            .foregroundStyle(Retro.amber)
                            .multilineTextAlignment(.center)
                    }

                    // A guest has no other way back to its progress, so it cannot sign out.
                    if !sessionStore.isGuest {
                        signOutSwitch
                            .padding(.top, 10)
                    }

                    Text("Jaha · Version \(Self.versionText)")
                        .font(RetroFont.label(10, weight: .medium))
                        .foregroundStyle(Retro.labelOnDarkSoft)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 24)
            }
            .retroScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .retroTabBar()
            .fullScreenCover(isPresented: $showPlacementRetake) {
                OnboardingView(recommendationOnly: true)
            }
            .confirmationDialog("Logga ut?", isPresented: $showSignOutConfirmation, titleVisibility: .visible) {
                Button("Logga ut", role: .destructive) {
                    sessionStore.signOut()
                }
                Button("Avbryt", role: .cancel) {
                    isSignOutGuardOpen = false
                }
            }
            .confirmationDialog(
                "Nollställ klara lektioner?",
                isPresented: $showResetCompletedConfirmation,
                titleVisibility: .visible
            ) {
                Button("Nollställ", role: .destructive) {
                    Task { await resetCompletedLessons() }
                }
                Button("Avbryt", role: .cancel) {}
            } message: {
                Text("Alla klara lektioner avmarkeras så du kan börja om. Skapade dialoger och chattar finns kvar.")
            }
        }
    }

    /// Replays the onboarding cards from the learner's next lesson (the
    /// placement lesson for a new learner). Progress is not touched.
    private var replayIntroduction: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("INTRODUKTION")
                    .font(RetroFont.label(14))
                    .foregroundStyle(Retro.labelOnDark)
                Text("Visa guiden igen från din nästa lektion")
                    .font(RetroFont.label(10, weight: .medium))
                    .foregroundStyle(Retro.labelOnDarkSoft)
            }
            Spacer()
            Button {
                Walkthrough.replay()
                tabSelection?.wrappedValue = .lessons
            } label: {
                RetroKeyLabel(systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(RetroKeyStyle(tint: .bone))
            .frame(width: 58, height: 52)
            .accessibilityLabel("Visa introduktionen igen")
        }
        .retroPanel(padding: 12)
    }

    private func resetCompletedLessons() async {
        guard !isResettingCompleted else { return }
        isResettingCompleted = true
        resetCompletedMessage = nil
        defer { isResettingCompleted = false }
        do {
            _ = try await BackendClient.shared.resetCompletedLessons()
            NotificationCenter.default.post(name: .lessonCompletionsDidReset, object: nil)
            resetCompletedMessage = "Klara lektioner har nollställts."
        } catch {
            resetCompletedMessage = "Kunde inte nollställa. Kontrollera anslutningen."
        }
    }

    private var accountPlate: some View {
        VStack(alignment: .leading, spacing: 8) {
            plateRow("Användare", sessionStore.isGuest ? "Gäst" : sessionStore.user?.email ?? (providers.contains("google") && !providers.contains("apple") ? "Google-konto" : "Apple-ID"))
            plateRow("Modell", "1983")
            plateRow("Tillverkad", "i Sverige")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LinearGradient(colors: [Retro.brass.mix(with: .white, by: 0.15), Retro.brassDark], startPoint: .top, endPoint: .bottom))
        )
        .overlay(alignment: .topLeading) { BrassScrew().padding(6) }
        .overlay(alignment: .topTrailing) { BrassScrew().padding(6) }
        .overlay(alignment: .bottomLeading) { BrassScrew().padding(6) }
        .overlay(alignment: .bottomTrailing) { BrassScrew().padding(6) }
        .shadow(color: .black.opacity(0.4), radius: 4, y: 3)
    }

    /// Kopplade konton: once linked, either sign-in opens this account. The
    /// server refuses to link an account that already has its own progress.
    /// For a guest this is "Logga in": the sign-in is linked to the guest's
    /// progress, or, if that Apple/Google account already has progress of its
    /// own, the app moves to that account.
    private var linkedAccounts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(sessionStore.isGuest ? "LOGGA IN" : "KOPPLADE KONTON")
                .font(RetroFont.label(10))
                .tracking(1)
                .foregroundStyle(Retro.labelOnDarkSoft)
            if sessionStore.isGuest {
                Text("Logga in för att spara dina framsteg och fortsätta på andra enheter.")
                    .font(RetroFont.label(11, weight: .medium))
                    .foregroundStyle(Retro.labelOnDark)
            }
            linkRow("Apple", linked: providers.contains("apple"), available: true) {
                Task { await sessionStore.linkApple() }
            }
            linkRow("Google", linked: providers.contains("google"), available: GoogleSignInFlow.isAvailable) {
                Task { await sessionStore.linkGoogle(using: webAuthenticationSession) }
            }
            if let message = sessionStore.linkMessage {
                Text(message)
                    .font(RetroFont.label(11, weight: .medium))
                    .foregroundStyle(Retro.labelOnDark)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Older cached users have no provider list; an iOS account then signed in with Apple.
    private var providers: [String] {
        sessionStore.user?.providers ?? ["apple"]
    }

    private func linkRow(_ provider: String, linked: Bool, available: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Text(provider.uppercased())
                .font(RetroFont.label(12))
                .tracking(1)
                .foregroundStyle(Retro.labelOnDark)
            Spacer()
            if linked {
                Text("KOPPLAT")
                    .font(RetroFont.digits(13))
                    .foregroundStyle(Retro.amber)
                    .padding(.vertical, 10)
            } else {
                Button(action: action) {
                    RetroKeyLabel(title: sessionStore.isGuest ? "Logga in" : "Koppla", titleSize: 12)
                }
                .buttonStyle(RetroKeyStyle(tint: .bone, cornerRadius: 6))
                .frame(width: 110, height: 40)
                .disabled(!available || sessionStore.isLinking)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Retro.walnutDeep.opacity(0.55))
        )
    }

    private func plateRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased())
                .font(RetroFont.label(10))
                .tracking(1)
                .foregroundStyle(Retro.walnutDeep.opacity(0.75))
            Spacer(minLength: 12)
            Text(value)
                .font(RetroFont.digits(13))
                .foregroundStyle(Retro.walnutDeep)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var signOutSwitch: some View {
        HStack(spacing: 14) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isSignOutGuardOpen.toggle()
                }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Retro.accent)
                        .frame(width: 26, height: 34)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(
                            LinearGradient(colors: [Retro.ochre, Retro.ink], startPoint: .leading, endPoint: .trailing)
                        )
                        .opacity(0.85)
                        .frame(width: 34, height: 40)
                        .scaleEffect(y: isSignOutGuardOpen ? 0.34 : 1, anchor: .top)
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSignOutGuardOpen ? "Stäng skyddet" : "Öppna skyddet för utloggning")

            VStack(alignment: .leading, spacing: 2) {
                Text("LOGGA UT")
                    .font(RetroFont.label(14))
                    .foregroundStyle(Retro.labelOnDark)
                Text(isSignOutGuardOpen ? "Tryck igen för att logga ut" : "Lyft skyddet först")
                    .font(RetroFont.label(10, weight: .medium))
                    .foregroundStyle(Retro.labelOnDarkSoft)
            }

            Spacer()

            Button {
                showSignOutConfirmation = true
            } label: {
                RetroKeyLabel(systemImage: "power")
            }
            .buttonStyle(RetroKeyStyle(tint: .accent))
            .frame(width: 58, height: 52)
            .disabled(!isSignOutGuardOpen)
        }
        .retroPanel(padding: 12)
    }

    private static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }
}

#Preview {
    ContentView()
}
