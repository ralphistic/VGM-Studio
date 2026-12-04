import XCTest

final class SPCRollSmoke: XCTestCase {
    func testSNESNoteDragsPitchThenTime() {
        let app = XCUIApplication()
        app.launchEnvironment["VGM_STUDIO_UI_FIXTURE_KIND"] = "spc"
        app.launchEnvironment["VGM_STUDIO_UI_FIXTURE"] = "H4sIAAAAAAACA+3aO0pDURAA0JukSeMGHiTcDRivSeEC/FQiwgWrNAEtAiFpNG1WENKLnbsQ7G2Et4AsIHXS2CiJVmKr4odzmhlmYGCmnnxymLfz6f5eSjGProbn8ag/uIgHvcteHKdWJxVF0QzV8OPSbjttBPhCi/r04TE0yud5+XRTrmbHy1lltahM5++L3dfizotrAQAAAAAAAPwBKfgtAAAAgH/qtnY2zlt31/dOAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAwDeaTEK9uglv+cfeZ4fH37//Gs6jSr8AAgEA"
        app.launch()
        let editor = app.buttons["Open SNES arrangement"]
        XCTAssertTrue(editor.waitForExistence(timeout: 40), app.debugDescription)
        editor.tap()
        let roll = app.descendants(matching: .any).matching(identifier: "spc.roll").firstMatch
        XCTAssertTrue(roll.waitForExistence(timeout: 25), app.debugDescription)
        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            roll.coordinate(withNormalizedOffset: CGVector(dx:x,dy:y))
        }
        point(0.28,0.5).tap()
        let pitch = app.staticTexts["spc.pitchEdit"]
        let timing = app.staticTexts["spc.timing"]
        XCTAssertTrue(pitch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(pitch.label, "Pitch +0 st")
        XCTAssertTrue(timing.exists)
        let before = timing.label
        point(0.28,0.5).press(forDuration: 0.12, thenDragTo: point(0.28,0.36))
        XCTAssertEqual(pitch.label, "Pitch +2 st", app.debugDescription)
        XCTAssertEqual(timing.label, before, "Pitch drag must not move the note in time")
        point(0.28,0.35).press(forDuration: 0.12, thenDragTo: point(0.41,0.35))
        XCTAssertNotEqual(timing.label, before, app.debugDescription)
        XCTAssertEqual(pitch.label, "Pitch +2 st", "Timing drag must not retune the note")
    }
}
