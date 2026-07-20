import AirCodexCore
import Foundation

enum CodexDirectError: LocalizedError, Sendable {
  case endpointUnavailable
  case rendererUnavailable
  case bridgeUnavailable
  case noActiveThread
  case incompatible(String)
  case confirmationTimedOut(String)
  case requestFailed(String)

  var status: CodexDirectStatus {
    switch self {
    case .endpointUnavailable: .restartRequired
    case .noActiveThread: .noActiveThread
    case .rendererUnavailable, .bridgeUnavailable, .incompatible, .confirmationTimedOut, .requestFailed:
      .incompatible
    }
  }

  var invalidatesDirectControl: Bool {
    if case .confirmationTimedOut = self { return false }
    return true
  }

  var errorDescription: String? {
    switch self {
    case .endpointUnavailable:
      "Codex 正在运行，但未启用直接控制。请从 AirCodex 重启 Codex。"
    case .rendererUnavailable:
      "已连接调试端口，但没有找到可控制的 Codex 窗口。"
    case .bridgeUnavailable:
      "当前 Codex 未暴露可用的渲染层消息桥；AirCodex 已停止直接控制。"
    case .noActiveThread:
      "Codex 当前没有可控制的本地任务或新任务编辑器。"
    case .incompatible(let detail):
      "当前 Codex 与 AirCodex 直接控制不兼容：\(detail)"
    case .confirmationTimedOut(let detail):
      "Codex 已接收控制，但状态确认超时：\(detail)"
    case .requestFailed(let detail):
      "Codex 直接控制请求失败：\(detail)"
    }
  }
}

actor CodexDirectService {
  static let debuggingPort = 49_373
  static let debuggingArguments = [
    "--remote-debugging-address=127.0.0.1",
    "--remote-debugging-port=\(debuggingPort)",
  ]

  private struct DevToolsTarget: Decodable, Sendable {
    var id: String
    var title: String
    var type: String
    var url: String
    var webSocketDebuggerUrl: String
  }

  private struct ControlSurface: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
      case thread(String)
      case newTask
    }

    var kind: Kind
    var composerID: String
    var placement: CodexControlSurfacePlacement

    var threadID: String? {
      guard case .thread(let threadID) = kind else { return nil }
      return threadID
    }

    var isNewTask: Bool {
      guard case .newTask = kind else { return false }
      return true
    }
  }

  private struct TargetContext: Sendable {
    var target: DevToolsTarget
    var surface: ControlSurface
    var model: String
    var effort: String?
    var fastModeEnabled: Bool?
    var fastModeToggleAvailable: Bool
    var goalEditorAvailable: Bool
    var hasGoal: Bool?
    var catalog: [CodexModelOption]
  }

  private struct RendererCapability: Sendable {
    var bridgeAvailable: Bool
    var composerID: String?
    var placement: CodexControlSurfacePlacement?
    var threadID: String?
    var isNewTask: Bool
    var composerControllerAvailable: Bool
    var composerDirectSetterAvailable: Bool
    var visible: Bool
    var model: String?
    var modelLabel: String?
    var effort: String?
    var fastModeEnabled: Bool?
    var fastModeToggleAvailable: Bool
    var goalEditorAvailable: Bool
    var hasGoal: Bool?

    var surface: ControlSurface? {
      guard let composerID, let placement else { return nil }
      if let threadID {
        return ControlSurface(
          kind: .thread(threadID),
          composerID: composerID,
          placement: placement
        )
      }
      if isNewTask, composerControllerAvailable, composerDirectSetterAvailable {
        return ControlSurface(
          kind: .newTask,
          composerID: composerID,
          placement: placement
        )
      }
      return nil
    }
  }

  private struct SelectedTarget: Sendable {
    var target: DevToolsTarget
    var capability: RendererCapability
  }

  private struct BridgeResponse: Sendable {
    var result: [String: JSONValue]
  }

  private enum JSONValue: Sendable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(_ value: Any) {
      switch value {
      case let value as String: self = .string(value)
      case let value as NSNumber:
        if CFGetTypeID(value) == CFBooleanGetTypeID() {
          self = .bool(value.boolValue)
        } else {
          self = .number(value.doubleValue)
        }
      case let value as [String: Any]:
        self = .object(value.mapValues(JSONValue.init))
      case let value as [Any]:
        self = .array(value.map(JSONValue.init))
      default: self = .null
      }
    }

    var string: String? {
      guard case .string(let value) = self else { return nil }
      return value
    }

    var object: [String: JSONValue]? {
      guard case .object(let value) = self else { return nil }
      return value
    }

    var array: [JSONValue]? {
      guard case .array(let value) = self else { return nil }
      return value
    }
  }

  private let session: URLSession
  private var context: TargetContext?
  private var commandID = 0

  init() {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 4
    configuration.timeoutIntervalForResource = 5
    session = URLSession(configuration: configuration)
  }

  func reset() {
    context = nil
  }

  func isDebuggingEndpointAvailable() async -> Bool {
    guard let url = URL(string: "http://127.0.0.1:\(Self.debuggingPort)/json/version") else {
      return false
    }
    var request = URLRequest(url: url)
    request.timeoutInterval = 0.35
    do {
      let (_, response) = try await session.data(for: request)
      return (response as? HTTPURLResponse)?.statusCode == 200
    } catch {
      return false
    }
  }

  func probe(requiredModels: [ModelReference]) async throws -> CodexDirectSnapshot {
    context = nil
    let selected = try await selectActiveTarget()
    guard let surface = selected.capability.surface else {
      throw CodexDirectError.noActiveThread
    }
    let modelResponse = try await request(
      target: selected.target,
      threadID: surface.threadID,
      method: "model/list",
      params: ["includeHidden": false]
    )
    let catalog = try parseCatalog(modelResponse.result)
    try validate(requiredModels: requiredModels, in: catalog)

    guard
      let currentModel = rendererModel(
        model: selected.capability.model,
        label: selected.capability.modelLabel,
        in: catalog
      )
    else {
      throw CodexDirectError.incompatible("无法从当前任务读取模型")
    }
    guard
      let currentEffort = selected.capability.effort,
      currentModel.reasoningEfforts.contains(currentEffort)
    else {
      throw CodexDirectError.incompatible("无法从当前任务读取有效的推理强度")
    }

    if let threadID = surface.threadID {
      _ = try await request(
        target: selected.target,
        threadID: threadID,
        method: "thread/settings/update",
        params: ["model": currentModel.model, "effort": currentEffort]
      )
    } else if !selected.capability.composerDirectSetterAvailable {
      throw CodexDirectError.incompatible("新任务编辑器没有暴露可用的无弹窗设置控制器")
    }

    let confirmed = try await inspect(selected.target, composerID: surface.composerID)
    guard confirmed.surface == surface else {
      throw CodexDirectError.noActiveThread
    }
    guard
      let confirmedModel = rendererModel(
        model: confirmed.model,
        label: confirmed.modelLabel,
        in: catalog
      ),
      confirmedModel.model == currentModel.model,
      confirmed.effort == currentEffort
    else {
      throw CodexDirectError.incompatible("能力探测后无法确认当前模型与推理强度")
    }

    context = TargetContext(
      target: selected.target,
      surface: surface,
      model: confirmedModel.model,
      effort: confirmed.effort,
      fastModeEnabled: confirmed.fastModeEnabled,
      fastModeToggleAvailable: confirmed.fastModeToggleAvailable,
      goalEditorAvailable: confirmed.goalEditorAvailable,
      hasGoal: confirmed.hasGoal,
      catalog: catalog
    )
    return snapshot(from: context!)
  }

  func selectModel(_ reference: ModelReference, requiredModels: [ModelReference]) async throws
    -> CodexDirectSnapshot
  {
    let current = try await requireContext(requiredModels: requiredModels)
    guard let option = modelOption(for: reference, in: current.catalog) else {
      throw CodexDirectError.incompatible("模型目录中找不到 \(reference.displayName)")
    }
    return try await update(model: option.model, effort: nil, current: current)
  }

  func cycleModels(_ cycle: [ModelReference]) async throws -> CodexDirectSnapshot {
    guard !cycle.isEmpty else { throw CodexDirectError.incompatible("模型循环为空") }
    let current = try await requireContext(requiredModels: cycle)
    let currentIndex =
      cycle.firstIndex { reference in
        modelOption(for: reference, in: current.catalog)?.model == current.model
      } ?? -1
    let reference = cycle[(currentIndex + 1) % cycle.count]
    guard let option = modelOption(for: reference, in: current.catalog) else {
      throw CodexDirectError.incompatible("模型目录中找不到 \(reference.displayName)")
    }
    return try await update(model: option.model, effort: nil, current: current)
  }

  func adjustReasoning(delta: Int, requiredModels: [ModelReference]) async throws -> CodexDirectSnapshot {
    let current = try await requireContext(requiredModels: requiredModels)
    guard let model = current.catalog.first(where: { $0.model == current.model }) else {
      throw CodexDirectError.incompatible("当前模型 \(current.model) 不在模型目录中")
    }
    guard !model.reasoningEfforts.isEmpty else {
      throw CodexDirectError.incompatible("当前模型没有可调推理等级")
    }
    let effort = current.effort ?? model.defaultReasoningEffort
    let currentIndex =
      model.reasoningEfforts.firstIndex(of: effort)
      ?? model.reasoningEfforts.firstIndex(of: model.defaultReasoningEffort)
      ?? 0
    let targetIndex = min(max(currentIndex + delta, 0), model.reasoningEfforts.count - 1)
    guard targetIndex != currentIndex else { return snapshot(from: current) }
    return try await updateReasoningEffort(model.reasoningEfforts[targetIndex], current: current)
  }

  func cycleReasoning(requiredModels: [ModelReference]) async throws -> CodexDirectSnapshot {
    let current = try await requireContext(requiredModels: requiredModels)
    guard let model = current.catalog.first(where: { $0.model == current.model }) else {
      throw CodexDirectError.incompatible("当前模型 \(current.model) 不在模型目录中")
    }
    guard !model.reasoningEfforts.isEmpty else {
      throw CodexDirectError.incompatible("当前模型没有可调推理等级")
    }
    let effort = current.effort ?? model.defaultReasoningEffort
    let currentIndex = model.reasoningEfforts.firstIndex(of: effort) ?? -1
    let target = model.reasoningEfforts[(currentIndex + 1) % model.reasoningEfforts.count]
    return try await updateReasoningEffort(target, current: current)
  }

  func toggleFastMode(requiredModels: [ModelReference]) async throws -> CodexDirectSnapshot {
    let current = try await requireContext(requiredModels: requiredModels)
    guard current.fastModeToggleAvailable, let wasEnabled = current.fastModeEnabled else {
      throw CodexDirectError.incompatible("当前编辑器没有暴露可确认的速度模式控制器")
    }
    let expected = !wasEnabled
    try await invokeFastModeToggle(
      target: current.target,
      composerID: current.surface.composerID,
      expectedEnabled: expected
    )

    for attempt in 0..<40 {
      if attempt > 0 { try? await Task.sleep(for: .milliseconds(100)) }
      guard
        let capability = try? await inspect(
          current.target,
          composerID: current.surface.composerID
        )
      else { continue }
      guard capability.surface == current.surface else {
        context = nil
        throw CodexDirectError.noActiveThread
      }
      guard capability.fastModeToggleAvailable, capability.fastModeEnabled == expected else { continue }
      let updated = refreshedContext(current, capability: capability)
      context = updated
      return snapshot(from: updated)
    }

    context = nil
    throw CodexDirectError.incompatible("速度模式控制器已触发，但渲染状态未确认目标值")
  }

  func toggleGoalMode(requiredModels: [ModelReference]) async throws -> CodexDirectSnapshot {
    let current = try await requireContext(requiredModels: requiredModels)
    guard current.goalEditorAvailable, let wasEnabled = current.hasGoal else {
      throw CodexDirectError.incompatible("当前编辑器没有暴露可确认的目标模式控制器")
    }
    let expected = !wasEnabled
    try await invokeGoalMode(
      target: current.target,
      composerID: current.surface.composerID,
      enable: expected
    )

    for attempt in 0..<12 {
      if attempt > 0 { try? await Task.sleep(for: .milliseconds(75)) }
      guard
        let capability = try? await inspect(
          current.target,
          composerID: current.surface.composerID
        )
      else { continue }
      guard capability.surface == current.surface else {
        context = nil
        throw CodexDirectError.noActiveThread
      }
      guard capability.goalEditorAvailable else { continue }
      guard capability.hasGoal == expected else { continue }
      let updated = refreshedContext(current, capability: capability)
      context = updated
      return snapshot(from: updated)
    }

    context = nil
    throw CodexDirectError.incompatible("目标模式控制器已触发，但渲染状态未确认目标值")
  }

  private func updateReasoningEffort(_ effort: String, current: TargetContext) async throws
    -> CodexDirectSnapshot
  {
    guard
      let model = current.catalog.first(where: { $0.model == current.model }),
      model.reasoningEfforts.contains(effort)
    else {
      throw CodexDirectError.incompatible("当前模型不支持推理强度 \(effort)")
    }

    // This is the same semantic handler used by Codex's reasoning menu, invoked
    // directly so no popover is opened and no app-server timeout blocks the knob.
    try await invokeReasoningSelection(
      target: current.target,
      composerID: current.surface.composerID,
      effort: effort
    )

    for attempt in 0..<12 {
      if attempt > 0 { try? await Task.sleep(for: .milliseconds(20)) }
      guard
        let capability = try? await inspect(
          current.target,
          composerID: current.surface.composerID
        )
      else { continue }
      guard let actualSurface = capability.surface else { continue }
      let surfaceMatches =
        actualSurface == current.surface
        || (current.surface.isNewTask && actualSurface.threadID != nil)
      guard surfaceMatches else {
        context = nil
        throw CodexDirectError.noActiveThread
      }
      guard
        capability.effort == effort,
        let actualModel = rendererModel(
          model: capability.model,
          label: capability.modelLabel,
          in: current.catalog
        )
      else { continue }

      let updated = TargetContext(
        target: current.target,
        surface: actualSurface,
        model: actualModel.model,
        effort: capability.effort,
        fastModeEnabled: capability.fastModeEnabled,
        fastModeToggleAvailable: capability.fastModeToggleAvailable,
        goalEditorAvailable: capability.goalEditorAvailable,
        hasGoal: capability.hasGoal,
        catalog: current.catalog
      )
      context = updated
      return snapshot(from: updated)
    }

    // Keep the last good bridge context. A busy renderer must not turn one missed
    // confirmation into a four-second stall plus a full capability re-probe.
    throw CodexDirectError.confirmationTimedOut("推理强度未在 220ms 内显示为 \(effort)")
  }

  private func requireContext(requiredModels: [ModelReference]) async throws -> TargetContext {
    if let current = context,
      let capability = try? await inspect(current.target),
      capability.bridgeAvailable,
      capability.visible,
      let activeSurface = capability.surface,
      let model = rendererModel(
        model: capability.model,
        label: capability.modelLabel,
        in: current.catalog
      ),
      let effort = capability.effort,
      model.reasoningEfforts.contains(effort)
    {
      try validate(requiredModels: requiredModels, in: current.catalog)
      let refreshed = TargetContext(
        target: current.target,
        surface: activeSurface,
        model: model.model,
        effort: effort,
        fastModeEnabled: capability.fastModeEnabled,
        fastModeToggleAvailable: capability.fastModeToggleAvailable,
        goalEditorAvailable: capability.goalEditorAvailable,
        hasGoal: capability.hasGoal,
        catalog: current.catalog
      )
      context = refreshed
      return refreshed
    }
    context = nil
    _ = try await probe(requiredModels: requiredModels)
    guard let context else { throw CodexDirectError.incompatible("能力探测没有建立控制上下文") }
    return context
  }

  private func update(model: String?, effort: String?, current: TargetContext) async throws
    -> CodexDirectSnapshot
  {
    let expectedModel: String?
    let expectedEffort: String?
    let failureDescription: String

    switch current.surface.kind {
    case .thread(let threadID):
      var params: [String: Any] = [:]
      if let model { params["model"] = model }
      if let effort { params["effort"] = effort }
      _ = try await request(
        target: current.target,
        threadID: threadID,
        method: "thread/settings/update",
        params: params
      )
      expectedModel = model
      expectedEffort = effort
      failureDescription = "thread/settings/update 已返回，但渲染状态未确认目标值"

    case .newTask:
      let targetModel = model ?? current.model
      guard let targetOption = current.catalog.first(where: { $0.model == targetModel }) else {
        throw CodexDirectError.incompatible("目标模型 \(targetModel) 不在模型目录中")
      }
      let targetEffort =
        effort
        ?? current.effort.flatMap { targetOption.reasoningEfforts.contains($0) ? $0 : nil }
        ?? targetOption.defaultReasoningEffort
      guard targetOption.reasoningEfforts.contains(targetEffort) else {
        throw CodexDirectError.incompatible("目标模型不支持推理强度 \(targetEffort)")
      }
      try await invokeComposerSelection(
        target: current.target,
        composerID: current.surface.composerID,
        model: targetModel,
        effort: targetEffort
      )
      expectedModel = targetModel
      expectedEffort = targetEffort
      failureDescription = "Codex 新任务设置控制器已触发，但渲染状态未确认目标值"
    }

    for attempt in 0..<40 {
      if attempt > 0 { try? await Task.sleep(for: .milliseconds(100)) }
      guard
        let capability = try? await inspect(
          current.target,
          composerID: current.surface.composerID
        )
      else { continue }
      guard let actualSurface = capability.surface else { continue }
      let surfaceMatches =
        actualSurface == current.surface
        || (current.surface.isNewTask && actualSurface.threadID != nil)
      guard surfaceMatches else {
        context = nil
        throw CodexDirectError.noActiveThread
      }
      guard
        let actualModel = rendererModel(
          model: capability.model,
          label: capability.modelLabel,
          in: current.catalog
        )
      else { continue }
      let modelMatches = expectedModel == nil || actualModel.model == expectedModel
      let effortMatches = expectedEffort == nil || capability.effort == expectedEffort
      guard modelMatches, effortMatches else { continue }

      let updated = TargetContext(
        target: current.target,
        surface: actualSurface,
        model: actualModel.model,
        effort: capability.effort,
        fastModeEnabled: capability.fastModeEnabled,
        fastModeToggleAvailable: capability.fastModeToggleAvailable,
        goalEditorAvailable: capability.goalEditorAvailable,
        hasGoal: capability.hasGoal,
        catalog: current.catalog
      )
      context = updated
      return snapshot(from: updated)
    }

    context = nil
    throw CodexDirectError.incompatible(failureDescription)
  }

  private func selectActiveTarget() async throws -> SelectedTarget {
    let targets = try await loadTargets().filter { $0.type == "page" && !$0.webSocketDebuggerUrl.isEmpty }
    guard !targets.isEmpty else { throw CodexDirectError.rendererUnavailable }

    var bridgeTargetWithoutControl: DevToolsTarget?
    var candidates: [(DevToolsTarget, RendererCapability)] = []
    for target in targets {
      guard let capability = try? await inspect(target) else { continue }
      guard capability.bridgeAvailable else { continue }
      if capability.surface != nil {
        candidates.append((target, capability))
      } else {
        bridgeTargetWithoutControl = target
      }
    }
    if let selected = candidates.first(where: { $0.1.visible }) ?? candidates.first {
      return SelectedTarget(target: selected.0, capability: selected.1)
    }
    if bridgeTargetWithoutControl != nil { throw CodexDirectError.noActiveThread }
    throw CodexDirectError.bridgeUnavailable
  }

  private func loadTargets() async throws -> [DevToolsTarget] {
    guard let url = URL(string: "http://127.0.0.1:\(Self.debuggingPort)/json/list") else {
      throw CodexDirectError.endpointUnavailable
    }
    var request = URLRequest(url: url)
    request.timeoutInterval = 1.2
    do {
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
        throw CodexDirectError.endpointUnavailable
      }
      return try JSONDecoder().decode([DevToolsTarget].self, from: data)
    } catch let error as CodexDirectError {
      throw error
    } catch {
      throw CodexDirectError.endpointUnavailable
    }
  }

  private func inspect(_ target: DevToolsTarget, composerID: String? = nil) async throws
    -> RendererCapability
  {
    let requestedComposerLiteral = try composerID.map(jsonLiteral) ?? "null"
    let value = try await evaluate(
      target: target,
      expression: """
        (() => {
          const bridgeAvailable = typeof window.electronBridge?.sendMessageFromView === "function";
          const requestedComposerID = \(requestedComposerLiteral);
          const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
          const normalizeThreadID = (value) => {
            if (typeof value !== "string") return null;
            const decoded = (() => {
              try { return decodeURIComponent(value); } catch { return value; }
            })();
            const candidate = decoded.startsWith("local:") ? decoded.slice(6) : decoded;
            return uuidPattern.test(candidate) ? candidate : null;
          };

          const composerKey = Symbol.for("com.zhaoyuxuan.aircodex.composer-id");
          const interactionStateKey = Symbol.for(
            "com.zhaoyuxuan.aircodex.active-composer-state.v1"
          );
          const fiberFor = (element) => {
            if (!element) return null;
            const key = Object.keys(element).find(
              (name) => name.startsWith("__reactFiber$") || name.startsWith("__reactInternalInstance$")
            );
            return key ? element[key] : null;
          };
          const ensureComposerID = (root) => {
            if (!root) return null;
            if (typeof root[composerKey] !== "string") root[composerKey] = crypto.randomUUID();
            return root[composerKey];
          };
          const isVisibleRoot = (root) => {
            const rect = root.getBoundingClientRect();
            const style = getComputedStyle(root);
            return rect.width > 0 && rect.height > 0
              && style.display !== "none" && style.visibility !== "hidden";
          };
          const visibleComposerRoots = () => Array.from(
            document.querySelectorAll('[data-codex-composer-root]')
          ).filter(isVisibleRoot);
          const rootForNode = (node, roots) => {
            if (!(node instanceof Node)) return null;
            const element = node instanceof Element ? node : node.parentElement;
            const direct = element?.closest?.('[data-codex-composer-root]');
            if (direct && roots.includes(direct)) return direct;
            for (let ancestor = element; ancestor; ancestor = ancestor.parentElement) {
              const contained = roots.filter((root) => ancestor.contains(root));
              if (contained.length === 1) return contained[0];
              if (contained.length > 1) return null;
            }
            return null;
          };
          const distanceToRoot = (root, point) => {
            const rect = root.getBoundingClientRect();
            const dx = point.x < rect.left
              ? rect.left - point.x
              : point.x > rect.right ? point.x - rect.right : 0;
            const dy = point.y < rect.top
              ? rect.top - point.y
              : point.y > rect.bottom ? point.y - rect.bottom : 0;
            return Math.hypot(dx, dy);
          };
          const nearestRoot = (roots, point) => {
            if (!point || roots.length === 0) return null;
            return roots.reduce((best, root) =>
              distanceToRoot(root, point) < distanceToRoot(best, point) ? root : best
            );
          };
          const composerHint = (root) => {
            let fiber = fiberFor(root);
            let isSideChat = null;
            let conversationID = null;
            for (let depth = 0; fiber && depth < 180; depth += 1) {
              const props = fiber.memoizedProps;
              if (props && typeof props === "object") {
                if (typeof props.isSideChat === "boolean") isSideChat = props.isSideChat;
                if (!conversationID) conversationID = normalizeThreadID(props.conversationId);
              }
              fiber = fiber.return;
            }
            return { isSideChat, conversationID };
          };

          let interactionState = window[interactionStateKey];
          if (!interactionState) {
            interactionState = {
              lastComposerID: null,
              lastPoint: null,
              sequence: 0
            };
            const rememberInteraction = (event) => {
              const roots = visibleComposerRoots();
              if (roots.length === 0) return;
              const point = typeof event.clientX === "number" && typeof event.clientY === "number"
                ? { x: event.clientX, y: event.clientY }
                : null;
              const root = rootForNode(event.target, roots);
              if (!root) return;
              interactionState.lastComposerID = ensureComposerID(root);
              if (point) interactionState.lastPoint = point;
              interactionState.sequence += 1;
            };
            interactionState.rememberInteraction = rememberInteraction;
            document.addEventListener("pointerdown", rememberInteraction, true);
            document.addEventListener("focusin", rememberInteraction, true);
            Object.defineProperty(window, interactionStateKey, {
              configurable: true,
              value: interactionState
            });
          }

          const roots = visibleComposerRoots();
          for (const root of roots) ensureComposerID(root);
          let composerRoot = null;
          if (requestedComposerID) {
            composerRoot = roots.find((root) => root[composerKey] === requestedComposerID) || null;
          } else {
            composerRoot = roots.find((root) => root[composerKey] === interactionState.lastComposerID)
              || rootForNode(document.activeElement, roots)
              || nearestRoot(roots, interactionState.lastPoint)
              || roots.find((root) => composerHint(root).isSideChat !== true)
              || roots[0]
              || null;
          }
          const selectedComposerID = ensureComposerID(composerRoot);
          const hint = composerRoot ? composerHint(composerRoot) : {
            isSideChat: null,
            conversationID: null
          };
          const isSideChat = hint.isSideChat === true;
          const placement = composerRoot ? (isSideChat ? "side" : "main") : null;

          let legacyThreadID = null;
          const legacyMatch = location.pathname.match(/^\\/local\\/([^/?#]+)/);
          if (legacyMatch) legacyThreadID = normalizeThreadID(legacyMatch[1]);

          const activeThread = document.querySelector(
            '[data-app-action-sidebar-thread-active="true"][data-app-action-sidebar-thread-host-id="local"]'
          );
          const sidebarThreadID = normalizeThreadID(
            activeThread?.getAttribute("data-app-action-sidebar-thread-id")
          );

          const trigger = composerRoot?.querySelector('[data-codex-intelligence-trigger="true"]') || null;
          let model = null;
          let modelLabel = null;
          let effort = trigger?.getAttribute("data-selected-reasoning-effort") || null;
          let fastModeEnabled = null;
          let fastModeToggleAvailable = false;
          let goalEditorAvailable = false;
          let hasGoal = null;
          let composerControllerAvailable = false;
          let composerDirectSetterAvailable = false;
          let routeKind = null;
          let routeThreadID = null;
          let routeDraftID = null;
          let scopedConversationID = hint.conversationID;
          let fiber = fiberFor(trigger) || fiberFor(composerRoot);

          const seen = new WeakSet();
          let inspectedObjects = 0;
          const inspectState = (value, depth = 0) => {
            if (!value || typeof value !== "object" || depth > 6 || inspectedObjects > 900) return;
            if (seen.has(value)) return;
            seen.add(value);
            inspectedObjects += 1;

            if (!routeKind && typeof value.routeKind === "string") {
              routeKind = value.routeKind;
              const rawRouteID =
                value.conversationId || value.clientThreadId || value.threadId || value.id;
              routeThreadID = normalizeThreadID(rawRouteID);
              if (routeKind === "client-local-thread" && !routeThreadID
                && typeof rawRouteID === "string") {
                routeDraftID = rawRouteID;
              }
            }

            const candidate = value.selectedLabelCandidate;
            if (candidate && typeof candidate === "object") {
              if (!model && typeof candidate.model === "string") model = candidate.model;
              if (!modelLabel && typeof candidate.modelLabel === "string") {
                modelLabel = candidate.modelLabel;
              }
            }

            for (const key of Object.keys(value)) {
              if (["_owner", "stateNode", "return", "child", "sibling", "alternate"].includes(key)) {
                continue;
              }
              const next = value[key];
              if (next && typeof next === "object") inspectState(next, depth + 1);
            }
          };

          const isDirectSetter = (value) => {
            if (typeof value !== "function" || value.length !== 2) return false;
            try {
              const source = Function.prototype.toString.call(value);
              return source.includes("isManuallyChanged")
                && source.includes("modelSettings")
                && source.includes("clear-prewarmed-threads-for-host");
            } catch {
              return false;
            }
          };
          const containsDirectSetter = (root) => {
            const scanned = new WeakSet();
            let scannedObjects = 0;
            let found = false;
            const scan = (value, depth = 0) => {
              if (found || value == null || depth > 40) return;
              if (isDirectSetter(value)) {
                found = true;
                return;
              }
              if (typeof value !== "object" || scanned.has(value) || scannedObjects > 12000) {
                return;
              }
              scanned.add(value);
              scannedObjects += 1;
              if (Array.isArray(value)) {
                for (const item of value) scan(item, depth + 1);
                return;
              }
              for (const key of Object.keys(value)) {
                if (["return", "child", "sibling", "stateNode", "_owner", "alternate"].includes(key)) {
                  continue;
                }
                scan(value[key], depth + 1);
              }
            };
            scan(root);
            return found;
          };

          let controllerAncestorsRemaining = 0;
          for (let depth = 0; fiber && depth < 160; depth += 1) {
            const props = fiber.memoizedProps;
            if (props && typeof props === "object"
              && typeof props.onSelectModel === "function"
              && typeof props.onSelectReasoningEffort === "function"
              && Array.isArray(props.models)) {
              composerControllerAvailable = true;
              controllerAncestorsRemaining = 8;
              if (typeof props.model === "string") model = props.model;
              if (typeof props.reasoningEffort === "string") effort = props.reasoningEffort;
              const hasPriorityOption = Array.isArray(props.serviceTierOptions)
                && props.serviceTierOptions.some((option) => option?.value === "priority");
              if (typeof props.onSelectServiceTier === "function" && hasPriorityOption) {
                fastModeToggleAvailable = true;
                fastModeEnabled = props.selectedServiceTier === "priority";
              }
            }
            if (!scopedConversationID && props && typeof props === "object") {
              scopedConversationID = normalizeThreadID(props.conversationId);
            }
            if (!composerDirectSetterAvailable && controllerAncestorsRemaining > 0) {
              composerDirectSetterAvailable = containsDirectSetter([
                fiber.memoizedState,
                fiber.updateQueue
              ]);
              controllerAncestorsRemaining -= 1;
            }
            inspectState(props);
            inspectState(fiber.memoizedState);
            fiber = fiber.return;
          }

          const rootFiber = fiberFor(composerRoot);
          const queue = rootFiber ? [rootFiber] : [];
          const visitedFibers = new WeakSet();
          let visitedFiberCount = 0;
          while (queue.length > 0 && visitedFiberCount < 20000
            && (!goalEditorAvailable || hasGoal === null)) {
            const current = queue.shift();
            if (!current || visitedFibers.has(current)) continue;
            visitedFibers.add(current);
            visitedFiberCount += 1;
            const props = current.memoizedProps;
            if (props && typeof props === "object") {
              if (typeof props.onOpenGoalEditor === "function") goalEditorAvailable = true;
              if (typeof props.hasGoal === "boolean" && typeof props.onClearGoal === "function") {
                hasGoal = props.hasGoal;
              }
            }
            if (current.child) queue.push(current.child);
            if (current.sibling) queue.push(current.sibling);
          }

          let threadID = null;
          if (isSideChat) {
            threadID = scopedConversationID;
          } else {
            threadID = legacyThreadID || sidebarThreadID;
            if (routeKind === "local-thread") {
              threadID = routeThreadID || scopedConversationID || threadID;
            } else if (routeKind === "client-local-thread") {
              threadID = routeThreadID;
            } else if (routeKind === "home" || routeKind === "new-thread-panel") {
              threadID = null;
            } else {
              threadID = scopedConversationID || threadID;
            }
          }
          const isNewTaskRoute = routeKind === "home"
            || routeKind === "new-thread-panel"
            || (routeKind === "client-local-thread" && !!routeDraftID);
          const isNewTask = !!trigger
            && composerControllerAvailable
            && threadID === null
            && (isSideChat || isNewTaskRoute || routeKind === null);

          if (!modelLabel && trigger) {
            modelLabel = trigger.innerText?.split("\\n").map((part) => part.trim()).find(Boolean) || null;
          }
          return {
            bridgeAvailable,
            composerID: selectedComposerID,
            placement,
            threadID,
            isNewTask,
            composerControllerAvailable,
            composerDirectSetterAvailable,
            visible: composerRoot !== null && document.visibilityState === "visible",
            model,
            modelLabel,
            effort,
            fastModeEnabled,
            fastModeToggleAvailable,
            goalEditorAvailable,
            hasGoal
          };
        })()
        """
    )
    return RendererCapability(
      bridgeAvailable: value["bridgeAvailable"] as? Bool ?? false,
      composerID: value["composerID"] as? String,
      placement: (value["placement"] as? String).flatMap(CodexControlSurfacePlacement.init(rawValue:)),
      threadID: value["threadID"] as? String,
      isNewTask: value["isNewTask"] as? Bool ?? false,
      composerControllerAvailable: value["composerControllerAvailable"] as? Bool ?? false,
      composerDirectSetterAvailable: value["composerDirectSetterAvailable"] as? Bool ?? false,
      visible: value["visible"] as? Bool ?? false,
      model: value["model"] as? String,
      modelLabel: value["modelLabel"] as? String,
      effort: value["effort"] as? String,
      fastModeEnabled: value["fastModeEnabled"] as? Bool,
      fastModeToggleAvailable: value["fastModeToggleAvailable"] as? Bool ?? false,
      goalEditorAvailable: value["goalEditorAvailable"] as? Bool ?? false,
      hasGoal: value["hasGoal"] as? Bool
    )
  }

  private func invokeComposerSelection(
    target: DevToolsTarget,
    composerID: String,
    model: String,
    effort: String
  ) async throws {
    let composerIDLiteral = try jsonLiteral(composerID)
    let modelLiteral = try jsonLiteral(model)
    let effortLiteral = try jsonLiteral(effort)
    let value = try await evaluate(
      target: target,
      expression: """
        (async () => {
          const composerID = \(composerIDLiteral);
          const composerKey = Symbol.for("com.zhaoyuxuan.aircodex.composer-id");
          const composerRoot = Array.from(
            document.querySelectorAll('[data-codex-composer-root]')
          ).find((root) => root[composerKey] === composerID) || null;
          if (!composerRoot) {
            return { ok: false, message: "selected composer unavailable" };
          }
          const trigger = composerRoot.querySelector('[data-codex-intelligence-trigger="true"]');
          if (!trigger) {
            return { ok: false, message: "composer intelligence trigger missing" };
          }
          const key = Object.keys(trigger).find(
            (name) => name.startsWith("__reactFiber$") || name.startsWith("__reactInternalInstance$")
          );
          let fiber = key ? trigger[key] : null;
          let controller = null;
          let directSetter = null;
          let controllerAncestorsRemaining = 0;

          const isDirectSetter = (value) => {
            if (typeof value !== "function" || value.length !== 2) return false;
            try {
              const source = Function.prototype.toString.call(value);
              return source.includes("isManuallyChanged")
                && source.includes("modelSettings")
                && source.includes("clear-prewarmed-threads-for-host");
            } catch {
              return false;
            }
          };
          const findDirectSetter = (root) => {
            const scanned = new WeakSet();
            let scannedObjects = 0;
            let match = null;
            const scan = (value, depth = 0) => {
              if (match || value == null || depth > 40) return;
              if (isDirectSetter(value)) {
                match = value;
                return;
              }
              if (typeof value !== "object" || scanned.has(value) || scannedObjects > 12000) {
                return;
              }
              scanned.add(value);
              scannedObjects += 1;
              if (Array.isArray(value)) {
                for (const item of value) scan(item, depth + 1);
                return;
              }
              for (const key of Object.keys(value)) {
                if (["return", "child", "sibling", "stateNode", "_owner", "alternate"].includes(key)) {
                  continue;
                }
                scan(value[key], depth + 1);
              }
            };
            scan(root);
            return match;
          };

          for (let depth = 0; fiber && depth < 180; depth += 1) {
            const props = fiber.memoizedProps;
            if (props && typeof props === "object"
              && typeof props.onSelectModel === "function"
              && typeof props.onSelectReasoningEffort === "function"
              && Array.isArray(props.models)) {
              controller = props;
              controllerAncestorsRemaining = 8;
            }
            if (!directSetter && controllerAncestorsRemaining > 0) {
              directSetter = findDirectSetter([
                fiber.memoizedState,
                fiber.updateQueue
              ]);
              controllerAncestorsRemaining -= 1;
            }
            fiber = fiber.return;
            if (controller && directSetter) break;
          }
          if (!controller) {
            return { ok: false, message: "composer model settings controller missing" };
          }
          if (!directSetter) {
            return { ok: false, message: "composer direct model settings setter missing" };
          }

          const model = \(modelLiteral);
          const effort = \(effortLiteral);
          if (controller.modelOptionsDisabled === true) {
            return { ok: false, message: "composer model settings are disabled" };
          }
          if (controller.reasoningEffortDisabled === true) {
            return { ok: false, message: "composer reasoning settings are disabled" };
          }

          try {
            await directSetter(model, effort);
            return { ok: true };
          } catch (error) {
            return { ok: false, message: error?.message || String(error) };
          }
        })()
        """,
      awaitPromise: true
    )
    guard value["ok"] as? Bool == true else {
      throw CodexDirectError.incompatible(
        value["message"] as? String ?? "Codex 新任务模型设置控制器不可用"
      )
    }
  }

  private func invokeReasoningSelection(
    target: DevToolsTarget,
    composerID: String,
    effort: String
  ) async throws {
    let composerIDLiteral = try jsonLiteral(composerID)
    let effortLiteral = try jsonLiteral(effort)
    let value = try await evaluate(
      target: target,
      expression: """
        (() => {
          const composerID = \(composerIDLiteral);
          const composerKey = Symbol.for("com.zhaoyuxuan.aircodex.composer-id");
          const composerRoot = Array.from(
            document.querySelectorAll('[data-codex-composer-root]')
          ).find((root) => root[composerKey] === composerID) || null;
          const trigger = composerRoot?.querySelector('[data-codex-intelligence-trigger="true"]');
          if (!trigger) return { ok: false, message: "composer intelligence trigger missing" };
          const key = Object.keys(trigger).find(
            (name) => name.startsWith("__reactFiber$") || name.startsWith("__reactInternalInstance$")
          );
          let fiber = key ? trigger[key] : null;
          let controller = null;
          let directSetter = null;
          let controllerAncestorsRemaining = 0;
          const targetEffort = \(effortLiteral);
          const needsDirectSetter = targetEffort === "ultra";

          const isDirectSetter = (value) => {
            if (typeof value !== "function" || value.length !== 2) return false;
            try {
              const source = Function.prototype.toString.call(value);
              return source.includes("isManuallyChanged")
                && source.includes("modelSettings")
                && source.includes("clear-prewarmed-threads-for-host");
            } catch {
              return false;
            }
          };
          const findDirectSetter = (root) => {
            const scanned = new WeakSet();
            let scannedObjects = 0;
            let match = null;
            const scan = (value, depth = 0) => {
              if (match || value == null || depth > 40) return;
              if (isDirectSetter(value)) {
                match = value;
                return;
              }
              if (typeof value !== "object" || scanned.has(value) || scannedObjects > 12000) {
                return;
              }
              scanned.add(value);
              scannedObjects += 1;
              if (Array.isArray(value)) {
                for (const item of value) scan(item, depth + 1);
                return;
              }
              for (const name of Object.keys(value)) {
                if (["return", "child", "sibling", "stateNode", "_owner", "alternate"].includes(name)) {
                  continue;
                }
                scan(value[name], depth + 1);
              }
            };
            scan(root);
            return match;
          };

          for (let depth = 0; fiber && depth < 180; depth += 1) {
            const props = fiber.memoizedProps;
            if (props && typeof props === "object"
              && typeof props.onSelectReasoningEffort === "function"
              && Array.isArray(props.models)) {
              controller = props;
              controllerAncestorsRemaining = 8;
            }
            if (needsDirectSetter && !directSetter && controllerAncestorsRemaining > 0) {
              directSetter = findDirectSetter([fiber.memoizedState, fiber.updateQueue]);
              controllerAncestorsRemaining -= 1;
            }
            fiber = fiber.return;
            if (controller && (!needsDirectSetter || directSetter)) break;
          }
          if (!controller) {
            return { ok: false, message: "composer reasoning controller missing" };
          }
          if (controller.reasoningEffortDisabled === true) {
            return { ok: false, message: "composer reasoning settings are disabled" };
          }
          if (needsDirectSetter && !directSetter) {
            return { ok: false, message: "composer direct reasoning setter missing" };
          }

          try {
            if (needsDirectSetter) {
              // The menu handler can open an Ultra access dialog. The editor's
              // own direct setter preserves the no-popover contract.
              directSetter(controller.model, targetEffort).catch(() => {});
            } else {
              controller.onSelectReasoningEffort(targetEffort);
            }
            return { ok: true };
          } catch (error) {
            return { ok: false, message: error?.message || String(error) };
          }
        })()
        """
    )
    guard value["ok"] as? Bool == true else {
      throw CodexDirectError.incompatible(
        value["message"] as? String ?? "Codex 推理强度控制器不可用"
      )
    }
  }

  private func invokeFastModeToggle(
    target: DevToolsTarget,
    composerID: String,
    expectedEnabled: Bool
  ) async throws {
    let composerIDLiteral = try jsonLiteral(composerID)
    let expectedLiteral = expectedEnabled ? "true" : "false"
    let value = try await evaluate(
      target: target,
      expression: """
        (async () => {
          const composerID = \(composerIDLiteral);
          const composerKey = Symbol.for("com.zhaoyuxuan.aircodex.composer-id");
          const composerRoot = Array.from(
            document.querySelectorAll('[data-codex-composer-root]')
          ).find((root) => root[composerKey] === composerID) || null;
          const trigger = composerRoot?.querySelector('[data-codex-intelligence-trigger="true"]');
          if (!trigger) return { ok: false, message: "composer intelligence trigger missing" };
          const key = Object.keys(trigger).find(
            (name) => name.startsWith("__reactFiber$") || name.startsWith("__reactInternalInstance$")
          );
          let fiber = key ? trigger[key] : null;
          let controller = null;
          for (let depth = 0; fiber && depth < 180; depth += 1) {
            const props = fiber.memoizedProps;
            const hasPriorityOption = Array.isArray(props?.serviceTierOptions)
              && props.serviceTierOptions.some((option) => option?.value === "priority");
            if (typeof props?.onSelectServiceTier === "function" && hasPriorityOption) {
              controller = props;
              break;
            }
            fiber = fiber.return;
          }
          if (!controller) {
            return { ok: false, message: "composer service tier controller missing" };
          }
          const expectedEnabled = \(expectedLiteral);
          try {
            await controller.onSelectServiceTier(expectedEnabled ? "priority" : null);
            return { ok: true, expectedEnabled };
          } catch (error) {
            return { ok: false, message: error?.message || String(error) };
          }
        })()
        """,
      awaitPromise: true
    )
    guard value["ok"] as? Bool == true else {
      throw CodexDirectError.incompatible(
        value["message"] as? String ?? "Codex 速度模式控制器不可用"
      )
    }
  }

  private func invokeGoalMode(
    target: DevToolsTarget,
    composerID: String,
    enable: Bool
  ) async throws {
    let composerIDLiteral = try jsonLiteral(composerID)
    let enableLiteral = enable ? "true" : "false"
    let value = try await evaluate(
      target: target,
      expression: """
        (async () => {
          const composerID = \(composerIDLiteral);
          const composerKey = Symbol.for("com.zhaoyuxuan.aircodex.composer-id");
          const composerRoot = Array.from(
            document.querySelectorAll('[data-codex-composer-root]')
          ).find((root) => root[composerKey] === composerID) || null;
          if (!composerRoot) return { ok: false, message: "composer root missing" };
          const key = Object.keys(composerRoot).find(
            (name) => name.startsWith("__reactFiber$") || name.startsWith("__reactInternalInstance$")
          );
          const rootFiber = key ? composerRoot[key] : null;
          if (!rootFiber) return { ok: false, message: "composer React fiber missing" };

          let openGoalEditor = null;
          let clearGoal = null;
          let hasGoal = null;
          let activeMode = null;
          let collaborationModes = null;
          let setSelectedMode = null;
          const queue = [rootFiber];
          const visited = new WeakSet();
          let visitedCount = 0;
          while (queue.length > 0 && visitedCount < 20000) {
            const current = queue.shift();
            if (!current || visited.has(current)) continue;
            visited.add(current);
            visitedCount += 1;
            const props = current.memoizedProps;
            if (props && typeof props === "object") {
              if (typeof props.onOpenGoalEditor === "function") {
                openGoalEditor = props.onOpenGoalEditor;
              }
              if (typeof props.hasGoal === "boolean" && typeof props.onClearGoal === "function") {
                hasGoal = props.hasGoal;
                clearGoal = props.onClearGoal;
              }
              if (props.activeCollaborationMode && typeof props.activeCollaborationMode.mode === "string"
                && typeof props.setSelectedCollaborationMode === "function") {
                activeMode = props.activeCollaborationMode.mode;
                collaborationModes = props.collaborationModes;
                setSelectedMode = props.setSelectedCollaborationMode;
              }
            }
            if (current.child) queue.push(current.child);
            if (current.sibling) queue.push(current.sibling);
          }

          const enable = \(enableLiteral);
          if (enable && !openGoalEditor) {
            return { ok: false, message: "independent goal editor controller missing" };
          }
          if (!enable && (hasGoal !== true || !clearGoal)) {
            return { ok: false, message: "active goal clear controller missing" };
          }

          try {
            if (enable) {
              if (activeMode === "plan" && setSelectedMode) {
                const hasDefaultMode = Array.isArray(collaborationModes)
                  && collaborationModes.some((mode) => mode?.mode === "default");
                await setSelectedMode(hasDefaultMode ? "default" : null);
              }
              // Codex keeps this Promise pending for the lifetime of the goal
              // editor. Do not await it or the next toggle can never run.
              openGoalEditor();
            } else {
              clearGoal();
            }
            return { ok: true, enabled: enable };
          } catch (error) {
            return { ok: false, message: error?.message || String(error) };
          }
        })()
        """,
      awaitPromise: true
    )
    guard value["ok"] as? Bool == true else {
      throw CodexDirectError.incompatible(
        value["message"] as? String ?? "Codex 目标模式控制器不可用"
      )
    }
  }

  private func request(
    target: DevToolsTarget,
    threadID: String?,
    method: String,
    params: [String: Any]
  ) async throws -> BridgeResponse {
    let methodLiteral = try jsonLiteral(method)
    let paramsLiteral = try jsonLiteral(params)
    let threadIDLiteral = try threadID.map(jsonLiteral) ?? "null"
    let expression = """
      (async () => {
        const bridge = window.electronBridge;
        if (typeof bridge?.sendMessageFromView !== "function") {
          return { ok: false, kind: "bridge", message: "electronBridge.sendMessageFromView missing" };
        }
        const threadID = \(threadIDLiteral);
        const method = \(methodLiteral);
        const params = { ...\(paramsLiteral) };
        if (method === "thread/settings/update") {
          if (!threadID) return { ok: false, kind: "thread", message: "no active local thread" };
          params.threadId = threadID;
        }
        const requestID = `aircodex-${crypto.randomUUID()}`;

        return await new Promise((resolve) => {
          let finished = false;
          const finish = (value) => {
            if (finished) return;
            finished = true;
            clearTimeout(timeout);
            window.removeEventListener("message", onMessage);
            resolve(value);
          };
          const findObject = (value, predicate, depth = 0) => {
            if (!value || typeof value !== "object" || depth > 4) return null;
            if (predicate(value)) return value;
            for (const key of ["message", "response", "notification", "request", "data"]) {
              const found = findObject(value[key], predicate, depth + 1);
              if (found) return found;
            }
            return null;
          };
          const onMessage = (event) => {
            const data = event.data;
            const response = findObject(
              data,
              (value) => (value.id === requestID || value.requestId === requestID)
                && ("result" in value || "error" in value)
            );
            if (response) {
              if (response.error) {
                finish({ ok: false, kind: "request", message: response.error.message || "request failed" });
                return;
              }
              finish({ ok: true, result: response.result ?? {} });
            }
          };
          window.addEventListener("message", onMessage);
          const timeout = setTimeout(
            () => finish({ ok: false, kind: "timeout", message: `${method} timed out` }),
            3500
          );
          bridge.sendMessageFromView({
            type: "mcp-request",
            hostId: "local",
            request: { id: requestID, method, params }
          }).catch((error) => finish({
            ok: false,
            kind: "request",
            message: error?.message || String(error)
          }));
        });
      })()
      """
    let value = try await evaluate(target: target, expression: expression, awaitPromise: true)
    guard value["ok"] as? Bool == true else {
      switch value["kind"] as? String {
      case "bridge": throw CodexDirectError.bridgeUnavailable
      case "thread": throw CodexDirectError.noActiveThread
      default: throw CodexDirectError.requestFailed(value["message"] as? String ?? "未知错误")
      }
    }
    let result = (value["result"] as? [String: Any] ?? [:]).mapValues(JSONValue.init)
    return BridgeResponse(result: result)
  }

  private func evaluate(
    target: DevToolsTarget,
    expression: String,
    awaitPromise: Bool = false
  ) async throws -> [String: Any] {
    guard let socketURL = URL(string: target.webSocketDebuggerUrl) else {
      throw CodexDirectError.rendererUnavailable
    }
    commandID += 1
    let id = commandID
    let payload: [String: Any] = [
      "id": id,
      "method": "Runtime.evaluate",
      "params": [
        "expression": expression,
        "awaitPromise": awaitPromise,
        "returnByValue": true,
        "userGesture": false,
      ],
    ]
    let data = try JSONSerialization.data(withJSONObject: payload)
    guard let string = String(data: data, encoding: .utf8) else {
      throw CodexDirectError.incompatible("无法编码 CDP 请求")
    }

    var request = URLRequest(url: socketURL)
    request.timeoutInterval = 5
    let socket = session.webSocketTask(with: request)
    socket.resume()
    defer { socket.cancel(with: .goingAway, reason: nil) }
    try await socket.send(.string(string))
    for _ in 0..<40 {
      let message = try await socket.receive()
      let responseData: Data
      switch message {
      case .string(let value): responseData = Data(value.utf8)
      case .data(let value): responseData = value
      @unknown default: continue
      }
      guard
        let object = try JSONSerialization.jsonObject(with: responseData) as? [String: Any],
        object["id"] as? Int == id
      else { continue }
      if let error = object["error"] as? [String: Any] {
        throw CodexDirectError.requestFailed(error["message"] as? String ?? "CDP 执行失败")
      }
      guard
        let result = object["result"] as? [String: Any],
        result["exceptionDetails"] == nil,
        let remote = result["result"] as? [String: Any]
      else {
        throw CodexDirectError.incompatible("Codex 渲染层脚本执行失败")
      }
      if let value = remote["value"] as? [String: Any] { return value }
      throw CodexDirectError.incompatible(remote["description"] as? String ?? "渲染层没有返回对象")
    }
    throw CodexDirectError.requestFailed("CDP 响应超时")
  }

  private func parseCatalog(_ result: [String: JSONValue]) throws -> [CodexModelOption] {
    guard let items = result["data"]?.array else {
      throw CodexDirectError.incompatible("model/list 响应缺少 data")
    }
    let catalog = items.compactMap { value -> CodexModelOption? in
      guard let item = value.object else { return nil }
      let model = item["model"]?.string ?? item["id"]?.string ?? ""
      guard !model.isEmpty else { return nil }
      let efforts =
        item["supportedReasoningEfforts"]?.array?.compactMap { option in
          option.object?["reasoningEffort"]?.string
        } ?? []
      return CodexModelOption(
        model: model,
        displayName: item["displayName"]?.string ?? model,
        reasoningEfforts: efforts,
        defaultReasoningEffort: item["defaultReasoningEffort"]?.string ?? efforts.first ?? ""
      )
    }
    guard !catalog.isEmpty else {
      throw CodexDirectError.incompatible("model/list 返回空模型目录")
    }
    return catalog
  }

  private func validate(requiredModels: [ModelReference], in catalog: [CodexModelOption]) throws {
    let missing = requiredModels.filter { modelOption(for: $0, in: catalog) == nil }
    if !missing.isEmpty {
      throw CodexDirectError.incompatible(
        "模型目录缺少 \(missing.map(\.displayName).joined(separator: "、"))"
      )
    }
  }

  private func modelOption(for reference: ModelReference, in catalog: [CodexModelOption]) -> CodexModelOption? {
    let terms = ([reference.id, reference.displayName] + reference.aliases).map {
      $0.lowercased().replacingOccurrences(of: " ", with: "-")
    }
    return catalog.first { option in
      let values = [option.model, option.displayName].map {
        $0.lowercased().replacingOccurrences(of: " ", with: "-")
      }
      return values.contains { value in terms.contains { term in value.contains(term) } }
    }
  }

  private func rendererModel(
    model: String?,
    label: String?,
    in catalog: [CodexModelOption]
  ) -> CodexModelOption? {
    if let model,
      let exact = catalog.first(where: { $0.model.caseInsensitiveCompare(model) == .orderedSame })
    {
      return exact
    }

    let candidates = [model, label].compactMap { value -> String? in
      guard let value else { return nil }
      let normalized = normalizeModelIdentity(value)
      return normalized.isEmpty ? nil : normalized
    }
    return catalog.first { option in
      let values = [option.model, option.displayName].map(normalizeModelIdentity)
      return values.contains { value in
        candidates.contains { candidate in
          candidate == value
            || (candidate.count >= 4 && value.contains(candidate))
            || (value.count >= 4 && candidate.contains(value))
        }
      }
    }
  }

  private func refreshedContext(
    _ current: TargetContext,
    capability: RendererCapability
  ) -> TargetContext {
    let model =
      rendererModel(
        model: capability.model,
        label: capability.modelLabel,
        in: current.catalog
      )?.model ?? current.model
    return TargetContext(
      target: current.target,
      surface: capability.surface ?? current.surface,
      model: model,
      effort: capability.effort ?? current.effort,
      fastModeEnabled: capability.fastModeEnabled,
      fastModeToggleAvailable: capability.fastModeToggleAvailable,
      goalEditorAvailable: capability.goalEditorAvailable,
      hasGoal: capability.hasGoal,
      catalog: current.catalog
    )
  }

  private func normalizeModelIdentity(_ value: String) -> String {
    value.lowercased()
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .joined()
  }

  private func snapshot(from context: TargetContext) -> CodexDirectSnapshot {
    CodexDirectSnapshot(
      status: .ready,
      message: "Direct Bridge 已就绪 · \(context.surface.placement.displayName)",
      bridgeReachable: true,
      surfacePlacement: context.surface.placement,
      threadID: context.surface.threadID,
      isNewTask: context.surface.isNewTask,
      model: context.model,
      reasoningEffort: context.effort,
      fastModeEnabled: context.fastModeEnabled,
      fastModeToggleAvailable: context.fastModeToggleAvailable,
      goalEditorAvailable: context.goalEditorAvailable,
      hasGoal: context.hasGoal,
      availableModels: context.catalog
    )
  }

  private func jsonLiteral(_ value: Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    guard let literal = String(data: data, encoding: .utf8) else {
      throw CodexDirectError.incompatible("无法编码渲染层参数")
    }
    return literal
  }
}
