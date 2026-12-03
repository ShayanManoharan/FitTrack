import Combine
import Foundation

/// One account's shared history. Failed refreshes keep the last successful snapshot.
@MainActor
final class SavedWorkoutsStore: ObservableObject {
    static let pageSize = 10

    @Published private(set) var workouts: [Workout] = []
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String?
    private let repository: any SavedWorkoutRepository
    private let requestTimeout: Duration
    private let deadline = CloudRequestDeadline()
    private var nextCursor: WorkoutPageCursor?
    private var hasMorePages = true
    private var hasLoadedFirstPage = false
    private var wantsAllPages = false
    private var refreshPending = false

    init(repository: any SavedWorkoutRepository = WorkoutRepository(), requestTimeout: Duration = .seconds(15)) {
        self.repository = repository
        self.requestTimeout = requestTimeout
    }

    func load() {
        guard !hasLoadedFirstPage || errorMessage != nil else { return }
        loadFirstPage()
    }

    func loadFirstPage() {
        guard !isBusy else { return }
        readPage(after: nil, replacing: [], allPages: wantsAllPages)
    }

    func loadNextPage() {
        guard !isBusy, hasMorePages else { return }
        readPage(after: nextCursor, replacing: nil, allPages: wantsAllPages)
    }

    func loadAllPages() {
        wantsAllPages = true
        guard !isBusy else { refreshPending = true; return }
        guard hasMorePages else { return }
        readPage(after: nextCursor, replacing: nil, allPages: true)
    }

    func refresh() {
        guard !isBusy else { refreshPending = true; return }
        loadFirstPage()
    }

    func refreshAllPages() {
        // Calendar's complete history must not shrink to ten records on later navigation.
        wantsAllPages = true
        refresh()
    }

    private func readPage(after cursor: WorkoutPageCursor?, replacing replacement: [Workout]?, allPages: Bool) {
        let request = beginRequest()
        repository.fetchWorkouts(after: cursor, pageSize: Self.pageSize) { [weak self] result in
            Task { @MainActor in
                guard let self, self.deadline.finish(request) else { return }
                self.isBusy = false
                switch result {
                case .success(let page):
                    var updated = replacement ?? self.workouts
                    var seen = Set(updated.map(\.id))
                    updated.append(contentsOf: page.workouts.filter { seen.insert($0.id).inserted })
                    let hasMore = page.hasMore && page.nextCursor != nil
                    if allPages && hasMore {
                        // Publish a replacement only after every requested page succeeds.
                        self.readPage(after: page.nextCursor, replacing: updated, allPages: true)
                        return
                    }
                    self.workouts = updated
                    self.nextCursor = page.nextCursor
                    self.hasMorePages = hasMore
                    self.hasLoadedFirstPage = true
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                }
                self.runPendingRefresh()
            }
        }
    }

    private func beginRequest() -> UUID {
        isBusy = true
        errorMessage = nil
        return deadline.start(after: requestTimeout) { [weak self] in
            guard let self else { return }
            self.isBusy = false
            self.errorMessage = CloudRequestError.timedOut.localizedDescription
            self.runPendingRefresh()
        }
    }

    private func runPendingRefresh() {
        guard !isBusy, refreshPending else { return }
        refreshPending = false
        loadFirstPage()
    }

    func rename(_ workout: Workout, to name: String, onSuccess: @escaping () -> Void) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isBusy else { return }
        guard !name.isEmpty, name.count <= 50 else {
            errorMessage = "Use a workout name between 1 and 50 characters."
            return
        }
        var updated = workout
        updated.workoutType = name
        let request = beginRequest()
        repository.updateWorkout(updated) { [weak self] result in
            Task { @MainActor in
                guard let self, self.deadline.finish(request) else { return }
                self.isBusy = false
                switch result {
                case .success:
                    if let index = self.workouts.firstIndex(where: { $0.id == updated.id }) {
                        self.workouts[index] = updated
                    }
                    onSuccess()
                case .failure(let error): self.errorMessage = error.localizedDescription
                }
                self.runPendingRefresh()
            }
        }
    }

    func delete(_ workout: Workout, onSuccess: @escaping () -> Void = {}) {
        guard !isBusy else { return }
        let request = beginRequest()
        repository.deleteWorkout(id: workout.id) { [weak self] result in
            Task { @MainActor in
                guard let self, self.deadline.finish(request) else { return }
                self.isBusy = false
                switch result {
                case .success:
                    self.workouts.removeAll { $0.id == workout.id }
                    onSuccess()
                case .failure(let error): self.errorMessage = error.localizedDescription
                }
                self.runPendingRefresh()
            }
        }
    }
}
