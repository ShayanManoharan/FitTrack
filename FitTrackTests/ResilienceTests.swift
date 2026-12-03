import Foundation
import Testing
@testable import FitTrack

@MainActor
struct ResilienceTests {
    private func waitUntil(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(2))
        while !condition() && clock.now < end { try await Task.sleep(for: .milliseconds(1)) }
        try #require(condition(), "The asynchronous operation did not settle")
    }

    private func workout(_ number: Int) -> Workout {
        Workout(workoutID: "saved-\(number)", userID: "resilience-test", gymID: "rpac",
                date: Date(timeIntervalSince1970: Double(10_000 - number)), duration: 60,
                workoutType: "Workout \(number)", exercises: [])
    }

    private func page(_ workouts: [Workout], more: Bool = false) -> WorkoutPage {
        WorkoutPage(workouts: workouts,
                    nextCursor: workouts.last.map { WorkoutPageCursor(date: $0.date, workoutID: $0.id) },
                    hasMore: more)
    }

    @Test func relaunchRestoresExerciseTargetsSetsGymAndSessionIdentity() throws {
        let suite = "ResilienceTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkoutStore(defaults: defaults, saveRemote: { _, _ in })
        let plan = WorkoutPlan(name: "Recovery", exercises: [WorkoutCatalog.exercises[0], WorkoutCatalog.exercises[2]])
        store.savePlan(plan)
        store.selectGym("north-recreation")
        #expect(store.scheduleWorkout(planID: plan.id, on: Date()))
        store.startWorkout(plan: plan)
        for set in try #require(store.session?.currentExercise?.sets) { store.completeSet(set.id) }
        store.advanceExercise()
        var targets = try #require(store.session?.currentExercise?.sets)
        targets[0].weight = 55
        targets[0].reps = 9
        targets[0].rest = 45
        store.editSets(targets)
        store.completeSet(targets[0].id)
        let expected = try #require(store.session)

        let reopenedDefaults = try #require(UserDefaults(suiteName: suite))
        let restored = WorkoutStore(defaults: reopenedDefaults, saveRemote: { _, _ in })
        #expect(restored.session == expected)
        #expect(restored.session?.currentIndex == 1)
        #expect(restored.session?.currentExercise?.sets.first?.isComplete == true)
        #expect(restored.session?.scheduledWorkoutID != nil)
        #expect(restored.plans == [plan] && restored.gymID == "north-recreation")
        #expect(restored.hasActiveSession && restored.hasPendingSession && !restored.isSaving)
        restored.startWorkout(plan: WorkoutCatalog.defaultPlan)
        #expect(restored.session == expected)
    }

    @Test func saveTimeoutPreservesDraftAndRejectsLateSuccessBeforeRetry() async throws {
        let suite = "ResilienceTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var requests: [Workout] = []
        var replies: [(Result<Void, Error>) -> Void] = []
        let store = WorkoutStore(defaults: defaults, requestTimeout: .milliseconds(100)) { workout, completion in
            requests.append(workout)
            replies.append(completion)
        }
        store.startWorkout(plan: WorkoutPlan(name: "Pending", exercises: [WorkoutCatalog.exercises[0]]))
        store.skipExercise()
        let expected = try #require(store.session)
        store.saveWorkout()
        try await waitUntil { !store.isSaving }
        #expect(store.session == expected && !store.isSaved && store.history.isEmpty)
        #expect(store.saveMessage?.contains("could not be confirmed") == true)
        let restored = WorkoutStore(defaults: defaults, saveRemote: { _, _ in })
        #expect(restored.session == expected && restored.hasPendingSession && !restored.isSaving)

        store.saveWorkout()
        replies[0](.success(())) // The timed-out attempt must not mark the retry as saved.
        replies[1](.failure(CloudRequestError.offline))
        try await waitUntil { !store.isSaving }
        #expect(!store.isSaved && store.history.isEmpty && store.session == expected)
        store.saveWorkout()
        replies[2](.success(()))
        try await waitUntil { !store.isSaving }
        #expect(store.isSaved && store.history.count == 1)
        #expect(requests.count == 3 && Set(requests.map(\.workoutID)) == [expected.id.uuidString])
    }

    @Test func localPlanCRUDAndSchedulingRemainUsableAfterCloudSaveFailure() async throws {
        let suite = "ResilienceTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var cloudCalls = 0
        let store = WorkoutStore(defaults: defaults) { _, completion in
            cloudCalls += 1
            completion(.failure(CloudRequestError.offline))
        }
        var plan = WorkoutPlan(name: "Local", exercises: [WorkoutCatalog.exercises[0]])
        store.savePlan(plan)
        store.startWorkout(plan: plan)
        store.skipExercise()
        store.saveWorkout()
        try await waitUntil { !store.isSaving }
        let pending = store.session
        plan.name = "Edited offline"
        store.savePlan(plan)
        #expect(store.plans.first?.name == "Edited offline")
        #expect(store.scheduleWorkout(planID: plan.id, on: Date()))
        #expect(store.scheduleRestDay(on: Date()))
        store.removeScheduledWorkout(try #require(store.scheduledWorkouts.first?.id))
        store.deletePlan(plan.id)
        #expect(store.plans.isEmpty && store.scheduledWorkouts.isEmpty)
        store.savePlan(plan)
        store.selectGym("north-recreation")
        let restored = WorkoutStore(defaults: defaults, saveRemote: { _, _ in })
        #expect(restored.plans == [plan] && restored.gymID == "north-recreation")
        #expect(restored.session == pending && restored.hasPendingSession)
        #expect(cloudCalls == 1)
    }

    @Test func pageFailureKeepsLoadedHistoryAndRetriesTheSameCursor() async throws {
        let repository = ResilienceHistoryRepository()
        let store = SavedWorkoutsStore(repository: repository)
        let first = (1...10).map(workout)
        store.loadFirstPage()
        repository.reads[0](.success(page(first, more: true)))
        try await waitUntil { !store.isBusy }
        store.loadNextPage()
        repository.reads[1](.failure(CloudRequestError.offline))
        try await waitUntil { !store.isBusy }
        #expect(store.workouts.map(\.id) == first.map(\.id) && store.errorMessage != nil)
        store.loadNextPage()
        #expect(repository.cursors[1]?.workoutID == repository.cursors[2]?.workoutID)
        repository.reads[2](.success(page([workout(11)])))
        try await waitUntil { !store.isBusy }
        #expect(store.workouts.count == 11 && store.errorMessage == nil)
    }

    @Test func failedFullRefreshKeepsAllCalendarHistoryAcrossHomeNavigation() async throws {
        let repository = ResilienceHistoryRepository()
        let store = SavedWorkoutsStore(repository: repository)
        let first = (1...10).map(workout)
        store.refreshAllPages()
        repository.reads[0](.success(page(first, more: true)))
        try await waitUntil { repository.reads.count == 2 }
        repository.reads[1](.success(page([workout(11)])))
        try await waitUntil { !store.isBusy }
        let original = store.workouts.map(\.id)
        store.load() // Home/Saved Workouts reappearing must not truncate Calendar history.
        #expect(repository.reads.count == 2 && original.count == 11)
        store.refresh()
        repository.reads[2](.success(page(first, more: true)))
        try await waitUntil { repository.reads.count == 4 }
        repository.reads[3](.failure(CloudRequestError.offline))
        try await waitUntil { !store.isBusy }
        #expect(store.workouts.map(\.id) == original && store.errorMessage != nil)
        #expect(repository.pageSizes.allSatisfy { $0 == 10 })
    }

    @Test func stalledReadCanRetryAndItsLateCallbackCannotReplaceNewerHistory() async throws {
        let repository = ResilienceHistoryRepository()
        let store = SavedWorkoutsStore(repository: repository, requestTimeout: .milliseconds(100))
        store.load()
        try await waitUntil { !store.isBusy }
        #expect(store.errorMessage != nil)
        store.refresh()
        repository.reads[0](.success(page([workout(1)])))
        repository.reads[1](.success(page([workout(2)])))
        try await waitUntil { !store.isBusy }
        #expect(store.workouts.map(\.id) == ["saved-2"] && store.errorMessage == nil)
    }
}

@MainActor
private final class ResilienceHistoryRepository: SavedWorkoutRepository {
    var reads: [(Result<WorkoutPage, Error>) -> Void] = []
    var cursors: [WorkoutPageCursor?] = []
    var pageSizes: [Int] = []
    func fetchWorkouts(completion: @escaping (Result<[Workout], Error>) -> Void) {
        completion(.failure(CloudRequestError.offline))
    }
    func fetchWorkouts(after cursor: WorkoutPageCursor?, pageSize: Int,
                       completion: @escaping (Result<WorkoutPage, Error>) -> Void) {
        cursors.append(cursor)
        pageSizes.append(pageSize)
        reads.append(completion)
    }
    func updateWorkout(_ workout: Workout, completion: @escaping (Result<Void, Error>) -> Void) {
        completion(.failure(CloudRequestError.offline))
    }
    func deleteWorkout(id: String, completion: @escaping (Result<Void, Error>) -> Void) {
        completion(.failure(CloudRequestError.offline))
    }
}
