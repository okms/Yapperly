import XCTest

@MainActor
final class Onboarding: XCTestCase {
  private func openYapperlyInApps(_ settings: XCUIApplication) -> Bool {
    let list = settings.collectionViews.firstMatch
    let entry = list.descendants(matching: .any).matching(
      NSPredicate(format: "label == 'Yapperly'")
    ).firstMatch
    guard list.cells.firstMatch.waitForExistence(timeout: 15) else { return false }
    // Search Apps has a separate index that can lag behind the installed list.
    // On a clean simulator Yapperly is near the bottom of the alphabetical list.
    for _ in 0..<6 {
      if entry.isHittable {
        entry.tap()
        return true
      }
      settings.swipeUp()
    }
    if entry.wait(for: \.isHittable, toEqual: true, timeout: 5) {
      entry.tap()
      return true
    }
    return false
  }

  func testFirstUse() throws {
    #if targetEnvironment(simulator)
      let app = XCUIApplication()
      continueAfterFailure = false
      app.launch()
      XCTAssertTrue(app.buttons["Later"].waitForExistence(timeout: 8))
      XCTAssertTrue(app.descendants(matching: .any)["providerKeyHelp"].exists)
      let languages = app.buttons["dictationLanguages"]
      XCTAssertTrue(languages.waitForExistence(timeout: 4))
      languages.tap()
      let norwegian = app.buttons["spokenLanguage.nb-NO"]
      let english = app.buttons["spokenLanguage.en-US"]
      let automatic = app.buttons["spokenLanguage.auto"]
      XCTAssertTrue(norwegian.waitForExistence(timeout: 4))
      XCTAssertTrue(norwegian.isSelected && english.isSelected)
      automatic.tap()
      XCTAssertTrue(automatic.isSelected)
      norwegian.tap()
      XCTAssertTrue(norwegian.isSelected && !english.isSelected)
      english.tap()
      XCTAssertTrue(norwegian.isSelected && english.isSelected)
      app.buttons["Done"].tap()
      app.buttons["gemini-transcribe-live-1"].firstMatch.tap()
      let browse = app.buttons["browseModels"]
      XCTAssertTrue(browse.waitForExistence(timeout: 4))
      browse.tap()
      XCTAssertTrue(app.buttons["Discover models"].waitForExistence(timeout: 4))
      let lists = app.segmentedControls.firstMatch
      XCTAssertTrue(lists.buttons["Recommended"].isSelected)
      lists.buttons["Compatible"].tap()
      XCTAssertTrue(lists.buttons["Compatible"].isSelected)
      lists.buttons["All models"].tap()
      XCTAssertTrue(lists.buttons["All models"].isSelected)
      lists.buttons["Recommended"].tap()
      app.buttons["Close"].tap()
      XCTAssertTrue(app.buttons["Close"].waitForNonExistence(timeout: 4))
      app.buttons["setupSave"].tap()
      XCTAssertTrue(app.staticTexts["Enter your API key to continue."].waitForExistence(timeout: 3))
      app.buttons["Later"].tap()
      XCTAssertTrue(app.buttons["Set up dictation"].waitForExistence(timeout: 4))
      app.terminate()
      app.launch()
      XCTAssertTrue(app.buttons["Set up dictation"].waitForExistence(timeout: 5))
      app.buttons["Use the Yapperly keyboard"].tap()
      let shortcut = app.buttons["keyboardSettings"]
      XCTAssertTrue(shortcut.waitForExistence(timeout: 4))
      let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
      let keyboards = settings.descendants(matching: .any).matching(
        NSPredicate(format: "label BEGINSWITH 'Keyboards'")
      ).firstMatch
      // A new install can be missing from search even when it is in the Apps list.
      // Reopen Settings once if neither route has registered the keyboard yet.
      for attempt in 0..<2 {
        if attempt > 0 {
          settings.terminate()
          app.activate()
          XCTAssertTrue(shortcut.wait(for: \.isHittable, toEqual: true, timeout: 8))
        }
        shortcut.tap()
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 8))
        if keyboards.waitForExistence(timeout: 10) { break }
        guard settings.buttons["General"].exists else { continue }
        let apps = settings.buttons["Apps"]
        if !apps.isHittable { settings.swipeUp() }
        guard apps.wait(for: \.isHittable, toEqual: true, timeout: 6) else { continue }
        apps.tap()
        guard openYapperlyInApps(settings) else { continue }
        if keyboards.waitForExistence(timeout: 10) { break }
      }
      XCTAssertTrue(keyboards.waitForExistence(timeout: 6), settings.debugDescription)
      keyboards.tap()
      let disposable = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "YapperlyConsentTest"
      let keyboard = disposable
        ? settings.switches["org.yapperly.qa.Yapperly.Keyboard"] : settings.switches.firstMatch
      XCTAssertTrue(keyboard.waitForExistence(timeout: 8), settings.debugDescription)
      if disposable {
        keyboard.coordinate(
          withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)
        ).tap()
        XCTAssertTrue(
          settings.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[c] 'Allow Full Access'")
          ).firstMatch.waitForExistence(timeout: 5), settings.debugDescription)
      }
      app.activate()
      XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
      let resume = app.collectionViews.buttons["Set up dictation"]
      XCTAssertTrue(resume.wait(for: \.isHittable, toEqual: true, timeout: 5))
      resume.tap()
      let field = app.secureTextFields["setupKey"]
      XCTAssertTrue(field.waitForExistence(timeout: 5))
      field.tap()
      field.typeText("placeholder-for-ui-test\n")
      XCTAssertTrue(app.buttons["Start dictation"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.staticTexts["First dictation"].exists)
      app.terminate()
      app.launch()
      XCTAssertTrue(app.buttons["Start dictation"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.staticTexts["First dictation"].exists)
      app.buttons["Start dictation"].tap()
      let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      let prompt = springboard.alerts.firstMatch
      XCTAssertTrue(prompt.waitForExistence(timeout: 8))
      let deny = prompt.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Don'")).firstMatch
      XCTAssertTrue(deny.exists)
      deny.tap()
      XCTAssertTrue(app.buttons["Open microphone settings"].waitForExistence(timeout: 6))
      app.terminate()
      app.launch()
      XCTAssertTrue(app.buttons["Open microphone settings"].waitForExistence(timeout: 6))
    #else
      throw XCTSkip("Use a fresh, disposable simulator.")
    #endif
  }

  func testHistoryAndWritingTools() throws {
    #if targetEnvironment(simulator)
      let app = XCUIApplication()
      continueAfterFailure = false
      app.launch()
      let later = app.buttons["Later"]
      if later.waitForExistence(timeout: 3) { later.tap() }
      let tools = app.buttons["Dictation tools"]
      XCTAssertTrue(tools.waitForExistence(timeout: 8))
      tools.tap()
      app.buttons["Writing presets and dictionary"].tap()
      XCTAssertTrue(app.navigationBars["Writing"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.staticTexts["Word replacements"].exists)
      let dictionary = app.staticTexts["Vocabulary dictionary"]
      if !dictionary.exists {
        app.staticTexts["Word replacements"].swipeUp()
        XCTAssertTrue(dictionary.waitForExistence(timeout: 4))
        dictionary.swipeDown()
      } else {
        XCTAssertTrue(dictionary.exists)
      }
      let preset = app.buttons["New preset"]
      let addPreset = app.buttons["Add preset"]
      XCTAssertTrue(addPreset.exists)
      addPreset.tap()
      XCTAssertTrue(preset.waitForExistence(timeout: 3))
      preset.tap()
      let name = app.textFields.matching(identifier: "presetName").firstMatch
      XCTAssertTrue(name.waitForExistence(timeout: 3))
      name.tap()
      name.press(forDuration: 1.1)
      if app.menuItems["Select All"].exists { app.menuItems["Select All"].tap() }
      name.typeText("UI test preset")
      app.buttons["Save"].tap()

      tools.tap()
      app.buttons["History"].tap()
      XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 5))
      XCTAssertTrue(
        app.staticTexts[
          "Keep the last 30 results. Turning this off stops future saves. Delete existing entries below."
        ].exists)
      let done = app.buttons["Done"]
      XCTAssertTrue(done.exists)
      done.tap()
      XCTAssertTrue(tools.waitForExistence(timeout: 3))
      app.terminate()
    #else
      throw XCTSkip("Use an iOS simulator.")
    #endif
  }
}
