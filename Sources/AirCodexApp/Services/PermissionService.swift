import AppKit
import ApplicationServices
import CoreGraphics
import Observation

@MainActor
@Observable
final class PermissionService {
  enum PermissionKind {
    case inputMonitoring
    case accessibility
  }

  private(set) var inputMonitoringGranted = false
  private(set) var accessibilityGranted = false

  init() {
    refresh()
  }

  func refresh() {
    inputMonitoringGranted = CGPreflightListenEventAccess()
    accessibilityGranted = AXIsProcessTrusted()
  }

  @discardableResult
  func requestInputMonitoring() -> Bool {
    let result = CGRequestListenEventAccess()
    refresh()
    return result
  }

  @discardableResult
  func requestAccessibility() -> Bool {
    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    let result = AXIsProcessTrustedWithOptions(options)
    refresh()
    return result
  }

  func openSystemSettings(_ kind: PermissionKind) {
    let path: String
    switch kind {
    case .inputMonitoring:
      path = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
    case .accessibility:
      path = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    }
    guard let url = URL(string: path) else { return }
    NSWorkspace.shared.open(url)
  }
}
