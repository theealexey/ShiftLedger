import XCTest

final class SL572ShiftArchiveUITests: XCTestCase {
    @MainActor
    func testArchivedShiftUsesCanonicalEditorAndDeletion() throws {
        continueAfterFailure = false
        let app = launch(language: "en", size: "L", reset: true)
        let saved = app.buttons["home.savedShifts"]
        XCTAssertTrue(saved.waitForExistence(timeout: 20))
        XCTAssertEqual(saved.value as? String, "2")
        XCTAssertTrue(app.cells["home.recentShift.57200000-0000-4000-8000-000000000001"].exists)
        XCTAssertFalse(app.cells["home.recentShift.57200000-0000-4000-8000-000000000002"].exists)
        shot("home", app)
        selectArchivedPaycheck(in: app)
        let homePage = app.scrollViews["overview.pageScroll"]
        for _ in 0..<4 where !saved.isHittable { homePage.swipeDown() }
        XCTAssertTrue(saved.isHittable)
        saved.tap()
        let active = app.buttons["overview.shift.57200000-0000-4000-8000-000000000001"]
        let archived = app.buttons["overview.shift.57200000-0000-4000-8000-000000000002"]
        XCTAssertTrue(active.waitForExistence(timeout: 8))
        XCTAssertFalse(archived.exists)
        XCTAssertTrue(app.navigationBars["Active shifts"].exists)
        XCTAssertEqual(app.staticTexts["overview.shiftCount.label"].label, "Total")
        XCTAssertFalse(app.staticTexts["overview.receipt.historyScope"].exists)
        shot("active", app)
        let search = app.textFields["shiftHistory.search"]
        XCTAssertTrue(search.exists)
        search.tap()
        search.typeText("SL-572")
        app.keyboards.buttons["Search"].tap()
        XCTAssertTrue(active.exists)
        XCTAssertFalse(archived.exists)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(active.waitForExistence(timeout: 8))
        XCTAssertEqual(search.value as? String, "SL-572")
        app.tabBars.buttons["tabs.archive"].tap()
        let entry = app.cells["archive.shifts.entry"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        XCTAssertEqual(entry.value as? String, "1")
        shot("archive-landing", app)
        app.tabBars.buttons["tabs.home"].tap()
        let shortcut = app.buttons["home.archivedShifts"]
        let page = app.scrollViews["overview.pageScroll"]
        for _ in 0..<4 where !shortcut.isHittable { page.swipeDown() }
        XCTAssertTrue(shortcut.isHittable)
        shortcut.tap()
        XCTAssertTrue(archived.waitForExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Archived shifts"].exists)
        XCTAssertEqual(app.staticTexts["overview.shiftCount.label"].label, "Total")
        XCTAssertFalse(app.staticTexts["overview.receipt.historyScope"].exists)
        shot("home-archive-shortcut", app)
        let archiveSearch = app.textFields["shiftHistory.search"]
        XCTAssertTrue(archiveSearch.isHittable)
        XCTAssertNotEqual(archiveSearch.value as? String, "SL-572")
        archiveSearch.tap()
        archiveSearch.typeText("no such work type")
        app.keyboards.buttons["Search"].tap()
        XCTAssertTrue(app.staticTexts["shiftHistory.noMatches"].waitForExistence(timeout: 8))
        XCTAssertFalse(archived.exists)
        shot("573-current-job-no-results", app)
        app.buttons["shiftHistory.clearSearch"].tap()
        XCTAssertTrue(archived.waitForExistence(timeout: 8))
        for title in ["Oldest first", "Highest amount first", "Lowest amount first", "Newest first"] {
            app.buttons["shiftHistory.searchOptions"].tap()
            app.buttons["Sort"].tap()
            app.buttons[title].tap()
            XCTAssertTrue(archived.exists)
        }
        app.buttons["shiftHistory.searchOptions"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Search settings")).firstMatch.tap()
        let filter = app.scrollViews["shiftHistory.filterScroll"]
        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["shiftHistory.date.month"].exists)
        XCTAssertTrue(app.buttons["shiftHistory.date.all"].exists)
        XCTAssertTrue(app.buttons["shiftHistory.date.custom"].exists)
        shot("573-current-job-filter", app)
        app.buttons["shiftHistory.cancel"].tap()
        XCTAssertTrue(archived.isHittable)
        app.buttons["shiftHistory.searchOptions"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Search settings")).firstMatch.tap()
        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        app.buttons["shiftHistory.date.custom"].tap()
        let sheetHeader = app.navigationBars["Filters"]
        XCTAssertTrue(sheetHeader.isHittable)
        let start = sheetHeader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 420)))
        XCTAssertTrue(filter.waitForNonExistence(timeout: 8))
        XCTAssertTrue(archived.isHittable)

        app.buttons["shiftHistory.searchOptions"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Search settings")).firstMatch.tap()
        let minimum = app.textFields["shiftHistory.amount.minimum"]
        for _ in 0..<4 where !minimum.isHittable { filter.swipeUp() }
        XCTAssertTrue(minimum.isHittable)
        minimum.tap()
        minimum.typeText("25")
        app.toolbars.buttons.firstMatch.tap()
        let apply = app.buttons["shiftHistory.apply"]
        for _ in 0..<4 where !apply.isHittable { filter.swipeUp() }
        apply.tap()
        XCTAssertTrue(app.staticTexts["shiftHistory.noMatches"].waitForExistence(timeout: 8))
        XCTAssertFalse(archived.exists)
        app.buttons["shiftHistory.reset"].tap()
        XCTAssertTrue(archived.isHittable)
        XCTAssertFalse(active.exists)
        archived.tap()
        let edit = app.buttons["overview.shift.57200000-0000-4000-8000-000000000002.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        shot("archive-expanded", app)
        edit.tap()
        let editor = app.scrollViews["editShift.screen"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        shot("archive-edit", app)
        let delete = app.buttons["editShift.delete"]
        for _ in 0..<4 where !delete.isHittable { editor.swipeUp() }
        XCTAssertTrue(delete.isHittable)
        delete.tap()
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(editor.exists)
        delete.tap()
        app.alerts.buttons["Delete Shift"].tap()
        XCTAssertTrue(app.staticTexts["overview.shiftHistory.empty"].waitForExistence(timeout: 8))
        XCTAssertFalse(archived.exists)
        shot("archive-empty", app)
        app.tabBars.buttons["tabs.home"].tap()
        XCTAssertEqual(saved.value as? String, "1")
        expectGross("12.35", in: app)
        app.terminate()
        let reopened = launch(language: "ru", size: "AccessibilityXXXL", reset: false)
        XCTAssertTrue(reopened.buttons["home.savedShifts"].waitForExistence(timeout: 15))
        XCTAssertEqual(reopened.buttons["home.savedShifts"].value as? String, "1")
        shot("home-ru-axxxl", reopened)
    }

    @MainActor
    func testHistoricalPaycheckAndNativeHomeSwipeRemainIndependentOfActiveHistory() {
        continueAfterFailure = false
        let app = launch(language: "en", size: "L", reset: true)
        let saved = app.buttons["home.savedShifts"]
        XCTAssertTrue(saved.waitForExistence(timeout: 20))
        let page = app.scrollViews["overview.pageScroll"]
        selectArchivedPaycheck(in: app)
        let paycheck = app.buttons["overview.checkPaycheck"]
        for _ in 0..<4 where !paycheck.isHittable { page.swipeDown() }
        XCTAssertTrue(paycheck.isHittable)
        paycheck.tap()
        let input = app.textFields["actualGrossEntry.amount.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText("20")
        let compare = app.buttons["actualGrossEntry.compare"]
        if !compare.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(compare.isHittable)
        compare.tap()
        let expected = app.staticTexts["paycheckResult.expected.value"]
        XCTAssertTrue(expected.waitForExistence(timeout: 8))
        XCTAssertTrue(expected.label.contains("24.69"))
        shot("historical-paycheck", app)

        app.terminate()
        let reopened = launch(language: "en", size: "L", reset: false)
        let current = reopened.cells["home.recentShift.57200000-0000-4000-8000-000000000001"]
        XCTAssertTrue(current.waitForExistence(timeout: 15))
        current.swipeLeft()
        let nativeDelete = reopened.buttons["Delete"]
        XCTAssertTrue(nativeDelete.waitForExistence(timeout: 8))
        nativeDelete.tap()
        reopened.alerts.buttons["Delete Shift"].tap()
        XCTAssertTrue(current.waitForNonExistence(timeout: 8))
        let reopenedSaved = reopened.buttons["home.savedShifts"]
        XCTAssertEqual(reopenedSaved.value as? String, "1")
        reopenedSaved.tap()
        XCTAssertTrue(reopened.staticTexts["overview.shiftHistory.empty"].waitForExistence(timeout: 8))
        shot("active-empty", reopened)
    }

    @MainActor
    func testWeeklyPayrollKeepsBothMonthsInRussian() throws {
        continueAfterFailure = false
        let app = launch(language: "ru", size: "L", reset: true, weekly: true)
        let saved = app.buttons["home.savedShifts"]
        XCTAssertTrue(saved.waitForExistence(timeout: 20))
        XCTAssertEqual(saved.value as? String, "2")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Stockholm"))
        let now = Date()
        let month = try XCTUnwrap(calendar.dateInterval(of: .month, for: now))
        let anchor = try XCTUnwrap(calendar.date(byAdding: .day, value: -2, to: month.start))
        let days = try XCTUnwrap(calendar.dateComponents([.day], from: anchor, to: now).day)
        let previous = app.buttons["overview.period.previous"]
        let page = app.scrollViews["overview.pageScroll"]
        for _ in 0..<(days / 7) {
            for _ in 0..<4 where !previous.isHittable { page.swipeUp() }
            XCTAssertTrue(previous.isHittable)
            previous.tap()
        }
        let gross = app.staticTexts["overview.expectedGross.amount"]
        let hasBothMonths = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "37,04"),
                                                     object: gross)
        XCTAssertEqual(XCTWaiter.wait(for: [hasBothMonths], timeout: 8), .completed)
        for _ in 0..<4 where !gross.isHittable { page.swipeUp() }
        XCTAssertTrue(gross.isHittable)
        shot("weekly-payroll-ru", app)

        app.terminate()
        let accessible = launch(language: "ru", size: "AccessibilityXXXL", reset: false)
        XCTAssertTrue(accessible.buttons["home.savedShifts"].waitForExistence(timeout: 15))
        accessible.tabBars.buttons["tabs.archive"].tap()
        let entry = accessible.cells["archive.shifts.entry"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        XCTAssertEqual(entry.value as? String, "1")
        shot("archive-landing-ru-axxxl", accessible)
        entry.tap()
        let row = accessible.buttons["overview.shift.57200000-0000-4000-8000-000000000002"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        for _ in 0..<4 where !row.isHittable { accessible.scrollViews["overview.pageScroll"].swipeUp() }
        XCTAssertTrue(row.isHittable)
        row.tap()
        let edit = accessible.buttons["overview.shift.57200000-0000-4000-8000-000000000002.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        for _ in 0..<4 where !edit.isHittable { accessible.scrollViews["overview.pageScroll"].swipeUp() }
        XCTAssertTrue(edit.isHittable)
        shot("archive-expanded-ru-axxxl", accessible)
    }

    @MainActor
    private func selectArchivedPaycheck(in app: XCUIApplication) {
        let page = app.scrollViews["overview.pageScroll"]
        let picker = app.buttons["home.calculation.chooseShift"]
        for _ in 0..<4 where !picker.isHittable { page.swipeUp() }
        XCTAssertTrue(picker.isHittable)
        picker.tap()
        let historic = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "8:00")).firstMatch
        XCTAssertTrue(historic.waitForExistence(timeout: 8))
        historic.tap()
        expectGross("24.69", in: app)
    }

    @MainActor
    private func expectGross(_ value: String, in app: XCUIApplication) {
        let amount = app.staticTexts["overview.expectedGross.amount"]
        let payroll = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", value),
                                                object: amount)
        XCTAssertEqual(XCTWaiter.wait(for: [payroll], timeout: 8), .completed)
    }

    @MainActor
    private func launch(language: String, size: String, reset: Bool, weekly: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SHIFTLEDGER_UI_TEST_STORE"] = "1"
        app.launchArguments = [
            "-AppleLanguages", "(\(language))", "-AppleLocale", language == "ru" ? "ru_RU" : "en_US",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)",
            "-AppleICUForce12HourTime", "YES", "-AppleICUForce24HourTime", "NO"
        ]
        if reset { app.launchArguments += ["-ui-testing-reset-store", "-ui-testing-seed-shift-months"] }
        if weekly { app.launchArguments.append("-ui-testing-shift-months-weekly") }
        app.launch()
        return app
    }

    @MainActor
    private func shot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "SL572-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
