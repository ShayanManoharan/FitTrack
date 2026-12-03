#if DEBUG
import SwiftUI

/// The production screens/store, isolated from real accounts for process-recovery tests.
/// Relaunches reuse this test suite; only the first launch explicitly resets it.
struct ResilienceUITestRoot: View {
    private static var resetSuites = Set<String>()
    static var requestedSuite: String? {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("--ui-testing-resilience"),
              let suite = process.environment["FITTRACK_RESILIENCE_SUITE"],
              suite.hasPrefix("fittrack.resilience.ui.") else { return nil }
        return suite
    }

    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var auth: AuthViewModel
    @StateObject private var store: WorkoutStore
    @StateObject private var saved: SavedWorkoutsStore
    @StateObject private var profile: ProfileStore

    init(suite: String, auth: AuthViewModel) {
        self.auth = auth
        let defaults = UserDefaults(suiteName: suite)!
        if ProcessInfo.processInfo.arguments.contains("--reset-resilience-state"),
           Self.resetSuites.insert(suite).inserted {
            defaults.removePersistentDomain(forName: suite)
        }
        let isNew = defaults.data(forKey: "fittrack.native.state") == nil
        let store = WorkoutStore(defaults: defaults, saveRemote: { _, completion in
            completion(.failure(CloudRequestError.offline))
        })
        if isNew {
            store.savePlan(WorkoutPlan(name: "Resilience Recovery",
                exercises: [WorkoutCatalog.exercises[0], WorkoutCatalog.exercises[2]]))
            store.selectGym("north-recreation")
        }
        _store = StateObject(wrappedValue: store)
        _saved = StateObject(wrappedValue: SavedWorkoutsStore(repository: UnavailableUITestRepository()))
        _profile = StateObject(wrappedValue: ProfileStore(user: AuthenticatedUser(
            id: "resilience-ui", email: "resilience@example.com", displayName: "Recovery"), defaults: defaults))
    }

    var body: some View {
        MainControllerView(store: store, savedWorkouts: saved, profile: profile, auth: auth)
            .ignoresSafeArea(.container, edges: .bottom)
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { store.persist() }
            }
    }
}

@MainActor
private final class UnavailableUITestRepository: SavedWorkoutRepository {
    func fetchWorkouts(completion: @escaping (Result<[Workout], Error>) -> Void) {
        completion(.failure(CloudRequestError.offline))
    }
    func fetchWorkouts(after cursor: WorkoutPageCursor?, pageSize: Int,
                       completion: @escaping (Result<WorkoutPage, Error>) -> Void) {
        completion(.failure(CloudRequestError.offline))
    }
    func updateWorkout(_ workout: Workout, completion: @escaping (Result<Void, Error>) -> Void) {
        completion(.failure(CloudRequestError.offline))
    }
    func deleteWorkout(id: String, completion: @escaping (Result<Void, Error>) -> Void) {
        completion(.failure(CloudRequestError.offline))
    }
}
#endif
