import Combine
import Foundation

/// What the server already has generated with its current setup (`GET /lessons/ready`):
/// shared lesson texts in full, audio and speaking plans as flags only.
struct ReadyLessonList: Decodable {
    struct Lesson: Decodable {
        let lessonID: String
        let audioReady: Bool
        let generatedLesson: GeneratedLesson

        enum CodingKeys: String, CodingKey {
            case lessonID = "lesson_id"
            case audioReady = "audio_ready"
            case generatedLesson = "generated_lesson"
        }
    }

    let lessons: [Lesson]
    let speakingPlanLessonIDs: [String]

    enum CodingKeys: String, CodingKey {
        case lessons
        case speakingPlanLessonIDs = "speaking_plan_lesson_ids"
    }
}

/// Keeps the server's ready list on the phone, so those lessons open at once, also offline.
@MainActor
final class ReadyLessonStore: ObservableObject {
    private var lessonsByID: [String: ReadyLessonList.Lesson] = [:]
    private var speakingPlanLessonIDs: Set<String> = []
    private var hasList = false
    private var isRefreshing = false

    init() {
        if let data = try? Data(contentsOf: Self.cacheURL),
           let list = try? BackendClient.shared.decodeReadyLessons(from: data) {
            apply(list)
        }
    }

    func lesson(for lessonID: String) -> ReadyLessonList.Lesson? {
        lessonsByID[lessonID]
    }

    func hasSpeakingPlan(for lessonID: String) -> Bool {
        speakingPlanLessonIDs.contains(lessonID)
    }

    /// An unchanged list costs a 304. A failure keeps the last good copy.
    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let cachedETag = hasList ? UserDefaults.standard.string(forKey: Self.etagKey) : nil
        do {
            guard let download = try await BackendClient.shared.readyLessons(etag: cachedETag) else { return }
            apply(try BackendClient.shared.decodeReadyLessons(from: download.data))
            // Without the ETag a failed write is downloaded again instead of trusted.
            UserDefaults.standard.removeObject(forKey: Self.etagKey)
            try FileManager.default.createDirectory(
                at: Self.cacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try download.data.write(to: Self.cacheURL, options: .atomic)
            UserDefaults.standard.set(download.etag, forKey: Self.etagKey)
        } catch {
            // Lessons still open through the per-lesson check.
        }
    }

    private func apply(_ list: ReadyLessonList) {
        lessonsByID = Dictionary(list.lessons.map { ($0.lessonID, $0) }, uniquingKeysWith: { first, _ in first })
        speakingPlanLessonIDs = Set(list.speakingPlanLessonIDs)
        hasList = true
    }

    private static let etagKey = "ready_lessons_etag"

    private static var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ready_lessons.json")
    }
}
