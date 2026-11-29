import XCTest

final class SL570HomeShiftDeletionUITests: XCTestCase {
    @MainActor
    func testNativeDeletePreservesHistoryAndCalculation() throws {
        continueAfterFailure = false
        let app = launched(reset: true)
        let saved = app.buttons["home.savedShifts"]
        XCTAssertTrue(saved.waitForExistence(timeout: 15))
        try add(in: app, start: (11, "PM"), end: (1, "AM"), yesterday: true)
        try add(in: app, start: (6, "AM"), end: (7, "AM"))
        try add(in: app, start: (8, "AM"), end: (11, "AM"), withBreak: true)
        try add(in: app, start: (12, "PM"), end: (2, "PM"))
        try add(in: app, start: (4, "PM"), end: (8, "PM"))

        XCTAssertEqual(saved.value as? String, "5")
        let firstFour = recent(in: app).map(\.identifier)
        XCTAssertEqual(firstFour.count, 4)
        let latestID = try XCTUnwrap(firstFour.first)
        let gross = app.staticTexts["overview.expectedGross.amount"]
        XCTAssertTrue(gross.label.contains("400"), gross.label)
        shot("01-home-four-of-five")

        app.tabBars.buttons["Shifts"].tap()
        let search = app.textFields["shiftHistory.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        let originalHistory = history(in: app)
        XCTAssertEqual(originalHistory.count, 5)
        XCTAssertEqual(Array(originalHistory.prefix(4)), firstFour.map(ledgerID))
        app.buttons["shiftHistory.searchOptions"].tap()
        app.buttons["Sort"].tap()
        app.buttons["Oldest first"].tap()
        search.tap()
        search.typeText("Unnamed")
        app.keyboards.buttons["Search"].tap()
        XCTAssertEqual(history(in: app), Array(originalHistory.reversed()))
        app.tabBars.buttons["Home"].tap()

        let row = app.cells[latestID]
        let page = app.scrollViews["overview.pageScroll"]
        try visible(row, on: page, in: app)
        let beforeScroll = row.frame.midY
        let verticalStart = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        verticalStart.press(forDuration: 0.08, thenDragTo: verticalStart.withOffset(CGVector(dx: 0, dy: -48)),
                            withVelocity: .slow, thenHoldForDuration: 0.25)
        XCTAssertNotEqual(row.frame.midY, beforeScroll)
        try visible(row, on: page, in: app)
        row.tap()
        XCTAssertTrue(app.scrollViews["editShift.screen"].waitForExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        XCTAssertFalse(app.scrollViews["editShift.screen"].exists)

        try reveal(row, in: app, full: true)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.scrollViews["editShift.screen"].exists)
        XCTAssertEqual(saved.value as? String, "5")
        shot("02-native-delete-action")
        app.buttons["Delete"].tap()
        let confirmation = app.alerts["Delete forever?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        XCTAssertTrue(confirmation.staticTexts["Removes it from history and expected pay."].exists)
        shot("03-delete-confirmation")
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 8))
        XCTAssertEqual(saved.value as? String, "5")
        XCTAssertEqual(recent(in: app).map(\.identifier), firstFour)
        try reveal(row, in: app)
        app.buttons["Delete"].tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        confirmation.buttons["Delete Shift"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))
        XCTAssertEqual(saved.value as? String, "4")
        XCTAssertEqual(recent(in: app).map { ledgerID($0.identifier) }, Array(originalHistory.dropFirst()))
        XCTAssertTrue(gross.label.contains("200"), gross.label)
        let overnight = try XCTUnwrap(recent(in: app).last)
        XCTAssertTrue(overnight.label.contains("11:00"), overnight.label)
        shot("04-home-after-delete")
        try visible(overnight, on: page, in: app)
        shot("05-overnight-replacement")
        app.tabBars.buttons["Shifts"].tap()
        XCTAssertEqual(search.value as? String, "Unnamed")
        XCTAssertEqual(history(in: app), Array(originalHistory.dropFirst().reversed()))
        shot("06-shifts-reloaded")
        app.terminate()

        for (language, size) in [("ru", "L"), ("ru", "AccessibilityXXXL"), ("en", "AccessibilityXXXL")] {
            let localized = launched(language: language, size: size)
            let isRussian = language == "ru"
            let actionTitle = isRussian ? "Удалить" : "Delete"
            let confirmationTitle = isRussian ? "Удалить навсегда?" : "Delete forever?"
            let warning = isRussian ? "Смена исчезнет из истории и расчёта зарплаты."
                : "Removes it from history and expected pay."
            let count = localized.buttons["home.savedShifts"]
            XCTAssertTrue(count.waitForExistence(timeout: 12))
            XCTAssertEqual(count.value as? String, "4")
            XCTAssertFalse(localized.cells[latestID].exists)
            let target = try XCTUnwrap(recent(in: localized).first)
            try reveal(target, in: localized, action: actionTitle)
            shot("07-\(language)-\(size)-native-delete")
            localized.buttons[actionTitle].tap()
            let alert = localized.alerts[confirmationTitle]
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            XCTAssertTrue(alert.staticTexts[warning].exists)
            shot("08-\(language)-\(size)-confirmation")
            alert.buttons[isRussian ? "Отмена" : "Cancel"].tap()
            XCTAssertEqual(count.value as? String, "4")
            localized.terminate()
        }

        let reopened = launched()
        let reopenedSaved = reopened.buttons["home.savedShifts"]
        XCTAssertTrue(reopenedSaved.waitForExistence(timeout: 12))
        XCTAssertEqual(reopenedSaved.value as? String, "4")
        XCTAssertFalse(reopened.cells[latestID].exists)
        let oldID = try XCTUnwrap(recent(in: reopened).last?.identifier)
        let old = reopened.cells[oldID]
        try visible(old, on: reopened.scrollViews["overview.pageScroll"], in: reopened)
        old.tap()
        let edit = reopened.scrollViews["editShift.screen"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        let deleteInEdit = reopened.buttons["editShift.delete"]
        try reachable(deleteInEdit, scroll: edit)
        deleteInEdit.tap()
        reopened.alerts.buttons["Delete Shift"].tap()
        XCTAssertTrue(old.waitForNonExistence(timeout: 8))
        XCTAssertEqual(reopenedSaved.value as? String, "3")
        let reopenedGross = reopened.staticTexts["overview.expectedGross.amount"]
        XCTAssertTrue(reopenedGross.label.contains("200"), reopenedGross.label)
        for count in [2, 1, 0] {
            let nextID = try XCTUnwrap(recent(in: reopened).first?.identifier)
            let next = reopened.cells[nextID]
            try reveal(next, in: reopened)
            reopened.buttons["Delete"].tap()
            let alert = reopened.alerts["Delete forever?"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            alert.buttons["Delete Shift"].tap()
            XCTAssertTrue(next.waitForNonExistence(timeout: 8))
            XCTAssertEqual(reopenedSaved.value as? String, String(count))
        }
        XCTAssertTrue(reopened.staticTexts["home.latestShifts.empty"].exists)
        XCTAssertFalse(reopened.buttons["overview.checkPaycheck"].isEnabled)
        shot("09-empty-home")
    }

    @MainActor
    func testActiveAmountFilterSurvivesHomeDeletion() throws {
        continueAfterFailure = false
        let app = launched(reset: true)
        let saved = app.buttons["home.savedShifts"]
        XCTAssertTrue(saved.waitForExistence(timeout: 15))
        try add(in: app, start: (6, "AM"), end: (7, "AM"))
        try add(in: app, start: (8, "AM"), end: (10, "AM"))
        XCTAssertEqual(saved.value as? String, "2")
        let homeIDs = recent(in: app).map(\.identifier)
        XCTAssertEqual(homeIDs.count, 2)
        let matchingID = try XCTUnwrap(homeIDs.first)
        let remainingID = try XCTUnwrap(homeIDs.last)

        app.tabBars.buttons["Shifts"].tap()
        XCTAssertEqual(Set(history(in: app)), Set(homeIDs.map(ledgerID)))
        app.buttons["shiftHistory.searchOptions"].tap()
        let settings = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Search settings")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let form = app.scrollViews["shiftHistory.filterScroll"]
        let minimum = app.textFields["shiftHistory.amount.minimum"]
        try reachable(minimum, scroll: form)
        minimum.tap()
        minimum.typeText("150")
        app.toolbars.buttons["Done"].tap()
        let apply = app.buttons["shiftHistory.apply"]
        try reachable(apply, scroll: form)
        apply.tap()
        XCTAssertTrue(app.staticTexts["Showing 1 of 2"].waitForExistence(timeout: 8))
        XCTAssertEqual(history(in: app), [ledgerID(matchingID)])
        app.tabBars.buttons["Home"].tap()
        XCTAssertEqual(saved.value as? String, "2")
        XCTAssertEqual(Set(recent(in: app).map(\.identifier)), Set(homeIDs))
        try reveal(app.cells[matchingID], in: app)
        app.buttons["Delete"].tap()
        let alert = app.alerts["Delete forever?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        alert.buttons["Delete Shift"].tap()
        XCTAssertTrue(app.cells[matchingID].waitForNonExistence(timeout: 8))
        XCTAssertEqual(saved.value as? String, "1")
        XCTAssertEqual(recent(in: app).map(\.identifier), [remainingID])
        app.tabBars.buttons["Shifts"].tap()
        XCTAssertTrue(app.staticTexts["Showing 0 of 1"].waitForExistence(timeout: 8))
        XCTAssertTrue(history(in: app).isEmpty)
        XCTAssertTrue((app.buttons["shiftHistory.searchOptions"].value as? String)?.contains("1 active filter") == true)
        let reset = app.buttons["shiftHistory.reset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 8))
        reset.tap()
        XCTAssertEqual(history(in: app), [ledgerID(remainingID)])
        XCTAssertFalse(app.buttons[ledgerID(matchingID)].exists)
        shot("SL570-active-filter-after-reset")
    }

    @MainActor
    private func launched(reset: Bool = false, language: String = "en", size: String = "L") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SHIFTLEDGER_UI_TEST_STORE"] = "1"
        let locale = language == "en" ? "en_US" : "ru_RU"
        app.launchArguments = ["-ui-testing-seed-job", "-AppleLanguages", "(\(language))", "-AppleLocale", locale,
                               "-AppleICUForce24HourTime", "NO", "-AppleICUForce12HourTime", "YES",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"]
        if reset { app.launchArguments.append("-ui-testing-reset-store") }
        app.launch()
        return app
    }

    @MainActor
    private func history(in app: XCUIApplication) -> [String] {
        app.buttons.matching(NSPredicate(format: "identifier MATCHES %@",
                                         "overview[.]shift[.][0-9A-Fa-f-]{36}"))
            .allElementsBoundByIndex.map(\.identifier)
    }

    private func ledgerID(_ homeID: String) -> String {
        "overview.shift." + homeID.dropFirst("home.recentShift.".count)
    }

    @MainActor
    private func reveal(_ row: XCUIElement, in app: XCUIApplication, action: String = "Delete",
                        full: Bool = false) throws {
        let page = app.scrollViews["overview.pageScroll"]
        try visible(row, on: page, in: app)
        let viewportTop = page.frame.minY
        let viewportBottom = app.tabBars.firstMatch.frame.minY
        let y = (max(row.frame.minY, viewportTop) + min(row.frame.maxY, viewportBottom)) / 2
        let base = app.coordinate(withNormalizedOffset: .zero)
        let start = base.withOffset(CGVector(dx: row.frame.minX + row.frame.width * 0.94, dy: y))
        let end = base.withOffset(CGVector(dx: row.frame.minX + row.frame.width * (full ? 0.06 : 0.48), dy: y))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertTrue(app.buttons[action].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons[action].isHittable)
    }

    @MainActor
    private func visible(_ row: XCUIElement, on page: XCUIElement, in app: XCUIApplication) throws {
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let top = max(page.frame.minY, app.navigationBars.firstMatch.frame.maxY)
        let bottom = app.tabBars.firstMatch.frame.minY
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let anchor = origin.withOffset(CGVector(dx: page.frame.midX, dy: (top + bottom) / 2))
        for _ in 0..<10 {
            if row.isHittable && row.frame.midY >= top + 30 && row.frame.midY <= bottom - 30 { return }
            let delta: CGFloat = row.frame.midY < top + 30 ? 116 : -116
            anchor.press(forDuration: 0.08, thenDragTo: anchor.withOffset(CGVector(dx: 0, dy: delta)),
                         withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTAssertTrue(row.isHittable, row.identifier)
    }

    @MainActor
    private func recent(in app: XCUIApplication) -> [XCUIElement] {
        app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.recentShift.")).allElementsBoundByIndex
    }

    @MainActor
    private func reachable(_ element: XCUIElement, scroll: XCUIElement, towardTop: Bool = false) throws {
        XCTAssertTrue(element.waitForExistence(timeout: 8))
        for _ in 0..<8 where !element.isHittable {
            if towardTop { scroll.swipeDown() } else { scroll.swipeUp() }
        }
        XCTAssertTrue(element.isHittable, element.identifier)
    }

    @MainActor
    private func add(in app: XCUIApplication, start: (Int, String), end: (Int, String),
                     yesterday: Bool = false, withBreak: Bool = false) throws {
        let add = app.buttons["overview.addShift"]
        try reachable(add, scroll: app.scrollViews["overview.pageScroll"])
        add.tap()
        let form = app.scrollViews["addShift.screen"]
        XCTAssertTrue(form.waitForExistence(timeout: 8))
        func set(_ identifier: String, _ time: (Int, String), minute: String = "00", previousDay: Bool = false) throws {
            let button = app.buttons[identifier]
            try reachable(button, scroll: form)
            button.tap()
            let picker = app.datePickers.firstMatch
            XCTAssertTrue(picker.waitForExistence(timeout: 8))
            let wheels = picker.pickerWheels.allElementsBoundByIndex
            XCTAssertEqual(wheels.count, 4)
            if previousDay {
                let wheel = wheels[0]
                let original = wheel.value as? String
                let center = wheel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                center.press(forDuration: 0.2, thenDragTo: center.withOffset(CGVector(dx: 0, dy: 36)),
                             withVelocity: .slow, thenHoldForDuration: 0.2)
                XCTAssertNotEqual(wheel.value as? String, original)
            }
            wheels[1].adjust(toPickerWheelValue: String(time.0))
            wheels[2].adjust(toPickerWheelValue: minute)
            wheels[3].adjust(toPickerWheelValue: time.1)
            app.navigationBars.buttons["Done"].tap()
        }
        try set("addShift.start", start, previousDay: yesterday)
        try set("addShift.end", end)
        if withBreak {
            let toggle = app.switches["addShift.unpaidBreak"]
            try reachable(toggle, scroll: form)
            toggle.tap()
            try set("addShift.breakStart", (9, "AM"))
            try set("addShift.breakEnd", (9, "AM"), minute: "30")
        }
        let save = app.navigationBars.buttons["Save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.buttons["home.savedShifts"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
