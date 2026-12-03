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
        verifyHistorySearch(in: app)
        XCTAssertEqual(history(in: app), original)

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
        let catalogSearch = archivedList.textFields.matching(identifier: "archive.jobs.search").firstMatch
        XCTAssertTrue(catalogSearch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["shiftHistory.searchOptions"].exists)
        XCTAssertTrue(catalogSearch.isHittable)
        catalogSearch.tap()
        catalogSearch.typeText("nothing-found")
        XCTAssertTrue(archivedList.descendants(matching: .any)["archive.jobs.noMatches"].waitForExistence(timeout: 8))
        XCTAssertTrue(archivedList.cells["archive.shifts.entry"].exists)
        let clearCatalog = archivedList.buttons.matching(identifier: "archive.jobs.search.clear").firstMatch
        clearCatalog.tap()
        catalogSearch.typeText("PRIMARY JOB")
        XCTAssertTrue(archived.waitForExistence(timeout: 8))
        clearCatalog.tap()
        let prefix = String(identifier.dropFirst("jobSelection.job.".count).prefix(8))
        XCTAssertFalse(prefix.isEmpty)
        catalogSearch.typeText(prefix)
        app.keyboards.buttons["Search"].tap()
        XCTAssertTrue(archived.isHittable)
        capture("573-catalog-uuid-search", in: app)
        archived.tap()
        XCTAssertEqual(history(in: app), original)
        verifyHistorySearch(in: app)
        XCTAssertEqual(history(in: app), original)
        restore(in: app)
        XCTAssertTrue(archivedList.waitForExistence(timeout: 10))
        XCTAssertTrue(archived.waitForNonExistence(timeout: 10))
        XCTAssertTrue(tab.isSelected)
        XCTAssertEqual(catalogSearch.value as? String, prefix)

        app.terminate()
        app.launch()
        XCTAssertTrue(list.cells[identifier].waitForExistence(timeout: 15))
        XCTAssertFalse(String(describing: list.cells[identifier].value).contains("Archived"))
    }

    @MainActor
    func testArchiveCatalogSearchDistinguishesDuplicateAndUnnamedJobs() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SHIFTLEDGER_UI_TEST_STORE"] = "1"
        app.launchArguments = [
            "-ui-testing-reset-store", "-ui-testing-seed-job-archive", "-ui-testing-archive-catalog-identities",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        let tab = app.tabBars.buttons["Archive"]
        XCTAssertTrue(tab.waitForExistence(timeout: 12))
        tab.tap()
        let catalog = app.tables["archive.jobs.list"]
        let search = catalog.textFields.matching(identifier: "archive.jobs.search").firstMatch
        XCTAssertTrue(search.isHittable)
        search.tap()
        search.typeText("ecole nord")
        app.keyboards.buttons["Search"].tap()
        let duplicates = catalog.cells.matching(NSPredicate(format: "label == %@", "École Nord"))
        XCTAssertEqual(duplicates.count, 2)
        let duplicateIDs = duplicates.allElementsBoundByIndex.map(\.identifier)
        XCTAssertEqual(Set(duplicateIDs).count, 2)
        XCTAssertTrue(catalog.cells["archive.shifts.entry"].isHittable)
        capture("573-catalog-duplicate-names", in: app)
        let first = try XCTUnwrap(duplicateIDs.first)
        let clear = catalog.buttons.matching(identifier: "archive.jobs.search.clear").firstMatch
        clear.tap()
        search.tap()
        search.typeText("Unnamed Job")
        app.keyboards.buttons["Search"].tap()
        XCTAssertTrue(catalog.cells["Unnamed Job"].exists)
        XCTAssertEqual(duplicates.count, 0)
        clear.tap()
        search.tap()
        search.typeText(String(first.dropFirst("jobSelection.job.".count)))
        app.keyboards.buttons["Search"].tap()
        XCTAssertEqual(duplicates.count, 1)
        XCTAssertTrue(catalog.cells[first].isHittable)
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
            XCTAssertTrue(app.buttons["shiftHistory.searchOptions"].isHittable)
            XCTAssertTrue(app.buttons["archive.history.restore"].isHittable)
            let mutationTitles = russian
                ? ["Архивировать смену", "Восстановить смену", "По правилам автоархива", "Редактировать смену", "Удалить смену"]
                : ["Archive shift", "Restore shift", "Reset to automatic", "Edit shift", "Delete Shift"]
            for title in mutationTitles {
                XCTAssertFalse(app.buttons[title].exists)
            }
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
    private func verifyHistorySearch(in app: XCUIApplication) {
        let search = app.textFields["shiftHistory.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        let table = app.tables["archive.history.list"]
        let total = table.descendants(matching: .any)["archive.history.total"]
        let before = total.value as? String
        XCTAssertNotNil(before)
        search.tap()
        search.typeText("no such work type")
        app.keyboards.buttons["Search"].tap()
        let rows = table.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "archive.history.shift.")
        )
        XCTAssertEqual(rows.count, 0)
        XCTAssertEqual(total.value as? String, before)
        XCTAssertTrue(app.buttons["archive.history.restore"].isHittable)
        XCTAssertFalse(app.buttons["editShift.screen"].exists)
        capture("573-history-no-results", in: app)
        app.buttons["shiftHistory.clearSearch"].tap()
        XCTAssertEqual(rows.count, 2)

        search.tap()
        search.typeText("LECTURES")
        app.keyboards.buttons["Search"].tap()
        XCTAssertEqual(rows.count, 2)
        app.buttons["shiftHistory.clearSearch"].tap()

        let filter = openFilters(in: app)
        XCTAssertTrue(app.buttons["shiftHistory.date.month"].exists)
        app.buttons["shiftHistory.date.custom"].tap()
        XCTAssertTrue(app.datePickers["shiftHistory.date.start"].exists)
        app.buttons["shiftHistory.date.all"].tap()
        let workType = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Lectures")).firstMatch
        for _ in 0..<4 where !workType.isHittable { filter.swipeUp() }
        XCTAssertTrue(workType.isHittable)
        workType.tap()
        let minimum = app.textFields["shiftHistory.amount.minimum"]
        for _ in 0..<4 where !minimum.isHittable { filter.swipeUp() }
        XCTAssertTrue(minimum.isHittable)
        minimum.tap()
        minimum.typeText("101")
        app.toolbars.buttons.firstMatch.tap()
        let apply = app.buttons["shiftHistory.apply"]
        for _ in 0..<4 where !apply.isHittable { filter.swipeUp() }
        apply.tap()
        XCTAssertEqual(rows.count, 0)
        XCTAssertEqual(total.value as? String, before)
        capture("573-history-amount-filter", in: app)
        let resetSheet = openFilters(in: app)
        let reset = app.buttons["shiftHistory.resetDraft"]
        for _ in 0..<4 where !reset.isHittable { resetSheet.swipeUp() }
        reset.tap()
        for _ in 0..<4 where !apply.isHittable { resetSheet.swipeUp() }
        apply.tap()
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(total.value as? String, before)
    }

    @MainActor
    private func openFilters(in app: XCUIApplication) -> XCUIElement {
        app.buttons["shiftHistory.searchOptions"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Search settings")).firstMatch.tap()
        let filter = app.scrollViews["shiftHistory.filterScroll"]
        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        return filter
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
