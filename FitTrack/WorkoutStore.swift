import Foundation
import Combine

@MainActor
final class WorkoutStore: ObservableObject {
    @Published private(set) var session: WorkoutSession?
    @Published private(set) var plans: [WorkoutPlan] = []
    @Published private(set) var scheduledWorkouts: [ScheduledWorkout] = []
    @Published private(set) var gymID = "rpac"
    @Published private(set) var history: [WorkoutSession] = []
    @Published private(set) var isSaving = false
    @Published private(set) var saveMessage: String?
    @Published private(set) var isSaved = false
    @Published private(set) var storageMessage: String?
    private let defaults: UserDefaults
    private let authRepository: AuthRepository
    private let requiresAuthentication: Bool
    private let saveRemote: @MainActor (Workout, @escaping (Result<Void, Error>) -> Void) -> Void
    private let onWorkoutSaved: (() -> Void)?
    private let requestTimeout: Duration
    private let saveDeadline = CloudRequestDeadline()

    static let gyms = GymCatalog.gyms
    var gymName: String { Self.gyms.first { $0.id == gymID }?.name ?? "RPAC" }
    var todayPlan: WorkoutPlan { scheduledWorkout(on: Date())?.plan ?? plans.first ?? WorkoutCatalog.defaultPlan }
    var hasActiveSession: Bool { session != nil && session?.finishedAt == nil }
    var hasPendingSession: Bool { session != nil && !isSaved }

    init(defaults: UserDefaults = .standard,
         authRepository: AuthRepository = AuthRepository(),
         requestTimeout: Duration = .seconds(15),
         onWorkoutSaved: (() -> Void)? = nil,
         saveRemote: (@MainActor (Workout, @escaping (Result<Void, Error>) -> Void) -> Void)? = nil) {
        self.defaults = defaults
        self.requestTimeout = requestTimeout
        self.authRepository = authRepository
        self.requiresAuthentication = saveRemote == nil
        self.onWorkoutSaved = onWorkoutSaved
        self.saveRemote = saveRemote ?? { workout, completion in
            WorkoutRepository(authRepository: authRepository).createWorkout(workout, completion: completion)
        }
        if let data = defaults.data(forKey: "fittrack.native.state") {
            do {
                let state = try JSONDecoder().decode(Cache.self, from: data)
                session = state.session
                plans = state.plans
                history = state.history
                gymID = state.gymID
                isSaved = state.isSaved
                scheduledWorkouts = state.scheduledWorkouts ?? []
            } catch { storageMessage = "Saved local data could not be read. \(error.localizedDescription)" }
        }
    }

    func startWorkout(plan: WorkoutPlan? = nil) {
        guard !hasPendingSession, !isSaving else { return }
        let appointment = scheduledWorkout(on: Date())
        let matching = appointment?.isRestDay == false && (plan == nil || plan?.id == appointment?.plan?.id) ? appointment : nil
        let plan = plan ?? todayPlan
        guard !plan.exercises.isEmpty else { return }
        session = WorkoutSession(name: plan.name, gymID: matching?.gymID ?? gymID, exercises: plan.exercises.map { exercise in
            var copy = exercise
            copy.id = UUID()
            copy.isSkipped = false
            copy.sets = copy.sets.map { target in
                var copy = target
                copy.id = UUID()
                copy.isComplete = false
                return copy
            }
            return copy
        })
        session?.scheduledWorkoutID = matching?.id
        isSaved = false
        saveMessage = nil
        persist()
    }

    func completeSet(_ id: UUID) { session?.completeSet(id); persist() }
    func replaceExercise(with alternative: SessionExercise) { session?.replaceExercise(with: alternative); persist() }
    func editSets(_ targets: [PlannedSet]) { session?.editSets(targets); persist() }
    func advanceExercise() { session?.advance(); persist() }
    func skipExercise() { session?.advance(skipping: true); persist() }
    func selectGym(_ id: String) {
        guard Self.gyms.contains(where: { $0.id == id }) else { return }
        gymID = id
        if hasActiveSession { session?.gymID = id }
        persist()
    }
    func savePlan(_ plan: WorkoutPlan) {
        guard !plan.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !plan.exercises.isEmpty else { return }
        if let index = plans.firstIndex(where: { $0.id == plan.id }) { plans[index] = plan }
        else { plans.append(plan) }
        persist()
    }
    func deletePlan(_ id: UUID) { plans.removeAll { $0.id == id }; persist() }

    func removeSavedWorkout(id: String) {
        history.removeAll { $0.id.uuidString == id }
        if isSaved && session?.id.uuidString == id {
            session = nil
            isSaved = false
            saveMessage = nil
        }
        persist()
    }

    func scheduledWorkout(on date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> ScheduledWorkout? {
        scheduledWorkouts.first { $0.isOn(date, calendar: calendar) }
    }

    @discardableResult
    func scheduleWorkout(planID: UUID, on date: Date, calendar: Calendar = Calendar(identifier: .gregorian), now: Date = Date()) -> Bool {
        guard calendar.startOfDay(for: date) >= calendar.startOfDay(for: now),
              let plan = plans.first(where: { $0.id == planID }), !plan.exercises.isEmpty else { return false }
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        if let index = scheduledWorkouts.firstIndex(where: { $0.isOn(date, calendar: calendar) }) {
            scheduledWorkouts[index].plan = plan
            scheduledWorkouts[index].gymID = gymID
        } else {
            scheduledWorkouts.append(ScheduledWorkout(day: day, plan: plan, gymID: gymID))
        }
        persist()
        return true
    }

    @discardableResult
    func scheduleRestDay(on date: Date, calendar: Calendar = Calendar(identifier: .gregorian), now: Date = Date()) -> Bool {
        guard calendar.startOfDay(for: date) >= calendar.startOfDay(for: now) else { return false }
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        // Use a new assignment ID so finishing an already-active workout cannot remove the rest day.
        let rest = ScheduledWorkout(day: day, plan: nil, gymID: gymID)
        if let index = scheduledWorkouts.firstIndex(where: { $0.isOn(date, calendar: calendar) }) {
            scheduledWorkouts[index] = rest
        } else { scheduledWorkouts.append(rest) }
        persist()
        return true
    }

    func removeScheduledWorkout(_ id: UUID) {
        scheduledWorkouts.removeAll { $0.id == id }
        persist()
    }

    func saveWorkout() {
        guard let session, let end = session.finishedAt, !isSaving, !isSaved else { return }
        isSaving = true
        saveMessage = nil
        let id = session.id.uuidString
        guard let userID = authRepository.currentUser?.id ?? (requiresAuthentication ? nil : "demo-user") else {
            isSaving = false
            saveMessage = "Sign in before saving a workout."
            return
        }
        let sessionGymName = Self.gyms.first { $0.id == session.gymID }?.name
        let workout = Workout(workoutID: id, userID: userID, gymID: session.gymID, gymName: sessionGymName,
                              date: end, duration: max(0, Int(end.timeIntervalSince(session.startedAt))),
                              workoutType: session.name, exercises: session.exercises.map { exercise in
            WorkoutExercise(workoutID: id, exerciseID: exercise.exerciseID,
                            weight: exercise.sets.first?.weight ?? 0,
                            reps: exercise.sets.first?.reps ?? 0,
                            sets: exercise.sets.filter(\.isComplete).count,
                            name: exercise.name, muscleGroup: exercise.muscleGroup,
                            equipment: exercise.equipment, setResults: exercise.sets,
                            isSkipped: exercise.isSkipped)
        })
        let request = saveDeadline.start(after: requestTimeout) { [weak self] in
            guard let self else { return }
            self.isSaving = false
            self.saveMessage = CloudRequestError.timedOut.localizedDescription
            self.persist()
        }
        saveRemote(workout) { [weak self] result in
            Task { @MainActor in
                guard let self, self.saveDeadline.finish(request), self.session?.id == session.id else { return }
                self.isSaving = false
                switch result {
                case .success:
                    self.isSaved = true
                    self.saveMessage = "Workout saved."
                    if !self.history.contains(where: { $0.id == session.id }) { self.history.append(session) }
                    if let scheduleID = session.scheduledWorkoutID {
                        self.scheduledWorkouts.removeAll { $0.id == scheduleID }
                    }
                    self.persist()
                    self.onWorkoutSaved?()
                case .failure(let error):
                    self.saveMessage = "Could not save workout: \(error.localizedDescription). Your workout remains on this device; try again."
                }
            }
        }
    }

    private struct Cache: Codable {
        var session: WorkoutSession?
        var plans: [WorkoutPlan]
        var history: [WorkoutSession]
        var gymID: String
        var isSaved: Bool
        var scheduledWorkouts: [ScheduledWorkout]? = nil
    }
    func persist() {
        do {
            let data = try JSONEncoder().encode(Cache(session: session, plans: plans, history: history,
                                                     gymID: gymID, isSaved: isSaved, scheduledWorkouts: scheduledWorkouts))
            defaults.set(data, forKey: "fittrack.native.state")
            storageMessage = nil
        } catch { storageMessage = "Could not save local progress: \(error.localizedDescription)" }
    }
}
