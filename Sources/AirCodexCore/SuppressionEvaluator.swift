import Foundation

public struct SuppressionRuleRecord: Hashable, Sendable {
  public var signature: SystemEventSignature
  public var scope: ActivationScope
  public var policy: ConsumptionPolicy

  public init(signature: SystemEventSignature, scope: ActivationScope, policy: ConsumptionPolicy) {
    self.signature = signature
    self.scope = scope
    self.policy = policy
  }
}

public struct SuppressionContext: Hashable, Sendable {
  public var mappingEnabled: Bool
  public var codexRunning: Bool
  public var codexFrontmost: Bool

  public init(mappingEnabled: Bool, codexRunning: Bool, codexFrontmost: Bool) {
    self.mappingEnabled = mappingEnabled
    self.codexRunning = codexRunning
    self.codexFrontmost = codexFrontmost
  }
}

public struct ArmedSystemEventGate: Sendable {
  private var pendingPresses: [SystemEventSignature: [UInt64]] = [:]
  private var pendingReleases: [SystemEventSignature: [UInt64]] = [:]

  public init() {}

  public mutating func arm(
    _ signature: SystemEventSignature,
    at timestamp: UInt64,
    windowNanoseconds: UInt64 = 150_000_000
  ) {
    pendingPresses[signature, default: []].append(timestamp + windowNanoseconds)
  }

  public mutating func consume(
    _ signature: SystemEventSignature,
    isKeyDown: Bool,
    at timestamp: UInt64
  ) -> Bool {
    prune(at: timestamp)
    if isKeyDown {
      guard consumeFirst(for: signature, from: &pendingPresses) else { return false }
      pendingReleases[signature, default: []].append(timestamp + 2_000_000_000)
      return true
    }
    return consumeFirst(for: signature, from: &pendingReleases)
  }

  public mutating func reset() {
    pendingPresses.removeAll()
    pendingReleases.removeAll()
  }

  private mutating func prune(at timestamp: UInt64) {
    pendingPresses = pendingPresses.compactMapValues { deadlines in
      let active = deadlines.filter { $0 >= timestamp }
      return active.isEmpty ? nil : active
    }
    pendingReleases = pendingReleases.compactMapValues { deadlines in
      let active = deadlines.filter { $0 >= timestamp }
      return active.isEmpty ? nil : active
    }
  }

  private func consumeFirst(
    for signature: SystemEventSignature,
    from storage: inout [SystemEventSignature: [UInt64]]
  ) -> Bool {
    guard var deadlines = storage[signature], !deadlines.isEmpty else { return false }
    deadlines.removeFirst()
    if deadlines.isEmpty {
      storage.removeValue(forKey: signature)
    } else {
      storage[signature] = deadlines
    }
    return true
  }
}

public enum SuppressionEvaluator {
  public static func shouldSuppress(
    _ signature: SystemEventSignature,
    rules: [SuppressionRuleRecord],
    context: SuppressionContext
  ) -> Bool {
    guard context.mappingEnabled else { return false }
    return rules.contains { rule in
      guard rule.signature == signature else { return false }
      switch rule.policy {
      case .never:
        return false
      case .always:
        return true
      case .whenActionRuns:
        return switch rule.scope {
        case .codexFrontmost: context.codexFrontmost
        case .codexRunning: context.codexRunning
        case .always: true
        }
      }
    }
  }
}
