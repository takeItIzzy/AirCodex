import Foundation

public struct InputMatcher: Sendable {
  public init() {}

  public func control(
    matching event: HIDEventRecord,
    device: DeviceIdentity,
    profile: MappingProfile
  ) -> PhysicalControlID? {
    guard profile.mappingEnabled, event.isActuation else { return nil }
    return profile.bindings.first { binding in
      guard binding.signature?.matches(event, deviceFingerprint: device.fingerprint) == true else {
        return false
      }
      // Air75's built-in brightness layer and F14/F15 are byte-for-byte
      // identical on BLE. Refuse the ambiguous signature so F1/F2 remain
      // native brightness keys; the UI asks the user to reassign the custom
      // slot to an unused usage (for example F19/F20) and learn it again.
      if device.isAir75, binding.signature?.conflictsWithBrightnessLayer == true {
        return false
      }
      return true
    }?.control
  }

  public func duplicateSignatureGroups(in profile: MappingProfile) -> [[PhysicalControlID]] {
    let learned = profile.bindings.compactMap { binding -> (HIDSignature, PhysicalControlID)? in
      guard let signature = binding.signature else { return nil }
      return (signature, binding.control)
    }
    let grouped = Dictionary(grouping: learned, by: \.0)
    return grouped.values
      .map { $0.map(\.1) }
      .filter { $0.count > 1 }
      .sorted { $0[0].rawValue < $1[0].rawValue }
  }
}

public struct GuidedLearningSession: Sendable, Equatable {
  public private(set) var pendingControls: [PhysicalControlID] = []
  public private(set) var completedCount = 0
  public private(set) var activeControl: PhysicalControlID?
  public private(set) var capturedControl: PhysicalControlID?

  public init() {}

  public var isActive: Bool { !pendingControls.isEmpty }
  public var nextControl: PhysicalControlID? { pendingControls.first }

  @discardableResult
  public mutating func start(_ controls: [PhysicalControlID]) -> PhysicalControlID? {
    pendingControls = controls
    completedCount = 0
    capturedControl = nil
    activeControl = controls.first
    return activeControl
  }

  public mutating func markCaptured(_ control: PhysicalControlID) -> Bool {
    guard activeControl == control, pendingControls.first == control else { return false }
    activeControl = nil
    capturedControl = control
    return true
  }

  /// Confirms the current capture but deliberately leaves the next control paused.
  /// The caller must invoke `armNext()` before another HID event can be learned.
  @discardableResult
  public mutating func confirmCaptured(_ control: PhysicalControlID) -> PhysicalControlID? {
    guard capturedControl == control, pendingControls.first == control else { return nil }
    pendingControls.removeFirst()
    completedCount += 1
    capturedControl = nil
    activeControl = nil
    return pendingControls.first
  }

  @discardableResult
  public mutating func retryCaptured() -> PhysicalControlID? {
    guard let capturedControl, pendingControls.first == capturedControl else { return nil }
    self.capturedControl = nil
    activeControl = capturedControl
    return activeControl
  }

  @discardableResult
  public mutating func armNext() -> PhysicalControlID? {
    guard activeControl == nil, capturedControl == nil else { return nil }
    activeControl = pendingControls.first
    return activeControl
  }

  public mutating func cancel() {
    pendingControls.removeAll()
    completedCount = 0
    activeControl = nil
    capturedControl = nil
  }
}

public enum HIDLearningCandidateSelector {
  public static func best(
    in events: [HIDEventRecord],
    for control: PhysicalControlID
  ) -> HIDEventRecord? {
    events
      .filter(\.isActuation)
      // Air75 knob gestures are reported by the Consumer, relative, or
      // vendor-defined interfaces. Extended F13-F24 inputs are also valid
      // remap targets; ordinary keyboard-page traffic remains ignored so
      // typing cannot overwrite a pending knob capture.
      .filter { control.isKeySlot || $0.usagePage != 0x07 || isExtendedFunctionKey($0) }
      .max { lhs, rhs in
        let lhsScore = score(lhs, for: control)
        let rhsScore = score(rhs, for: control)
        if lhsScore == rhsScore { return lhs.timestamp > rhs.timestamp }
        return lhsScore < rhsScore
      }
  }

  private static func score(_ event: HIDEventRecord, for control: PhysicalControlID) -> Int {
    let isKeyboardArray = event.usagePage == 0x07 && event.usage == UInt32.max
    let isConsumerControl = event.usagePage == 0x0C
    let isSignedRelativeValue = event.logicalMin < 0 && event.logicalMax > 0
    let isVendorDefined = event.usagePage >= 0xFF00
    let isKeyboardControl = event.usagePage == 0x07

    if control.isKeySlot {
      if isKeyboardArray { return 900 }
      if isConsumerControl { return 800 }
      if isVendorDefined { return 700 }
      if isKeyboardControl { return 600 }
      if isSignedRelativeValue { return 500 }
    } else {
      if isExtendedFunctionKey(event) { return 950 }
      if isSignedRelativeValue { return 900 }
      if isConsumerControl { return 850 }
      if isVendorDefined { return 800 }
      if isKeyboardArray { return 700 }
      if isKeyboardControl { return 600 }
    }
    return 100
  }

  private static func isExtendedFunctionKey(_ event: HIDEventRecord) -> Bool {
    guard event.usagePage == 0x07 else { return false }
    let keyboardUsage = event.usage == UInt32.max ? UInt32(exactly: event.value) : event.usage
    guard let keyboardUsage else { return false }
    return (0x68...0x73).contains(keyboardUsage)
  }
}

public enum SystemEventCorrelator {
  public static func nearestKeyDown(
    to timestamp: UInt64,
    in events: [SystemEventRecord],
    windowNanoseconds: UInt64 = 120_000_000,
    expectedKind: SystemEventKind? = nil
  ) -> SystemEventRecord? {
    events
      .filter(\.isKeyDown)
      .filter { expectedKind == nil || $0.signature.kind == expectedKind }
      .filter { absoluteDifference($0.timestamp, timestamp) <= windowNanoseconds }
      .min {
        absoluteDifference($0.timestamp, timestamp)
          < absoluteDifference($1.timestamp, timestamp)
      }
  }

  private static func absoluteDifference(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
    lhs >= rhs ? lhs - rhs : rhs - lhs
  }
}

public struct KnobAccumulator: Sendable {
  public private(set) var pendingDelta = 0
  public private(set) var lastTimestamp: UInt64?
  public var mergeWindowNanoseconds: UInt64

  public init(mergeWindowNanoseconds: UInt64 = 40_000_000) {
    self.mergeWindowNanoseconds = mergeWindowNanoseconds
  }

  public mutating func push(delta: Int, timestamp: UInt64) -> Int? {
    guard delta != 0 else { return nil }
    if let lastTimestamp, timestamp > lastTimestamp,
      timestamp - lastTimestamp > mergeWindowNanoseconds
    {
      let completed = pendingDelta
      pendingDelta = delta
      self.lastTimestamp = timestamp
      return completed == 0 ? nil : completed
    }
    pendingDelta += delta
    lastTimestamp = timestamp
    return nil
  }

  public mutating func drain() -> Int {
    defer {
      pendingDelta = 0
      lastTimestamp = nil
    }
    return pendingDelta
  }
}
