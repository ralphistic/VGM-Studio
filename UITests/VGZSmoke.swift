import XCTest

final class VGZSmoke: XCTestCase {
    func testCompressedTrackOpensAndTransposes() {
        let app = XCUIApplication()
        app.launchEnvironment["VGM_STUDIO_UI_FIXTURE"] = "H4sIAAAAAAACAwtLz1VoZWBgCGBkQAEdEWgCQLCVqxRM8yCJBRkwBjnUBwXIBzXwB5kwBrnUB4XIB7XwB1kwBnnUB0XIB3XwB9kwBvkwBMXIB/XwB21gD9pyIGiJUtCCliCND4kua4I0GIBkGgA4FAyoiQAAAA=="
        app.launch()
        let editor = app.buttons["Open arrangement & piano roll"]
        XCTAssertTrue(editor.waitForExistence(timeout: 40), app.debugDescription)
        XCTAssertTrue(app.sliders["Playback position"].exists, app.debugDescription)
        capture("Studio - loaded track")
        editor.tap()
        let all = app.buttons["All"]
        XCTAssertTrue(all.waitForExistence(timeout: 10), app.debugDescription)
        capture("Studio - Genesis arrangement")
        all.tap()
        let selection = app.staticTexts["vgm.selection"]
        XCTAssertTrue(selection.exists)
        let before = selection.label
        XCTAssertNotEqual(before, "1", "Expected one pitched note to show its pitch")
        app.buttons["vgm.transposeUp"].tap()
        XCTAssertNotEqual(selection.label, before, "Transposing should change the selected pitch")
    }
    func testWelcomeMakesImportAndLibraryObvious() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["Open music or project"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons["SoundFont library"].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["Play"].exists)
        capture("Studio - welcome")
    }

    func testDemoPlaysAndReachesSoundToolsWithoutFiles() {
        let app = XCUIApplication()
        app.launch()
        let demo = app.buttons["Try the demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 15), app.debugDescription)
        demo.tap()
        let play = app.buttons["Play"]
        XCTAssertTrue(play.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["After Hours"].exists)
        play.tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Pause"].tap()
        capture("Studio - demo playback")
        app.buttons["Open arrangement & piano roll"].tap()
        let all = app.buttons["All"]
        XCTAssertTrue(all.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Change sound"].exists)
        all.tap()
        XCTAssertTrue(app.buttons["Change sound"].exists)
        app.buttons["vgm.transposeUp"].tap()
        XCTAssertTrue(app.buttons["Undo"].isEnabled)
        capture("Studio - selected demo notes")
        app.buttons["Undo"].tap()
        XCTAssertFalse(app.buttons["Undo"].isEnabled)
    }

    func testNativeFilesPickerCanOpenAndCancel() {
        let app = XCUIApplication()
        app.launch()
        let open = app.buttons["Open music or project"]
        XCTAssertTrue(open.waitForExistence(timeout: 15), app.debugDescription)
        open.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 15), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Selection cancelled"].exists)
    }

    func testNativeFilesImportsAndRecoversFromInvalidMusic() {
        let app = XCUIApplication()
        app.launchEnvironment["VGM_STUDIO_UI_FILES"] = "1"
        app.launch()
        let open = app.buttons["Open music or project"]
        XCTAssertTrue(open.waitForExistence(timeout: 15), app.debugDescription)
        open.tap()
        tapPickedFile("Damaged Track", app: app)
        XCTAssertTrue(app.staticTexts["studio.importError"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(open.isEnabled, app.debugDescription)
        open.tap()
        tapPickedFile("Playable Track", app: app)
        let arrangement = app.buttons["Open arrangement & piano roll"]
        XCTAssertTrue(arrangement.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.buttons["Play"].exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts["studio.importError"].exists, app.debugDescription)
        capture("Studio - imported from native Files")
    }

    private func tapPickedFile(_ title: String, app: XCUIApplication) {
        let titleQuery = NSPredicate(format: "label BEGINSWITH %@", title)
        let row = app.staticTexts.matching(titleQuery).firstMatch
        if !row.waitForExistence(timeout: 8) {
            let folder = app.staticTexts["VGM Studio Test Files"].firstMatch
            if !folder.isHittable {
                let browse = app.buttons["Browse"].firstMatch
                if browse.isHittable { browse.tap() }
                let local = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "On My iPhone")).firstMatch
                if local.waitForExistence(timeout: 5) && local.isHittable { local.tap() }
                let directory = app.staticTexts["VGM Studio"].firstMatch
                if directory.isHittable && !folder.isHittable { directory.tap() }
            }
            if folder.isHittable { folder.tap() }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
    }

    func testDarkModeAndLargeTextFirstRun() {
        let app = XCUIApplication()
        app.launchEnvironment["VGM_STUDIO_UI_DARK"] = "1"
        app.launchEnvironment["VGM_STUDIO_UI_LARGE"] = "1"
        app.launch()
        let open = app.buttons["Open music or project"]
        XCTAssertTrue(open.waitForExistence(timeout: 15), app.debugDescription)
        if !open.isHittable { app.swipeUp() }
        XCTAssertTrue(open.isHittable, app.debugDescription)
        capture("Studio - welcome dark with large text")
        let demo = app.buttons["Try the demo"]
        if !demo.isHittable { app.swipeUp() }
        XCTAssertTrue(demo.isHittable, app.debugDescription)
        demo.tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 15), app.debugDescription)
        capture("Studio - player dark with large text")
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}
