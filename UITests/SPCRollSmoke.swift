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

    func testSNESInstrumentCanBeRenamedAndTrimmed() {
        let app = XCUIApplication()
        app.launchEnvironment["VGM_STUDIO_UI_FIXTURE_KIND"] = "spc"
        app.launchEnvironment["VGM_STUDIO_UI_FIXTURE"] = "H4sIAAAAAAACA+3aLUuDURQA4LtZVgTB9oJyw6p6VcTux5KIcGHJMtAgiBZ965ptDIxiEPwXgt0ivD9gP2DZFYviNInVgR88TzmHc+DAOfnk3e28kPc211OK+fT85CC2jo4P41bnrBPLtLiaiqKYD/Xw49LyShoLMEHDRu/hMcxVL4Pq+boa9Xee+rXRsNYbfC7uvxeXXl0LAAAAAAAA4A9IwW8BAAAA/FM3U+0yT99d3d+WG7PNtcuLGTcBAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABg8rrd0KiPw0f+tffd4fH37/8GQlvVoAACAQA="
        app.launch()
        let editor = app.buttons["Open SNES arrangement"]
        XCTAssertTrue(editor.waitForExistence(timeout: 40), app.debugDescription)
        editor.tap()
        let instruments = app.buttons["Instruments"]
        let instrumentReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            instruments.exists && instruments.isEnabled
        }, object: instruments)
        XCTAssertEqual(XCTWaiter.wait(for: [instrumentReady], timeout: 20), .completed, app.debugDescription)
        instruments.tap()
        let source = app.buttons["brr.source.2"]
        XCTAssertTrue(source.waitForExistence(timeout: 10), app.debugDescription)
        let sampleList = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        sampleList.name = "Studio - SNES instruments"
        sampleList.lifetime = .keepAlways
        add(sampleList)
        source.tap()
        let name = app.textFields["brr.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10), app.debugDescription)
        name.tap()
        name.typeText(" VGMVariant")
        XCTAssertTrue((name.value as? String)?.contains("VGMVariant") ?? false, app.debugDescription)
        let start = app.sliders["brr.start"]
        XCTAssertTrue(start.exists, app.debugDescription)
        start.adjust(toNormalizedSliderPosition: 1)
        XCTAssertTrue(app.staticTexts["Keep samples 16–32 of 32"].exists, app.debugDescription)
        app.buttons["brr.save"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "VGMVariant")).firstMatch.waitForExistence(timeout: 10),
                      app.debugDescription)
    }
}
