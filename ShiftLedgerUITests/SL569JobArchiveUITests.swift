import XCTest

final class SL569JobArchiveUITests: XCTestCase {
    private let primary = "Primary Job with a long catalog name"

    @MainActor
    func testFullSwipeAndCancelThenArchiveFromSelectionAndRelaunch() {
        let app = launch()
        let list = app.tables["jobSelection.list"]
        let job = list.cells[primary]
        guard job.waitForExistence(timeout: 15) else { return XCTFail("Active Job missing") }

        let archivedIdentifier = job.identifier
        job.swipeLeft(velocity: .fast)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertTrue(list.exists)
        XCTAssertFalse(String(describing: job.value).contains("Archived"))
        revealArchive(of: job, in: app)
        capture("01-native-swipe", app)
        app.buttons["Archive"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        capture("02-en-confirmation", app)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertFalse(String(describing: job.value).contains("Archived"))

        revealArchive(of: job, in: app)
        app.buttons["Archive"].tap()
        alert.buttons["Archive"].tap()
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        XCTAssertTrue(String(describing: job.value).contains("Archived"))
        capture("03-updated-sections", app)
        checkArchivedHistory(of: job, in: app, screenshot: "04-history")
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let archiveTab = app.tabBars.buttons["Archive"]
        XCTAssertTrue(archiveTab.waitForExistence(timeout: 15))
        archiveTab.tap()
        let reopened = app.tables["archive.jobs.list"].cells[archivedIdentifier]
        XCTAssertTrue(reopened.waitForExistence(timeout: 10))
        XCTAssertTrue(String(describing: reopened.value).contains("Archived"))
        checkArchivedHistory(of: reopened, in: app, screenshot: "05-reopened-history")
    }

    @MainActor
    func testSettingsArchivesCurrentJobAndOtherJobRemainsUsable() {
        let app = launch(russian: true, accessibility: true)
        let list = app.tables["jobSelection.list"]
        let job = list.cells[primary]
        guard job.waitForExistence(timeout: 15) else { return XCTFail("Active Job missing") }
        job.tap()
        let tabs = app.tabBars.firstMatch
        tabs.buttons["Настройки"].tap()
        let action = revealSettingsAction(in: app)
        capture("06-ru-accessibility-settings", app)
        action.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        capture("07-ru-accessibility-confirmation", app)
        let message = alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", primary)).firstMatch
        XCTAssertTrue(message.exists)
        let lower = alert.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.54))
        let upper = alert.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.21))
        lower.press(forDuration: 0.05, thenDragTo: upper)
        capture("07b-ru-accessibility-confirmation-scrolled", app)
        let archive = alert.buttons["В архив"]
        XCTAssertGreaterThanOrEqual(archive.frame.height, 44)
        XCTAssertGreaterThanOrEqual(archive.frame.width, 44)
        archive.tap()
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        XCTAssertFalse(tabs.exists)
        XCTAssertTrue(String(describing: job.value).contains("В архиве"))
        checkArchivedHistory(of: job, in: app, screenshot: "08-ru-accessibility-history")
        app.navigationBars.buttons.firstMatch.tap()
        let other = list.cells["Работа без названия"]
        if !other.isHittable { list.swipeDown() }
        other.tap()
        XCTAssertTrue(app.tabBars.buttons["Главная"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testSingleJobExplainsProtectionAndRetainsHome() {
        let app = launch(single: true)
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.buttons["Settings"].waitForExistence(timeout: 15))
        tabs.buttons["Settings"].tap()
        let action = revealSettingsAction(in: app)
        action.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts["The last active job cannot be archived."].waitForExistence(timeout: 5))
        XCTAssertFalse(alert.buttons["Archive"].exists)
        capture("09-last-active", app)
        alert.buttons.firstMatch.tap()
        tabs.buttons["Home"].tap()
        XCTAssertTrue(tabs.buttons["Home"].isSelected)
        tabs.buttons["Archive"].tap()
        XCTAssertEqual(app.tables["archive.jobs.list"].cells.count, 0)
    }

    @MainActor
    private func launch(russian: Bool = false, accessibility: Bool = false, single: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SHIFTLEDGER_UI_TEST_STORE"] = "1"
        app.launchArguments = ["-ui-testing-reset-store", "-ui-testing-seed-job-archive",
                               "-AppleLanguages", russian ? "(ru)" : "(en)",
                               "-AppleLocale", russian ? "ru_RU" : "en_US",
                               "-UIPreferredContentSizeCategoryName",
                               accessibility ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        if single { app.launchArguments.append("-ui-testing-single-active-job") }
        app.launch()
        return app
    }

    @MainActor
    private func revealArchive(of row: XCUIElement, in app: XCUIApplication) {
        let archive = app.buttons["Archive"]
        if !archive.isHittable { row.swipeLeft() }
        XCTAssertTrue(archive.isHittable)
        XCTAssertGreaterThanOrEqual(archive.frame.width, 44)
        XCTAssertGreaterThanOrEqual(archive.frame.height, 44)
    }

    @MainActor
    private func revealSettingsAction(in app: XCUIApplication) -> XCUIElement {
        let action = app.buttons["settings.archiveJob"]
        let scroll = app.scrollViews["settings.scroll"]
        for _ in 0..<4 where !action.isHittable { scroll.swipeUp() }
        XCTAssertTrue(action.isHittable)
        XCTAssertGreaterThanOrEqual(action.frame.height, 44)
        XCTAssertGreaterThanOrEqual(action.frame.width, 44)
        return action
    }

    @MainActor
    private func checkArchivedHistory(of job: XCUIElement, in app: XCUIApplication, screenshot: String) {
        for _ in 0..<4 where !job.isHittable { app.tables["jobSelection.list"].swipeUp() }
        job.tap()
        let history = app.tables["archive.history.list"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        let total = history.descendants(matching: .any)["archive.history.total"]
        XCTAssertTrue(String(describing: total.value).replacingOccurrences(of: ",", with: ".").contains("200.008"))
        let rows = history.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "archive.history.shift."))
        XCTAssertEqual(rows.count, 2)
        XCTAssertFalse(app.buttons["overview.addShift"].exists)
        capture(screenshot, app)
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
