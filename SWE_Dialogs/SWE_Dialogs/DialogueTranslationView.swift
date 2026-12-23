import SwiftUI
import UIKit

/// Preference key reporting each dialogue turn's vertical frame in the shared `"dialoguePaper"` space.
private struct DialogueTurnFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]

    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Tactile paper dialogue view with a recessed right-edge hardware EN touch-strip
/// replacing the system scrollbar. Touch and slide along the strip to live-translate
/// the turn beside your finger; quick-tap next to a turn to latch/unlatch it.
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
    @State private var scrubY: CGFloat?
    @State private var latchedTurns: Set<Int> = []
    @State private var touchStartPoint: CGPoint?
    @State private var touchStartTime: Date?
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var didRestoreScrollOffset = false

    private let stripWidth: CGFloat = 26
    private let stripVerticalInset: CGFloat = 8
    private let stripTrailingInset: CGFloat = 6

    private var hasReadyTranslations: Bool {
        guard let translations else { return false }
        return translations.count == lines.count && !lines.isEmpty
    }

    var body: some View {
        HStack(spacing: 0) {
            dialogueScrollView
            touchStrip
                .padding(.vertical, stripVerticalInset)
                .padding(.trailing, stripTrailingInset)
                .padding(.leading, 4)
        }
        .coordinateSpace(name: "dialoguePaper")
        .background(Retro.paper)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 5, x: 1, y: 3)
        .onPreferenceChange(DialogueTurnFramesKey.self) { frames in
            turnFrames = frames
            if let previewIndex = previewScrubTurnIndex,
               scrubbedTurnIndex == nil,
               let frame = frames[previewIndex] {
                scrubbedTurnIndex = previewIndex
                scrubY = frame.midY
            }
            if !previewLatchedTurns.isEmpty && latchedTurns.isEmpty {
                latchedTurns = previewLatchedTurns
            }
        }
        .onChange(of: lines) { _, _ in
            latchedTurns.removeAll()
            scrubbedTurnIndex = nil
            scrubY = nil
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
            .padding(.trailing, 8)
            .padding(.top, 16)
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

    // MARK: - Recessed Hardware EN Touch-Strip

    private var touchStrip: some View {
        GeometryReader { stripGeo in
            let stripOriginY = stripGeo.frame(in: .named("dialoguePaper")).minY
            let stripHeight = stripGeo.size.height
            let headerHeight: CGFloat = 28
            let trackTop: CGFloat = headerHeight + 2
            let trackBottom: CGFloat = max(trackTop + 10, stripHeight - 8)
            let isEngaged = scrubY != nil
            let hasActive = isEngaged || !latchedTurns.isEmpty

            ZStack(alignment: .top) {
                // Machined recessed graphite housing.
                let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                shape
                    .fill(
                        Retro.inset
                            .shadow(.inner(color: .black.opacity(0.92), radius: 4, y: 2))
                    )
                    .overlay(shape.stroke(Color.black.opacity(0.65), lineWidth: 1))
                    .background(
                        shape
                            .stroke(Color.white.opacity(0.32), lineWidth: 0.75)
                            .offset(x: 0.5, y: 0.75)
                    )

                // Subtle vertical capacitive rail + knurl ticks.
                Canvas { context, size in
                    let centerX = size.width / 2
                    let railRect = CGRect(
                        x: centerX - 1.25,
                        y: trackTop,
                        width: 2.5,
                        height: max(0, trackBottom - trackTop)
                    )
                    context.fill(
                        Path(roundedRect: railRect, cornerRadius: 1.25),
                        with: .color(Color.black.opacity(0.75))
                    )
                    let highlightRect = CGRect(
                        x: centerX + 1.0,
                        y: trackTop,
                        width: 0.6,
                        height: max(0, trackBottom - trackTop)
                    )
                    context.fill(
                        Path(highlightRect),
                        with: .color(Color.white.opacity(0.08))
                    )

                    // Fine precision ruler lines along the rail.
                    var y = trackTop + 8
                    while y < trackBottom - 6 {
                        let line = CGRect(x: centerX - 5, y: y, width: 10, height: 0.6)
                        context.fill(Path(line), with: .color(Color.white.opacity(0.06)))
                        y += 12
                    }

                    // Per-turn index ticks aligned to visible dialogue turns.
                    for (index, frame) in turnFrames {
                        let localMidY = frame.midY - stripOriginY
                        guard localMidY >= trackTop + 4, localMidY <= trackBottom - 4 else { continue }
                        let isLatched = latchedTurns.contains(index)
                        let isScrubbed = scrubbedTurnIndex == index
                        if isLatched && !isScrubbed {
                            let tickRect = CGRect(x: centerX - 6, y: localMidY - 1.5, width: 12, height: 3)
                            context.fill(
                                Path(roundedRect: tickRect, cornerRadius: 1.5),
                                with: .color(Retro.amber)
                            )
                        } else if !isScrubbed {
                            let tickRect = CGRect(x: centerX - 3.5, y: localMidY - 0.75, width: 7, height: 1.5)
                            context.fill(
                                Path(roundedRect: tickRect, cornerRadius: 0.75),
                                with: .color(Retro.brass.opacity(hasReadyTranslations ? 0.45 : 0.22))
                            )
                        }
                    }
                }
                .allowsHitTesting(false)

                // Top silkscreen "EN" cap + status LED.
                VStack(spacing: 3) {
                    Text("EN")
                        .font(RetroFont.label(8))
                        .tracking(0.8)
                        .foregroundStyle(
                            hasActive
                                ? Retro.amber
                                : (hasReadyTranslations ? Retro.labelOnDark : Retro.labelOnDarkSoft)
                        )
                    StripStatusLED(
                        isActive: hasActive,
                        isLoading: isLoadingTranslations && !hasReadyTranslations,
                        isReady: hasReadyTranslations
                    )
                }
                .frame(width: stripWidth, height: headerHeight)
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

                // Active optical slider thumb tracking the learner's finger.
                if let scrubY {
                    let localY = min(max(scrubY - stripOriginY, trackTop + 12), trackBottom - 12)
                    StripSliderThumb(isLoading: isLoadingTranslations && !hasReadyTranslations)
                        .position(x: stripWidth / 2, y: localY)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle().inset(by: -6))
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

                        // Ignore drags that begin directly on the top EN reset cap unless dragged down.
                        let localY = value.location.y - stripOriginY
                        if localY < headerHeight && abs(value.translation.height) < 6 {
                            return
                        }

                        scrubY = value.location.y
                        let hitIndex = turnIndex(nearY: value.location.y)
                        if hitIndex != scrubbedTurnIndex {
                            if hitIndex != nil {
                                DialogueHaptics.scrubTick()
                            }
                            withAnimation(.easeOut(duration: 0.15)) {
                                scrubbedTurnIndex = hitIndex
                            }
                        }
                    }
                    .onEnded { value in
                        let startPoint = touchStartPoint ?? value.location
                        let elapsed = Date().timeIntervalSince(touchStartTime ?? Date())
                        let travel = hypot(value.location.x - startPoint.x, value.location.y - startPoint.y)
                        let localStartY = startPoint.y - stripOriginY

                        touchStartPoint = nil
                        touchStartTime = nil

                        if localStartY < headerHeight && travel < 10 && elapsed < 0.3 {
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
                            withAnimation(.easeOut(duration: 0.16)) {
                                if latchedTurns.contains(tappedIndex) {
                                    latchedTurns.remove(tappedIndex)
                                } else {
                                    latchedTurns.insert(tappedIndex)
                                }
                            }
                        }

                        withAnimation(.easeOut(duration: 0.18)) {
                            scrubY = nil
                            scrubbedTurnIndex = nil
                        }
                    }
            )
        }
        .frame(width: stripWidth)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("English translation strip")
        .accessibilityHint("Touch and slide along the strip to translate dialogue lines, or tap to keep a line translated.")
    }

    private func turnIndex(nearY y: CGFloat) -> Int? {
        guard !turnFrames.isEmpty else { return nil }
        // Direct hit first.
        for (index, frame) in turnFrames {
            if y >= frame.minY && y <= frame.maxY {
                return index
            }
        }
        // Otherwise pick the closest turn vertically (handles spacing gaps between turns).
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

// MARK: - Turn Row

private struct DialogueTurnRow: View {
    let speaker: String
    let swedishText: String
    let englishText: String?
    let showEnglish: Bool
    let isScrubbed: Bool
    let isLatched: Bool
    let isPendingTranslation: Bool
    let onTranslateSelection: (String) -> Void

    private var englishInk: Color {
        Color(red: 0.30, green: 0.18, blue: 0.10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(speaker.uppercased())
                    .font(RetroFont.label(11))
                    .tracking(1.0)
                    .foregroundStyle(Retro.inkAccent)

                if showEnglish {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(isScrubbed ? Retro.amber : Retro.accent)
                            .frame(width: 4.5, height: 4.5)
                        Text("EN")
                            .font(RetroFont.label(9))
                            .tracking(0.8)
                            .foregroundStyle(isScrubbed ? Retro.accent : Retro.ochre)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                } else if isPendingTranslation {
                    Text("EN …")
                        .font(RetroFont.label(9))
                        .tracking(0.8)
                        .foregroundStyle(Retro.ochre)
                        .transition(.opacity)
                }

                Spacer(minLength: 0)
            }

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
        .padding(.vertical, showEnglish ? 5 : 0)
        .background {
            if showEnglish {
                // Optical amber decoder wash fading toward the right touch-strip,
                // extending slightly into the margins so the text's left edge never shifts.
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
                            .fill(isScrubbed ? Retro.amber : Retro.accent.opacity(0.8))
                            .frame(width: 2.5)
                            .padding(.vertical, 3)
                            .shadow(
                                color: isScrubbed ? Retro.amber.opacity(0.6) : .clear,
                                radius: 3
                            )
                    }
                    .padding(.horizontal, -8)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: showEnglish)
        .animation(.easeOut(duration: 0.15), value: isScrubbed)
    }
}

// MARK: - Strip Subcomponents

private struct StripStatusLED: View {
    let isActive: Bool
    let isLoading: Bool
    let isReady: Bool

    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(ledColor)
            .frame(width: 4.5, height: 4.5)
            .shadow(color: glowColor, radius: isActive ? 3 : 1.5)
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
        if isActive { return Retro.amber }
        if isLoading { return Retro.amber.opacity(0.85) }
        if isReady { return Retro.amber.opacity(0.45) }
        return Color(white: 0.26)
    }

    private var glowColor: Color {
        if isActive { return Retro.amber.opacity(0.75) }
        if isLoading { return Retro.amber.opacity(0.45) }
        return .clear
    }
}

/// Precision machined slider carriage that glides under the learner's finger on the touch strip.
private struct StripSliderThumb: View {
    let isLoading: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        ZStack {
            shape
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.34), Color(white: 0.16), Color(white: 0.11)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(shape.stroke(Color.black.opacity(0.85), lineWidth: 0.8))
                .overlay(
                    shape
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.6)
                        .padding(0.75)
                )
                .shadow(color: .black.opacity(0.65), radius: 3, y: 1.5)

            // Center glowing amber optical indicator bar + flanking grip grooves.
            VStack(spacing: 3) {
                Capsule()
                    .fill(Color.black.opacity(0.6))
                    .frame(width: 10, height: 1.2)
                Capsule()
                    .fill(isLoading ? Retro.amber.opacity(0.55) : Retro.amber)
                    .frame(width: 12, height: 3)
                    .shadow(color: Retro.amber.opacity(0.85), radius: 3)
                Capsule()
                    .fill(Color.black.opacity(0.6))
                    .frame(width: 10, height: 1.2)
            }
        }
        .frame(width: 20, height: 26)
        .overlay(alignment: .leading) {
            // Subtle pointer notch aiming left toward the translated dialogue line.
            Capsule()
                .fill(Retro.amber)
                .frame(width: 3, height: 8)
                .offset(x: -2.5)
                .shadow(color: Retro.amber.opacity(0.7), radius: 2.5)
        }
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
