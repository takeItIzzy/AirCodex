import Foundation

public enum CodexActionCapability: String, Codable, Sendable {
  case shortcut
  case direct
  case none
}

public struct ActionDescriptor: Identifiable, Hashable, Sendable {
  public var id: String { action.storageKey }
  public var action: CodexAction
  public var title: String
  public var subtitle: String
  public var symbolName: String
  public var capability: CodexActionCapability

  public init(
    action: CodexAction,
    title: String,
    subtitle: String,
    symbolName: String,
    capability: CodexActionCapability
  ) {
    self.action = action
    self.title = title
    self.subtitle = subtitle
    self.symbolName = symbolName
    self.capability = capability
  }
}

public enum ActionCatalog {
  public static let all: [ActionDescriptor] = [
    .init(action: .none, title: "未映射", subtitle: "保留物理按键原行为", symbolName: "minus.circle", capability: .none),
    .init(action: .newTask, title: "新建任务", subtitle: "⌘N", symbolName: "plus.bubble", capability: .shortcut),
    .init(action: .quickChat, title: "快速聊天", subtitle: "⌘⌥N", symbolName: "bolt.bubble", capability: .shortcut),
    .init(action: .toggleSidebar, title: "切换侧边栏", subtitle: "⌘B", symbolName: "sidebar.left", capability: .shortcut),
    .init(
      action: .openReview, title: "打开 Review", subtitle: "⌃⇧G", symbolName: "doc.text.magnifyingglass",
      capability: .shortcut),
    .init(action: .toggleTerminal, title: "切换终端", subtitle: "⌃`", symbolName: "terminal", capability: .shortcut),
    .init(action: .searchTasks, title: "搜索任务", subtitle: "⌘G", symbolName: "magnifyingglass", capability: .shortcut),
    .init(
      action: .findInTask, title: "任务内查找", subtitle: "⌘F", symbolName: "text.magnifyingglass", capability: .shortcut),
    .init(
      action: .cycleModels, title: "循环 Sol / Terra / Luna", subtitle: "直接更新当前任务，不打开选择器",
      symbolName: "arrow.triangle.2.circlepath", capability: .direct),
    .init(
      action: .selectModel(.sol), title: "选择 Sol", subtitle: "复杂任务", symbolName: "sun.max", capability: .direct),
    .init(
      action: .selectModel(.terra), title: "选择 Terra", subtitle: "通用任务", symbolName: "globe.americas",
      capability: .direct),
    .init(
      action: .selectModel(.luna), title: "选择 Luna", subtitle: "高吞吐任务", symbolName: "moon.stars",
      capability: .direct),
    .init(
      action: .adjustReasoning(delta: 1), title: "提高推理强度", subtitle: "向上移动一个等级",
      symbolName: "gauge.with.dots.needle.67percent", capability: .direct),
    .init(
      action: .adjustReasoning(delta: -1), title: "降低推理强度", subtitle: "向下移动一个等级",
      symbolName: "gauge.with.dots.needle.33percent", capability: .direct),
    .init(
      action: .cycleReasoning, title: "循环推理强度", subtitle: "依次切换可用等级", symbolName: "dial.medium",
      capability: .direct),
    .init(
      action: .toggleFastMode, title: "切换速度模式", subtitle: "直接切换 Fast，不打开模型菜单",
      symbolName: "bolt.fill", capability: .direct),
    .init(
      action: .manageGoal, title: "切换目标模式", subtitle: "调用 Codex 原生目标开关，与规划模式独立",
      symbolName: "scope", capability: .direct),
  ]

  public static func descriptor(for action: CodexAction) -> ActionDescriptor {
    all.first(where: { $0.action == action })
      ?? .init(action: action, title: action.storageKey, subtitle: "", symbolName: "questionmark", capability: .none)
  }

  public static func defaultShortcut(for action: CodexAction) -> KeyboardShortcut? {
    switch action {
    case .newTask:
      KeyboardShortcut(keyCode: 45, modifiers: [.command], displayName: "⌘N")
    case .quickChat:
      KeyboardShortcut(keyCode: 45, modifiers: [.command, .option], displayName: "⌘⌥N")
    case .toggleSidebar:
      KeyboardShortcut(keyCode: 11, modifiers: [.command], displayName: "⌘B")
    case .openReview:
      KeyboardShortcut(keyCode: 5, modifiers: [.control, .shift], displayName: "⌃⇧G")
    case .toggleTerminal:
      KeyboardShortcut(keyCode: 50, modifiers: [.control], displayName: "⌃`")
    case .searchTasks:
      KeyboardShortcut(keyCode: 5, modifiers: [.command], displayName: "⌘G")
    case .findInTask:
      KeyboardShortcut(keyCode: 3, modifiers: [.command], displayName: "⌘F")
    default:
      nil
    }
  }
}
