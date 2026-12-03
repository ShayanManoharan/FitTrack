import XCTest

/// Instrumented tests: launch the app in Simulator and interact with its real views.
@MainActor
final class FitTrackUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // Preserve the existing CP5 launch checks alongside Kevin's two CP6 tests.
    func testExample() throws {
        XCUIApplication().launch()
    }

    func testLaunchPerformance() throws {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }

    private func launch(_ route: String, category: String) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [route, "-UIPreferredContentSizeCategoryName", category]
        app.launch()
        return app
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), file: file, line: line)
        for _ in 0..<12 {
            if element.isHittable { return }
            // Keep the gesture above the keyboard so it scrolls the form.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTFail("Control could not be reached by scrolling", file: file, line: line)
    }

    func testSignInScalesAndRemainsUsableAtLargestTextSize() {
        let app = launch("--ui-testing-login", category: "UICTContentSizeCategoryL")
        let heading = app.staticTexts["loginHeading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        let normalHeight = heading.frame.height
        app.terminate()
        app.launchArguments = ["--ui-testing-login", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(heading.frame.height, normalHeight * 1.4, "The heading must actually scale with the system setting")
        let email = app.textFields["loginEmail"]
        reveal(email, in: app)
        email.tap(); email.typeText("student@example.com")
        let password = app.secureTextFields["loginPassword"]
        reveal(password, in: app)
        password.tap(); password.typeText("Example123!")
        // Hide the keyboard without submitting credentials to Firebase.
        if app.buttons["Done"].isHittable { app.buttons["Done"].tap() }
        else { app.swipeDown() }
        let submit = app.buttons["loginSubmit"]
        reveal(submit, in: app)
        XCTAssertTrue(submit.isEnabled)
        XCTAssertGreaterThanOrEqual(submit.frame.height, 44)
        XCTAssertGreaterThanOrEqual(submit.frame.minX, 0)
        XCTAssertLessThanOrEqual(submit.frame.maxX, app.frame.width)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Sign-in at largest accessibility text size"; screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testCompleteExerciseAtLargestTextSize() {
        let app = launch("--ui-testing-workout", category: "UICTContentSizeCategoryAccessibilityXXXL")
        let exercise = app.staticTexts["currentExercise"]
        XCTAssertTrue(exercise.waitForExistence(timeout: 5))
        let initialExercise = exercise.label
        let sets = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "workoutSet."))
        XCTAssertGreaterThan(sets.count, 0)
        for index in 0..<sets.count {
            let set = app.buttons["workoutSet.\(index)"]
            reveal(set, in: app)
            XCTAssertGreaterThanOrEqual(set.frame.height, 44)
            set.tap()
            XCTAssertEqual(set.value as? String, "Complete")
        }
        let advance = app.buttons["advanceExercise"]
        reveal(advance, in: app)
        XCTAssertTrue(advance.isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Completed sets at largest accessibility text size"; screenshot.lifetime = .keepAlways
        add(screenshot)
        advance.tap()
        let changed = NSPredicate(format: "label != %@", initialExercise)
        expectation(for: changed, evaluatedWith: exercise)
        waitForExpectations(timeout: 5)
    }
}
