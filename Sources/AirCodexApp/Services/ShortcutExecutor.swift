import AirCodexCore
import CoreGraphics
import Foundation

struct ShortcutExecutor: Sendable {
  enum ShortcutError: LocalizedError {
    case eventCreationFailed

    var errorDescription: String? { "无法创建系统键盘事件" }
  }

  func post(_ shortcut: KeyboardShortcut) throws {
    guard
      let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: shortcut.keyCode, keyDown: true),
      let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: shortcut.keyCode, keyDown: false)
    else {
      throw ShortcutError.eventCreationFailed
    }
    let flags = cgFlags(from: shortcut.modifiers)
    keyDown.flags = flags
    keyUp.flags = flags
    keyDown.post(tap: .cghidEventTap)
    keyUp.post(tap: .cghidEventTap)
  }

  private func cgFlags(from modifiers: ShortcutModifiers) -> CGEventFlags {
    var result: CGEventFlags = []
    if modifiers.contains(.command) { result.insert(.maskCommand) }
    if modifiers.contains(.option) { result.insert(.maskAlternate) }
    if modifiers.contains(.control) { result.insert(.maskControl) }
    if modifiers.contains(.shift) { result.insert(.maskShift) }
    return result
  }
}
