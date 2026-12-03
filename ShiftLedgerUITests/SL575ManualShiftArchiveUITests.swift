import XCTest

final class SL575ManualShiftArchiveUITests: XCTestCase {
    private let current = "57200000-0000-4000-8000-000000000001"
    private let historical = "57200000-0000-4000-8000-000000000002"

    @MainActor
    func testNativeArchiveRestoreResetAndRelaunch() throws {
        continueAfterFailure = false
        let app = launch()
        let saved = app.buttons["home.savedShifts"]
        XCTAssertEqual(saved.value as? String, "2")
        let page = app.scrollViews["overview.pageScroll"]
        let picker = app.buttons["home.calculation.chooseShift"]
        reveal(picker, in: page)
        picker.tap()
        let oldPeriod = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "8:00")).firstMatch
        XCTAssertTrue(oldPeriod.waitForExistence(timeout: 8))
        oldPeriod.tap()
        let gross = app.staticTexts["overview.expectedGross.amount"]
        XCTAssertTrue(gross.label.contains("24.69"))

        let homeRow = app.cells["home.recentShift.\(current)"]
        reveal(homeRow, in: page, upward: false)
        homeRow.swipeLeft()
        let swipe = app.buttons["Archive shift"]
        XCTAssertTrue(swipe.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Delete"].exists)
        shot("home-swipe", app)
        swipe.tap()
        XCTAssertTrue(homeRow.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(saved.value as? String, "2")
        XCTAssertTrue(gross.label.contains("24.69"))

        app.tabBars.buttons["tabs.shifts"].tap()
        let row = app.buttons["overview.shift.\(current)"]
        XCTAssertTrue(app.staticTexts["overview.shiftHistory.empty"].waitForExistence(timeout: 8))
        XCTAssertFalse(row.exists)
        openArchive(app, count: "2")
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        app.buttons["shiftHistory.searchOptions"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Search settings")).firstMatch.tap()
        let month = app.buttons["shiftHistory.date.month"]
        XCTAssertTrue(month.waitForExistence(timeout: 8))
        month.tap()
        let filter = app.scrollViews["shiftHistory.filterScroll"]
        let apply = app.buttons["shiftHistory.apply"]
        reveal(apply, in: filter)
        apply.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["overview.shift.\(historical)"].exists)
        shot("archive-this-month", app)

        row.tap()
        let restore = app.buttons["overview.shift.\(current).restore"]
        reveal(restore, in: page)
        XCTAssertTrue(app.buttons["overview.shift.\(current).edit"].exists)
        XCTAssertTrue(app.buttons["overview.shift.\(current).archiveOptions"].exists)
        shot("archive-expanded", app)
        restore.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))

        app.tabBars.buttons["tabs.shifts"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["overview.shift.\(current).archive"].exists)
        shot("restored-active", app)
        row.tap()
        let archive = app.buttons["overview.shift.\(current).archive"]
        reveal(archive, in: page)
        XCTAssertTrue(app.buttons["overview.shift.\(current).edit"].exists)
        shot("active-expanded", app)
        resetDisposition(current, in: app)
        XCTAssertTrue(row.exists)
        XCTAssertFalse(app.buttons["overview.shift.\(current).archiveOptions"].exists)

        // Re-archive, edit the existing shift, then reset from forceArchived.
        reveal(archive, in: page)
        archive.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))
        openArchive(app)
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let edit = app.buttons["overview.shift.\(current).edit"]
        reveal(edit, in: page)
        edit.tap()
        let editor = app.scrollViews["editShift.screen"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        let end = app.buttons["editShift.end"]
        reveal(end, in: editor)
        end.tap()
        let datePicker = app.datePickers.firstMatch
        XCTAssertTrue(datePicker.waitForExistence(timeout: 8))
        datePicker.pickerWheels.element(boundBy: 1).adjust(toPickerWheelValue: "2")
        app.navigationBars.buttons["Done"].tap()
        let save = app.navigationBars.buttons["Save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(row.exists)
        if !app.buttons["overview.shift.\(current).archiveOptions"].exists { row.tap() }
        XCTAssertTrue(row.label.contains("24.69"))
        resetDisposition(current, in: app)
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))

        // Remove This Month and restore the automatically archived previous-month shift.
        app.buttons["shiftHistory.reset"].tap()
        let pastRow = app.buttons["overview.shift.\(historical)"]
        XCTAssertTrue(pastRow.waitForExistence(timeout: 8))
        pastRow.tap()
        let restorePast = app.buttons["overview.shift.\(historical).restore"]
        reveal(restorePast, in: page)
        restorePast.tap()
        XCTAssertTrue(pastRow.waitForNonExistence(timeout: 8))
        app.tabBars.buttons["tabs.home"].tap()
        XCTAssertTrue(gross.label.contains("24.69"))
        XCTAssertEqual(saved.value as? String, "2")
        app.terminate()

        let reopened = launch(reset: false)
        reopened.tabBars.buttons["tabs.shifts"].tap()
        XCTAssertTrue(reopened.buttons["overview.shift.\(historical)"].waitForExistence(timeout: 10))
        XCTAssertTrue(reopened.buttons["overview.shift.\(current)"].exists)
        reopened.buttons["overview.shift.\(historical)"].tap()
        XCTAssertTrue(reopened.buttons["overview.shift.\(historical).archiveOptions"].exists)
        reopened.tabBars.buttons["tabs.home"].tap()
        XCTAssertEqual(reopened.buttons["home.savedShifts"].value as? String, "2")
        let reopenedRow = reopened.cells["home.recentShift.\(current)"]
        reveal(reopenedRow, in: reopened.scrollViews["overview.pageScroll"])
        reopenedRow.swipeLeft()
        let delete = reopened.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 8))
        delete.tap()
        XCTAssertTrue(reopened.alerts.buttons["Cancel"].waitForExistence(timeout: 8))
        reopened.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(reopenedRow.exists)
    }

    @MainActor
    func testRussianAccessibilityExpandedActions() {
        continueAfterFailure = false
        let app = launch(language: "ru", size: "AccessibilityXXXL")
        app.tabBars.buttons["tabs.shifts"].tap()
        let row = app.buttons["overview.shift.\(current)"]
        let page = app.scrollViews["overview.pageScroll"]
        reveal(row, in: page)
        row.tap()
        let edit = app.buttons["overview.shift.\(current).edit"]
        let archive = app.buttons["overview.shift.\(current).archive"]
        reveal(archive, in: page)
        XCTAssertEqual(archive.label, "Архивировать смену")
        XCTAssertGreaterThanOrEqual(archive.frame.height, 44)
        XCTAssertGreaterThanOrEqual(edit.frame.height, 44)
        XCTAssertFalse(edit.frame.intersects(archive.frame))
        shot("ru-axxxl-active", app)
        archive.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))
        openArchive(app, count: "2")
        reveal(row, in: page)
        row.tap()
        let restore = app.buttons["overview.shift.\(current).restore"]
        let options = app.buttons["overview.shift.\(current).archiveOptions"]
        reveal(options, in: page)
        XCTAssertEqual(restore.label, "Восстановить смену")
        XCTAssertEqual(options.label, "Параметры архива")
        XCTAssertGreaterThanOrEqual(restore.frame.height, 44)
        XCTAssertGreaterThanOrEqual(options.frame.height, 44)
        XCTAssertFalse(edit.frame.intersects(restore.frame))
        XCTAssertFalse(restore.frame.intersects(options.frame))
        shot("ru-axxxl-archive", app)
        options.tap()
        XCTAssertTrue(app.buttons["По правилам автоархива"].waitForExistence(timeout: 8))
        app.buttons["По правилам автоархива"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))
    }

    @MainActor
    func testRussianStandardExpandedActions() {
        continueAfterFailure = false
        let app = launch(language: "ru")
        app.tabBars.buttons["tabs.shifts"].tap()
        let row = app.buttons["overview.shift.\(current)"]
        let page = app.scrollViews["overview.pageScroll"]
        reveal(row, in: page)
        row.tap()
        let archive = app.buttons["overview.shift.\(current).archive"]
        reveal(archive, in: page)
        XCTAssertEqual(archive.label, "Архивировать смену")
        XCTAssertGreaterThanOrEqual(archive.frame.height, 44)
        shot("ru-standard-active", app)
        archive.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))
        openArchive(app, count: "2")
        reveal(row, in: page)
        row.tap()
        let restore = app.buttons["overview.shift.\(current).restore"]
        let options = app.buttons["overview.shift.\(current).archiveOptions"]
        reveal(options, in: page)
        XCTAssertEqual(restore.label, "Восстановить смену")
        XCTAssertGreaterThanOrEqual(options.frame.height, 44)
        shot("ru-standard-archive", app)
        restore.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))
    }

    @MainActor
    private func openArchive(_ app: XCUIApplication, count: String? = nil) {
        app.tabBars.buttons["tabs.archive"].tap()
        if app.otherElements["archive.shifts.screen"].exists { return }
        let entry = app.cells["archive.shifts.entry"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        if let count { XCTAssertEqual(entry.value as? String, count) }
        entry.tap()
        XCTAssertTrue(app.otherElements["archive.shifts.screen"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func resetDisposition(_ id: String, in app: XCUIApplication) {
        let options = app.buttons["overview.shift.\(id).archiveOptions"]
        reveal(options, in: app.scrollViews["overview.pageScroll"])
        options.tap()
        let reset = app.buttons["Reset to automatic"]
        XCTAssertTrue(reset.waitForExistence(timeout: 8))
        reset.tap()
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in scroll: XCUIElement, upward: Bool = true) {
        XCTAssertTrue(element.waitForExistence(timeout: 8))
        for _ in 0..<6 where !element.isHittable {
            if upward { scroll.swipeUp() } else { scroll.swipeDown() }
        }
        XCTAssertTrue(element.isHittable, element.debugDescription)
    }

    @MainActor
    private func launch(language: String = "en", size: String = "L", reset: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SHIFTLEDGER_UI_TEST_STORE"] = "1"
        app.launchArguments = [
            "-AppleLanguages", "(\(language))", "-AppleLocale", language == "ru" ? "ru_RU" : "en_US",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)",
            "-AppleICUForce12HourTime", "YES", "-AppleICUForce24HourTime", "NO"
        ]
        if reset { app.launchArguments += ["-ui-testing-reset-store", "-ui-testing-seed-shift-months"] }
        app.launch()
        XCTAssertTrue(app.buttons["home.savedShifts"].waitForExistence(timeout: 15))
        return app
    }

    @MainActor
    private func shot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "SL575-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
