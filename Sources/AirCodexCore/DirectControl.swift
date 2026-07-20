import Foundation

public enum CodexDirectStatus: String, Codable, Hashable, Sendable {
  case codexNotRunning
  case restartRequired
  case probing
  case ready
  case noActiveThread
  case incompatible
}

public enum CodexControlSurfacePlacement: String, Codable, Hashable, Sendable {
  case main
  case side

  public var displayName: String {
    switch self {
    case .main: "主对话"
    case .side: "侧边对话"
    }
  }
}

public struct CodexModelOption: Codable, Hashable, Identifiable, Sendable {
  public var id: String { model }
  public var model: String
  public var displayName: String
  public var reasoningEfforts: [String]
  public var defaultReasoningEffort: String

  public init(
    model: String,
    displayName: String,
    reasoningEfforts: [String],
    defaultReasoningEffort: String
  ) {
    self.model = model
    self.displayName = displayName
    self.reasoningEfforts = reasoningEfforts
    self.defaultReasoningEffort = defaultReasoningEffort
  }
}

public struct CodexDirectSnapshot: Codable, Hashable, Sendable {
  public var status: CodexDirectStatus
  public var message: String
  public var codexRunning: Bool
  public var codexFrontmost: Bool
  public var bridgeReachable: Bool
  public var surfacePlacement: CodexControlSurfacePlacement?
  public var threadID: String?
  public var isNewTask: Bool
  public var model: String?
  public var reasoningEffort: String?
  public var fastModeEnabled: Bool?
  public var fastModeToggleAvailable: Bool
  public var goalEditorAvailable: Bool
  public var hasGoal: Bool?
  public var availableModels: [CodexModelOption]

  public init(
    status: CodexDirectStatus = .codexNotRunning,
    message: String = "等待 Codex",
    codexRunning: Bool = false,
    codexFrontmost: Bool = false,
    bridgeReachable: Bool = false,
    surfacePlacement: CodexControlSurfacePlacement? = nil,
    threadID: String? = nil,
    isNewTask: Bool = false,
    model: String? = nil,
    reasoningEffort: String? = nil,
    fastModeEnabled: Bool? = nil,
    fastModeToggleAvailable: Bool = false,
    goalEditorAvailable: Bool = false,
    hasGoal: Bool? = nil,
    availableModels: [CodexModelOption] = []
  ) {
    self.status = status
    self.message = message
    self.codexRunning = codexRunning
    self.codexFrontmost = codexFrontmost
    self.bridgeReachable = bridgeReachable
    self.surfacePlacement = surfacePlacement
    self.threadID = threadID
    self.isNewTask = isNewTask
    self.model = model
    self.reasoningEffort = reasoningEffort
    self.fastModeEnabled = fastModeEnabled
    self.fastModeToggleAvailable = fastModeToggleAvailable
    self.goalEditorAvailable = goalEditorAvailable
    self.hasGoal = hasGoal
    self.availableModels = availableModels
  }

  public var isReady: Bool { status == .ready }

  public var codexState: CodexState {
    CodexState(
      isRunning: codexRunning,
      isFrontmost: codexFrontmost,
      model: model,
      reasoningEffort: reasoningEffort,
      isConfirmed: isReady && (threadID != nil || isNewTask),
      statusMessage: message
    )
  }
}
