import SwiftUI
import UIKit

/// Preference key reporting each dialogue turn's vertical frame in the shared `"dialoguePaper"` space.
private struct DialogueTurnFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]

    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Tactile paper dialogue view with a persistent top-right `EN` header and a stealthy
/// 3D tactile keycap button to the right of each replica (replacing the system scrollbar).
/// Tap a button to latch/unlatch English for that replica, or press & slide down the
/// button column to live-peek across replicas.
struct DialoguePaperView: View {
    let lines: [DialogueLine]
    let translations: [String]?
    let isLoadingTranslations: Bool
    @Binding var scrollOffsetY: CGFloat
    let onRequestTranslations: () -> Void
    let onTranslateSelection: (String) -> Void
    var previewScrubTurnIndex: Int? = nil
    var previewLatchedTurns: Set<Int> = []

    @State private var turnFrames: [Int: CGRect] = [:]
    @State private var scrubbedTurnIndex: Int?
    @State private var latchedTurns: Set<Int> = []
    @State private var touchStartPoint: CGPoint?
    @State private var touchStartTime: Date?
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var didRestoreScrollOffset = false

    private let buttonColumnWidth: CGFloat = 26
    private let trailingMargin: CGFloat = 8
    private let headerHeight: CGFloat = 28

    private var hasReadyTranslations: Bool {
        guard let translations else { return false }
        return translations.count == lines.count && !lines.isEmpty
    }

    private var hasAnyActive: Bool {
        scrubbedTurnIndex != nil || !latchedTurns.isEmpty
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            dialogueScrollView

            // Invisible touch lane over the right button column so both quick taps
            // and hold-and-slide scrubbing across buttons work smoothly without
            // interfering with scrolling on the dialogue text to the left.
            rightColumnGestureRail

            // Persistent "EN" label pinned at the top-right above the button column.
            persistentENHeader
        }
        .coordinateSpace(name: "dialoguePaper")
        .background(Retro.paper)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 5, x: 1, y: 3)
        .onPreferenceChange(DialogueTurnFramesKey.self) { frames in
            turnFrames = frames
            if let previewIndex = previewScrubTurnIndex,
               scrubbedTurnIndex == nil,
               frames[previewIndex] != nil {
                scrubbedTurnIndex = previewIndex
            }
            if !previewLatchedTurns.isEmpty && latchedTurns.isEmpty {
                latchedTurns = previewLatchedTurns
            }
        }
        .onChange(of: lines) { _, _ in
            latchedTurns.removeAll()
            scrubbedTurnIndex = nil
        }
    }

    // MARK: - Dialogue Scroll Area

    private var dialogueScrollView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    let isScrubbed = scrubbedTurnIndex == index
                    let isLatched = latchedTurns.contains(index)
                    let translatedText = translation(at: index)
                    let showEnglish = (isScrubbed || isLatched) && translatedText != nil

                    DialogueTurnRow(
                        speaker: line.speaker.rawValue,
                        swedishText: line.text,
                        englishText: translatedText,
                        showEnglish: showEnglish,
                        isScrubbed: isScrubbed,
                        isLatched: isLatched,
                        isPendingTranslation: (isScrubbed || isLatched) && translatedText == nil && isLoadingTranslations,
                        buttonColumnWidth: buttonColumnWidth,
                        isButtonDown: isScrubbed || isLatched,
                        isTranslationReady: hasReadyTranslations,
                        onTranslateSelection: onTranslateSelection
                    )
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: DialogueTurnFramesKey.self,
                                value: [index: proxy.frame(in: .named("dialoguePaper"))]
                            )
                        }
                    )
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, trailingMargin)
            .padding(.top, 26)
            .padding(.bottom, 22)
        }
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: CGFloat.self) { geo in
            max(0, geo.contentOffset.y + geo.contentInsets.top)
        } action: { _, newOffset in
            if abs(scrollOffsetY - newOffset) > 0.5 {
                scrollOffsetY = newOffset
            }
        }
        .onAppear {
            if !didRestoreScrollOffset, scrollOffsetY > 1 {
                didRestoreScrollOffset = true
                scrollPosition.scrollTo(y: scrollOffsetY)
            } else {
                didRestoreScrollOffset = true
            }
        }
    }

    private func translation(at index: Int) -> String? {
        guard let translations, index >= 0, index < translations.count else { return nil }
        return translations[index]
    }

    // MARK: - Persistent Top-Right EN Header

    private var persistentENHeader: some View {
        VStack(spacing: 3) {
            Text("EN")
                .font(RetroFont.label(8.5))
                .tracking(0.8)
                .foregroundStyle(
                    hasAnyActive
                        ? Retro.accent
                        : (hasReadyTranslations ? Retro.ink.opacity(0.65) : Retro.inkSoft.opacity(0.6))
                )
            ENStatusLED(
                isActive: hasAnyActive,
                isLoading: isLoadingTranslations && !hasReadyTranslations,
                isReady: hasReadyTranslations
            )
        }
        .frame(width: buttonColumnWidth, height: headerHeight)
        .padding(.top, 4)
        .padding(.trailing, trailingMargin)
        .padding(.leading, 4)
        .background(
            LinearGradient(
                stops: [
                    .init(color: Retro.paper, location: 0.0),
                    .init(color: Retro.paper, location: 0.72),
                    .init(color: Retro.paper.opacity(0.0), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if !latchedTurns.isEmpty {
                DialogueHaptics.latch()
                withAnimation(.easeOut(duration: 0.16)) {
                    latchedTurns.removeAll()
                }
            } else if !hasReadyTranslations {
                onRequestTranslations()
            }
        }
        .accessibilityLabel("English translation")
        .accessibilityHint(latchedTurns.isEmpty ? "Tap a button beside any line to translate it." : "Tap to return all lines to Swedish.")
    }

    // MARK: - Right-Column Tap & Scrub Gesture Lane

    private var rightColumnGestureRail: some View {
        Color.clear
            .frame(width: buttonColumnWidth + trailingMargin + 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("dialoguePaper"))
                    .onChanged { value in
                        if touchStartPoint == nil {
                            touchStartPoint = value.location
                            touchStartTime = Date()
                            if !hasReadyTranslations && !isLoadingTranslations {
                                onRequestTranslations()
                            }
                        }

                        // Ignore touches starting on the persistent EN header unless dragged down.
                        if value.location.y < headerHeight + 4 && abs(value.translation.height) < 6 {
                            return
                        }

                        let hitIndex = turnIndex(nearY: value.location.y)
                        if hitIndex != scrubbedTurnIndex {
                            if hitIndex != nil {
                                DialogueHaptics.scrubTick()
                            }
                            withAnimation(.easeOut(duration: 0.14)) {
                                scrubbedTurnIndex = hitIndex
                            }
                        }
                    }
                    .onEnded { value in
                        let startPoint = touchStartPoint ?? value.location
                        let elapsed = Date().timeIntervalSince(touchStartTime ?? Date())
                        let travel = hypot(value.location.x - startPoint.x, value.location.y - startPoint.y)

                        touchStartPoint = nil
                        touchStartTime = nil

                        if startPoint.y < headerHeight + 4 && travel < 10 && elapsed < 0.3 {
                            if !latchedTurns.isEmpty {
                                DialogueHaptics.latch()
                                withAnimation(.easeOut(duration: 0.16)) {
                                    latchedTurns.removeAll()
                                }
                            } else if !hasReadyTranslations {
                                onRequestTranslations()
                            }
                        } else if travel < 10 && elapsed < 0.28,
                                  let tappedIndex = turnIndex(nearY: value.location.y) {
                            DialogueHaptics.latch()
                            withAnimation(.easeOut(duration: 0.15)) {
                                if latchedTurns.contains(tappedIndex) {
                                    latchedTurns.remove(tappedIndex)
                                } else {
                                    latchedTurns.insert(tappedIndex)
                                }
                            }
                        }

                        withAnimation(.easeOut(duration: 0.16)) {
                            scrubbedTurnIndex = nil
                        }
                    }
            )
    }

    private func turnIndex(nearY y: CGFloat) -> Int? {
        guard !turnFrames.isEmpty else { return nil }
        for (index, frame) in turnFrames {
            if y >= frame.minY && y <= frame.maxY {
                return index
            }
        }
        var closestIndex: Int?
        var closestDistance = CGFloat.greatestFiniteMagnitude
        for (index, frame) in turnFrames {
            let distance = min(abs(y - frame.minY), abs(y - frame.maxY))
            if distance < closestDistance {
                closestDistance = distance
                closestIndex = index
            }
        }
        return closestDistance <= 44 ? closestIndex : nil
    }
}

// MARK: - Stealthy 3D Replica Button

/// Stealthy, unlit matte cream-ivory push-pad modeled with subtle top-left daylight:
/// flush with the paper when unpressed (delicate hairline seam + monochrome molded grip ribs),
/// and softly sunk into a recessed cutout when pressed or latched.
private struct ReplicaTranslateButton: View {
    let isDown: Bool
    let isScrubbed: Bool
    let isReady: Bool

    private let cornerRadius: CGFloat = 6

    // Warm, stealthy matte cream-ivory (gentler top-left to bottom-right contrast).
    private var faceTop: Color {
        isDown
            ? Color(red: 0.87, green: 0.83, blue: 0.73)
            : Color(red: 0.93, green: 0.90, blue: 0.81)
    }

    private var faceBottom: Color {
        isDown
            ? Color(red: 0.90, green: 0.86, blue: 0.77)
            : Color(red: 0.90, green: 0.86, blue: 0.76)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            if isDown {
                // Sunk into the surface: softer top-left occlusion shadow
                // + gentle bottom-right catchlight along the far rim.
                shape
                    .fill(
                        LinearGradient(
                            colors: [faceTop, faceBottom],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        shape
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.44, green: 0.39, blue: 0.28).opacity(0.18),
                                        Color(red: 0.44, green: 0.39, blue: 0.28).opacity(0.04),
                                        Color.clear,
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: UnitPoint(x: 0.62, y: 0.62)
                                )
                            )
                    )
                    .overlay(
                        shape
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.48, green: 0.43, blue: 0.32).opacity(0.30),
                                        Color(red: 0.48, green: 0.43, blue: 0.32).opacity(0.08),
                                        Color.white.opacity(0.38),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.95
                            )
                    )
                    .background(
                        shape
                            .stroke(Color.white.opacity(0.45), lineWidth: 0.7)
                            .offset(x: 0.4, y: 0.5)
                    )
            } else {
                // Flush matte molded pad with softer, calmer daylight contrast.
                shape
                    .fill(
                        LinearGradient(
                            colors: [faceTop, faceBottom],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .shadow(
                        color: Color(red: 0.48, green: 0.43, blue: 0.31).opacity(0.11),
                        radius: 1.2,
                        x: 0.6,
                        y: 0.8
                    )
                    .overlay(
                        shape
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.52),
                                        Color(red: 0.80, green: 0.76, blue: 0.64).opacity(0.28),
                                        Color(red: 0.68, green: 0.63, blue: 0.50).opacity(0.32),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.75
                            )
                    )
            }

            // Two monochrome molded grip ribs formed purely by highlight & soft shadow.
            VStack(spacing: 3.5) {
                moldedGripRib
                moldedGripRib
            }
            .offset(x: isDown ? 0.25 : 0, y: isDown ? 1.0 : 0)
        }
        .opacity(isReady ? 1.0 : 0.65)
        .animation(.spring(response: 0.16, dampingFraction: 0.86), value: isDown)
    }

    private var moldedGripRib: some View {
        ZStack {
            // Soft underside shadow cast by the raised ridge.
            Capsule()
                .fill(Color(red: 0.48, green: 0.43, blue: 0.31).opacity(isDown ? 0.16 : 0.19))
                .frame(width: 11.5, height: 1.8)
                .offset(x: 0.2, y: 0.85)
                .blur(radius: 0.35)

            // Raised monochrome cream-ivory ridge catching gentle top-left light.
            Capsule()
                .fill(
                    LinearGradient(
                        colors: isDown
                            ? [
                                Color(red: 0.92, green: 0.89, blue: 0.80),
                                Color(red: 0.83, green: 0.79, blue: 0.69),
                            ]
                            : [
                                Color(red: 0.96, green: 0.94, blue: 0.87),
                                Color(red: 0.87, green: 0.83, blue: 0.73),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 11.5, height: 1.8)
        }
    }
}

// MARK: - Turn Row

private struct DialogueTurnRow: View {
    let speaker: String
    let swedishText: String
    let englishText: String?
    let showEnglish: Bool
    let isScrubbed: Bool
    let isLatched: Bool
    let isPendingTranslation: Bool
    let buttonColumnWidth: CGFloat
    let isButtonDown: Bool
    let isTranslationReady: Bool
    let onTranslateSelection: (String) -> Void

    private var englishInk: Color {
        Color(red: 0.30, green: 0.18, blue: 0.10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(speaker.uppercased())
                .font(RetroFont.label(11))
                .tracking(1.0)
                .foregroundStyle(Retro.inkAccent)
                .padding(.trailing, buttonColumnWidth + 10)

            // Button is vertically centered strictly on the phrase text (excluding ANNA/ERIK label).
            HStack(alignment: .center, spacing: 10) {
                Group {
                    if showEnglish, let englishText {
                        Text(englishText)
                            .font(RetroFont.reading())
                            .foregroundStyle(englishInk)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .transition(.opacity)
                    } else {
                        TranslatableTextView(
                            text: swedishText,
                            textColor: Retro.uiInk,
                            font: RetroFont.readingUIFont(),
                            onTranslateSelection: onTranslateSelection
                        )
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, showEnglish ? 4 : 0)
                .background {
                    if showEnglish {
                        // Warm amber decoder wash strictly behind the phrase text (excluding ANNA/ERIK).
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Retro.amber.opacity(isScrubbed ? 0.09 : 0.06),
                                        Retro.amber.opacity(isScrubbed ? 0.22 : 0.14),
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .overlay(alignment: .trailing) {
                                Capsule()
                                    .fill(isScrubbed ? Retro.amber : Retro.accent.opacity(0.75))
                                    .frame(width: 2.5)
                                    .padding(.vertical, 3)
                                    .shadow(
                                        color: isScrubbed ? Retro.amber.opacity(0.6) : .clear,
                                        radius: 3
                                    )
                            }
                            .padding(.leading, -8)
                            .padding(.trailing, -5)
                            .transition(.opacity)
                    }
                }

                ReplicaTranslateButton(
                    isDown: isButtonDown,
                    isScrubbed: isScrubbed,
                    isReady: isTranslationReady
                )
                .frame(width: buttonColumnWidth, height: 38)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.15), value: showEnglish)
        .animation(.easeOut(duration: 0.15), value: isScrubbed)
    }
}

// MARK: - Top EN Status LED

private struct ENStatusLED: View {
    let isActive: Bool
    let isLoading: Bool
    let isReady: Bool

    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(ledColor)
            .frame(width: 4.5, height: 4.5)
            .shadow(color: glowColor, radius: isActive ? 2.5 : 1)
            .opacity(isLoading ? (pulse ? 0.95 : 0.25) : 1)
            .onAppear {
                if isLoading {
                    withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                        pulse = true
                    }
                }
            }
            .onChange(of: isLoading) { _, loading in
                if loading {
                    pulse = false
                    withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                        pulse = true
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.2)) {
                        pulse = false
                    }
                }
            }
    }

    private var ledColor: Color {
        if isActive { return Retro.accent }
        if isLoading { return Retro.amber }
        if isReady { return Retro.ochre.opacity(0.6) }
        return Retro.inkSoft.opacity(0.3)
    }

    private var glowColor: Color {
        if isActive { return Retro.amber.opacity(0.6) }
        if isLoading { return Retro.amber.opacity(0.45) }
        return .clear
    }
}

// MARK: - Inline Stealthy EN Pad (for Comprehension Questions)

/// Compact inline version of the stealthy matte cream-ivory flush/sunk button,
/// placed on the right end of a `Fråga N:` or `FRÅGOR` header line so zero
/// horizontal text width is lost.
struct InlineENPad: View {
    let isActive: Bool
    let isReady: Bool
    let action: () -> Void

    private let cornerRadius: CGFloat = 5

    private var faceTop: Color {
        isActive
            ? Color(red: 0.87, green: 0.83, blue: 0.73)
            : Color(red: 0.93, green: 0.90, blue: 0.81)
    }

    private var faceBottom: Color {
        isActive
            ? Color(red: 0.90, green: 0.86, blue: 0.77)
            : Color(red: 0.90, green: 0.86, blue: 0.76)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Button {
            DialogueHaptics.latch()
            action()
        } label: {
            ZStack {
                if isActive {
                    shape
                        .fill(
                            LinearGradient(
                                colors: [faceTop, faceBottom],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            shape.fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.44, green: 0.39, blue: 0.28).opacity(0.18),
                                        Color(red: 0.44, green: 0.39, blue: 0.28).opacity(0.04),
                                        Color.clear,
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: UnitPoint(x: 0.62, y: 0.62)
                                )
                            )
                        )
                        .overlay(
                            shape.stroke(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.48, green: 0.43, blue: 0.32).opacity(0.30),
                                        Color(red: 0.48, green: 0.43, blue: 0.32).opacity(0.08),
                                        Color.white.opacity(0.38),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.9
                            )
                        )
                        .background(
                            shape
                                .stroke(Color.white.opacity(0.45), lineWidth: 0.65)
                                .offset(x: 0.4, y: 0.5)
                        )
                } else {
                    shape
                        .fill(
                            LinearGradient(
                                colors: [faceTop, faceBottom],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .shadow(
                            color: Color(red: 0.48, green: 0.43, blue: 0.31).opacity(0.11),
                            radius: 1.1,
                            x: 0.5,
                            y: 0.75
                        )
                        .overlay(
                            shape.stroke(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.52),
                                        Color(red: 0.80, green: 0.76, blue: 0.64).opacity(0.28),
                                        Color(red: 0.68, green: 0.63, blue: 0.50).opacity(0.32),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.75
                            )
                        )
                }

                Text("EN")
                    .font(RetroFont.label(9.5))
                    .tracking(0.8)
                    .foregroundStyle(isActive ? Retro.accent : Retro.ink.opacity(0.62))
                    .offset(y: isActive ? 0.6 : 0)
            }
            .frame(width: 34, height: 22)
        }
        .buttonStyle(.plain)
        .opacity(isReady ? 1.0 : 0.55)
        .animation(.spring(response: 0.16, dampingFraction: 0.86), value: isActive)
        .accessibilityLabel(isActive ? "Show question in Swedish" : "Translate question to English")
    }
}

/// Shared warm amber decoder wash behind translated question text.
struct QuestionTranslationHighlight: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .padding(.vertical, isActive ? 4 : 0)
            .background {
                if isActive {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Retro.amber.opacity(0.06),
                                    Retro.amber.opacity(0.16),
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .overlay(alignment: .trailing) {
                            Capsule()
                                .fill(Retro.accent.opacity(0.75))
                                .frame(width: 2.5)
                                .padding(.vertical, 3)
                        }
                        .padding(.horizontal, -8)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: isActive)
    }
}

// MARK: - Haptics

private enum DialogueHaptics {
    private static let scrubGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let latchGenerator = UIImpactFeedbackGenerator(style: .rigid)

    static func scrubTick() {
        scrubGenerator.prepare()
        scrubGenerator.impactOccurred(intensity: 0.6)
    }

    static func latch() {
        latchGenerator.prepare()
        latchGenerator.impactOccurred(intensity: 0.8)
    }
}
