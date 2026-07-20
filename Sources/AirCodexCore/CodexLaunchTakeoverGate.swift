import Foundation

public struct CodexLaunchTakeoverGate: Sendable {
  public static let codexBundleIdentifier = "com.openai.codex"

  public private(set) var isManagedRelaunchInProgress = false
  private let handledProcessLimit = 32
  private var handledProcessIdentifiers: Set<Int32> = []
  private var handledProcessOrder: [Int32] = []

  public init() {}

  public mutating func shouldHandleLaunch(
    bundleIdentifier: String?,
    processIdentifier: Int32,
    isEnabled: Bool
  ) -> Bool {
    guard isEnabled,
      bundleIdentifier == Self.codexBundleIdentifier,
      processIdentifier > 0
    else { return false }

    guard handledProcessIdentifiers.insert(processIdentifier).inserted else { return false }
    handledProcessOrder.append(processIdentifier)
    if handledProcessOrder.count > handledProcessLimit {
      handledProcessIdentifiers.remove(handledProcessOrder.removeFirst())
    }
    return !isManagedRelaunchInProgress
  }

  public mutating func beginManagedRelaunch() {
    isManagedRelaunchInProgress = true
  }

  public mutating func endManagedRelaunch() {
    isManagedRelaunchInProgress = false
  }
}
