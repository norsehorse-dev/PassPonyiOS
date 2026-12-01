//
//  SnapshotTests.swift
//  PassPonyUITests
//
//  Drives the app through the screens used for App Store screenshots. Run by
//  fastlane snapshot through the PassPonySnapshots scheme; the PassPony
//  scheme doesn't include this target, so normal builds never run it.
//
//  The app is launched with -seedDemoStore, which skips the tour and fills
//  an empty passage store with the DEBUG demo entries (AppModel's
//  seedDemoStore). Rows are found by those entry names ("web",
//  "github.com"), which are data and read the same in every language;
//  buttons are found by accessibilityIdentifier, which is never translated.
//

import XCTest

final class SnapshotTests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureScreenshots() throws {
        let app = XCUIApplication()
        setupSnapshot(app)
        app.launchArguments += ["-seedDemoStore"]
        // An iPad is captured in landscape: the two columns fill a wide
        // screen, where a tall one is mostly empty below them.
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        app.launch()

        // The system's back button where it has its usual identifier (an
        // open iPhone Duo stacks its bar buttons down the side, so their
        // place in a navigation bar is not something to count on), else
        // the first button of the first bar.
        func goBack() {
            let named = app.buttons["BackButton"].firstMatch
            if named.exists { named.tap() } else { app.navigationBars.buttons.element(boundBy: 0).tap() }
        }

        // 1. The store, folders first like `pass ls`. The sync button is
        // only hittable once nothing (an unlock prompt) covers the list.
        let web = app.staticTexts["web"]
        XCTAssertTrue(web.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["syncButton"].isHittable, "something covers the store list")
        // A window wide enough shows two columns (an iPad, an open iPhone
        // Duo on its side): the list on the left, the chosen entry on the
        // right. Folders still push in the left column, and an entry stays
        // on the right while the left column goes back. The width is the
        // app's own rule, WideStoreView.minimumWidth.
        let twoColumns = app.windows.firstMatch.frame.width >= 700
        if twoColumns {
            // Fill the right column first, so the first screenshot is not
            // half empty: an entry with a one-time code, then back to the
            // folders.
            web.tap()
            let google = app.staticTexts["google.com"]
            XCTAssertTrue(google.waitForExistence(timeout: 10))
            google.tap()
            XCTAssertTrue(app.staticTexts["pony.rider"].firstMatch.waitForExistence(timeout: 10))
            goBack()
            XCTAssertTrue(app.staticTexts["finance"].waitForExistence(timeout: 10))
            sleep(2) // let the one-time code ring settle
        }
        snapshot("01Store")

        // 2. An entry: password, fields, one-time code, passkey.
        web.tap()
        let github = app.staticTexts["github.com"]
        XCTAssertTrue(github.waitForExistence(timeout: 10))
        github.tap()
        XCTAssertTrue(app.staticTexts["pony"].firstMatch.waitForExistence(timeout: 10))
        sleep(2) // let the one-time code ring settle
        snapshot("02Entry")
        goBack()
        if !twoColumns { goBack() }

        // 3. Sync: your own git remote, HTTPS or SSH.
        let sync = app.buttons["syncButton"]
        XCTAssertTrue(sync.waitForExistence(timeout: 10))
        sync.tap()
        let syncDone = app.buttons["syncDoneButton"]
        XCTAssertTrue(syncDone.waitForExistence(timeout: 10))
        snapshot("03Sync")
        syncDone.tap()

        // 4. Keys backup, with a recovery code on screen.
        let more = app.buttons["moreMenu"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        let backup = app.buttons["backupKeysButton"]
        XCTAssertTrue(backup.waitForExistence(timeout: 10))
        backup.tap()
        let create = app.buttons["createBackupButton"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        sleep(1)
        snapshot("04Backup")
        app.buttons["backupDoneButton"].tap()

        // 5. The password generator.
        let add = app.buttons["addButton"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let generator = app.buttons["generatorSettingsButton"]
        XCTAssertTrue(generator.waitForExistence(timeout: 10))
        generator.tap()
        XCTAssertTrue(app.buttons["generatorCancelButton"].waitForExistence(timeout: 10))
        sleep(1)
        snapshot("05Generator")
    }
}
