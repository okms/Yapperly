import XCTest

@MainActor
final class Onboarding: XCTestCase {
  func testFirstUse() throws {
    #if targetEnvironment(simulator)
      let app = XCUIApplication()
      continueAfterFailure = false
      app.launch()
      XCTAssertTrue(app.buttons["Later"].waitForExistence(timeout: 8))
      app.buttons["Later"].tap()
      XCTAssertTrue(app.buttons["Set up dictation"].waitForExistence(timeout: 4))
      app.terminate()
      app.launch()
      XCTAssertTrue(app.buttons["Set up dictation"].waitForExistence(timeout: 5))
      app.buttons["Set up dictation"].tap()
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
}
