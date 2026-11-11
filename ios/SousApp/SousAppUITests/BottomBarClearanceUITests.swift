import XCTest

/// Guards a bug that has now come back twice: the last buttons on the recipe canvas
/// (RESET RECIPE, RESTORE ORIGINAL RECIPE) ending up partly under the Talk to Sous bar
/// when the list is scrolled all the way down. See "RESET RECIPE / RESTORE ORIGINAL
/// RECIPE hidden behind the Talk to Sous bar" in docs/KnownIssues.md.
///
/// The cause both times was the canvas reserving too little scroll space under the bar,
/// which no unit test can see — it only shows up in real layout, so this one drives the
/// real app. It uses the DEBUG-only `-sous-fixture canvas` launch flag to land on a
/// recipe with no backend, sign-in or LLM involved.
final class BottomBarClearanceUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func test_lastCanvasButtons_clearTheTalkToSousBar_atTheBottomOfTheScroll() throws {
        // A simulator signed in to an Apple ID can raise a system alert ("Apple Account
        // Verification") that swallows every touch. It is environment noise, not app
        // behaviour, so dismiss it and carry on.
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for label in ["Not Now", "Cancel", "OK"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }

        let app = XCUIApplication()
        app.launchArguments += ["-sous-fixture", "canvas"]
        app.launch()

        let talk = app.buttons["talkToSousButton"]
        let reset = app.buttons["resetRecipeButton"]
        let restore = app.buttons["restoreOriginalRecipeButton"]
        XCTAssertTrue(talk.waitForExistence(timeout: 15), "The canvas fixture did not reach the Talk to Sous bar")

        // Scroll down until nothing moves any more. The fixture's recipe differs from its
        // original, so RESTORE ORIGINAL RECIPE is the lowest row; fall back to RESET RECIPE
        // if that ever changes. Swiping stops once a swipe leaves the lowest button where
        // it already was — i.e. we are at the end of the content.
        var previousMaxY: CGFloat?
        var reachedBottom = false
        for _ in 0..<20 {
            app.swipeUp()
            let lowest = restore.exists ? restore : reset
            guard lowest.exists else { continue }
            let maxY = lowest.frame.maxY
            if let previousMaxY, abs(previousMaxY - maxY) < 0.5 {
                reachedBottom = true
                break
            }
            previousMaxY = maxY
        }
        XCTAssertTrue(reachedBottom, "Never reached the end of the recipe — the buttons did not settle")

        XCTAssertTrue(reset.exists, "RESET RECIPE is missing at the bottom of the recipe")

        // The point of the test: at the lowest scroll position, every button's bottom edge
        // is above the top of the Talk to Sous button. `frame` is geometry, not what is
        // visible, so a button sitting under the bar fails even if its centre is tappable.
        let barTop = talk.frame.minY
        XCTAssertLessThanOrEqual(
            reset.frame.maxY, barTop,
            "RESET RECIPE is partly hidden behind the Talk to Sous bar at the bottom of the scroll "
            + "(button bottom \(reset.frame.maxY), bar top \(barTop))"
        )
        if restore.exists {
            XCTAssertLessThanOrEqual(
                restore.frame.maxY, barTop,
                "RESTORE ORIGINAL RECIPE is partly hidden behind the Talk to Sous bar at the bottom of the scroll "
                + "(button bottom \(restore.frame.maxY), bar top \(barTop))"
            )
        }
    }
}
