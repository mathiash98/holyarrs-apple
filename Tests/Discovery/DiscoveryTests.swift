import XCTest

final class DiscoveryTests: XCTestCase {
    let app = XCUIApplication(bundleIdentifier:"no.mathias.holyarrs")
    let remote = XCUIRemote.shared
    var focus: String {
        let element = app.descendants(matching:.any).matching(NSPredicate(format:"hasFocus == true")).firstMatch
        return element.exists ? element.label : ""
    }
    func press(_ button: XCUIRemote.Button) {
        remote.press(button)
        usleep(500000)
        print("FOCUS",focus.prefix(55))
    }
    func shot(_ n: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = n
        shot.lifetime = .keepAlways
        add(shot)
    }
    override func setUp() {
        continueAfterFailure = false
        app.activate()
        sleep(2)
    }

    func testSearchReturn() {
        XCTAssertEqual(focus, "Keyboard")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.exists)
        field.typeText("Dune")
        sleep(4)
        shot("Results")
        for kind in ["Movie", "Show"] {
            let match = NSPredicate(format: "label ENDSWITH %@", "· " + kind)
            XCTAssertTrue(app.descendants(matching: .any).matching(match).firstMatch.exists)
        }
        for _ in 0..<5 {
            if focus.contains(", ") { break }
            press(.down)
        }
        press(.down)
        press(.right)
        let before = focus
        shot("Selected")
        guard before.contains(", ") else { XCTFail("Not a poster"); return }
        press(.select)
        for _ in 0..<15 {
            sleep(1)
            if !focus.isEmpty && focus != before { break }
        }
        shot("Detail")
        guard !focus.isEmpty, focus != before else { XCTFail("Details not loaded"); return }
        press(.menu)
        sleep(2)
        shot("Returned")
        XCTAssertEqual(focus,before)
    }

    func testLibraryEntry() {
        XCTAssertEqual(focus, "Library")
        press(.down)
        sleep(2)
        shot("Library")
        XCTAssertFalse(["Library", "Browse all", "Movies", "Shows"].contains(focus))
        press(.right)
        sleep(1)
        shot("Following")
        press(.up)
        XCTAssertEqual(focus, "Library")
    }

    func testQueuedMenu() {
        // Start with the menu already open. Never press Select on a live transfer.
        XCTAssertTrue(app.buttons["Move to top of queue"].exists)
        XCTAssertTrue(app.buttons["Pause"].exists)
        XCTAssertEqual(focus, "Force start")
        shot("Menu")
    }
}
