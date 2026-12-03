import Combine
import Foundation

/// State for the existing repository's cloud read, update, and delete operations.
@MainActor
final class SavedWorkoutsStore: ObservableObject {
    static let pageSize = 10

    @Published private(set) var workouts: [Workout] = []
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String?
    private let repository: any SavedWorkoutRepository
    private var nextCursor: WorkoutPageCursor?
    private var hasMorePages = true
    private var loadsAllPages = false
    private var refreshPending = false
    private var refreshAllPending = false

    init(repository: any SavedWorkoutRepository = WorkoutRepository()) {
        self.repository = repository
    }

    func load() {
        loadFirstPage()
    }

    func loadFirstPage() {
        guard !isBusy else { return }
        workouts = []
        nextCursor = nil
        hasMorePages = true
        loadsAllPages = false
        isBusy = true
        errorMessage = nil
        fetchNextPage()
    }

    func loadNextPage() {
        guard !isBusy, hasMorePages else { return }
        loadsAllPages = false
        isBusy = true
        errorMessage = nil
        fetchNextPage()
    }

    func loadAllPages() {
        guard !isBusy else { return }
        loadsAllPages = true
        if workouts.isEmpty && nextCursor == nil {
            hasMorePages = true
        }
        guard hasMorePages else {
            loadsAllPages = false
            return
        }
        isBusy = true
        errorMessage = nil
        fetchNextPage()
    }

    private func fetchNextPage() {
        repository.fetchWorkouts(after: nextCursor, pageSize: Self.pageSize) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                defer { self.runPendingRefresh() }
                switch result {
                case .success(let page):
                    let existingIDs = Set(self.workouts.map(\.id))
                    self.workouts.append(contentsOf: page.workouts.filter { !existingIDs.contains($0.id) })
                    self.nextCursor = page.nextCursor
                    self.hasMorePages = page.hasMore && page.nextCursor != nil
                    self.isBusy = false
                    if self.loadsAllPages && self.hasMorePages {
                        self.loadAllPages()
                    } else {
                        self.loadsAllPages = false
                    }
                case .failure(let error):
                    self.isBusy = false
                    self.loadsAllPages = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func refresh() {
        if isBusy { refreshPending = true }
        else { loadFirstPage() }
    }

    func refreshAllPages() {
        guard !isBusy else {
            refreshPending = true
            refreshAllPending = true
            return
        }
        workouts = []
        nextCursor = nil
        hasMorePages = true
        loadsAllPages = true
        isBusy = true
        errorMessage = nil
        fetchNextPage()
    }

    private func runPendingRefresh() {
        guard !isBusy, refreshPending else { return }
        let all = refreshAllPending
        refreshPending = false
        refreshAllPending = false
        if all { refreshAllPages() }
        else { loadFirstPage() }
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
        isBusy = true
        errorMessage = nil
        repository.updateWorkout(updated) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                defer { self.runPendingRefresh() }
                self.isBusy = false
                switch result {
                case .success:
                    if let index = self.workouts.firstIndex(where: { $0.id == updated.id }) {
                        self.workouts[index] = updated
                    }
                    onSuccess()
                case .failure(let error): self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func delete(_ workout: Workout, onSuccess: @escaping () -> Void = {}) {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        repository.deleteWorkout(id: workout.id) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                defer { self.runPendingRefresh() }
                self.isBusy = false
                switch result {
                case .success:
                    self.workouts.removeAll { $0.id == workout.id }
                    onSuccess()
                case .failure(let error): self.errorMessage = error.localizedDescription
                }
            }
        }
    }
}
