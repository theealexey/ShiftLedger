import XCTest

final class SL571JobRestoreUITests: XCTestCase {
    @MainActor
    func testRestoreFromChooseJobAndArchiveKeepsPersistedIdentity() {
        continueAfterFailure = false
        let app = launch(reset: true)
        let list = app.tables["jobSelection.list"]
        let row = list.cells["Primary Job with a long catalog name"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        let identifier = row.identifier
        archive(row, in: app)
        row.tap()
        let original = history(in: app)
        XCTAssertTrue(app.navigationBars["Archived Job History"].exists)
        XCTAssertTrue(app.buttons["archive.history.restore"].isHittable)
        capture("01-archive-history", in: app)

        restore(in: app, confirm: false)
        XCTAssertEqual(history(in: app), original)
        restore(in: app)
        XCTAssertTrue(list.cells[identifier].waitForExistence(timeout: 10))
        XCTAssertFalse(String(describing: row.value).contains("Archived"))
        XCTAssertFalse(app.tabBars.firstMatch.exists)

        archive(row, in: app)
        app.terminate()
        app.launchArguments.removeAll { $0 == "-ui-testing-reset-store" }
        app.launch()
        let tab = app.tabBars.buttons["Archive"]
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        tab.tap()
        let archivedList = app.tables["archive.jobs.list"]
        let archived = archivedList.cells[identifier]
        XCTAssertTrue(archived.waitForExistence(timeout: 10))
        archived.tap()
        XCTAssertEqual(history(in: app), original)
        restore(in: app)
        XCTAssertTrue(archivedList.waitForExistence(timeout: 10))
        XCTAssertTrue(archived.waitForNonExistence(timeout: 10))
        XCTAssertTrue(tab.isSelected)

        app.terminate()
        app.launch()
        XCTAssertTrue(list.cells[identifier].waitForExistence(timeout: 15))
        XCTAssertFalse(String(describing: list.cells[identifier].value).contains("Archived"))
    }

    @MainActor
    func testArchivedHistoryShowsAnOvernightBreakInEnglishAndRussian() {
        continueAfterFailure = false
        for russian in [false, true] {
            let app = launch(reset: true, russianAccessibility: russian, single: true, historyDetails: true)
            let list = app.tables["jobSelection.list"]
            let job = list.cells[russian ? "Работа без названия" : "Unnamed Job"]
            XCTAssertTrue(job.waitForExistence(timeout: 15))
            for _ in 0..<4 where !job.isHittable { list.swipeUp() }
            XCTAssertTrue(job.isHittable)
            job.tap()
            _ = history(in: app, decimalSeparator: russian ? "," : ".")
            let table = app.tables["archive.history.list"]
            let overnight = table.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "archive.history.shift.")
            ).firstMatch
            let value = String(describing: overnight.value)
            XCTAssertTrue(value.contains(russian ? "Lectures (архив)" : "Lectures (archived)"), value)
            XCTAssertTrue(value.contains(russian ? "2 ч 30 мин" : "2 h 30 min"), value)
            XCTAssertTrue(value.contains(russian ? "Неоплачиваемый перерыв: 30 мин" : "Unpaid break: 30 min"), value)
            XCTAssertTrue(overnight.label.contains(russian ? "9 октября" : "October 9"))
            XCTAssertTrue(overnight.label.contains(russian ? "10 октября" : "October 10"))
            if !russian { XCTAssertFalse(overnight.label.contains(" г.")) }
            for _ in 0..<5 where !overnight.isHittable { table.swipeUp() }
            XCTAssertTrue(overnight.isHittable)
            capture(russian ? "overnight-archive-ru-axxxl" : "overnight-archive-en", in: app)
            if russian {
                table.swipeUp(velocity: .slow)
                capture("overnight-archive-break-ru-axxxl", in: app)
            }
            app.terminate()
        }
    }

    @MainActor
    func testRestoreFromZeroActiveJobsAtRussianAccessibilitySize() {
        verifyZeroActiveRestore(single: false)
    }

    @MainActor
    func testRestoreSingleArchivedJobAfterRelaunch() {
        verifyZeroActiveRestore(single: true)
    }

    @MainActor
    private func verifyZeroActiveRestore(single: Bool) {
        continueAfterFailure = false
        let app = launch(reset: true, russianAccessibility: true, single: single)
        XCTAssertTrue(app.tables["jobSelection.list"].waitForExistence(timeout: 15))
        capture("all-archived-choose-job", in: app)
        app.terminate()
        app.launchArguments.removeAll { $0 == "-ui-testing-reset-store" }
        app.launch()
        let list = app.tables["jobSelection.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        let row = list.cells[single ? "Работа без названия" : "Primary Job with a long catalog name"]
        for _ in 0..<4 where !row.isHittable { list.swipeUp() }
        XCTAssertTrue(row.isHittable)
        let identifier = row.identifier
        row.tap()
        let shiftIDs = history(in: app, decimalSeparator: ",")
        XCTAssertTrue(app.navigationBars["Архив"].exists)
        XCTAssertTrue(app.buttons["archive.history.restore"].isHittable)
        restore(in: app, confirm: false, russian: true)
        XCTAssertEqual(history(in: app, decimalSeparator: ","), shiftIDs)
        capture("02-ru-axxxl-history", in: app)
        restore(in: app, russian: true)
        XCTAssertTrue(list.cells[identifier].waitForExistence(timeout: 10))
        XCTAssertFalse(String(describing: list.cells[identifier].value).contains("В архиве"))
        for _ in 0..<4 where !list.cells[identifier].isHittable { list.swipeDown() }
        list.cells[identifier].tap()
        XCTAssertTrue(app.tabBars.buttons["Главная"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["home.savedShifts"].value as? String, "2")
        capture("03-ru-axxxl-home-after-restore", in: app)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Главная"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["home.savedShifts"].value as? String, "2")
    }

    @MainActor
    private func launch(reset: Bool, russianAccessibility: Bool = false, single: Bool = false,
                        historyDetails: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SHIFTLEDGER_UI_TEST_STORE"] = "1"
        app.launchArguments = ["-ui-testing-seed-job-archive", "-AppleLanguages", russianAccessibility ? "(ru)" : "(en)",
                               "-AppleLocale", russianAccessibility ? "ru_RU" : "en_US"]
        if reset { app.launchArguments.append("-ui-testing-reset-store") }
        if single { app.launchArguments.append("-ui-testing-single-active-job") }
        if historyDetails {
            app.launchArguments += ["-ui-testing-archive-history-details", "-ui-testing-all-jobs-archived"]
        }
        if russianAccessibility {
            app.launchArguments += ["-ui-testing-all-jobs-archived", "-UIPreferredContentSizeCategoryName",
                                    "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        return app
    }

    @MainActor
    private func archive(_ job: XCUIElement, in app: XCUIApplication) {
        job.swipeLeft()
        let action = app.buttons["Archive"]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        action.tap()
        let confirm = app.alerts.buttons["Archive"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(job.waitForExistence(timeout: 10))
        XCTAssertTrue(String(describing: job.value).contains("Archived"))
    }

    @MainActor
    private func restore(in app: XCUIApplication, confirm: Bool = true, russian: Bool = false) {
        let button = app.buttons["archive.history.restore"]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        XCTAssertTrue(button.isHittable)
        button.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        capture(russian ? "04-ru-axxxl-restore-confirmation" : "04-en-restore-confirmation", in: app)
        let action = alert.buttons[confirm ? (russian ? "Восстановить" : "Restore") : (russian ? "Отмена" : "Cancel")]
        XCTAssertTrue(action.exists)
        if !action.isHittable { alert.swipeUp() }
        action.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func history(in app: XCUIApplication, decimalSeparator: String = ".") -> [String] {
        let table = app.tables["archive.history.list"]
        XCTAssertTrue(table.waitForExistence(timeout: 10))
        let total = table.descendants(matching: .any)["archive.history.total"]
        let text = String(describing: total.value)
        XCTAssertTrue(text.contains("200\(decimalSeparator)01"))
        XCTAssertFalse(text.contains("200\(decimalSeparator)008"))
        let rows = table.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "archive.history.shift.")
        )
        XCTAssertEqual(rows.count, 2)
        return rows.allElementsBoundByIndex.map(\.identifier)
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "SL571-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
