import AppKit
import SwiftUI
import os

@main
enum AirCodexMain {
  @MainActor
  static func main() {
    let application = NSApplication.shared
    let delegate = AirCodexApplicationDelegate()
    application.setActivationPolicy(.regular)
    application.delegate = delegate
    application.run()
    _ = delegate
  }
}

@MainActor
final class AirCodexApplicationDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private let logger = Logger(subsystem: "com.zhaoyuxuan.aircodex", category: "Lifecycle")
  private let model = AppModel()
  private var window: NSWindow?
  private var statusItem: NSStatusItem?

  func applicationDidFinishLaunching(_ notification: Notification) {
    installMainMenu()
    installStatusItem()
    Task { await model.start() }
    // Window restoration from an earlier SwiftUI lifecycle can finish after
    // applicationDidFinishLaunching. Create the authoritative AppKit window on
    // the next run-loop turn so restoration cannot order it out again.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
      self?.createMainWindow()
      NSApp.activate(ignoringOtherApps: true)
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    showMainWindow()
    return true
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  private func createMainWindow() {
    guard window == nil else {
      showMainWindow()
      return
    }
    let rootView = RootView()
      .environment(model)
      .frame(minWidth: 1_100, minHeight: 700)
    let hostingView = NSHostingView(rootView: rootView)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1_320, height: 820),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = "AirCodex"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isMovableByWindowBackground = true
    window.minSize = NSSize(width: 1_100, height: 700)
    window.backgroundColor = NSColor(red: 0.035, green: 0.045, blue: 0.055, alpha: 1)
    window.contentView = hostingView
    window.delegate = self
    window.center()
    self.window = window
    NSApp.activate(ignoringOtherApps: true)
    window.orderFrontRegardless()
    window.makeKey()
    logger.info(
      "Created main window #\(window.windowNumber); visible=\(window.isVisible); appWindows=\(NSApp.windows.count)")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak window] in
      guard let self, let window else { return }
      window.orderFrontRegardless()
      window.makeKey()
      self.logger.info("Main window after launch: visible=\(window.isVisible); appWindows=\(NSApp.windows.count)")
    }
  }

  @objc private func showMainWindow() {
    if window == nil { createMainWindow() }
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  @objc private func toggleMapping() {
    model.setMappingEnabled(!model.profile.mappingEnabled)
    rebuildStatusMenu()
  }

  @objc private func openDiagnostics() {
    model.selectedSection = .diagnostics
    showMainWindow()
  }

  @objc private func refreshCodex() {
    model.refreshCodexState()
  }

  @objc private func checkForUpdates() {
    model.checkForUpdates()
  }

  @objc private func terminate() {
    model.stop()
    NSApp.terminate(nil)
  }

  private func installStatusItem() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(systemSymbolName: "keyboard.badge.ellipsis", accessibilityDescription: "AirCodex")
    statusItem = item
    rebuildStatusMenu()
  }

  private func rebuildStatusMenu() {
    let menu = NSMenu()
    menu.addItem(withTitle: "打开 AirCodex", action: #selector(showMainWindow), keyEquivalent: "")
    menu.addItem(
      withTitle: model.profile.mappingEnabled ? "暂停映射" : "启用映射", action: #selector(toggleMapping), keyEquivalent: "")
    menu.addItem(withTitle: "设备诊断", action: #selector(openDiagnostics), keyEquivalent: "")
    menu.addItem(withTitle: "刷新 Codex 状态", action: #selector(refreshCodex), keyEquivalent: "")
    menu.addItem(withTitle: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: "")
    menu.addItem(.separator())
    menu.addItem(withTitle: "退出 AirCodex", action: #selector(terminate), keyEquivalent: "q")
    for item in menu.items { item.target = self }
    statusItem?.menu = menu
  }

  private func installMainMenu() {
    let mainMenu = NSMenu()
    let appItem = NSMenuItem()
    mainMenu.addItem(appItem)
    let appMenu = NSMenu()
    appMenu.addItem(
      withTitle: "关于 AirCodex", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    let quit = appMenu.addItem(withTitle: "退出 AirCodex", action: #selector(terminate), keyEquivalent: "q")
    quit.target = self
    appItem.submenu = appMenu

    let controlItem = NSMenuItem()
    mainMenu.addItem(controlItem)
    let controlMenu = NSMenu(title: "控制")
    let toggle = controlMenu.addItem(withTitle: "暂停/启用映射", action: #selector(toggleMapping), keyEquivalent: "p")
    toggle.keyEquivalentModifierMask = [.command, .option]
    toggle.target = self
    let refresh = controlMenu.addItem(withTitle: "刷新 Codex 状态", action: #selector(refreshCodex), keyEquivalent: "r")
    refresh.keyEquivalentModifierMask = [.command, .option]
    refresh.target = self
    controlItem.submenu = controlMenu
    NSApp.mainMenu = mainMenu
  }
}
