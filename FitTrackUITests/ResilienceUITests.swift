import XCTest

@MainActor
final class ResilienceUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launchFixture() -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--ui-testing-resilience", "--reset-resilience-state",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launchEnvironment["FITTRACK_RESILIENCE_SUITE"] = "fittrack.resilience.ui.\(UUID())"
        app.launch()
        XCTAssertTrue(app.buttons["startWorkout"].waitForExistence(timeout: 10))
        return app
    }

    func testWorkoutTargetsAndProgressSurviveTerminationAndRotation() {
        let app = launchFixture()
        tap(app.buttons["startWorkout"], in: app)
        XCTAssertTrue(app.staticTexts["currentExercise"].waitForExistence(timeout: 5))
        for index in 0..<3 { tap(app.buttons["workoutSet.\(index)"], in: app) }
        tap(app.buttons["advanceExercise"], in: app)
        XCTAssertEqual(app.staticTexts["currentExercise"].label, "Seated Cable Row")
        tap(app.buttons["editSetTargets"], in: app)
        replace(app.textFields["Weight in pounds"].firstMatch, with: "55")
        replace(app.textFields["Reps"].firstMatch, with: "9")
        replace(app.textFields["Rest"].firstMatch, with: "45")
        tap(app.buttons["SAVE CHANGES"], in: app)
        tap(app.buttons["workoutSet.0"], in: app)
        XCTAssertEqual(app.buttons["workoutSet.0"].value as? String, "Complete")

        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-resilience-state" }
        app.launch()
        let resume = app.buttons["startWorkout"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        XCTAssertTrue(resume.label.contains("RESUME WORKOUT"))
        XCTAssertTrue(app.staticTexts["North Recreation Center"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Resilience Recovery"].firstMatch.exists)
        tap(resume, in: app)
        XCTAssertEqual(app.staticTexts["currentExercise"].label, "Seated Cable Row")
        XCTAssertEqual(app.buttons["workoutSet.0"].value as? String, "Complete")
        XCTAssertEqual(app.buttons["workoutSet.1"].value as? String, "Incomplete")
        XCUIDevice.shared.orientation = .landscapeLeft
        tap(app.buttons["editSetTargets"], in: app)
        XCTAssertEqual(app.textFields["Weight in pounds"].firstMatch.value as? String, "55")
        XCTAssertEqual(app.textFields["Reps"].firstMatch.value as? String, "9")
        XCTAssertEqual(app.textFields["Rest"].firstMatch.value as? String, "45")
        tap(app.buttons["Cancel"], in: app)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertEqual(app.buttons["workoutSet.0"].value as? String, "Complete")
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    func testCloudFailureKeepsLocalNavigationAndManualGymSelectionUsable() {
        let app = launchFixture()
        tap(app.buttons["startWorkout"], in: app)
        for _ in 0..<2 {
            tap(app.buttons["skipExercise"], in: app)
            tap(app.alerts.buttons["Skip exercise"], in: app)
        }
        tap(app.buttons["saveFinishedWorkout"], in: app)
        let offline = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "You're offline")).firstMatch
        XCTAssertTrue(offline.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["saveFinishedWorkout"].isEnabled)
        tap(app.buttons["workoutBackHome"], in: app)
        tap(app.buttons["mainTab2"], in: app)
        XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        tap(app.buttons["calendarToday"], in: app)
        tap(app.buttons["mainTab3"], in: app)
        tap(app.buttons["profile.units"], in: app)
        tap(app.buttons["Cancel"], in: app)
        XCUIDevice.shared.orientation = .portrait
        tap(app.buttons["mainTab0"], in: app)
        tap(app.buttons["findGyms"], in: app)
        tap(app.buttons["gym-rpac"], in: app)
        XCTAssertTrue(app.staticTexts["RPAC"].firstMatch.waitForExistence(timeout: 5))
        tap(app.buttons["View all →"], in: app)
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Resilience Recovery")).firstMatch, in: app)
        tap(app.buttons["EDIT PLAN"], in: app)
        tap(app.buttons["Delete workout plan"], in: app)
        tap(app.alerts.buttons["Delete plan"], in: app)
        XCTAssertTrue(app.staticTexts["No workout plans yet"].waitForExistence(timeout: 5))
        tap(app.buttons["Close"], in: app)
        tap(app.buttons["startWorkout"], in: app)
        XCTAssertTrue(app.staticTexts["Workout complete!"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["saveFinishedWorkout"].isEnabled)
        app.terminate()
    }

    private func replace(_ field: XCUIElement, with text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let value = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count) + text)
        XCTAssertEqual(field.value as? String, text)
    }

    private func tap(_ element: XCUIElement, in app: XCUIApplication,
                     file: StaticString = #filePath, line: UInt = #line) {
        for attempt in 0..<10 {
            let exists = element.waitForExistence(timeout: 0.5)
            if exists && element.isHittable {
                XCTAssertTrue(element.isEnabled, file: file, line: line)
                element.tap()
                return
            }
            // SwiftUI may omit off-screen controls from the accessibility tree.
            // Scroll before asserting existence, and keep gestures off the keyboard.
            var scroll = app.scrollViews.allElementsBoundByIndex.last ?? app.scrollViews.firstMatch
            if exists {
                let id = element.identifier.isEmpty ? element.label : element.identifier
                scroll = app.scrollViews.containing(.any, identifier: id).firstMatch
            }
            let frame = scroll.exists ? scroll.frame.intersection(app.frame) : app.frame
            let keyboard = app.keyboards.firstMatch
            let top = frame.minY + 20
            let bottom = min(frame.maxY, keyboard.exists ? keyboard.frame.minY : frame.maxY) - 20
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let upper = origin.withOffset(CGVector(dx: frame.minX + 8 - app.frame.minX, dy: top - app.frame.minY))
            let lower = origin.withOffset(CGVector(dx: frame.minX + 8 - app.frame.minX, dy: bottom - app.frame.minY))
            let scrollUp = exists ? element.frame.midY >= (top + bottom) / 2 : attempt < 5
            if scrollUp { lower.press(forDuration: 0.01, thenDragTo: upper) }
            else { upper.press(forDuration: 0.01, thenDragTo: lower) }
        }
        XCTFail("Control could not be revealed: \(element)\n\(app.debugDescription)", file: file, line: line)
    }
}
