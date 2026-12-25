import SwiftUI
import UIKit

struct LessonsHomeView: View {
    @EnvironmentObject private var appSessionStore: AppSessionStore
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var curriculumStore = CurriculumStore()
    @StateObject private var generationStore = LessonGenerationStore()
    @StateObject private var sessionStore = LessonSessionStore()
    @StateObject private var readyLessonStore = ReadyLessonStore()
    /// Held without observing: playback progress ticks several times a
    /// second and the path never shows it.
    @State private var lessonAudioPlayer = AudioPlayerController()

    @State private var path: [String] = []
    /// Only the jump direction is state; the scroll position feeding it is
    /// tracked outside SwiftUI so scrolling does not rebuild the path.
    @State private var jumpDirection: LessonPathJumpDirection = .down
    @State private var scrollTracking = LessonPathScrollTracking()
    @State private var didInitialScroll = false
    /// The user whose sessions were downloaded this launch. The download is
    /// large, so returning to the path does not repeat it.
    @State private var syncedUserID: Int?
    /// Folds the learner set by hand, as "id=1" (folded) or "id=0" (open),
    /// separated by ";". Rows without an entry follow the default: finished
    /// weeks and levels other than the current one are folded.
    @AppStorage("lessons_path_fold_overrides") private var foldOverridesRaw = ""
    /// Set by onboarding: the lesson the placement test placed the learner at.
    @AppStorage(OnboardingKeys.pendingLessonID) private var pendingPlacementLessonID = ""
    @State private var coachQueue: [CoachMark] = []
    @AppStorage(Walkthrough.replayKey) private var walkthroughReplay = 0

    var body: some View {
        let activeLessonID = activeLesson?.id
        let lessonNumbers = curriculumStore.lessonNumbers
        let weekNumbers = curriculumStore.weekNumbers

        NavigationStack(path: $path) {
            GeometryReader { geometry in
                ScrollViewReader { proxy in
                    ZStack(alignment: .top) {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                if let errorMessage = curriculumStore.errorMessage {
                                    Text(errorMessage)
                                        .font(.footnote)
                                        .foregroundStyle(Retro.ink)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding()
                                        .background(Retro.paper)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .padding(.horizontal, 16)
                                        .padding(.bottom, 18)
                                }

                                if displayWeeks.isEmpty, curriculumStore.errorMessage == nil {
                                    Text(curriculumStore.isLoading ? "Hämtar lektioner…" : "Inga lektioner hittades.")
                                        .font(RetroFont.label(14, weight: .medium))
                                        .foregroundStyle(Retro.labelOnDarkSoft)
                                        .frame(maxWidth: .infinity, alignment: .center)
                                        .padding(.top, 180)
                                } else {
                                    ForEach(levelGroups) { group in
                                        let isLevelFolded = isFolded(levelGroup: group)
                                        LessonLevelStrip(
                                            group: group,
                                            isFolded: isLevelFolded,
                                            activeLessonID: activeLessonID,
                                            sessionStore: sessionStore,
                                            onToggle: { toggleFold(levelGroup: group) }
                                        )
                                        .id(group.id)

                                        if !isLevelFolded {
                                            ForEach(group.weeks) { week in
                                                LessonPathWeekSection(
                                                    week: week,
                                                    weekNumber: weekNumbers[week.id],
                                                    isFolded: isFolded(week: week),
                                                    activeLessonID: activeLessonID,
                                                    lessonNumbers: lessonNumbers,
                                                    sessionStore: sessionStore,
                                                    onToggleFold: { toggleFold(week: week) },
                                                    onLessonTap: { lesson in
                                                        path.append(lesson.id)
                                                    },
                                                    onMarkLessonComplete: { lesson in
                                                        sessionStore.markCompleted(lessonID: lesson.id)
                                                    },
                                                    onMarkWeekComplete: { week in
                                                        sessionStore.markManyCompleted(
                                                            lessonIDs: week.lessons.map(\.id),
                                                            generationStore: generationStore
                                                        )
                                                    },
                                                    hasIncompleteEarlier: { lesson in
                                                        curriculumStore.lessons
                                                            .prefix { $0.id != lesson.id }
                                                            .contains { !sessionStore.state(for: $0.id).isCompleted }
                                                    },
                                                    onMarkAllEarlierComplete: { lesson in
                                                        let earlierIDs = curriculumStore.lessons
                                                            .prefix { $0.id != lesson.id }
                                                            .map(\.id)
                                                        sessionStore.markManyCompleted(
                                                            lessonIDs: earlierIDs,
                                                            generationStore: generationStore
                                                        )
                                                    }
                                                )
                                                .id(week.id)
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.top, LessonPathStyle.headerHeight + 6)
                            .padding(.bottom, 80)
                        }
                        .scrollIndicators(.hidden)
                        .sensoryFeedback(.selection, trigger: foldOverridesRaw)
                        .coordinateSpace(name: LessonPathStyle.scrollCoordinateSpace)
                        .onPreferenceChange(LessonVisibleWeekPreferenceKey.self) { frames in
                            updateVisibleWeek(from: frames, viewportHeight: geometry.size.height)
                            refreshJumpDirection(viewportHeight: geometry.size.height)
                        }
                        .onPreferenceChange(LessonVisibleLessonPreferenceKey.self) { frames in
                            scrollTracking.activeLessonFrame = frames.first
                            refreshJumpDirection(viewportHeight: geometry.size.height)
                        }

                        LessonPathHeader(lessonNumber: activeLessonID.flatMap { lessonNumbers[$0] })
                            // One layer, so the digit glows are not
                            // recomposited while the path scrolls beneath.
                            .padding(4)
                            .drawingGroup()
                            .padding(-4)
                            .padding(.horizontal, 16)
                            .padding(.top, 6)
                            .padding(.bottom, 10)
                            .background(
                                // Faceplate strip the rows scroll under, with an engraved line.
                                FaceplateBackground()
                                    // The plate's front edge, full width: a
                                    // lit top lip over a dark underside, so
                                    // the rows read as sliding under it.
                                    .overlay(alignment: .bottom) {
                                        VStack(spacing: 0) {
                                            Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1)
                                            Rectangle().fill(Color.black.opacity(0.35)).frame(height: 1)
                                            Rectangle().fill(Color.black.opacity(0.7)).frame(height: 1)
                                        }
                                    }
                                    // A painted shade, not a drop shadow: the
                                    // strip stays still over moving rows.
                                    .overlay(alignment: .bottom) {
                                        LinearGradient(colors: [.black.opacity(0.45), .black.opacity(0.12), .clear], startPoint: .top, endPoint: .bottom)
                                            .frame(height: 10)
                                            .offset(y: 10)
                                            .allowsHitTesting(false)
                                    }
                                    .ignoresSafeArea(edges: .top)
                            )

                        VStack {
                            Spacer()
                            HStack {
                                Button {
                                    scrollToActiveLesson(with: proxy)
                                } label: {
                                    RetroKeyLabel(systemImage: jumpArrowSystemImage)
                                }
                                .buttonStyle(RetroKeyStyle(tint: .graphite))
                                .frame(width: 56, height: 56)
                                .accessibilityLabel(jumpArrowAccessibilityLabel)

                                Spacer()
                            }
                            .padding(.leading, 16)
                            .padding(.bottom, 10)
                        }
                    }
                    .retroScreenBackground()
                    .onAppear {
                        configureStoresForCurrentUser()
                        scrollTracking.visibleWeekID = scrollTracking.visibleWeekID ?? firstWeekID
                        scrollToActiveLessonIfNeeded(with: proxy)
                        presentPathWalkthrough(activeLessonID: activeLessonID)
                    }
                    .onChange(of: appSessionStore.user?.id) { _, _ in
                        configureStoresForCurrentUser()
                    }
                    .onChange(of: firstLessonID) { _, _ in
                        scrollTracking.visibleWeekID = scrollTracking.visibleWeekID ?? firstWeekID
                        scrollToActiveLessonIfNeeded(with: proxy)
                    }
                    .onChange(of: walkthroughReplay) { _, _ in
                        // Mer replayed the introduction: back to the path, at the next lesson.
                        path = []
                        coachQueue = []
                        scrollToActiveLesson(with: proxy)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            presentPathWalkthrough(activeLessonID: activeLessonID)
                        }
                    }
                    .onChange(of: activeLessonID) { _, newID in
                        // After onboarding placement the placed lesson becomes current only
                        // once the marked-done lessons have synced; jump there then.
                        presentPathWalkthrough(activeLessonID: newID)
                        guard !pendingPlacementLessonID.isEmpty, newID == pendingPlacementLessonID else { return }
                        pendingPlacementLessonID = ""
                        scrollToActiveLesson(with: proxy)
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .retroTabBar()
            .coachMarks($coachQueue)
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task {
                    await sessionStore.uploadDirtySessions()
                }
                if appSessionStore.user != nil {
                    Task {
                        await readyLessonStore.refresh()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .lessonCompletionsDidReset)) { _ in
                sessionStore.clearCompletedFlagsLocally { lessonID in
                    generationStore.generatedLesson(for: lessonID) != nil
                }
                Task {
                    await sessionStore.syncFromBackend(generationStore: generationStore)
                }
            }
            .navigationDestination(for: String.self) { lessonID in
                if let lesson = curriculumStore.lesson(id: lessonID) {
                    LessonDetailView(
                        payload: lesson,
                        lessonNumber: curriculumStore.lessonNumbers[lesson.id],
                        generationStore: generationStore,
                        sessionStore: sessionStore,
                        readyLessonStore: readyLessonStore,
                        audioPlayer: lessonAudioPlayer
                    )
                } else {
                    Text("Lektionen hittades inte.")
                        .foregroundStyle(Retro.labelOnDarkSoft)
                }
            }
        }
    }

    private var lessonWeeks: [LessonPathWeek] {
        curriculumStore.pathWeeks
    }

    /// Weeks read top to bottom, like rows on a sequencer.
    private var displayWeeks: [LessonPathWeek] {
        lessonWeeks
    }

    private var levelGroups: [LessonPathLevelGroup] {
        LessonPathLevelGroup.makeGroups(from: displayWeeks)
    }

    // MARK: Folding

    private var foldOverrides: [String: Bool] {
        var overrides: [String: Bool] = [:]
        for entry in foldOverridesRaw.split(separator: ";") {
            let parts = entry.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            overrides[String(parts[0])] = parts[1] == "1"
        }
        return overrides
    }

    /// Onboarding walkthrough: explain the path once the current lesson is lit.
    /// While the placement's done-marks still sync, wait for the placed lesson.
    private func presentPathWalkthrough(activeLessonID: String?) {
        guard activeLessonID != nil, path.isEmpty,
              pendingPlacementLessonID.isEmpty || activeLessonID == pendingPlacementLessonID else { return }
        // After the scroll to the lit lesson has settled, so the tip points at it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard path.isEmpty else { return }
            $coachQueue.presentPending(Walkthrough.path())
        }
    }

    private func setFoldOverride(_ folded: Bool?, for id: String) {
        var overrides = foldOverrides
        overrides[id] = folded
        foldOverridesRaw = overrides
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value ? 1 : 0)" }
            .joined(separator: ";")
    }

    private var activeLevel: LessonLevel? {
        activeLesson?.courseLevel
    }

    private func defaultFolded(levelGroup: LessonPathLevelGroup) -> Bool {
        guard let activeLevel else { return false }
        return levelGroup.level != activeLevel
    }

    private func defaultFolded(week: LessonPathWeek) -> Bool {
        if let activeLesson, week.lessons.contains(activeLesson) { return false }
        return week.lessons.allSatisfy { sessionStore.state(for: $0.id).isCompleted }
    }

    private func isFolded(levelGroup: LessonPathLevelGroup) -> Bool {
        foldOverrides[levelGroup.id] ?? defaultFolded(levelGroup: levelGroup)
    }

    private func isFolded(week: LessonPathWeek) -> Bool {
        foldOverrides[week.id] ?? defaultFolded(week: week)
    }

    private func toggleFold(levelGroup: LessonPathLevelGroup) {
        let folded = !isFolded(levelGroup: levelGroup)
        withAnimation(.snappy(duration: 0.3)) {
            setFoldOverride(folded == defaultFolded(levelGroup: levelGroup) ? nil : folded, for: levelGroup.id)
        }
    }

    private func toggleFold(week: LessonPathWeek) {
        let folded = !isFolded(week: week)
        withAnimation(.snappy(duration: 0.3)) {
            setFoldOverride(folded == defaultFolded(week: week) ? nil : folded, for: week.id)
        }
    }

    /// Opens the level and week holding the current lesson. Returns whether
    /// anything had to open, so a scroll can wait for the layout.
    @discardableResult
    private func unfoldActiveLesson() -> Bool {
        guard let activeLesson,
              let week = lessonWeeks.first(where: { $0.lessons.contains(activeLesson) }),
              let group = levelGroups.first(where: { $0.level == week.level }) else {
            return false
        }
        var changed = false
        if isFolded(levelGroup: group) {
            setFoldOverride(defaultFolded(levelGroup: group) ? false : nil, for: group.id)
            changed = true
        }
        if isFolded(week: week) {
            setFoldOverride(defaultFolded(week: week) ? false : nil, for: week.id)
            changed = true
        }
        return changed
    }

    private var firstLessonID: String? {
        lessonWeeks.first?.lessons.first?.id
    }

    private var firstWeekID: String? {
        lessonWeeks.first?.id
    }

    private func configureStoresForCurrentUser() {
        let userID = appSessionStore.user?.id
        generationStore.configure(userID: userID)
        sessionStore.configure(
            userID: userID,
            generatedLessonSaver: { generationStore.save($0) },
            generatedLessonProvider: { generationStore.generatedLesson(for: $0) }
        )

        guard let userID, userID != syncedUserID else { return }
        syncedUserID = userID
        Task {
            await curriculumStore.refresh()
            await readyLessonStore.refresh()
        }
        Task {
            await sessionStore.syncFromBackend(generationStore: generationStore)
        }
    }

    private var activeLesson: LessonPayload? {
        let orderedLessons = curriculumStore.lessons
        return orderedLessons.first { !sessionStore.state(for: $0.id).isCompleted } ?? orderedLessons.first
    }

    private func scrollToActiveLessonIfNeeded(with proxy: ScrollViewProxy) {
        // On a first launch the curriculum arrives after the view appears;
        // wait for it so the initial scroll still lands on the active lesson.
        guard !didInitialScroll, activeLesson != nil else { return }
        didInitialScroll = true
        unfoldActiveLesson()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard let activeLesson,
                  let week = lessonWeeks.first(where: { $0.lessons.contains(activeLesson) }) else {
                guard let firstWeekID else { return }
                proxy.scrollTo(firstWeekID, anchor: .top)
                return
            }

            proxy.scrollTo(week.id, anchor: anchor(for: activeLesson, in: week))
        }
    }

    private func scrollToActiveLesson(with proxy: ScrollViewProxy) {
        var didUnfold = false
        withAnimation(.snappy(duration: 0.3)) {
            didUnfold = unfoldActiveLesson()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (didUnfold ? 0.15 : 0)) {
            guard let activeLesson,
                  let week = lessonWeeks.first(where: { $0.lessons.contains(activeLesson) }) else {
                guard let firstWeekID else { return }
                withAnimation(.snappy(duration: 0.35)) {
                    proxy.scrollTo(firstWeekID, anchor: .top)
                }
                return
            }

            withAnimation(.snappy(duration: 0.35)) {
                proxy.scrollTo(week.id, anchor: anchor(for: activeLesson, in: week))
            }
        }
    }

    private func anchor(for lesson: LessonPayload, in week: LessonPathWeek) -> UnitPoint {
        .center
    }

    private var jumpArrowSystemImage: String {
        switch jumpDirection {
        case .up:
            return "arrow.up"
        case .down:
            return "arrow.down"
        }
    }

    private var jumpArrowAccessibilityLabel: String {
        switch jumpDirection {
        case .up:
            return "Hoppa upp till nästa lektion"
        case .down:
            return "Hoppa ner till nästa lektion"
        }
    }

    private func refreshJumpDirection(viewportHeight: CGFloat) {
        let direction = currentJumpDirection(viewportHeight: viewportHeight)
        if direction != jumpDirection {
            jumpDirection = direction
        }
    }

    private func currentJumpDirection(viewportHeight: CGFloat) -> LessonPathJumpDirection {
        let top = visibleAreaTop
        let bottom = visibleAreaBottom(viewportHeight: viewportHeight)

        if let activeFrame = scrollTracking.activeLessonFrame {
            if activeFrame.maxY < top {
                return .up
            }

            if activeFrame.minY > bottom {
                return .down
            }

            let activeCenter = (activeFrame.minY + activeFrame.maxY) / 2
            let viewportCenter = (top + bottom) / 2
            return activeCenter < viewportCenter ? .up : .down
        }

        guard let activeLesson,
              let activeWeekIndex = lessonWeeks.firstIndex(where: { $0.lessons.contains(activeLesson) }),
              let visibleWeekID = scrollTracking.visibleWeekID,
              let visibleWeekIndex = lessonWeeks.firstIndex(where: { $0.id == visibleWeekID }) else {
            return .down
        }

        return activeWeekIndex > visibleWeekIndex ? .down : .up
    }

    private func updateVisibleWeek(from frames: [LessonVisibleWeekFrame], viewportHeight: CGFloat) {
        let top = visibleAreaTop
        let bottom = visibleAreaBottom(viewportHeight: viewportHeight)

        guard let bestFrame = frames.max(by: { lhs, rhs in
            visibleOverlap(for: lhs, top: top, bottom: bottom) <
                visibleOverlap(for: rhs, top: top, bottom: bottom)
        }) else {
            return
        }

        scrollTracking.visibleWeekID = bestFrame.id
    }

    private func visibleOverlap(for frame: LessonVisibleWeekFrame, top: CGFloat, bottom: CGFloat) -> CGFloat {
        max(0, min(frame.maxY, bottom) - max(frame.minY, top))
    }

    private var visibleAreaTop: CGFloat {
        LessonPathStyle.headerHeight + 16
    }

    private func visibleAreaBottom(viewportHeight: CGFloat) -> CGFloat {
        viewportHeight - 96
    }

}

private enum LessonPathJumpDirection {
    case up
    case down
}

/// Last reported frames of the current lesson's key and the most visible
/// week. A reference type so updating it while scrolling does not
/// invalidate the view.
private final class LessonPathScrollTracking {
    var activeLessonFrame: LessonVisibleLessonFrame?
    var visibleWeekID: String?
}

struct LessonPathWeek: Identifiable, Equatable {
    let level: LessonLevel
    let stage: Int
    let week: Int
    let stageName: String
    let lessons: [LessonPayload]

    var id: String {
        "\(level.rawValue)-stage-\(stage)-week-\(week)"
    }

    static func makeWeeks(from lessons: [LessonPayload]) -> [LessonPathWeek] {
        var weeks: [LessonPathWeek] = []
        var currentLessons: [LessonPayload] = []
        var currentKey: (level: LessonLevel, stage: Int, week: Int, stageName: String)?

        func flushCurrentWeek() {
            guard let key = currentKey, !currentLessons.isEmpty else { return }
            weeks.append(
                LessonPathWeek(
                    level: key.level,
                    stage: key.stage,
                    week: key.week,
                    stageName: key.stageName,
                    lessons: currentLessons
                )
            )
        }

        for lesson in lessons {
            let key = (
                level: lesson.courseLevel,
                stage: lesson.coursePosition.stage,
                week: lesson.coursePosition.week,
                stageName: lesson.coursePosition.stageName
            )

            if let currentKey,
               currentKey.level == key.level,
               currentKey.stage == key.stage,
               currentKey.week == key.week {
                currentLessons.append(lesson)
            } else {
                flushCurrentWeek()
                currentKey = key
                currentLessons = [lesson]
            }
        }

        flushCurrentWeek()
        return weeks
    }
}

private enum LessonPathStyle {
    static let headerHeight: CGFloat = 64
    static let scrollCoordinateSpace = "lesson-path-scroll"
}

private struct LessonPathHeader: View {
    let lessonNumber: Int?

    var body: some View {
        HStack(alignment: .center) {
            SvenskaWordmark(size: 34)

            Spacer()

            CounterWheels(digits: Self.digits(for: lessonNumber), size: 24, prefix: "DAG")
                .accessibilityElement(children: .ignore)
            .accessibilityLabel(lessonNumber.map { "Dag \($0)" } ?? "Dag")
        }
        .frame(height: LessonPathStyle.headerHeight - 10)
    }

    private static func digits(for number: Int?) -> [String] {
        let text = number.map { String(format: "%03d", $0) } ?? "---"
        return text.map(String.init)
    }
}

/// One week as a row of a step sequencer: a near-black module with the level
/// tag and week number, and seven step keys with a lamp above each.
private struct LessonPathWeekSection: View {
    let week: LessonPathWeek
    let weekNumber: Int?
    let isFolded: Bool
    let activeLessonID: String?
    let lessonNumbers: [String: Int]
    @ObservedObject var sessionStore: LessonSessionStore
    let onToggleFold: () -> Void
    let onLessonTap: (LessonPayload) -> Void
    let onMarkLessonComplete: (LessonPayload) -> Void
    let onMarkWeekComplete: (LessonPathWeek) -> Void
    let hasIncompleteEarlier: (LessonPayload) -> Bool
    let onMarkAllEarlierComplete: (LessonPayload) -> Void

    private static let stepsPerRow = 7

    var body: some View {
        let completedCount = week.lessons.filter { sessionStore.state(for: $0.id).isCompleted }.count
        let isWeekCompleted = completedCount == week.lessons.count

        VStack(alignment: .leading, spacing: 10) {
            Button(action: onToggleFold) {
                HStack(spacing: 8) {
                    LessonLevelTag(level: week.level)
                    Text(weekNumber.map { "VECKA \($0)" } ?? "VECKA")
                        .font(RetroFont.label(12))
                        .tracking(1.4)
                        .foregroundStyle(Retro.labelOnDarkSoft)
                        .fixedSize()
                        // Room for "VECKA 16", so folded lamps line up.
                        .frame(minWidth: 74, alignment: .leading)
                    if isFolded {
                        LessonLampRow(
                            states: week.lessons.map { lesson in
                                if lesson.id == activeLessonID { return .active }
                                return sessionStore.state(for: lesson.id).isCompleted ? .done : .ahead
                            },
                            speaking: week.lessons.map { sessionStore.isSpeakingComplete(for: $0.id) },
                            spacing: 9
                        )
                        .transition(.opacity)
                    }
                    Spacer(minLength: 4)
                    LessonFoldReadout(text: isWeekCompleted ? "KLAR" : "\(completedCount)/\(week.lessons.count)")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Vecka \(weekNumber.map(String.init) ?? ""), \(completedCount) av \(week.lessons.count) klara")
            .accessibilityHint(isFolded ? "Fäll ut veckan" : "Fäll ihop veckan")
            .accessibilityAddTraits(.isHeader)

            if !isFolded {
            HStack(spacing: 6) {
                ForEach(week.lessons) { lesson in
                    LessonPathStep(
                        lesson: lesson,
                        number: lessonNumbers[lesson.id],
                        state: sessionStore.state(for: lesson.id),
                        isWeekCompleted: isWeekCompleted,
                        isActive: lesson.id == activeLessonID,
                        isSpeakingComplete: sessionStore.isSpeakingComplete(for: lesson.id),
                        onTap: {
                            onLessonTap(lesson)
                        },
                        onMarkLessonComplete: {
                            onMarkLessonComplete(lesson)
                        },
                        onMarkWeekComplete: {
                            onMarkWeekComplete(week)
                        },
                        hasIncompleteEarlier: hasIncompleteEarlier(lesson),
                        onMarkAllEarlierComplete: {
                            onMarkAllEarlierComplete(lesson)
                        }
                    )
                    .id(lesson.id)
                    .coachAnchor(.activeLesson, when: lesson.id == activeLessonID)
                }
                ForEach(week.lessons.count..<max(week.lessons.count, Self.stepsPerRow), id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity)
                }
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .retroRecess(cornerRadius: 10, padding: 12)
        .clipped()
        // The whole module drawn as one layer: its keys, lamps, screws and
        // stacked shadows are too costly to composite piece by piece while
        // the path scrolls. The margin keeps glows and drop shadows inside
        // the layer.
        .padding(6)
        .drawingGroup()
        .padding(-6)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: LessonVisibleWeekPreferenceKey.self,
                    value: [
                        LessonVisibleWeekFrame(
                            id: week.id,
                            minY: proxy.frame(in: .named(LessonPathStyle.scrollCoordinateSpace)).minY,
                            maxY: proxy.frame(in: .named(LessonPathStyle.scrollCoordinateSpace)).maxY
                        )
                    ]
                )
            }
        }
    }
}

/// Step key with its lamp: amber when the lesson is done, rust on the current
/// lesson, dark ahead.
private struct LessonPathStep: View {
    let lesson: LessonPayload
    let number: Int?
    let state: LessonState
    let isWeekCompleted: Bool
    let isActive: Bool
    let isSpeakingComplete: Bool
    let onTap: () -> Void
    let onMarkLessonComplete: () -> Void
    let onMarkWeekComplete: () -> Void
    let hasIncompleteEarlier: Bool
    let onMarkAllEarlierComplete: () -> Void

    private var tint: RetroKeyTint {
        if isActive { return .accent }
        if state.isCompleted { return .bone }
        return .graphite
    }

    var body: some View {
        VStack(spacing: 6) {
            statusRow

            Button(action: onTap) {
                VStack(spacing: 1) {
                    Text(number.map(String.init) ?? "–")
                        .font(RetroFont.digits(isActive ? 16 : 14))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    if isActive {
                        Text("SPELA")
                            .font(RetroFont.label(7.5))
                            .tracking(0.6)
                    }
                }
                .opacity(state.isCompleted || isActive ? 1 : 0.7)
            }
            .buttonStyle(RetroKeyStyle(tint: tint, cornerRadius: 5, edge: 3))
            .frame(height: 46)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
        .background {
            // Only the current lesson reports where it is, for the jump key.
            if isActive {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: LessonVisibleLessonPreferenceKey.self,
                        value: [
                            LessonVisibleLessonFrame(
                                id: lesson.id,
                                minY: proxy.frame(in: .named(LessonPathStyle.scrollCoordinateSpace)).minY,
                                maxY: proxy.frame(in: .named(LessonPathStyle.scrollCoordinateSpace)).maxY
                            )
                        ]
                    )
                }
            }
        }
        .contextMenu {
            Button {
                onMarkLessonComplete()
            } label: {
                Label("Markera lektionen som klar", systemImage: "checkmark.circle")
            }
            .disabled(state.isCompleted)

            Button {
                onMarkWeekComplete()
            } label: {
                Label("Markera veckan som klar", systemImage: "checkmark.circle.fill")
            }
            .disabled(isWeekCompleted)

            Button {
                onMarkAllEarlierComplete()
            } label: {
                Label("Markera alla tidigare som klara", systemImage: "checklist")
            }
            .disabled(!hasIncompleteEarlier)
        }
    }

    /// Lamp (left) plus, once speaking practice has been completed at least
    /// once, a small glowing "speaking head" mark (right). The second slot
    /// stays reserved but invisible otherwise, so lamps don't drift between
    /// tiles in the same row.
    private var statusRow: some View {
        HStack(spacing: 4) {
            lamp
            speakingMark
        }
    }

    private var lamp: some View {
        let color: Color? = isActive ? Retro.accent.mix(with: Retro.amber, by: 0.35) : (state.isCompleted ? Retro.amber : nil)
        return Circle()
            .fill(color ?? Color(white: 0.16))
            .frame(width: 6, height: 6)
            .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
            .shadow(color: (color ?? .clear).opacity(0.8), radius: 3)
    }

    private var speakingMark: some View {
        LessonSpeakingMark(isLit: isSpeakingComplete, size: 8)
    }

    private var accessibilityText: String {
        let base = "Lektion \(number.map(String.init) ?? "")"
        if state.isCompleted { return base + ", klar" }
        if isActive { return base + ", nästa" }
        return base
    }
}

/// The weeks of one course level, in path order.
struct LessonPathLevelGroup: Identifiable {
    let level: LessonLevel
    let weeks: [LessonPathWeek]

    var id: String { "level-\(level.rawValue)" }

    static func makeGroups(from weeks: [LessonPathWeek]) -> [LessonPathLevelGroup] {
        var groups: [LessonPathLevelGroup] = []
        for week in weeks {
            if let last = groups.last, last.level == week.level {
                groups[groups.count - 1] = LessonPathLevelGroup(level: last.level, weeks: last.weeks + [week])
            } else {
                groups.append(LessonPathLevelGroup(level: week.level, weeks: [week]))
            }
        }
        return groups
    }
}

/// Header plate of a course level with a toggle lever: down shows its
/// weeks, up folds them into one lamp per week.
private struct LessonLevelStrip: View {
    let group: LessonPathLevelGroup
    let isFolded: Bool
    let activeLessonID: String?
    @ObservedObject var sessionStore: LessonSessionStore
    let onToggle: () -> Void

    var body: some View {
        let lessons = group.weeks.flatMap(\.lessons)
        let completedCount = lessons.filter { sessionStore.state(for: $0.id).isCompleted }.count

        Button(action: onToggle) {
            HStack(spacing: 10) {
                LessonLevelTag(level: group.level, size: 14)
                // Fixed width, so the rule after it starts at the same place
                // on every level, folded or not.
                ZStack(alignment: .leading) {
                    if isFolded {
                        LessonLampRow(states: group.weeks.map { week in
                            if week.lessons.contains(where: { $0.id == activeLessonID }) { return .active }
                            return week.lessons.allSatisfy { sessionStore.state(for: $0.id).isCompleted } ? .done : .ahead
                        }, size: 5, spacing: 3)
                        .transition(.opacity)
                    } else {
                        Text("\(group.weeks.count) VECKOR")
                            .font(RetroFont.label(12))
                            .tracking(1.4)
                            .foregroundStyle(Retro.labelOnDark)
                            .transition(.opacity)
                    }
                }
                .frame(width: 130, alignment: .leading)
                // Silkscreened section rule between the label and the readout.
                EngravedRule()
                    .frame(maxWidth: .infinity)
                // Zero-padded like the DAG counter, so every readout is the same width.
                LessonFoldReadout(text: String(format: "%03d/%03d", completedCount, lessons.count))
                ToggleLever(isUp: isFolded)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A shallow pocket in the faceplate: the same cut as a week module
        // but half as deep and only lightly smoked, so the level reads as a
        // section above the weeks rather than another module.
        .background {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            shape
                .fill(Color.black.opacity(0.22).shadow(.inner(color: .black.opacity(0.55), radius: 3, y: 2)))
                .overlay(shape.stroke(Color.black.opacity(0.4), lineWidth: 1))
                .background(shape.stroke(Color.white.opacity(0.06), lineWidth: 1).offset(y: 1))
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Nivå \(group.level.rawValue), \(completedCount) av \(lessons.count) lektioner klara")
        .accessibilityHint(isFolded ? "Fäll ut nivån" : "Fäll ihop nivån")
        .accessibilityAddTraits([.isHeader, .isButton])
    }
}

/// A line cut into the faceplate: a dark groove over a lit lower lip.
private struct EngravedRule: View {
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.black.opacity(0.55)).frame(height: 1)
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
        }
    }
}

/// Bat-handle toggle switch in a dark slot, lit from the top-left.
private struct ToggleLever: View {
    let isUp: Bool

    var body: some View {
        ZStack {
            Capsule()
                .fill(Color.black.shadow(.inner(color: .black, radius: 2, y: 1)))
                .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 1).offset(y: 0.5))
                .frame(width: 12, height: 26)
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Retro.bone.mix(with: .white, by: 0.35), Retro.bone, Retro.bone.mix(with: .black, by: 0.45)],
                        center: UnitPoint(x: 0.35, y: 0.3),
                        startRadius: 0,
                        endRadius: 8
                    )
                )
                .frame(width: 11, height: 11)
                .shadow(color: .black.opacity(0.7), radius: 1.5, y: 1.5)
                .offset(y: isUp ? -6 : 6)
        }
        .frame(width: 14, height: 28)
    }
}

/// Small amber count on a dark window, e.g. 5/7 or KLAR.
private struct LessonFoldReadout: View {
    let text: String

    var body: some View {
        Text(text)
            .font(RetroFont.digits(11))
            .foregroundStyle(Retro.amber)
            .shadow(color: Retro.amber.opacity(0.6), radius: 3)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.black.shadow(.inner(color: .black, radius: 1.5, y: 1)))
            )
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}

/// A row of status lamps: amber when done, rust-amber on the current item,
/// dark ahead. Same lamps as above the step keys.
private struct LessonLampRow: View {
    enum LampState { case done, active, ahead }

    let states: [LampState]
    /// Per lamp, whether speaking practice is done; when given, each lamp
    /// gets the speaking mark stacked above it.
    var speaking: [Bool]?
    var size: CGFloat = 6
    var spacing: CGFloat = 5

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(Array(states.enumerated()), id: \.offset) { index, state in
                let color: Color? = switch state {
                case .done: Retro.amber
                case .active: Retro.accent.mix(with: Retro.amber, by: 0.35)
                case .ahead: nil
                }
                VStack(spacing: 3) {
                    if let speaking, speaking.indices.contains(index) {
                        LessonSpeakingMark(isLit: speaking[index], size: 7)
                    }
                    Circle()
                        .fill(color ?? Color(white: 0.16))
                        .frame(width: size, height: size)
                        .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                        .shadow(color: (color ?? .clear).opacity(0.8), radius: 3)
                }
            }
        }
    }
}

/// Speaking-practice mark: a small head that lights amber, with the same
/// halo as a lit lamp, once speaking practice is done.
private struct LessonSpeakingMark: View {
    let isLit: Bool
    var size: CGFloat = 8

    var body: some View {
        Image(systemName: "person.wave.2.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(isLit ? Retro.amber : Color(white: 0.32))
            // A thin glyph needs a tight core glow plus a wider soft one to
            // read as lit as the solid lamps.
            .shadow(color: (isLit ? Retro.amber : .clear).opacity(0.9), radius: 1.5)
            .shadow(color: (isLit ? Retro.amber : .clear).opacity(0.7), radius: 4)
    }
}

/// Small bone plate with the course level, at the start of each week row.
private struct LessonLevelTag: View {
    let level: LessonLevel
    var size: CGFloat = 10

    var body: some View {
        Text(level.rawValue)
            .font(RetroFont.label(size))
            .tracking(0.8)
            .foregroundStyle(Retro.ink)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Retro.bone.shadow(.inner(color: .white.opacity(0.4), radius: 0.5, y: 0.5)))
            )
            .shadow(color: .black.opacity(0.5), radius: 1, y: 1)
            .fixedSize()
    }
}

private struct LessonVisibleWeekFrame: Equatable {
    let id: String
    let minY: CGFloat
    let maxY: CGFloat
}

private struct LessonVisibleWeekPreferenceKey: PreferenceKey {
    static var defaultValue: [LessonVisibleWeekFrame] = []

    static func reduce(value: inout [LessonVisibleWeekFrame], nextValue: () -> [LessonVisibleWeekFrame]) {
        value.append(contentsOf: nextValue())
    }
}

private struct LessonVisibleLessonFrame: Equatable {
    let id: String
    let minY: CGFloat
    let maxY: CGFloat
}

private struct LessonVisibleLessonPreferenceKey: PreferenceKey {
    static var defaultValue: [LessonVisibleLessonFrame] = []

    static func reduce(value: inout [LessonVisibleLessonFrame], nextValue: () -> [LessonVisibleLessonFrame]) {
        value.append(contentsOf: nextValue())
    }
}

struct LessonDetailView: View {
    let payload: LessonPayload
    let lessonNumber: Int?
    @ObservedObject var generationStore: LessonGenerationStore
    @ObservedObject var sessionStore: LessonSessionStore
    let readyLessonStore: ReadyLessonStore
    // Audio progress changes several times per second. The enclosing lesson view
    // does not render that progress itself, so observing it here needlessly
    // invalidates the chat and selectable dialogue text during playback.
    let audioPlayer: AudioPlayerController

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var isGeneratingLesson = false
    /// First visit: checking for the learner's own version and a shared copy.
    @State private var isOpeningLesson = false
    /// The server did not answer, so it is unknown whether the lesson already exists.
    @State private var didLessonOpeningFail = false
    @State private var chatVisibleHeight: CGFloat = 0
    @State private var pendingKeyboardDismissScroll = false
    @State private var isSending = false
    @State private var draft = ""
    @State private var errorMessage: String?
    @State private var showRegenerateConfirmation = false
    @State private var expandedPanel: LessonPanel?
    @State private var dialogueScrollOffsetY: CGFloat = 0
    @State private var dialogueTranslations: [String]?
    @State private var questionTranslations: [String]?
    @State private var dialogueTranslationsKey: String?
    @State private var isLoadingDialogueTranslations = false
    @State private var shouldFlashDialogButton = false
    @State private var isRequestingTranslationQuiz = false
    @State private var isSpeakingPracticePresented = false
    /// When the current lesson text and lesson audio waits began, for their loading strips.
    @State private var lessonTextWaitStartedAt: Date?
    @State private var audioWaitStartedAt: Date?
    @State private var loadingEstimates = LoadingEstimates.fallback
    @State private var coachQueue: [CoachMark] = []
    @State private var wasBackgrounded = false
    @State private var didCompleteLessonCheck = false
    @State private var pendingRetryMessage: (text: String, lookup: TranslationLookupMetadata?)?
    @State private var pendingTranslationQuizRetry = false
    @FocusState private var isChatFocused: Bool

    private var generatedLesson: GeneratedLesson? {
        generationStore.generatedLesson(for: payload.id)
    }

    private var currentDialogueTranslationKey: String? {
        guard let lesson = generatedLesson else { return nil }
        return "\(lesson.lessonID)|\(lesson.artifactID ?? "")|\(lesson.generatedAt.timeIntervalSince1970)"
    }

    private var currentQuestionTranslations: [String]? {
        dialogueTranslationsKey == currentDialogueTranslationKey ? questionTranslations : nil
    }

    private var lessonState: LessonState {
        sessionStore.state(for: payload.id)
    }

    private var messages: [LessonChatMessage] {
        sessionStore.messages(for: payload.id)
    }

    private var isLessonAudioReady: Bool {
        audioAvailability.isReady || sessionStore.isAudioOptional(for: payload.id)
    }

    private var audioAvailability: LessonAudioAvailability {
        sessionStore.audioAvailability(for: payload.id)
    }

    private var shouldOfferTranslationQuiz: Bool {
        lessonState.translationQuiz == nil &&
            lessonState.phase == .discussion &&
            !isLessonFlowFinished
    }

    /// A lesson marked complete from the path before it was played still
    /// runs its questions; only one that reached the translations is done.
    private var isLessonFlowFinished: Bool {
        lessonState.isCompleted && lessonState.translationQuiz != nil
    }

    private var isComprehensionComplete: Bool {
        switch lessonState.phase {
        case .discussion, .translation, .completed:
            return true
        case .notStarted, .generated, .listening, .comprehension:
            return false
        }
    }

    private var shouldShowCompletionAction: Bool {
        lessonState.isCompleted || (isComprehensionComplete && lessonState.translationQuiz != nil)
    }

    var body: some View {
        Group {
            if let generatedLesson {
                generatedLessonExperience(generatedLesson)
            } else {
                preGenerationView
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .coachMarks($coachQueue)
        .onAppear {
            draft = sessionStore.draft(for: payload.id)
            let didOpenReadyLesson = openReadyLessonAtOnce()
            loadExistingAudio()
            Task {
                if didOpenReadyLesson {
                    await sessionStore.loadSharedCopyAudio(lessonID: payload.id)
                } else if !isGeneratingLesson {
                    if sessionStore.hasPendingRegeneration(for: payload.id) {
                        await generateLesson(replacingExisting: true)
                    } else if let requestAudio = sessionStore.pendingSharedGenerationRequestAudio(for: payload.id),
                              generatedLesson == nil {
                        await generateLesson(replacingExisting: false, requestAudio: requestAudio)
                    } else if generatedLesson == nil {
                        await openExistingLesson()
                    }
                }
                if generatedLesson != nil, Walkthrough.isPending(.listen) || Walkthrough.isPending(.audioMissing) {
                    // Know whether the audio exists before the card says what to do.
                    await sessionStore.reconcileLessonAudio(lessonID: payload.id, requestIfMissing: false)
                }
                presentOpeningWalkthrough()
            }
            if audioAvailability.isInFlight {
                audioWaitStartedAt = Date()
            }
            if !didOpenReadyLesson {
                Task {
                    await sessionStore.reconcileLessonAudio(lessonID: payload.id)
                }
            }
            Task {
                if let estimates = try? await BackendClient.shared.loadingEstimates() {
                    loadingEstimates = estimates
                }
            }
        }
        .onChange(of: draft) { _, newDraft in
            sessionStore.setDraft(newDraft, for: payload.id)
        }
        .onDisappear {
            sessionStore.cancelLessonAudioReconciliation(lessonID: payload.id)
        }
        .task(id: currentDialogueTranslationKey) {
            await prefetchDialogueTranslations(force: false)
        }
        .onChange(of: audioAvailability) { _, availability in
            if availability.isInFlight {
                if audioWaitStartedAt == nil {
                    audioWaitStartedAt = Date()
                }
            } else {
                audioWaitStartedAt = nil
            }
            loadExistingAudio()
            if availability.isReady, let generatedLesson {
                appendInitialQuestionMessageIfNeeded(for: generatedLesson)
            }
        }
        .onChange(of: generatedLesson != nil && isLessonAudioReady) { _, isReady in
            // The tips for how a lesson is done wait until it is ready on this screen.
            guard isReady else { return }
            $coachQueue.presentPending(Walkthrough.lessonReady())
        }
        .onChange(of: lessonState.translationQuiz != nil) { _, hasQuiz in
            guard hasQuiz, !isLessonFlowFinished else { return }
            $coachQueue.presentPending(Walkthrough.translation())
        }
        .onChange(of: isNextStepReadyForWalkthrough) { _, isReady in
            guard isReady else { return }
            $coachQueue.presentPending(Walkthrough.nextStep())
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                wasBackgrounded = true
            case .active:
                let cameFromBackground = wasBackgrounded
                wasBackgrounded = false
                Task {
                    await sessionStore.uploadDirtySessions()
                    if !isGeneratingLesson {
                        if sessionStore.hasPendingRegeneration(for: payload.id) {
                            await generateLesson(replacingExisting: true)
                        } else if let requestAudio = sessionStore.pendingSharedGenerationRequestAudio(for: payload.id),
                                  generatedLesson == nil {
                            await generateLesson(replacingExisting: false, requestAudio: requestAudio)
                        } else if generatedLesson == nil, !didCompleteLessonCheck {
                            await openExistingLesson()
                        }
                    }
                    if generatedLesson != nil {
                        await sessionStore.reconcileLessonAudio(
                            lessonID: payload.id,
                            restartIfRunning: cameFromBackground && !audioAvailability.isReady
                        )
                    }
                    if cameFromBackground, generatedLesson != nil, !isSending, !isRequestingTranslationQuiz {
                        if let retry = pendingRetryMessage, errorMessage == nil {
                            await sendTutorMessage(retry.text, translationLookup: retry.lookup, isRetry: true)
                        } else if pendingTranslationQuizRetry {
                            pendingTranslationQuizRetry = false
                            await requestTranslationQuizIfNeeded()
                        }
                    }
                }
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .confirmationDialog(
            "Skapa en ny dialog?",
            isPresented: $showRegenerateConfirmation,
            titleVisibility: .visible
        ) {
            Button("Ny dialog", role: .destructive) {
                Task {
                    await generateLesson(replacingExisting: true)
                }
            }
            Button("Avbryt", role: .cancel) {}
        } message: {
            Text("Dialogen och frågorna byts ut. Chatten och ljudet för den här lektionen nollställs.")
        }
        .fullScreenCover(isPresented: $isSpeakingPracticePresented) {
            if let generatedLesson {
                SpeakingPracticeView(
                    payload: payload,
                    lessonNumber: lessonNumber,
                    generatedLesson: generatedLesson,
                    isPlanReady: readyLessonStore.hasSpeakingPlan(for: payload.id),
                    sessionStore: sessionStore
                )
            }
        }
        .onChange(of: isSpeakingPracticePresented) { wasPresented, isPresented in
            if isPresented {
                audioPlayer.stopPlayback()
            }
            guard wasPresented, !isPresented else { return }
            Task {
                await sessionStore.syncFromBackend(generationStore: generationStore)
            }
        }
    }

    private var preGenerationView: some View {
        VStack(spacing: 22) {
            LessonBackControlRow {
                dismiss()
            }

            Spacer()

            VStack(spacing: 18) {
                CassetteView(isPlaying: isGeneratingLesson, label: cassetteLabel, width: 250)
                    .padding(.vertical, 8)

                AmberReadout(
                    text: preGenerationStatus,
                    size: 14
                )
            }

            Group {
                if didLessonOpeningFail, !isGeneratingLesson, !isOpeningLesson {
                    retryOpeningKey
                } else {
                    lessonActionSection
                }
            }
            .padding(.horizontal, 24)

            if isGeneratingLesson, let lessonTextWaitStartedAt {
                EstimatedLoadStrip(
                    startedAt: lessonTextWaitStartedAt,
                    expected: loadingEstimates.lessonTextSeconds
                ) { remaining in
                    remaining.map { "Skriver lektionen · ca \($0) s" } ?? "Nästan klart…"
                }
                .padding(.horizontal, 48)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(Retro.paper)
                    .padding(12)
                    .background(Retro.accent.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Spacer()
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .retroScreenBackground()
    }

    private var preGenerationStatus: String {
        if isGeneratingLesson { return "SPELAR IN…" }
        if isOpeningLesson { return "HÄMTAR…" }
        return didLessonOpeningFail ? "INGET SVAR" : "TOMT BAND"
    }

    /// Shown instead of the create keys: the lesson may already exist, and creating it needs the server too.
    private var retryOpeningKey: some View {
        Button {
            Task {
                await openExistingLesson()
                presentOpeningWalkthrough()
            }
        } label: {
            RetroKeyLabel(title: "Försök igen", systemImage: "arrow.clockwise", titleSize: 15)
        }
        .buttonStyle(RetroKeyStyle(tint: .accent))
        .frame(height: 70)
    }

    private var cassetteLabel: String {
        lessonNumber.map { "Lektion \($0)" } ?? "Jaha"
    }

    private func generatedLessonExperience(_ generatedLesson: GeneratedLesson) -> some View {
        GeometryReader { _ in
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    LessonTopControlBar(
                        selection: $expandedPanel,
                        shouldFlashDialogButton: shouldFlashDialogButton,
                        // Without audio (e.g. offline) the dialogue can still be read.
                        areLessonControlsEnabled: isLessonAudioReady || audioAvailability.isFailed,
                        isMenuEnabled: true,
                        isSpeakEnabled: !isGeneratingLesson,
                        onSpeak: openSpeakingPractice
                    ) {
                        dismiss()
                    }
                        .simultaneousGesture(TapGesture().onEnded {
                            dismissKeyboard()
                        })

                    // Transport controls leave the keyboard up so the
                    // learner can replay audio while writing an answer.
                    LessonInlineAudioPlayer(
                        audioPlayer: audioPlayer,
                        availability: audioAvailability,
                        loadStartedAt: audioWaitStartedAt,
                        expectedLoad: loadingEstimates.lessonAudioSeconds,
                        cassetteLabel: cassetteLabel,
                        onGenerateOrRetry: {
                            Task { await generateAudio() }
                        }
                    )
                    .coachAnchor(.tapeDeck)

                    if expandedPanel == .menu {
                        lessonExpandedPanel(.menu, generatedLesson: generatedLesson)
                            .simultaneousGesture(TapGesture().onEnded {
                                dismissKeyboard()
                            })
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 10)

                // Dialogue and practice sheets sit above the chat paper; the
                // dialogue takes half of the paper area, the chat the other half.
                if let expandedPanel, expandedPanel != .menu {
                    lessonExpandedPanel(expandedPanel, generatedLesson: generatedLesson)
                        .frame(maxHeight: expandedPanel == .dialogue ? .infinity : nil)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                        .simultaneousGesture(TapGesture().onEnded {
                            dismissKeyboard()
                        })
                        .transition(.opacity)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if let errorMessage {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text(errorMessage)
                                        .font(.footnote)
                                        .foregroundStyle(Retro.pencilRed)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    if let retry = pendingRetryMessage, !isSending {
                                        Button("Försök igen") {
                                            Task {
                                                await sendTutorMessage(
                                                    retry.text,
                                                    translationLookup: retry.lookup,
                                                    isRetry: true
                                                )
                                            }
                                        }
                                        .font(RetroFont.label(11, weight: .semibold))
                                        .foregroundStyle(Retro.inkAccent)
                                    }
                                }
                            }

                            if messages.isEmpty && isLessonAudioReady {
                                LessonStageHeading(stage: .questions)
                                LessonAssistantOpening(
                                    firstQuestion: generatedLesson.comprehensionQuestions.first,
                                    firstQuestionTranslation: currentQuestionTranslations?.first,
                                    onRequestTranslations: {
                                        Task { await prefetchDialogueTranslations(force: true) }
                                    },
                                    onTranslateSelection: sendTranslationRequest
                                )
                            }

                            ForEach(chatRows, id: \.message.id) { row in
                                if let heading = row.heading {
                                    LessonStageHeading(stage: heading)
                                }
                                LessonChatMessageRow(
                                    message: row.message,
                                    questionTranslations: currentQuestionTranslations,
                                    onRequestTranslations: {
                                        Task { await prefetchDialogueTranslations(force: true) }
                                    },
                                    onTranslateSelection: sendTranslationRequest
                                )
                                    .id(row.message.id)
                            }

                            if isSending || isRequestingTranslationQuiz {
                                LessonTypingIndicatorRow()
                            }

                            Color.clear
                                .frame(height: 4)
                                .id("lesson-chat-bottom")
                        }
                        .modifier(PaperChatSurface(visibleHeight: chatVisibleHeight - 2))
                        .padding(.horizontal, 18)
                        .padding(.top, 2)
                    }
                    .onVisibleHeightChange { chatVisibleHeight = $0 }
                    .coachAnchor(.chat)
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicators(.hidden)
                    .paperRoller()
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded {
                        dismissKeyboardAndCollapseExpandedPanel()
                    })
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: messages.count) { _, _ in
                        withAnimation {
                            proxy.scrollTo("lesson-chat-bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: isChatFocused) { _, isFocused in
                        if isFocused {
                            pendingKeyboardDismissScroll = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                guard isChatFocused else { return }
                                withAnimation {
                                    proxy.scrollTo("lesson-chat-bottom", anchor: .bottom)
                                }
                            }
                        } else {
                            pendingKeyboardDismissScroll = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                                guard !isChatFocused else { return }
                                if pendingKeyboardDismissScroll {
                                    withAnimation(.easeOut(duration: 0.22)) {
                                        proxy.scrollTo("lesson-chat-bottom", anchor: .bottom)
                                    }
                                    pendingKeyboardDismissScroll = false
                                }
                            }
                        }
                    }
                    .onChange(of: chatVisibleHeight) { oldHeight, newHeight in
                        guard pendingKeyboardDismissScroll, !isChatFocused, newHeight > oldHeight + 1 else { return }
                        withAnimation(.easeOut(duration: 0.22)) {
                            proxy.scrollTo("lesson-chat-bottom", anchor: .bottom)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .retroScreenBackground()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            LessonChatInputBar(
                draft: $draft,
                isSending: isSending || isRequestingTranslationQuiz,
                isEnabled: isLessonAudioReady,
                canAdvanceLessonStep: canAdvanceLessonStep,
                nextStepAccessibilityLabel: nextStepAccessibilityLabel,
                canGoBackLessonStep: canStepBackLessonStep,
                previousStepAccessibilityLabel: previousStepAccessibilityLabel,
                isFocused: $isChatFocused,
                onNextQuestion: {
                    collapseExpandedPanel()
                    Task {
                        await advanceLessonStep()
                    }
                },
                onPreviousStep: {
                    collapseExpandedPanel()
                    stepBackLessonStep()
                },
                onSend: {
                    collapseExpandedPanel()
                    Task {
                        await sendTutorMessage(draft)
                    }
                }
            )
            .coachAnchor(.chatInput)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 4)
            // Taps on the bare ledge close an open sheet; the text field
            // handles its own taps, so writing keeps the dialogue open.
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        collapseExpandedPanel()
                    }
            }
            .retroBottomBacking()
        }
        .onChange(of: expandedPanel) { _, panel in
            if panel == .dialogue {
                shouldFlashDialogButton = false
            }
        }
        .toolbar(.hidden, for: .tabBar)
    }

    private func lessonExpandedPanel(_ panel: LessonPanel, generatedLesson: GeneratedLesson) -> some View {
        LessonExpandedPanel(
            panel: panel,
            payload: payload,
            generatedLesson: generatedLesson,
            lessonState: lessonState,
            dialogueScrollOffsetY: $dialogueScrollOffsetY,
            dialogueTranslations: dialogueTranslationsKey == currentDialogueTranslationKey ? dialogueTranslations : nil,
            questionTranslations: currentQuestionTranslations,
            isLoadingDialogueTranslations: isLoadingDialogueTranslations,
            isGeneratingLesson: isGeneratingLesson,
            audioAvailability: audioAvailability,
            isSending: isSending || isRequestingTranslationQuiz,
            isRequestingTranslationQuiz: isRequestingTranslationQuiz,
            onRequestDialogueTranslations: {
                Task {
                    await prefetchDialogueTranslations(force: true)
                }
            },
            onRegenerate: {
                showRegenerateConfirmation = true
            },
            onRegenerateAudio: {
                Task {
                    await generateAudio()
                }
            },
            onResetProgress: {
                resetChatAndProgress()
            },
            onMarkComplete: {
                sessionStore.markCompleted(lessonID: payload.id)
            },
            onTranslateSelection: { selection in
                sendTranslationRequest(selection)
            }
        )
    }

    private func openSpeakingPractice() {
        audioPlayer.stopPlayback()
        collapseExpandedPanel()
        isSpeakingPracticePresented = true
    }

    private func collapseExpandedPanel() {
        guard expandedPanel != nil else { return }
        withAnimation(.snappy(duration: 0.22)) {
            expandedPanel = nil
        }
    }

    private func dismissKeyboard() {
        isChatFocused = false
    }

    private func dismissKeyboardAndCollapseExpandedPanel() {
        dismissKeyboard()
        collapseExpandedPanel()
    }

    private var lessonActionSection: some View {
        VStack(spacing: 12) {
            Button {
                Task {
                    await generateLesson(replacingExisting: false)
                }
            } label: {
                if isGeneratingLesson {
                    ProgressView().tint(Retro.paper)
                } else {
                    RetroKeyLabel(title: "Skapa lektion", systemImage: "recordingtape", titleSize: 15)
                }
            }
            .buttonStyle(RetroKeyStyle(tint: .accent))
            .frame(height: 70)
            .coachAnchor(.createLesson)
            .disabled(isGeneratingLesson || isOpeningLesson)

            Button {
                Task {
                    await generateLesson(replacingExisting: false, requestAudio: false)
                }
            } label: {
                RetroKeyLabel(title: "Bara tal", systemImage: "mic", titleSize: 13)
            }
            .buttonStyle(RetroKeyStyle(tint: .graphite))
            .frame(height: 58)
            .coachAnchor(.speechOnly)
            .disabled(isGeneratingLesson || isOpeningLesson)
        }
    }

    private var currentAudioURL: URL? {
        guard case .ready(let fileURL, _) = audioAvailability else { return nil }
        return fileURL
    }

    /// Onboarding walkthrough, first branch: a lesson someone already wrote opens
    /// at once and gets the lesson steps; one nobody has written yet gets the
    /// "new lesson" card, and the steps follow while it is being written.
    private func presentOpeningWalkthrough() {
        if generatedLesson == nil {
            guard !isGeneratingLesson, !didLessonOpeningFail else { return }
            $coachQueue.presentPending(Walkthrough.newLesson(textSeconds: loadingEstimates.lessonTextSeconds))
        } else if isLessonAudioReady {
            $coachQueue.presentPending(Walkthrough.lessonReady())
        } else if case .missing = audioAvailability {
            $coachQueue.presentPending(Walkthrough.audioMissing(audioSeconds: loadingEstimates.lessonAudioSeconds))
        }
    }

    /// First visit to a lesson on the phone's ready list: opens it without waiting for the server.
    private func openReadyLessonAtOnce() -> Bool {
        guard generatedLesson == nil, !isGeneratingLesson,
              !sessionStore.hasPendingRegeneration(for: payload.id),
              sessionStore.pendingSharedGenerationRequestAudio(for: payload.id) == nil,
              sessionStore.canOpenSharedCopyAtOnce(lessonID: payload.id),
              let ready = readyLessonStore.lesson(for: payload.id) else { return false }
        startSharedCopy(ready.generatedLesson, isAudioReady: ready.audioReady)
        return true
    }

    private func startSharedCopy(_ lesson: GeneratedLesson, isAudioReady: Bool) {
        didCompleteLessonCheck = true
        didLessonOpeningFail = false
        generationStore.save(lesson)
        sessionStore.startSharedCopy(lessonID: payload.id, isAudioReady: isAudioReady)
        dialogueScrollOffsetY = 0
        if !isAudioReady {
            appendInitialQuestionMessageIfNeeded(for: lesson)
        }
    }

    /// First visit: opens the learner's own version from another device, or the shared copy if
    /// anyone already generated this lesson (free), instead of waiting for Skapa lektion. Audio
    /// is only loaded when it is already ready, so this never starts a paid generation.
    private func openExistingLesson() async {
        guard generatedLesson == nil, !isGeneratingLesson, !isOpeningLesson else { return }
        isOpeningLesson = true
        didLessonOpeningFail = false
        defer { isOpeningLesson = false }
        let bgToken = BackgroundTaskGuard.begin(named: "OpenLesson")
        defer { bgToken.end() }

        let ready = readyLessonStore.lesson(for: payload.id)
        let ownCheck = Task { try await BackendClient.shared.lessonSessionForOpening(lessonID: payload.id) }
        let sharedCheck = ready == nil
            ? Task { try await BackendClient.shared.cachedSharedLesson(payload: payload) }
            : nil
        defer { sharedCheck?.cancel() }

        let ownResult = await ownCheck.result
        guard generatedLesson == nil, !isGeneratingLesson else { return }
        switch ownResult {
        case .success(let session):
            if let session {
                sessionStore.adoptOwnSession(session)
                if generatedLesson != nil {
                    didCompleteLessonCheck = true
                    await sessionStore.reconcileLessonAudio(lessonID: payload.id, requestIfMissing: false)
                    return
                }
                // Only marked done: there is no own dialogue, so the shared copy can open.
            }
        case .failure where ready == nil:
            // The learner may have an own version, so a shared copy must not open in its place.
            didLessonOpeningFail = true
            return
        case .failure:
            // Offline or slow. If an own version turns up when the lesson syncs, that one wins.
            break
        }

        do {
            var shared = ready.map { (lesson: $0.generatedLesson, audioReady: $0.audioReady) }
            if let sharedCheck {
                shared = try await sharedCheck.value
            }
            guard generatedLesson == nil, !isGeneratingLesson else { return }
            didCompleteLessonCheck = true
            guard let shared else { return }
            startSharedCopy(shared.lesson, isAudioReady: shared.audioReady)
            await sessionStore.loadSharedCopyAudio(lessonID: payload.id)
        } catch {
            didLessonOpeningFail = true
        }
    }

    private func generateLesson(replacingExisting: Bool, requestAudio: Bool = true) async {
        if !replacingExisting, let generatedLesson, currentAudioURL == nil {
            sessionStore.clearPendingSharedGeneration(lessonID: payload.id)
            await generateAudio(for: generatedLesson)
            return
        }

        let model = OpenAIModelDefaults.lessonGenerator.trimmingCharacters(in: .whitespacesAndNewlines)
        let reasoningEffort = OpenAIModelDefaults.lessonGeneratorReasoningEffort

        isGeneratingLesson = true
        lessonTextWaitStartedAt = Date()
        errorMessage = nil
        if !replacingExisting {
            sessionStore.markPendingSharedGeneration(lessonID: payload.id, requestAudio: requestAudio)
        }
        let bgToken = BackgroundTaskGuard.begin(named: replacingExisting ? "RegenerateLesson" : "GenerateLesson")
        defer {
            bgToken.end()
            isGeneratingLesson = false
            lessonTextWaitStartedAt = nil
        }

        do {
            if replacingExisting {
                await sessionStore.uploadDirtySessions()
                let context = try sessionStore.beginRegeneration(lessonID: payload.id)
                let result = try await OpenAITutorService.regenerateLesson(
                    payload: payload,
                    operationKey: context.operationKey,
                    baseServerUpdatedAt: context.baseServerUpdatedAt
                )
                generationStore.save(result.lesson)
                sessionStore.adoptRegeneratedSession(result.session)
                dialogueScrollOffsetY = 0
                await sessionStore.reconcileLessonAudio(
                    lessonID: result.lesson.lessonID,
                    requestIfMissing: false
                )
                if case .ready(let fileURL, _) = sessionStore.audioAvailability(for: result.lesson.lessonID) {
                    appendInitialQuestionMessageIfNeeded(for: result.lesson)
                    audioPlayer.load(url: fileURL, metadata: .lessonDialogue(lessonNumber: lessonNumber))
                }
                return
            }

            let lesson = try await OpenAITutorService.generateLesson(
                payload: payload,
                model: model,
                reasoningEffort: reasoningEffort,
                privateAlternative: false,
                requestAudio: requestAudio
            )

            generationStore.save(lesson)
            sessionStore.markGenerated(lessonID: payload.id)
            dialogueScrollOffsetY = 0
            if requestAudio {
                await generateAudio(for: lesson)
            } else {
                appendInitialQuestionMessageIfNeeded(for: lesson)
            }
        } catch BackendError.lessonSessionConflict(let current) {
            sessionStore.clearPendingSharedGeneration(lessonID: payload.id)
            if let currentLesson = current.generatedLesson {
                generationStore.save(currentLesson)
            }
            sessionStore.adoptSessionAfterRegenerationConflict(current)
            errorMessage = "The lesson changed on another device. Please try again."
        } catch {
            let suspended = scenePhase != .active || BackgroundTaskGuard.isTransientSuspensionNetworkError(
                error,
                token: bgToken,
                wasBackgrounded: wasBackgrounded
            )
            if !suspended {
                if !replacingExisting {
                    sessionStore.clearPendingSharedGeneration(lessonID: payload.id)
                }
                errorMessage = "Something went wrong. Please try again."
            }
        }
    }

    private func generateAudio() async {
        guard let generatedLesson else {
            errorMessage = "Generate the lesson first."
            return
        }
        await generateAudio(for: generatedLesson)
    }

    private func generateAudio(for lesson: GeneratedLesson) async {
        errorMessage = nil
        await sessionStore.uploadDirtySessions()
        await sessionStore.requestLessonAudio(lessonID: lesson.lessonID)
        if case .ready(let fileURL, _) = sessionStore.audioAvailability(for: lesson.lessonID) {
            appendInitialQuestionMessageIfNeeded(for: lesson)
            audioPlayer.load(url: fileURL, metadata: .lessonDialogue(lessonNumber: lessonNumber))
        }
    }

    private func prefetchDialogueTranslations(force: Bool) async {
        guard let lesson = generatedLesson,
              let key = currentDialogueTranslationKey else {
            dialogueTranslations = nil
            questionTranslations = nil
            dialogueTranslationsKey = nil
            isLoadingDialogueTranslations = false
            return
        }
        if dialogueTranslationsKey != key {
            dialogueTranslations = nil
            questionTranslations = nil
            dialogueTranslationsKey = nil
        }
        if !force,
           dialogueTranslationsKey == key,
           let existing = dialogueTranslations,
           existing.count == lesson.dialogue.count,
           (lesson.comprehensionQuestions.isEmpty || questionTranslations?.count == lesson.comprehensionQuestions.count) {
            return
        }
        if isLoadingDialogueTranslations { return }
        isLoadingDialogueTranslations = true
        defer { isLoadingDialogueTranslations = false }
        do {
            let response = try await BackendClient.shared.lessonDialogueTranslation(
                lessonID: lesson.lessonID,
                artifactID: lesson.artifactID
            )
            guard currentDialogueTranslationKey == key,
                  response.translations.count == lesson.dialogue.count else {
                return
            }
            dialogueTranslations = response.translations
            if response.questionTranslations.count == lesson.comprehensionQuestions.count {
                questionTranslations = response.questionTranslations
            }
            dialogueTranslationsKey = key
        } catch {
            // Silently ignore background prefetch failures; touching an EN button retries on demand.
        }
    }

    private func resetChatAndProgress() {
        sessionStore.resetChatAndProgressForGeneratedLesson(lessonID: payload.id)
        sessionStore.setDraft("", for: payload.id)
        pendingRetryMessage = nil
        pendingTranslationQuizRetry = false
        errorMessage = nil
        if let generatedLesson {
            appendInitialQuestionMessageIfNeeded(for: generatedLesson)
        }
        draft = ""
        errorMessage = nil
    }

    private var canAdvanceLessonStep: Bool {
        guard let generatedLesson else { return false }
        guard isLessonAudioReady else { return false }
        guard !isLessonFlowFinished else { return false }
        if lessonState.phase == .translation, lessonState.translationQuiz != nil {
            return hasResponseForActiveTranslationSentence
        }
        if lessonState.phase == .discussion {
            return true
        }
        return hasResponseForActiveComprehensionQuestion(in: generatedLesson)
    }

    private var isNextStepReadyForWalkthrough: Bool {
        canAdvanceLessonStep &&
            !isSending &&
            !isRequestingTranslationQuiz &&
            messages.last?.role == .assistant
    }

    private var canStepBackLessonStep: Bool {
        guard let generatedLesson else { return false }
        guard isLessonAudioReady else { return false }
        guard !isLessonFlowFinished, lessonState.phase != .completed else { return false }
        if lessonState.phase == .translation, lessonState.translationQuiz != nil {
            return true
        }
        if lessonState.phase == .discussion {
            return !generatedLesson.comprehensionQuestions.isEmpty
        }
        guard let currentIndex = currentQuestionIndex(in: generatedLesson) else { return false }
        return currentIndex > 0
    }

    private var previousStepAccessibilityLabel: String {
        if let activeTranslationSentence {
            return activeTranslationSentence.index == 0
                ? "Tillbaka till diskussionen"
                : "Föregående mening"
        }
        if lessonState.phase == .discussion {
            return "Tillbaka till sista frågan"
        }
        return "Föregående fråga"
    }

    private var nextStepAccessibilityLabel: String {
        if let activeTranslationSentence {
            return activeTranslationSentence.index == activeTranslationSentence.count - 1
                ? "Avsluta lektionen"
                : "Nästa mening"
        }
        guard let generatedLesson else { return "Nästa fråga" }
        if lessonState.phase == .discussion {
            return "Börja översättningen"
        }
        if nextQuestionAfterCurrent(in: generatedLesson) == nil {
            return "Diskutera dialogen"
        }
        return "Nästa fråga"
    }

    private var activeTranslationSentence: (index: Int, count: Int, sentence: String)? {
        guard lessonState.phase == .translation,
              let quiz = lessonState.translationQuiz,
              !quiz.sentencesEN.isEmpty else { return nil }
        let index = min(max(lessonState.currentTranslationIndex ?? 0, 0), quiz.sentencesEN.count - 1)
        return (index, quiz.sentencesEN.count, quiz.sentencesEN[index])
    }

    private var hasResponseForActiveTranslationSentence: Bool {
        guard let activeTranslationSentence else { return false }
        let prompt = translationPromptText(
            index: activeTranslationSentence.index,
            count: activeTranslationSentence.count,
            sentence: activeTranslationSentence.sentence
        )
        return hasUserMessageAfterPrompt { message in
            message.content == prompt
        }
    }

    private func hasResponseForActiveComprehensionQuestion(in generatedLesson: GeneratedLesson) -> Bool {
        guard let currentIndex = currentQuestionIndex(in: generatedLesson) else { return false }
        let prompt = questionPromptText(
            for: generatedLesson.comprehensionQuestions[currentIndex],
            in: generatedLesson
        )
        return hasUserMessageAfterPrompt { message in
            message.content.hasSuffix(prompt)
        }
    }

    private func isStepPromptMessage(_ message: LessonChatMessage) -> Bool {
        message.role == .assistant && LessonChatStage(tutorMessage: message.content) != nil
    }

    private func hasUserMessageAfterPrompt(
        matchingPrompt: (LessonChatMessage) -> Bool
    ) -> Bool {
        for index in messages.indices {
            let message = messages[index]
            guard message.role == .assistant, matchingPrompt(message) else { continue }
            var cursor = messages.index(after: index)
            while cursor < messages.endIndex {
                let candidate = messages[cursor]
                if candidate.role == .user,
                   !candidate.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
                if isStepPromptMessage(candidate) {
                    break
                }
                cursor = messages.index(after: cursor)
            }
        }
        return false
    }

    private func currentQuestionIndex(in generatedLesson: GeneratedLesson) -> Int? {
        if let currentQuestionID = lessonState.currentQuestionID,
           let index = generatedLesson.comprehensionQuestions.firstIndex(where: { $0.id == currentQuestionID }) {
            return index
        }
        return generatedLesson.comprehensionQuestions.isEmpty ? nil : 0
    }

    private func nextQuestionAfterCurrent(in generatedLesson: GeneratedLesson) -> GeneratedQuestion? {
        guard let currentIndex = currentQuestionIndex(in: generatedLesson) else { return nil }
        let nextIndex = currentIndex + 1
        guard generatedLesson.comprehensionQuestions.indices.contains(nextIndex) else {
            return nil
        }
        return generatedLesson.comprehensionQuestions[nextIndex]
    }

    private func advanceLessonStep() async {
        guard !isSending, !isRequestingTranslationQuiz else { return }
        guard let generatedLesson else {
            errorMessage = "Generate the lesson before chatting."
            return
        }
        guard canAdvanceLessonStep else { return }

        if lessonState.phase == .translation, lessonState.translationQuiz != nil {
            advanceTranslationStep()
            return
        }

        if lessonState.phase == .discussion {
            shouldFlashDialogButton = false
            if let quiz = lessonState.translationQuiz,
               let firstSentence = quiz.sentencesEN.first {
                sessionStore.setCurrentTranslationIndex(0, lessonID: payload.id)
                sessionStore.appendMessage(
                    LessonChatMessage(
                        lessonID: payload.id,
                        role: .assistant,
                        content: translationPromptText(
                            index: 0,
                            count: quiz.sentencesEN.count,
                            sentence: firstSentence
                        )
                    )
                )
            } else {
                await requestTranslationQuizIfNeeded()
            }
            return
        }

        appendInitialQuestionMessageIfNeeded(for: generatedLesson)

        if let nextQuestion = nextQuestionAfterCurrent(in: generatedLesson) {
            sessionStore.setCurrentQuestion(nextQuestion.id, lessonID: payload.id)
            sessionStore.appendMessage(
                LessonChatMessage(
                    lessonID: payload.id,
                    role: .assistant,
                    content: questionPromptText(for: nextQuestion, in: generatedLesson)
                )
            )
        } else if lessonState.phase != .discussion {
            sessionStore.startDiscussion(lessonID: payload.id)
            shouldFlashDialogButton = expandedPanel != .dialogue
            sessionStore.appendMessage(
                LessonChatMessage(
                    lessonID: payload.id,
                    role: .assistant,
                    content: dialogueDiscussionPromptText
                )
            )
        }
    }

    private func stepBackLessonStep() {
        guard !isSending, !isRequestingTranslationQuiz else { return }
        guard let generatedLesson else { return }
        guard canStepBackLessonStep else { return }

        if let activeTranslationSentence, let quiz = lessonState.translationQuiz {
            if activeTranslationSentence.index > 0 {
                let previousIndex = activeTranslationSentence.index - 1
                let currentPrompt = translationPromptText(
                    index: activeTranslationSentence.index,
                    count: activeTranslationSentence.count,
                    sentence: activeTranslationSentence.sentence
                )
                let undidPrompt = sessionStore.removeLastMessage(lessonID: payload.id) { message in
                    message.role == .assistant && message.content == currentPrompt
                }
                sessionStore.setCurrentTranslationIndex(previousIndex, lessonID: payload.id)
                if !undidPrompt {
                    sessionStore.appendMessage(
                        LessonChatMessage(
                            lessonID: payload.id,
                            role: .assistant,
                            content: translationPromptText(
                                index: previousIndex,
                                count: activeTranslationSentence.count,
                                sentence: quiz.sentencesEN[previousIndex]
                            )
                        )
                    )
                }
            } else {
                // Keep translationQuiz intact and messages append-only (the quiz start
                // turn is already cached by the Interactor).
                sessionStore.startDiscussion(lessonID: payload.id)
                shouldFlashDialogButton = false
                sessionStore.appendMessage(
                    LessonChatMessage(
                        lessonID: payload.id,
                        role: .assistant,
                        content: dialogueDiscussionPromptText
                    )
                )
            }
            return
        }

        if lessonState.phase == .discussion {
            guard let lastQuestion = generatedLesson.comprehensionQuestions.last else { return }
            let undidPrompt = sessionStore.removeLastMessage(lessonID: payload.id) { message in
                message.role == .assistant && message.content == dialogueDiscussionPromptText
            }
            shouldFlashDialogButton = false
            sessionStore.setCurrentQuestion(lastQuestion.id, lessonID: payload.id)
            if !undidPrompt {
                sessionStore.appendMessage(
                    LessonChatMessage(
                        lessonID: payload.id,
                        role: .assistant,
                        content: questionPromptText(for: lastQuestion, in: generatedLesson)
                    )
                )
            }
            return
        }

        guard let currentIndex = currentQuestionIndex(in: generatedLesson),
              currentIndex > 0 else {
            return
        }
        let currentQuestion = generatedLesson.comprehensionQuestions[currentIndex]
        let previousQuestion = generatedLesson.comprehensionQuestions[currentIndex - 1]
        let currentPrompt = questionPromptText(for: currentQuestion, in: generatedLesson)
        let undidPrompt = sessionStore.removeLastMessage(lessonID: payload.id) { message in
            message.role == .assistant && message.content == currentPrompt
        }
        sessionStore.setCurrentQuestion(previousQuestion.id, lessonID: payload.id)
        if !undidPrompt {
            sessionStore.appendMessage(
                LessonChatMessage(
                    lessonID: payload.id,
                    role: .assistant,
                    content: questionPromptText(for: previousQuestion, in: generatedLesson)
                )
            )
        }
    }

    private func advanceTranslationStep() {
        guard let activeTranslationSentence else { return }
        let nextIndex = activeTranslationSentence.index + 1

        if nextIndex < activeTranslationSentence.count,
           let quiz = lessonState.translationQuiz {
            sessionStore.setCurrentTranslationIndex(nextIndex, lessonID: payload.id)
            sessionStore.appendMessage(
                LessonChatMessage(
                    lessonID: payload.id,
                    role: .assistant,
                    content: translationPromptText(
                        index: nextIndex,
                        count: activeTranslationSentence.count,
                        sentence: quiz.sentencesEN[nextIndex]
                    )
                )
            )
        } else {
            sessionStore.markCompleted(lessonID: payload.id)
            sessionStore.appendMessage(
                LessonChatMessage(
                    lessonID: payload.id,
                    role: .assistant,
                    content: "Klart. Lektionen är markerad som färdig."
                )
            )
        }
    }

    private func questionPromptText(for question: GeneratedQuestion, in generatedLesson: GeneratedLesson) -> String {
        let index = generatedLesson.comprehensionQuestions.firstIndex { $0.id == question.id } ?? 0
        return "Fråga \(index + 1): **\(question.questionSV)**"
    }

    private func openingQuestionPromptText(for question: GeneratedQuestion, in generatedLesson: GeneratedLesson) -> String {
        "Lyssna på lektionens ljud och svara sedan på förståelsefrågorna här. Du kan också fråga om ord eller grammatik från dialogen.\n\n\(questionPromptText(for: question, in: generatedLesson))"
    }

    private func appendInitialQuestionMessageIfNeeded(for generatedLesson: GeneratedLesson) {
        guard messages.isEmpty,
              let firstQuestion = generatedLesson.comprehensionQuestions.first else {
            return
        }

        sessionStore.appendMessage(
            LessonChatMessage(
                lessonID: payload.id,
                role: .assistant,
                content: openingQuestionPromptText(for: firstQuestion, in: generatedLesson)
            )
        )
    }

    private func translationPromptText(index: Int, count: Int, sentence: String) -> String {
        "Översätt \(index + 1)/\(count): **\(sentence)**"
    }

    private var dialogueDiscussionPromptText: String {
        LessonChatStage.discussionPrompt
    }

    /// Messages paired with the stage heading that starts before them, if any.
    private var chatRows: [(message: LessonChatMessage, heading: LessonChatStage?)] {
        var rows: [(message: LessonChatMessage, heading: LessonChatStage?)] = messages.map { ($0, nil) }
        var currentStage = LessonChatStage.opening
        for index in rows.indices {
            let message = rows[index].message
            guard message.role == .assistant,
                  let stage = LessonChatStage(tutorMessage: message.content),
                  stage > currentStage else {
                continue
            }
            currentStage = stage
            // The first translation prompt is posted right after the tutor's
            // reply that set up the quiz, so that reply opens the stage.
            if stage == .translation, index > 0, rows[index - 1].message.role == .assistant {
                rows[index - 1].heading = stage
            } else {
                rows[index].heading = stage
            }
        }
        return rows
    }

    private func requestStateForTutorMessage(generatedLesson: GeneratedLesson) -> LessonState {
        var state = lessonState
        guard !isLessonFlowFinished else { return state }

        switch state.phase {
        case .notStarted, .generated, .listening, .comprehension:
            let questionID = state.currentQuestionID ?? generatedLesson.comprehensionQuestions.first?.id
            if let questionID {
                sessionStore.setCurrentQuestion(questionID, lessonID: payload.id)
                state = sessionStore.state(for: payload.id)
            }
        case .discussion, .translation, .completed:
            break
        }

        return state
    }

    private func sendTutorMessage(
        _ message: String,
        translationLookup: TranslationLookupMetadata? = nil,
        isRetry: Bool = false
    ) async {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = OpenAIModelDefaults.lessonInteractor.trimmingCharacters(in: .whitespacesAndNewlines)
        let reasoningEffort = OpenAIModelDefaults.lessonInteractorReasoningEffort

        guard let generatedLesson else {
            errorMessage = "Generate the lesson before chatting."
            return
        }

        guard isLessonAudioReady else { return }

        guard !trimmedMessage.isEmpty else {
            return
        }

        dismissKeyboard()
        let requestState = requestStateForTutorMessage(generatedLesson: generatedLesson)
        let translationAttemptIndex = requestState.phase == .translation ? activeTranslationSentence?.index : nil

        if !isRetry, trimmedMessage == draft.trimmingCharacters(in: .whitespacesAndNewlines) {
            draft = ""
            sessionStore.setDraft("", for: payload.id)
        }
        errorMessage = nil
        pendingRetryMessage = nil
        isSending = true
        appendInitialQuestionMessageIfNeeded(for: generatedLesson)
        if !isRetry {
            sessionStore.appendMessage(
                LessonChatMessage(lessonID: payload.id, role: .user, content: trimmedMessage)
            )
        }
        let chatHistory = sessionStore.messages(for: payload.id)

        let bgToken = BackgroundTaskGuard.begin(named: "SendLessonMessage")
        defer { bgToken.end() }

        do {
            let response = try await OpenAITutorService.sendLessonMessage(
                payload: payload,
                generatedLesson: generatedLesson,
                state: requestState,
                chatHistory: chatHistory,
                latestUserMessage: trimmedMessage,
                model: model,
                reasoningEffort: reasoningEffort,
                translationLookup: translationLookup
            )
            try sessionStore.apply(response: response, generatedLesson: generatedLesson)
            if let translationAttemptIndex {
                sessionStore.appendTranslationAttempt(
                    sentenceIndex: translationAttemptIndex,
                    answer: trimmedMessage,
                    lessonID: payload.id
                )
            }
            sessionStore.appendMessage(
                LessonChatMessage(lessonID: payload.id, role: .assistant, content: response.assistantText)
            )
            pendingRetryMessage = nil
        } catch {
            pendingRetryMessage = (text: trimmedMessage, lookup: translationLookup)
            let suspended = scenePhase != .active || BackgroundTaskGuard.isTransientSuspensionNetworkError(
                error,
                token: bgToken,
                wasBackgrounded: wasBackgrounded
            )
            if !suspended || isRetry {
                errorMessage = error.localizedDescription
            }
        }
        isSending = false
    }

    private func sendTranslationRequest(_ selection: String) {
        guard isLessonAudioReady, !isSending, !isRequestingTranslationQuiz else { return }
        let lookup = TranslationLookupMetadata(
            selectedText: selection.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceKind: "lesson",
            sourceID: payload.id,
            sourceSurface: expandedPanel?.lookupSurface ?? "lesson_chat",
            surroundingText: nil,
            visibleCourseLevel: payload.courseLevel.rawValue,
            createdAt: Date()
        )
        Task {
            await sendTutorMessage(
                translationRequestMessage(for: selection),
                translationLookup: lookup
            )
        }
    }

    private func requestTranslationQuizIfNeeded() async {
        guard shouldOfferTranslationQuiz, !isRequestingTranslationQuiz, !isSending else { return }
        guard let generatedLesson else { return }

        let model = OpenAIModelDefaults.lessonInteractor.trimmingCharacters(in: .whitespacesAndNewlines)
        let reasoningEffort = OpenAIModelDefaults.lessonInteractorReasoningEffort

        let latestUserMessage = "SYSTEM_UI_ACTION: start_translation_quiz"
        let syntheticHistory = sessionStore.messages(for: payload.id) + [
            LessonChatMessage(lessonID: payload.id, role: .user, content: latestUserMessage)
        ]

        isRequestingTranslationQuiz = true
        isSending = true
        errorMessage = nil
        let bgToken = BackgroundTaskGuard.begin(named: "RequestTranslationQuiz")
        defer {
            bgToken.end()
            isRequestingTranslationQuiz = false
            isSending = false
        }

        do {
            let response = try await OpenAITutorService.sendLessonMessage(
                payload: payload,
                generatedLesson: generatedLesson,
                state: lessonState,
                chatHistory: syntheticHistory,
                latestUserMessage: latestUserMessage,
                model: model,
                reasoningEffort: reasoningEffort
            )
            pendingTranslationQuizRetry = false
            try sessionStore.apply(response: response, generatedLesson: generatedLesson)
            sessionStore.appendMessage(
                LessonChatMessage(lessonID: payload.id, role: .assistant, content: response.assistantText)
            )
            if let quiz = response.translationQuiz,
               let firstSentence = quiz.sentencesEN.first {
                sessionStore.appendMessage(
                    LessonChatMessage(
                        lessonID: payload.id,
                        role: .assistant,
                        content: translationPromptText(
                            index: 0,
                            count: quiz.sentencesEN.count,
                            sentence: firstSentence
                        )
                    )
                )
            }
        } catch {
            let suspended = scenePhase != .active || BackgroundTaskGuard.isTransientSuspensionNetworkError(
                error,
                token: bgToken,
                wasBackgrounded: wasBackgrounded
            )
            if suspended {
                pendingTranslationQuizRetry = true
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadExistingAudio() {
        guard let audioURL = currentAudioURL else { return }
        audioPlayer.load(url: audioURL, metadata: .lessonDialogue(lessonNumber: lessonNumber))
    }
}

private enum LessonPanel: CaseIterable, Identifiable, Hashable {
    case dialogue
    case practice
    case menu

    var id: Self { self }

    var title: String {
        switch self {
        case .dialogue:
            return "Dialog"
        case .practice:
            return "Öva"
        case .menu:
            return "Meny"
        }
    }

    var keyTitle: String? {
        switch self {
        case .dialogue, .practice:
            return title
        case .menu:
            return nil
        }
    }

    var keyImage: String? {
        switch self {
        case .dialogue, .practice:
            return nil
        case .menu:
            return "ellipsis"
        }
    }

    var lookupSurface: String {
        switch self {
        case .dialogue:
            return "generated_dialogue"
        case .practice:
            return "lesson_practice_panel"
        case .menu:
            return "lesson_menu"
        }
    }
}

private struct LessonBackControlRow: View {
    let onBack: () -> Void

    var body: some View {
        HStack {
            LessonTopControlButton(
                systemImage: "arrow.left",
                isSelected: false,
                isFlashing: false,
                accessibilityLabel: "Tillbaka",
                action: onBack
            )
            .frame(width: 58)

            Spacer()
        }
    }
}

/// The lesson's top strip, in three groups read left to right: back out,
/// the panels that open on this page (Dialog, Öva, menu), and Tala, an
/// ivory key like the Ericofon it leads to, which leaves for the speaking
/// screen.
private struct LessonTopControlBar: View {
    @Binding var selection: LessonPanel?
    let shouldFlashDialogButton: Bool
    let areLessonControlsEnabled: Bool
    let isMenuEnabled: Bool
    let isSpeakEnabled: Bool
    let onSpeak: () -> Void
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            LessonTopControlButton(
                systemImage: "arrow.left",
                isSelected: false,
                isFlashing: false,
                isEnabled: true,
                accessibilityLabel: "Tillbaka",
                action: onBack
            )
            .frame(width: 40)

            ModuleDivider()

            HStack(spacing: 6) {
                ForEach(LessonPanel.allCases) { panel in
                    LessonTopControlButton(
                        title: panel.keyTitle,
                        systemImage: panel.keyImage,
                        isSelected: selection == panel,
                        isFlashing: areLessonControlsEnabled && panel == .dialogue && shouldFlashDialogButton,
                        isEnabled: panel == .menu ? isMenuEnabled : areLessonControlsEnabled,
                        accessibilityLabel: panel.title
                    ) {
                        withAnimation(.snappy(duration: 0.22)) {
                            selection = selection == panel ? nil : panel
                        }
                    }
                    .frame(width: panel == .menu ? 40 : nil)
                    .coachAnchor(.dialogueKey, when: panel == .dialogue)
                }
            }

            ModuleDivider()

            Button(action: onSpeak) {
                HStack(spacing: 5) {
                    Image(systemName: "phone.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text("TALA")
                        .font(RetroFont.label(12))
                        .tracking(0.8)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .buttonStyle(RetroKeyStyle(tint: .bone, cornerRadius: 5, edge: 3))
            .frame(width: 84, height: 38)
            .coachAnchor(.speakKey)
            .disabled(!isSpeakEnabled)
            .accessibilityLabel("Tala")
            .accessibilityHint("Öppnar talövningen")
        }
        // One module, like a week row or the tape deck: screws in the
        // corners, the three groups split by engraved dividers.
        .padding(.horizontal, 4)
        .retroRecess(cornerRadius: 10, padding: 10)
    }
}

/// Vertical line cut into a module between groups of keys.
private struct ModuleDivider: View {
    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(Color.black.opacity(0.8)).frame(width: 1)
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
        }
        .frame(height: 28)
    }
}

/// Low typewriter-height key for the lesson/practice top strip. Selected keys
/// latch down in the accent.
struct LessonTopControlButton: View {
    let title: String?
    let systemImage: String?
    let isSelected: Bool
    let isFlashing: Bool
    let isEnabled: Bool
    let accessibilityLabel: String
    let action: () -> Void

    init(
        title: String? = nil,
        systemImage: String? = nil,
        isSelected: Bool,
        isFlashing: Bool,
        isEnabled: Bool = true,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.isFlashing = isFlashing
        self.isEnabled = isEnabled
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            RetroKeyLabel(title: title, systemImage: systemImage, titleSize: 12, imageSize: 15)
        }
        .buttonStyle(RetroKeyStyle(tint: isSelected ? .accent : .graphite, isLatched: isSelected, cornerRadius: 5, edge: 3))
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .overlay {
            if isFlashing, !isSelected {
                TimelineView(.animation) { context in
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(Retro.amber.opacity(0.25 + 0.6 * flashIntensity(at: context.date)), lineWidth: 2)
                        .padding(.bottom, 3)
                }
                .allowsHitTesting(false)
            }
        }
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func flashIntensity(at date: Date) -> Double {
        let period = 1.3
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        return phase < 0.5 ? phase * 2 : (1 - phase) * 2
    }
}

/// Tape-head strip for the lesson audio: a window onto the cassette reels, a
/// 5-second rewind key, the amber time readout over an LED progress strip,
/// and the play key.
private struct LessonInlineAudioPlayer: View {
    @ObservedObject var audioPlayer: AudioPlayerController
    let availability: LessonAudioAvailability
    /// When the audio request went in flight, for the loading strip.
    let loadStartedAt: Date?
    let expectedLoad: TimeInterval
    let cassetteLabel: String
    let onGenerateOrRetry: () -> Void

    private var fileURL: URL? {
        guard case .ready(let url, _) = availability else { return nil }
        return url
    }

    private var hasAudio: Bool {
        fileURL != nil
    }

    private var progress: Double {
        guard audioPlayer.duration > 0 else { return 0 }
        return min(max(audioPlayer.currentTime / audioPlayer.duration, 0), 1)
    }

    var body: some View {
        HStack(spacing: 10) {
            CassetteReelWindow(isPlaying: audioPlayer.isPlaying, width: 104)

            Button {
                audioPlayer.seek(to: max(audioPlayer.currentTime - 5, 0))
            } label: {
                Image(systemName: "gobackward.5")
                    .font(.system(size: 18.4, weight: .semibold))
            }
            .buttonStyle(RetroKeyStyle(tint: .graphite, cornerRadius: 5, edge: 3))
            .frame(width: 40, height: 48)
            .disabled(!hasAudio)
            .accessibilityLabel("Spola tillbaka 5 sekunder")

            VStack(alignment: .leading, spacing: 7) {
                readout
                if hasAudio {
                    progressStrip
                } else if availability.isInFlight, availability != .downloading, let loadStartedAt {
                    EstimatedLoadStrip(startedAt: loadStartedAt, expected: expectedLoad, segments: 16)
                        .padding(.vertical, 6)
                } else if !availability.isInFlight {
                    Button(action: onGenerateOrRetry) {
                        Text(recoveryActionTitle)
                            .font(RetroFont.label(10))
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(RetroKeyStyle(tint: .graphite, cornerRadius: 4, edge: 2))
                    .frame(height: 24)
                    .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                audioPlayer.togglePlayback()
            } label: {
                Image(systemName: audioPlayer.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .heavy))
            }
            .buttonStyle(RetroKeyStyle(tint: .accent, isLatched: audioPlayer.isPlaying, cornerRadius: 6, edge: 4))
            .frame(width: 50, height: 48)
            .disabled(!hasAudio)
            .accessibilityLabel(audioPlayer.isPlaying ? "Pausa ljudet" : "Spela ljudet")
        }
        .retroRecess(cornerRadius: 10, padding: 10)
    }

    private var readout: some View {
        HStack(spacing: 6) {
            if hasAudio {
                Text("\(audioPlayer.currentTime.lessonClockText) / \(audioPlayer.duration.lessonClockText)")
            } else if availability.isInFlight, availability != .downloading, let loadStartedAt {
                TimelineView(.periodic(from: loadStartedAt, by: 0.5)) { context in
                    let remaining = EstimatedLoadStrip.remainingSeconds(
                        elapsed: context.date.timeIntervalSince(loadStartedAt),
                        expected: expectedLoad
                    )
                    let label = availability == .queued ? "LJUDET KÖAS" : "SPELAR IN"
                    Text(remaining.map { "\(label) · CA \($0) S" } ?? "\(label) · NÄSTAN KLART")
                }
            } else {
                if availability.isInFlight {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Retro.amber)
                }
                Text(statusText)
            }
        }
        .font(RetroFont.digits(13))
        .foregroundStyle(Retro.amber)
        .shadow(color: Retro.amber.opacity(0.6), radius: 3)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private var progressStrip: some View {
        SegmentProgressBar(progress: progress, segments: 16, height: 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .overlay {
                GeometryReader { proxy in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let fraction = min(max(value.location.x / max(proxy.size.width, 1), 0), 1)
                                    audioPlayer.beginScrubbing()
                                    audioPlayer.scrub(to: fraction * audioPlayer.duration)
                                }
                                .onEnded { _ in
                                    audioPlayer.endScrubbing()
                                }
                        )
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Ljudposition")
            .accessibilityValue("\(audioPlayer.currentTime.lessonClockText) av \(audioPlayer.duration.lessonClockText)")
    }

    private var statusText: String {
        switch availability {
        case .queued:
            return "LJUDET KÖAS…"
        case .generating:
            return "SPELAR IN…"
        case .downloading:
            return "HÄMTAR LJUD…"
        case .failed:
            return "LJUDFEL"
        case .missing, .ready:
            return "INGET LJUD"
        }
    }

    private var recoveryActionTitle: String {
        if case .failed = availability { return "FÖRSÖK IGEN" }
        return "SKAPA LJUD"
    }
}

private struct LessonExpandedPanel: View {
    let panel: LessonPanel
    let payload: LessonPayload
    let generatedLesson: GeneratedLesson
    let lessonState: LessonState
    @Binding var dialogueScrollOffsetY: CGFloat
    let dialogueTranslations: [String]?
    let questionTranslations: [String]?
    let isLoadingDialogueTranslations: Bool
    let isGeneratingLesson: Bool
    let audioAvailability: LessonAudioAvailability
    let isSending: Bool
    let isRequestingTranslationQuiz: Bool
    let onRequestDialogueTranslations: () -> Void
    let onRegenerate: () -> Void
    let onRegenerateAudio: () -> Void
    let onResetProgress: () -> Void
    let onMarkComplete: () -> Void
    let onTranslateSelection: (String) -> Void

    @State private var showPracticeQuestionsEN = false

    var body: some View {
        switch panel {
        case .dialogue:
            DialoguePaperView(
                lines: generatedLesson.dialogue,
                translations: dialogueTranslations,
                isLoadingTranslations: isLoadingDialogueTranslations,
                scrollOffsetY: $dialogueScrollOffsetY,
                onRequestTranslations: onRequestDialogueTranslations,
                onTranslateSelection: onTranslateSelection
            )
            .frame(maxHeight: .infinity)
        case .practice:
            PaperSheet {
                practiceContent
            }
        case .menu:
            menuContent
        }
    }

    private var practiceContent: some View {
        let showTranslation = (lessonState.phase == .translation || lessonState.phase == .completed)
            && lessonState.translationQuiz != nil
        return VStack(alignment: .leading, spacing: 16) {
            if showTranslation, let quiz = lessonState.translationQuiz {
                VStack(alignment: .leading, spacing: 8) {
                    PaperCaption(text: "Översätt")
                    TranslatableTextView(
                        text: translationText(quiz),
                        textColor: Retro.uiInk,
                        font: RetroFont.readingUIFont(),
                        onTranslateSelection: onTranslateSelection
                    )
                }
            } else if isRequestingTranslationQuiz {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(Retro.ink)
                    Text("Förbereder översättningen…")
                        .font(RetroFont.reading(.subheadline))
                        .foregroundStyle(Retro.inkSoft)
                }
            }

            if !showTranslation {
                let hasQuestionEN = questionTranslations?.count == generatedLesson.comprehensionQuestions.count
                    && !generatedLesson.comprehensionQuestions.isEmpty
                let showingEN = showPracticeQuestionsEN && hasQuestionEN
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center) {
                        PaperCaption(text: "Frågor")
                        Spacer(minLength: 0)
                        InlineENPad(isActive: showingEN, isReady: hasQuestionEN) {
                            if !hasQuestionEN {
                                onRequestDialogueTranslations()
                            }
                            showPracticeQuestionsEN.toggle()
                        }
                    }
                    Group {
                        if showingEN, let questionTranslations {
                            Text(comprehensionTranslationText(questionTranslations))
                                .font(RetroFont.reading())
                                .foregroundStyle(Color(red: 0.30, green: 0.18, blue: 0.10))
                                .lineSpacing(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        } else {
                            TranslatableTextView(
                                text: comprehensionText,
                                textColor: Retro.uiInk,
                                font: RetroFont.readingUIFont(),
                                onTranslateSelection: onTranslateSelection
                            )
                        }
                    }
                    .modifier(QuestionTranslationHighlight(isActive: showingEN))
                }
            }
        }
    }

    private var comprehensionText: String {
        generatedLesson.comprehensionQuestions
            .enumerated()
            .map { index, question in "\(index + 1). \(question.questionSV)" }
            .joined(separator: "\n")
    }

    private func comprehensionTranslationText(_ translations: [String]) -> String {
        translations
            .enumerated()
            .map { index, text in "\(index + 1). \(text)" }
            .joined(separator: "\n")
    }

    private func translationText(_ quiz: TranslationQuiz) -> String {
        guard !quiz.sentencesEN.isEmpty else { return "" }
        let index = min(max(lessonState.currentTranslationIndex ?? 0, 0), quiz.sentencesEN.count - 1)
        return "\(index + 1)/\(quiz.sentencesEN.count). \(quiz.sentencesEN[index])"
    }

    private var menuContent: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: onRegenerate) {
                    RetroKeyLabel(title: "Ny dialog", systemImage: "arrow.triangle.2.circlepath", subtitle: "Skapa en ny", titleSize: 14)
                }
                .buttonStyle(RetroKeyStyle(tint: .graphite))
                .disabled(isGeneratingLesson)

                Button(action: onMarkComplete) {
                    RetroKeyLabel(
                        title: "Klar",
                        systemImage: lessonState.isCompleted ? "checkmark.seal.fill" : "checkmark",
                        subtitle: lessonState.isCompleted ? "Lektionen är klar" : "Markera som klar",
                        titleSize: 14
                    )
                }
                .buttonStyle(RetroKeyStyle(tint: .olive, isLatched: lessonState.isCompleted))
                .disabled(lessonState.isCompleted)
            }
            .frame(height: 96)

            Button(role: .destructive, action: onResetProgress) {
                RetroKeyLabel(title: "Nollställ", systemImage: "arrow.counterclockwise", subtitle: "Börja om lektionen", titleSize: 13)
            }
            .buttonStyle(RetroKeyStyle(tint: .dark))
            .frame(height: 80)
            .disabled(isSending || isGeneratingLesson)

            if !audioAvailability.isReady {
                Button(action: onRegenerateAudio) {
                    RetroKeyLabel(title: audioActionTitle, systemImage: "waveform", titleSize: 12)
                }
                .buttonStyle(RetroKeyStyle(tint: .bone))
                .frame(height: 50)
                .disabled(audioAvailability.isInFlight || isGeneratingLesson)
            }
        }
        .retroPanel(cornerRadius: 14, padding: 12)
    }

    private var audioActionTitle: String {
        switch audioAvailability {
        case .failed:
            return "Försök skapa ljud igen"
        case .missing:
            return "Skapa ljud"
        case .queued, .generating:
            return "Skapar ljud…"
        case .downloading:
            return "Hämtar ljud…"
        case .ready:
            return "Ljudet är klart"
        }
    }
}

/// Paper background for a chat timeline. Learning text stays undecorated.
/// Chat paper that always reaches the bottom bar: it fills the visible
/// scroll area and runs on under the bar, so no wood shows at the end.
struct PaperChatSurface: ViewModifier {
    var visibleHeight: CGFloat = 0
    private let tail: CGFloat = 40

    func body(content: Content) -> some View {
        PaperSheet(minHeight: visibleHeight + tail) {
            content
                .padding(.bottom, tail)
        }
        .padding(.bottom, -tail)
    }
}

extension ScrollView {
    /// Reports the scroll view's own height. Its frame already stops at the
    /// bottom bar, so the reported bottom inset is not subtracted.
    func onVisibleHeightChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.containerSize.height
        } action: { _, height in
            action(height)
        }
    }
}

private struct LessonAssistantOpening: View {
    let firstQuestion: GeneratedQuestion?
    let firstQuestionTranslation: String?
    let onRequestTranslations: () -> Void
    let onTranslateSelection: (String) -> Void

    @State private var showEnglish = false

    private var isShowingEN: Bool {
        showEnglish && firstQuestionTranslation != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PaperCaption(text: "Läraren")
            TranslatableTextView(
                text: "Lyssna på lektionens ljud och svara sedan på förståelsefrågorna här. Du kan också fråga om ord eller grammatik från dialogen.",
                textColor: Retro.uiInk,
                font: RetroFont.readingUIFont(),
                onTranslateSelection: onTranslateSelection
            )

            if let firstQuestion {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .center) {
                        Text("Fråga 1:")
                            .font(RetroFont.reading(weight: .bold))
                            .foregroundStyle(Retro.ink)
                        Spacer(minLength: 0)
                        InlineENPad(isActive: isShowingEN, isReady: firstQuestionTranslation != nil) {
                            if firstQuestionTranslation == nil {
                                onRequestTranslations()
                            }
                            showEnglish.toggle()
                        }
                    }

                    Group {
                        if isShowingEN, let translation = firstQuestionTranslation {
                            Text(translation)
                                .font(RetroFont.reading(weight: .bold))
                                .foregroundStyle(Color(red: 0.30, green: 0.18, blue: 0.10))
                                .lineSpacing(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        } else {
                            TranslatableTextView(
                                text: firstQuestion.questionSV,
                                textColor: Retro.uiInk,
                                font: RetroFont.readingUIFont(weight: .bold),
                                onTranslateSelection: onTranslateSelection
                            )
                        }
                    }
                    .modifier(QuestionTranslationHighlight(isActive: isShowingEN))
                }
                .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension String {
    func lessonChatAttributedString(color: UIColor, alignment: NSTextAlignment) -> NSAttributedString {
        let text = withPromptsOnOwnLine()
        let baseFont = RetroFont.readingUIFont()
        let boldFont = RetroFont.readingUIFont(weight: .bold)
        let italicFont = lessonChatItalicFont(baseFont)
        let boldItalicFont = lessonChatItalicFont(boldFont)
        let italicMarkers = Set(Self.inlineItalics.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
            .flatMap { [$0.lowerBound, text.index(before: $0.upperBound)] })
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineSpacing = 2
        let result = NSMutableAttributedString()
        var index = text.startIndex
        var isBold = false
        var isItalic = false

        while index < text.endIndex {
            if text[index...].hasPrefix("**") {
                isBold.toggle()
                index = text.index(index, offsetBy: 2)
                continue
            }
            if italicMarkers.contains(index) {
                isItalic.toggle()
                index = text.index(after: index)
                continue
            }

            let nextIndex = text.index(after: index)
            let font = isItalic ? (isBold ? boldItalicFont : italicFont) : (isBold ? boldFont : baseFont)
            result.append(
                NSAttributedString(
                    string: String(text[index]),
                    attributes: [
                        .font: font,
                        .foregroundColor: color,
                        .paragraphStyle: paragraph
                    ]
                )
            )
            index = nextIndex
        }

        return result
    }

    private func lessonChatItalicFont(_ font: UIFont) -> UIFont {
        let traits = font.fontDescriptor.symbolicTraits.union(.traitItalic)
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    // Match paired single asterisks on the same line, leaving bold and stray asterisks alone.
    private static let inlineItalics = try! NSRegularExpression(
        pattern: #"(?<![\\*])\*(?![\s*])[^*\r\n]*?(?<![\\\s])\*(?!\*)"#
    )

    /// Starts each "Fråga N:" / "Översätt N/M:" prompt on its own line with a
    /// bold label. Display only: stored messages keep their original text.
    private func withPromptsOnOwnLine() -> String {
        let range = NSRange(startIndex..., in: self)
        let separated = Self.promptLabel.stringByReplacingMatches(in: self, range: range, withTemplate: "\n\n**$1**\n")
        return String(separated.drop { $0.isNewline })
    }

    private static let promptLabel = try! NSRegularExpression(
        pattern: #"\s*(?:\*\*)?((?:Fråga \d+|Översätt \d+/\d+):)(?:\*\*)?[ \t]*"#
    )
}

/// Lesson chat stages, shown as headings on the paper. Detected from the
/// prompts the app itself posts when a stage starts.
enum LessonChatStage: Int, Comparable {
    case opening
    case questions
    case discussion
    case translation

    static let discussionPrompt = "Läs dialogen en gång till. Fråga om ord, uttryck eller något som är oklart."

    init?(tutorMessage content: String) {
        if content.range(of: #"Översätt \d+/\d+:"#, options: .regularExpression) != nil {
            self = .translation
        } else if content == Self.discussionPrompt {
            self = .discussion
        } else if content.range(of: #"Fråga \d+:"#, options: .regularExpression) != nil {
            self = .questions
        } else {
            return nil
        }
    }

    var title: String {
        switch self {
        case .opening: return ""
        case .questions: return "Lyssna och svara"
        case .discussion: return "Samtal om dialogen"
        case .translation: return "Översätt"
        }
    }

    static func < (lhs: LessonChatStage, rhs: LessonChatStage) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Bold stage title ruled across the paper.
struct LessonStageHeading: View {
    let stage: LessonChatStage

    var body: some View {
        HStack(spacing: 10) {
            rule
            Text(stage.title.uppercased())
                .font(RetroFont.label(13))
                .tracking(1.6)
                .foregroundStyle(Retro.ink)
                .fixedSize()
            rule
        }
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var rule: some View {
        Rectangle()
            .fill(Retro.ink.opacity(0.3))
            .frame(height: 1)
    }
}

/// One chat turn printed on the paper: tutor left in brown ink, learner
/// right in orange ink, each with a small caption.
struct LessonChatMessageRow: View {
    let message: LessonChatMessage
    var questionTranslations: [String]? = nil
    var onRequestTranslations: (() -> Void)? = nil
    let onTranslateSelection: ((String) -> Void)?

    @State private var showQuestionEN = false

    private var isUser: Bool {
        message.role == .user
    }

    var body: some View {
        HStack(alignment: .bottom) {
            if isUser {
                Spacer(minLength: 40)
            }

            VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                PaperCaption(text: isUser ? "Du" : "Läraren", color: isUser ? Retro.inkAccent.opacity(0.8) : Retro.inkSoft)
                if !isUser, let split = splitComprehensionQuestionBlock(in: message.content) {
                    assistantMessageWithQuestion(split)
                } else {
                    TranslatableTextView(
                        attributedText: message.content.lessonChatAttributedString(
                            color: isUser ? Retro.uiInkAccent : Retro.uiInk,
                            alignment: isUser ? .right : .natural
                        ),
                        fillsAvailableWidth: !isUser,
                        onTranslateSelection: onTranslateSelection
                    )
                }
            }

            if !isUser {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }

    @ViewBuilder
    private func assistantMessageWithQuestion(_ split: SplitComprehensionQuestion) -> some View {
        let translated = questionTranslation(at: split.questionIndex)
        let isShowingEN = showQuestionEN && translated != nil

        VStack(alignment: .leading, spacing: 0) {
            if !split.leadingText.isEmpty {
                TranslatableTextView(
                    attributedText: split.leadingText.lessonChatAttributedString(
                        color: Retro.uiInk,
                        alignment: .natural
                    ),
                    fillsAvailableWidth: true,
                    onTranslateSelection: onTranslateSelection
                )
                .padding(.bottom, 12)
            }

            HStack(alignment: .center) {
                Text(split.label)
                    .font(RetroFont.reading(weight: .bold))
                    .foregroundStyle(Retro.ink)
                Spacer(minLength: 0)
                InlineENPad(isActive: isShowingEN, isReady: translated != nil) {
                    if translated == nil {
                        onRequestTranslations?()
                    }
                    showQuestionEN.toggle()
                }
            }
            .padding(.bottom, 3)

            Group {
                if isShowingEN, let translated {
                    Text(translated)
                        .font(RetroFont.reading(weight: .bold))
                        .foregroundStyle(Color(red: 0.30, green: 0.18, blue: 0.10))
                        .lineSpacing(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                } else {
                    TranslatableTextView(
                        attributedText: split.questionText.lessonChatAttributedString(
                            color: Retro.uiInk,
                            alignment: .natural
                        ),
                        fillsAvailableWidth: true,
                        onTranslateSelection: onTranslateSelection
                    )
                }
            }
            .modifier(QuestionTranslationHighlight(isActive: isShowingEN))

            if !split.trailingText.isEmpty {
                TranslatableTextView(
                    attributedText: split.trailingText.lessonChatAttributedString(
                        color: Retro.uiInk,
                        alignment: .natural
                    ),
                    fillsAvailableWidth: true,
                    onTranslateSelection: onTranslateSelection
                )
                .padding(.top, 10)
            }
        }
    }

    private func questionTranslation(at index: Int) -> String? {
        guard let questionTranslations, index >= 0, index < questionTranslations.count else { return nil }
        return questionTranslations[index]
    }
}

private struct SplitComprehensionQuestion {
    let leadingText: String
    let label: String
    let questionIndex: Int
    let questionText: String
    let trailingText: String
}

/// Splits an assistant message containing `Fråga N:` so the header line can carry
/// the inline `EN` pad while the question body toggles SV <-> EN cleanly.
private func splitComprehensionQuestionBlock(in content: String) -> SplitComprehensionQuestion? {
    let regex = try! NSRegularExpression(
        pattern: #"(?:\*\*)?(Fråga (\d+):)(?:\*\*)?[ \t\r\n]*"#
    )
    let nsRange = NSRange(content.startIndex..., in: content)
    guard let match = regex.firstMatch(in: content, range: nsRange),
          let fullRange = Range(match.range, in: content),
          let labelRange = Range(match.range(at: 1), in: content),
          let numberRange = Range(match.range(at: 2), in: content),
          let number = Int(content[numberRange]),
          number >= 1 else {
        return nil
    }
    let leading = content[..<fullRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    let afterLabel = content[fullRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    guard !afterLabel.isEmpty else { return nil }

    // If a blank line follows the question, keep anything after it as trailing text.
    let questionBody: String
    let trailing: String
    if let breakRange = afterLabel.range(of: "\n\n") {
        questionBody = String(afterLabel[..<breakRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        trailing = String(afterLabel[breakRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    } else {
        questionBody = afterLabel
        trailing = ""
    }
    return SplitComprehensionQuestion(
        leadingText: leading,
        label: String(content[labelRange]),
        questionIndex: number - 1,
        questionText: questionBody,
        trailingText: trailing
    )
}

/// Keyboard strip: paper entry slot, orange send key, olive NÄSTA key.
struct LessonChatInputBar: View {
    @Binding var draft: String
    let isSending: Bool
    let isEnabled: Bool
    let canAdvanceLessonStep: Bool
    let nextStepAccessibilityLabel: String
    var canGoBackLessonStep: Bool = false
    var previousStepAccessibilityLabel: String = "Föregående steg"
    var isFocused: FocusState<Bool>.Binding
    let onNextQuestion: () -> Void
    var onPreviousStep: (() -> Void)? = nil
    let onSend: () -> Void

    @State private var isNextPressed = false
    @State private var isBackPopupPresented = false

    private var hasDraftText: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canSend: Bool {
        isEnabled && !isSending && hasDraftText
    }

    private var canTapNextQuestion: Bool {
        isEnabled && !isSending && canAdvanceLessonStep && !hasDraftText
    }

    private var canTriggerBackMenu: Bool {
        isEnabled && !isSending && canGoBackLessonStep && onPreviousStep != nil
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("", text: $draft, prompt: Text("Skriv här…").foregroundStyle(Retro.inkSoft), axis: .vertical)
                .font(RetroFont.reading())
                .foregroundStyle(Retro.ink)
                .tint(Retro.inkAccent)
                .lineLimit(1...4)
                .focused(isFocused)
                .disabled(isSending || !isEnabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .frame(minHeight: 50)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Retro.paper))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Retro.brassDark, lineWidth: 1.5))
                // Keys stand on a 4pt side wall; lift the field so its edges
                // line up with the key caps when they are up.
                .padding(.bottom, 4)

            Button(action: onSend) {
                if isSending {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Retro.paper)
                } else {
                    // Return mark, like the enter key on a terminal: drawn,
                    // not typed, so it fills the cap and sits centred.
                    ReturnKeyMark()
                        .stroke(style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                        .frame(width: 21.6, height: 21.6)
                        .offset(y: -1.5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .buttonStyle(RetroKeyStyle(tint: .accent))
            .frame(width: 52, height: 54)
            .disabled(!canSend)
            .accessibilityLabel("Skicka")

            nextStepKey
                .coachAnchor(.nextKey, when: onPreviousStep != nil)
        }
        .onChange(of: canTriggerBackMenu) { _, canTrigger in
            if !canTrigger {
                isBackPopupPresented = false
            }
        }
    }

    @ViewBuilder
    private var nextStepKey: some View {
        if let onPreviousStep {
            RetroKeyBody(
                tint: .olive,
                isDown: isNextPressed,
                isVisuallyEnabled: canTapNextQuestion,
                label: RetroKeyLabel(title: "Nästa", titleSize: 11)
            )
            .frame(width: 66, height: 54)
            .contentShape(Rectangle())
            .onTapGesture {
                if isBackPopupPresented {
                    isBackPopupPresented = false
                    return
                }
                guard canTapNextQuestion else { return }
                onNextQuestion()
            }
            .onLongPressGesture(
                minimumDuration: 0.4,
                pressing: { pressing in
                    isNextPressed = pressing && (canTapNextQuestion || canTriggerBackMenu)
                },
                perform: {
                    guard canTriggerBackMenu else { return }
                    isNextPressed = false
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    isBackPopupPresented = true
                }
            )
            .popover(
                isPresented: $isBackPopupPresented,
                attachmentAnchor: .rect(.bounds),
                arrowEdge: .bottom
            ) {
                Button {
                    isBackPopupPresented = false
                    onPreviousStep()
                } label: {
                    RetroKeyLabel(title: "Tillbaka", systemImage: "arrow.uturn.backward", titleSize: 11, imageSize: 12)
                        .padding(.horizontal, 12)
                }
                .buttonStyle(RetroKeyStyle(tint: .graphite, cornerRadius: 7, edge: 3))
                .frame(height: 44)
                .fixedSize(horizontal: true, vertical: false)
                .padding(8)
                .accessibilityLabel(previousStepAccessibilityLabel)
                .presentationCompactAdaptation(.popover)
                .presentationBackground(Retro.faceplate)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(nextStepAccessibilityLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: Text(previousStepAccessibilityLabel)) {
                guard canTriggerBackMenu else { return }
                onPreviousStep()
            }
        } else {
            Button(action: onNextQuestion) {
                RetroKeyLabel(title: "Nästa", titleSize: 11)
            }
            .buttonStyle(RetroKeyStyle(tint: .olive))
            .frame(width: 66, height: 54)
            .disabled(!canTapNextQuestion)
            .accessibilityLabel(nextStepAccessibilityLabel)
        }
    }
}

/// Enter-key arrow: a tall stem down the right, a foot running left, and an
/// open arrowhead, balanced around the middle of its frame.
private struct ReturnKeyMark: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let stemX = rect.minX + w * 0.84
        let footY = rect.minY + h * 0.66
        let tipX = rect.minX + w * 0.1
        let head = h * 0.22
        var path = Path()
        path.move(to: CGPoint(x: stemX, y: rect.minY + h * 0.15))
        path.addLine(to: CGPoint(x: stemX, y: footY))
        path.addLine(to: CGPoint(x: tipX, y: footY))
        path.move(to: CGPoint(x: tipX + head, y: footY - head))
        path.addLine(to: CGPoint(x: tipX, y: footY))
        path.addLine(to: CGPoint(x: tipX + head, y: footY + head))
        return path
    }
}

struct LessonTypingIndicatorRow: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PaperCaption(text: "Läraren")
            TimelineView(.animation(minimumInterval: 0.22, paused: false)) { context in
                let phase = Int(context.date.timeIntervalSinceReferenceDate * 4.5) % 3

                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(Retro.ink)
                            .frame(width: 7, height: 7)
                            .opacity(index == phase ? 0.9 : 0.25)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Läraren skriver")
    }
}

private extension TimeInterval {
    var lessonClockText: String {
        let seconds = Int(self)
        let minutesPart = seconds / 60
        let secondsPart = seconds % 60
        return String(format: "%02d:%02d", minutesPart, secondsPart)
    }
}

#Preview {
    LessonsHomeView()
}

// MARK: - Edge swipe back

/// Screens hide the navigation bar for their own chrome, which also turns
/// off the system's edge swipe back. Keep that swipe working whenever there
/// is a screen to go back to.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}
