import Foundation
import Testing

@testable import YapperCore

@Test func macDeepLinkValidTargets() {
  #expect(MacDeepLink(url: URL(string: "yapperly://keyboard")!) == .keyboard)
  #expect(MacDeepLink(url: URL(string: "yapperly://settings")!) == .settings)
  #expect(MacDeepLink(url: URL(string: "yapperly://record")!) == .recordToggle)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/toggle")!) == .recordToggle)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/start")!) == .recordStart)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/stop")!) == .recordStop)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/cancel")!) == .recordCancel)
}

@Test func macDeepLinkCaseInsensitiveSchemeHostAndSegments() {
  #expect(MacDeepLink(url: URL(string: "YAPPERLY://KEYBOARD")!) == .keyboard)
  #expect(MacDeepLink(url: URL(string: "YapperLy://Settings")!) == .settings)
  #expect(MacDeepLink(url: URL(string: "yapperly://RECORD")!) == .recordToggle)
  #expect(MacDeepLink(url: URL(string: "yapperly://RECORD/START")!) == .recordStart)
  #expect(MacDeepLink(url: URL(string: "yapperly://Record/Stop")!) == .recordStop)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/CANCEL")!) == .recordCancel)
}

@Test func macDeepLinkTrailingSlashesAreCleanedUp() {
  #expect(MacDeepLink(url: URL(string: "yapperly://keyboard/")!) == .keyboard)
  #expect(MacDeepLink(url: URL(string: "yapperly://settings/")!) == .settings)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/")!) == .recordToggle)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/toggle/")!) == .recordToggle)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/start/")!) == .recordStart)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/stop/")!) == .recordStop)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/cancel/")!) == .recordCancel)
}

@Test func macDeepLinkRejectsUnknownHostsAndPaths() {
  #expect(MacDeepLink(url: URL(string: "yapperly://")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://unknown")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://keyboard/extra")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://settings/start")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/unknown")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/start/extra")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/start/stop")!) == nil)
}

@Test func macDeepLinkRejectsForeignSchemes() {
  #expect(MacDeepLink(url: URL(string: "https://keyboard")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperrly://keyboard")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapplr://record/start")!) == nil)
  #expect(MacDeepLink(url: URL(string: "http://yapperly/keyboard")!) == nil)
}

@Test func macDeepLinkRejectsQueryFragmentPortAndCredentials() {
  #expect(MacDeepLink(url: URL(string: "yapperly://keyboard?x=1")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/start?mode=fast")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://record/stop#top")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://settings#section")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://record:8080/start")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://user@keyboard")!) == nil)
  #expect(MacDeepLink(url: URL(string: "yapperly://user:pass@record/start")!) == nil)
}