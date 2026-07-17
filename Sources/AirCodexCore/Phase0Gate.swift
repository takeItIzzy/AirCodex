import Foundation

public struct Phase0Evidence: Codable, Hashable, Sendable {
  public var bleDeviceConnected: Bool
  public var inputMonitoringGranted: Bool
  public var accessibilityGranted: Bool
  public var eventTapActive: Bool
  public var learnedControlCount: Int
  public var totalControlCount: Int
  public var duplicateSignatureGroupCount: Int
  public var systemEventCorrelationCount: Int
  public var suppressionObserved: Bool
  public var codexRunning: Bool
  public var directBridgeReady: Bool
  public var modelActionConfirmed: Bool
  public var reasoningActionConfirmed: Bool

  public init(
    bleDeviceConnected: Bool,
    inputMonitoringGranted: Bool,
    accessibilityGranted: Bool,
    eventTapActive: Bool,
    learnedControlCount: Int,
    totalControlCount: Int,
    duplicateSignatureGroupCount: Int,
    systemEventCorrelationCount: Int,
    suppressionObserved: Bool,
    codexRunning: Bool,
    directBridgeReady: Bool,
    modelActionConfirmed: Bool,
    reasoningActionConfirmed: Bool
  ) {
    self.bleDeviceConnected = bleDeviceConnected
    self.inputMonitoringGranted = inputMonitoringGranted
    self.accessibilityGranted = accessibilityGranted
    self.eventTapActive = eventTapActive
    self.learnedControlCount = learnedControlCount
    self.totalControlCount = totalControlCount
    self.duplicateSignatureGroupCount = duplicateSignatureGroupCount
    self.systemEventCorrelationCount = systemEventCorrelationCount
    self.suppressionObserved = suppressionObserved
    self.codexRunning = codexRunning
    self.directBridgeReady = directBridgeReady
    self.modelActionConfirmed = modelActionConfirmed
    self.reasoningActionConfirmed = reasoningActionConfirmed
  }
}

public enum Phase0CheckID: String, Codable, CaseIterable, Identifiable, Sendable {
  case bleDevice
  case inputMonitoring
  case accessibility
  case hardwareLearned
  case signaturesUnique
  case systemEventCorrelation
  case suppression
  case codexRunning
  case directBridge
  case modelControl
  case reasoningControl

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .bleDevice: "Air75 V3 · BLE"
    case .inputMonitoring: "Input Monitoring"
    case .accessibility: "Accessibility"
    case .hardwareLearned: "九项硬件学习"
    case .signaturesUnique: "硬件签名唯一"
    case .systemEventCorrelation: "系统事件关联"
    case .suppression: "原行为抑制"
    case .codexRunning: "Codex 运行"
    case .directBridge: "Codex Direct Bridge"
    case .modelControl: "模型动作确认"
    case .reasoningControl: "推理动作确认"
    }
  }
}

public struct Phase0Check: Codable, Hashable, Identifiable, Sendable {
  public var id: Phase0CheckID
  public var passed: Bool
  public var detail: String

  public init(id: Phase0CheckID, passed: Bool, detail: String) {
    self.id = id
    self.passed = passed
    self.detail = detail
  }
}

public struct Phase0Assessment: Codable, Hashable, Sendable {
  public var generatedAt: Date
  public var evidence: Phase0Evidence
  public var checks: [Phase0Check]

  public init(generatedAt: Date = Date(), evidence: Phase0Evidence, checks: [Phase0Check]) {
    self.generatedAt = generatedAt
    self.evidence = evidence
    self.checks = checks
  }

  public var isGo: Bool { checks.allSatisfy(\.passed) }
}

public enum Phase0Gate {
  public static func assess(_ evidence: Phase0Evidence, at date: Date = Date()) -> Phase0Assessment {
    let learnedAll =
      evidence.totalControlCount > 0
      && evidence.learnedControlCount == evidence.totalControlCount
    let unique = learnedAll && evidence.duplicateSignatureGroupCount == 0
    let suppressionPassed = evidence.eventTapActive && evidence.suppressionObserved

    return Phase0Assessment(
      generatedAt: date,
      evidence: evidence,
      checks: [
        .init(
          id: .bleDevice,
          passed: evidence.bleDeviceConnected,
          detail: evidence.bleDeviceConnected ? "已检测到 Bluetooth LE 设备" : "等待 Air75 V3 BLE"
        ),
        .init(
          id: .inputMonitoring,
          passed: evidence.inputMonitoringGranted,
          detail: evidence.inputMonitoringGranted ? "已授权" : "需要系统授权"
        ),
        .init(
          id: .accessibility,
          passed: evidence.accessibilityGranted,
          detail: evidence.accessibilityGranted ? "已授权" : "需要系统授权"
        ),
        .init(
          id: .hardwareLearned,
          passed: learnedAll,
          detail: "\(evidence.learnedControlCount)/\(evidence.totalControlCount)"
        ),
        .init(
          id: .signaturesUnique,
          passed: unique,
          detail: unique ? "九个签名互不重复" : "重复组 \(evidence.duplicateSignatureGroupCount)"
        ),
        .init(
          id: .systemEventCorrelation,
          passed: evidence.systemEventCorrelationCount > 0,
          detail: "已关联 \(evidence.systemEventCorrelationCount) 个系统事件"
        ),
        .init(
          id: .suppression,
          passed: suppressionPassed,
          detail: suppressionPassed ? "已观察到映射规则丢弃原事件" : "尚未完成已映射事件抑制实测"
        ),
        .init(
          id: .codexRunning,
          passed: evidence.codexRunning,
          detail: evidence.codexRunning ? "com.openai.codex 在线" : "Codex 未运行"
        ),
        .init(
          id: .directBridge,
          passed: evidence.directBridgeReady,
          detail: evidence.directBridgeReady ? "thread/settings/update 可用" : "直接控制能力尚未就绪"
        ),
        .init(
          id: .modelControl,
          passed: evidence.modelActionConfirmed,
          detail: evidence.modelActionConfirmed ? "目标模型已由响应与渲染状态确认" : "尚未确认 Sol/Terra/Luna 动作"
        ),
        .init(
          id: .reasoningControl,
          passed: evidence.reasoningActionConfirmed,
          detail: evidence.reasoningActionConfirmed ? "推理等级已由响应与渲染状态确认" : "尚未确认推理强度动作"
        ),
      ]
    )
  }
}
