import Combine
import Foundation

struct CurriculumResource: Codable {
    let schemaVersion: Int
    let generatedFrom: String
    let lessonCount: Int
    let lessons: [LessonPayload]
}

@MainActor
final class CurriculumStore: ObservableObject {
    @Published private(set) var lessons: [LessonPayload] = []
    @Published private(set) var errorMessage: String?

    /// The lesson path, derived once from the curriculum, which is fixed
    /// after loading.
    private(set) var pathWeeks: [LessonPathWeek] = []
    /// Lesson and week numbers restart at 1 for each course level.
    private(set) var lessonNumbers: [String: Int] = [:]
    private(set) var weekNumbers: [String: Int] = [:]

    private var lessonsByID: [String: LessonPayload] = [:]

    /// True while the first backend fetch is running and no cached copy
    /// exists yet, so the path can show a loading line instead of an error.
    @Published private(set) var isLoading = false

    private var isRefreshing = false

    init() {
        if let data = try? Data(contentsOf: Self.cacheURL),
           let resource = try? Self.decodeResource(from: data) {
            apply(resource)
        }
    }

    /// Fetches the curriculum from the backend, which serves the lesson
    /// briefs in `Materials/Lessons`. The last good copy is cached on disk
    /// with its ETag, so an unchanged curriculum costs a 304 and the path
    /// still works offline.
    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        isLoading = lessons.isEmpty
        defer {
            isRefreshing = false
            isLoading = false
        }

        let cachedETag = lessons.isEmpty ? nil : UserDefaults.standard.string(forKey: Self.etagKey)
        do {
            guard let download = try await BackendClient.shared.curriculum(etag: cachedETag) else {
                return
            }
            let resource = try Self.decodeResource(from: download.data)
            apply(resource)
            try? FileManager.default.createDirectory(
                at: Self.cacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try download.data.write(to: Self.cacheURL, options: .atomic)
            UserDefaults.standard.set(download.etag, forKey: Self.etagKey)
        } catch {
            if lessons.isEmpty {
                errorMessage = "Kunde inte hämta lektionerna. \(error.localizedDescription)"
            }
        }
    }

    var availableLevels: [LessonLevel] {
        LessonLevel.allCases.filter { level in
            lessons.contains { $0.courseLevel == level }
        }
    }

    func stages(for level: LessonLevel) -> [Int] {
        uniqueSorted(lessons.filter { $0.courseLevel == level }.map { $0.coursePosition.stage })
    }

    func weeks(level: LessonLevel, stage: Int) -> [Int] {
        uniqueSorted(
            lessons
                .filter { $0.courseLevel == level && $0.coursePosition.stage == stage }
                .map { $0.coursePosition.week }
        )
    }

    func days(level: LessonLevel, stage: Int, week: Int) -> [LessonPayload] {
        lessons
            .filter {
                $0.courseLevel == level &&
                $0.coursePosition.stage == stage &&
                $0.coursePosition.week == week
            }
            .sorted { $0.coursePosition.day < $1.coursePosition.day }
    }

    func lesson(id: String) -> LessonPayload? {
        lessonsByID[id]
    }

    func firstIncompleteLesson(level: LessonLevel, sessionStore: LessonSessionStore) -> LessonPayload? {
        lessons
            .filter { $0.courseLevel == level }
            .sorted(by: lessonOrder)
            .first { !sessionStore.state(for: $0.id).isCompleted }
    }

    private func apply(_ resource: CurriculumResource) {
        lessons = resource.lessons.sorted(by: lessonOrder)
        lessonsByID = Dictionary(uniqueKeysWithValues: lessons.map { ($0.id, $0) })
        pathWeeks = LessonPathWeek.makeWeeks(from: lessons)
        lessonNumbers = Self.levelNumbers(for: lessons, id: \.id, level: \.courseLevel)
        weekNumbers = Self.levelNumbers(for: pathWeeks, id: \.id, level: \.level)
        errorMessage = nil
    }

    private static func levelNumbers<Item>(
        for items: [Item],
        id: KeyPath<Item, String>,
        level: KeyPath<Item, LessonLevel>
    ) -> [String: Int] {
        var numbers: [String: Int] = [:]
        var counters: [LessonLevel: Int] = [:]
        for item in items {
            let next = (counters[item[keyPath: level]] ?? 0) + 1
            counters[item[keyPath: level]] = next
            numbers[item[keyPath: id]] = next
        }
        return numbers
    }

    private func uniqueSorted(_ values: [Int]) -> [Int] {
        Array(Set(values)).sorted()
    }

    private func lessonOrder(_ lhs: LessonPayload, _ rhs: LessonPayload) -> Bool {
        if lhs.courseLevel.sortOrder != rhs.courseLevel.sortOrder {
            return lhs.courseLevel.sortOrder < rhs.courseLevel.sortOrder
        }
        if lhs.coursePosition.stage != rhs.coursePosition.stage {
            return lhs.coursePosition.stage < rhs.coursePosition.stage
        }
        if lhs.coursePosition.week != rhs.coursePosition.week {
            return lhs.coursePosition.week < rhs.coursePosition.week
        }
        return lhs.coursePosition.day < rhs.coursePosition.day
    }

    private static let etagKey = "curriculum_etag"

    private static var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("curriculum.json")
    }

    static func decodeResource(from data: Data) throws -> CurriculumResource {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let resource = try decoder.decode(CurriculumResource.self, from: data)

        guard resource.lessonCount == resource.lessons.count else {
            throw CurriculumStoreError.lessonCountMismatch(expected: resource.lessonCount, actual: resource.lessons.count)
        }
        let duplicateIDs = Dictionary(grouping: resource.lessons, by: \.id)
            .filter { $0.value.count > 1 }
            .map(\.key)
        guard duplicateIDs.isEmpty else {
            throw CurriculumStoreError.duplicateLessonIDs(duplicateIDs.sorted())
        }

        return resource
    }
}

enum CurriculumStoreError: LocalizedError {
    case lessonCountMismatch(expected: Int, actual: Int)
    case duplicateLessonIDs([String])

    var errorDescription: String? {
        switch self {
        case .lessonCountMismatch(let expected, let actual):
            return "Curriculum lesson count mismatch: expected \(expected), found \(actual)."
        case .duplicateLessonIDs(let ids):
            return "Duplicate lesson IDs in curriculum: \(ids.joined(separator: ", "))."
        }
    }
}
