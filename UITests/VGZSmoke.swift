import XCTest

final class VGZSmoke: XCTestCase {
    func testCompressedTrackOpensAndTransposes() {
        let app = XCUIApplication()
        app.launchEnvironment["VGM_STUDIO_UI_FIXTURE"] = "H4sIAAAAAAACAwtLz1VoZWBgCGBkQAEdEWgCQLCVqxRM8yCJBRkwBjnUBwXIBzXwB5kwBrnUB4XIB7XwB1kwBnnUB0XIB3XwB9kwBvkwBMXIB/XwB21gD9pyIGiJUtCCliCND4kua4I0GIBkGgA4FAyoiQAAAA=="
        app.launch()
        let editor = app.buttons["Open arrangement & piano roll"]
        XCTAssertTrue(editor.waitForExistence(timeout: 40), app.debugDescription)
        editor.tap()
        let all = app.buttons["All"]
        XCTAssertTrue(all.waitForExistence(timeout: 10), app.debugDescription)
        all.tap()
        let selection = app.staticTexts["vgm.selection"]
        XCTAssertTrue(selection.exists)
        let before = selection.label
        XCTAssertNotEqual(before, "1", "Expected one pitched note to show its pitch")
        app.buttons["vgm.transposeUp"].tap()
        XCTAssertNotEqual(selection.label, before, "Transposing should change the selected pitch")
    }
}
