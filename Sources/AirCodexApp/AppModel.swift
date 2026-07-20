import AirCodexCore
import AppKit
import Foundation
import Observation
import os

enum AppSection: String, CaseIterable, Identifiable {
  case control = "控制台"
  case diagnostics = "设备诊断"
  case permissions = "权限与启动"

  var id: String { rawValue }

  var symbol: String {
    switch self {
    case .control: "slider.horizontal.3"
    case .diagnostics: "waveform.path.ecg"
    case .permissions: "checkmark.shield"
    }
  }
}

struct ActionExecutionStatus: Identifiable, Sendable {
  enum Kind: Sendable { case idle, running, success, failure }

  var id = UUID()
  var kind: Kind
  var message: String
  var timestamp = Date()

  static let idle = ActionExecutionStatus(kind: .idle, message: "等待输入")
}

private struct PendingLearningCapture: Sendable {
  var control: PhysicalControlID
  var event: HIDEventRecord
  var device: DeviceIdentity
  var systemEvent: SystemEventRecord?
}

@MainActor
@Observable
final class AppModel: @unchecked Sendable {
  var selectedSection: AppSection = .control
  var profile: MappingProfile = .defaultProfile
  var connectedDevices: [DeviceIdentity] = []
  var recentHIDEvents: [HIDEventRecord] = []
  var recentSystemEvents: [SystemEventRecord] = []
  var learningControl: PhysicalControlID?
  var learningStatus = "选择一个控制槽位开始学习"
  var codexState = CodexState()
  var directControl = CodexDirectSnapshot()
  var actionStatus = ActionExecutionStatus.idle
  var eventTapActive = false
  var eventTapStatus = "尚未启动"
  var hidStatus = "尚未启动"
  var lastError: String?
  var launchAtLoginEnabled = false
  var automaticCodexLaunchTakeoverEnabled = false
  var automaticCodexLaunchTakeoverStatus = "已关闭；Codex 不会被自动重启"
  var updateStatus = "发布版尚未配置更新源"
  var isStarted = false
  var mappedSuppressionObserved = false
  var validatedActionKeys: Set<String> = []

  let permissions = PermissionService()

  private let logger = Logger(subsystem: "com.zhaoyuxuan.aircodex", category: "App")
  private let repository = MappingRepository()
  private let hidMonitor = HIDMonitor()
  private let eventTap = EventTapService()
  private let codexDirect = CodexDirectService()
  private let shortcutExecutor = ShortcutExecutor()
  private let launchAtLogin = LaunchAtLoginService()
  private let updateService = UpdateService()
  private let matcher = InputMatcher()
  private static let automaticCodexLaunchTakeoverPreferenceKey =
    "automaticCodexLaunchTakeoverEnabled"
  private var workspaceObservers: [NSObjectProtocol] = []
  private var saveTask: Task<Void, Never>?
  private var learningTask: Task<Void, Never>?
  private var actionTask: Task<Void, Never>?
  private var codexRefreshTask: Task<Void, Never>?
  private var directControlTask: Task<Void, Never>?
  private var automaticCodexLaunchTakeoverTask: Task<Void, Never>?
  private var codexLaunchTakeoverGate = CodexLaunchTakeoverGate()
  private var pendingReasoningDelta = 0
  private var queuedAction: (action: CodexAction, source: PhysicalControlID?)?
  private var lastControlTimestamp: [PhysicalControlID: UInt64] = [:]
  private var guidedLearningSession = GuidedLearningSession()
  private var pendingLearningCapture: PendingLearningCapture?
  private var learningCandidateEvents: [(event: HIDEventRecord, device: DeviceIdentity)] = []

  var connectedDevice: DeviceIdentity? { connectedDevices.first }
  var learnedCount: Int { profile.bindings.filter { $0.signature != nil }.count }
  var totalLearnableControls: Int { PhysicalControlID.allCases.count }
  var duplicateSignatureGroups: [[PhysicalControlID]] { matcher.duplicateSignatureGroups(in: profile) }
  var brightnessCollisionControls: [PhysicalControlID] {
    profile.bindings.compactMap { binding in
      guard binding.signature?.conflictsWithBrightnessLayer == true else { return nil }
      return binding.control
    }
  }
  var allControlsUnique: Bool { learnedCount == totalLearnableControls && duplicateSignatureGroups.isEmpty }
  var isGuidedLearning: Bool { guidedLearningSession.isActive }
  var guidedLearningProgress: String { "\(guidedLearningSession.completedCount)/\(totalLearnableControls)" }
  var nextGuidedControl: PhysicalControlID? { guidedLearningSession.nextControl }
  var pendingLearningControl: PhysicalControlID? { pendingLearningCapture?.control }
  var hasPendingLearningCapture: Bool { pendingLearningCapture != nil }
  var pendingLearningSummary: String? {
    guard let capture = pendingLearningCapture else { return nil }
    let event = capture.event
    return String(
      format: "P%02X U%02X R%d C%d V%d",
      event.usagePage,
      event.usage,
      event.reportID,
      event.elementCookie,
      event.value
    )
  }

  var phase0Assessment: Phase0Assessment {
    let modelConfirmed =
      validatedActionKeys.contains("cycle-models")
      || validatedActionKeys.contains { $0.hasPrefix("select-model-") }
    let reasoningConfirmed =
      validatedActionKeys.contains("cycle-reasoning")
      || validatedActionKeys.contains { $0.hasPrefix("reasoning-") }
    let evidence = Phase0Evidence(
      bleDeviceConnected: connectedDevice?.transport == .bluetoothLE,
      inputMonitoringGranted: permissions.inputMonitoringGranted,
      accessibilityGranted: permissions.accessibilityGranted,
      eventTapActive: eventTapActive,
      learnedControlCount: learnedCount,
      totalControlCount: totalLearnableControls,
      duplicateSignatureGroupCount: duplicateSignatureGroups.count,
      systemEventCorrelationCount: profile.bindings.filter { $0.systemEventSignature != nil }.count,
      suppressionObserved: mappedSuppressionObserved,
      codexRunning: codexState.isRunning,
      directBridgeReady: directControl.isReady,
      modelActionConfirmed: modelConfirmed,
      reasoningActionConfirmed: reasoningConfirmed
    )
    return Phase0Gate.assess(evidence)
  }

  init() {
    automaticCodexLaunchTakeoverEnabled = UserDefaults.standard.bool(
      forKey: Self.automaticCodexLaunchTakeoverPreferenceKey
    )
    automaticCodexLaunchTakeoverStatus =
      automaticCodexLaunchTakeoverEnabled
      ? "已启用；等待下一次新启动的 Codex"
      : "已关闭；Codex 不会被自动重启"
    configureServiceCallbacks()
  }

  deinit {
    hidMonitor.stop()
    eventTap.stop()
  }

  func start() async {
    guard !isStarted else { return }
    isStarted = true
    do {
      profile = try await repository.loadActiveProfile()
    } catch {
      profile = .defaultProfile
      lastError = "配置读取失败，已使用默认配置：\(error.localizedDescription)"
    }
    permissions.refresh()
    launchAtLoginEnabled = launchAtLogin.isEnabled
    updateService.startIfConfigured()
    updateStatus =
      updateService.isConfigured
      ? "Sparkle 2 更新已启用"
      : "构建时设置 AIRCODEX_APPCAST_URL 与 AIRCODEX_SPARKLE_PUBLIC_KEY 后启用"
    installWorkspaceObservers()
    startHardwareServices()
    refreshCodexState()
    updateSuppressionSnapshot()
  }

  func stop() {
    automaticCodexLaunchTakeoverTask?.cancel()
    automaticCodexLaunchTakeoverTask = nil
    hidMonitor.stop()
    eventTap.stop()
    for observer in workspaceObservers {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
    workspaceObservers.removeAll()
    isStarted = false
  }

  func startHardwareServices() {
    do {
      try hidMonitor.start()
      hidStatus = "正在等待 Air75 V3 · BLE"
    } catch {
      hidStatus = "HID 不可用"
      lastError = error.localizedDescription
    }
    eventTapActive = eventTap.start()
    permissions.refresh()
  }

  func restartAfterPermissionChange() {
    permissions.refresh()
    eventTap.stop()
    eventTapActive = eventTap.start()
    do {
      try hidMonitor.start()
    } catch {
      lastError = error.localizedDescription
    }
    refreshCodexState()
  }

  func requestInputMonitoring() {
    _ = permissions.requestInputMonitoring()
    restartAfterPermissionChange()
  }

  func requestAccessibility() {
    _ = permissions.requestAccessibility()
    restartAfterPermissionChange()
  }

  func setMappingEnabled(_ enabled: Bool) {
    if enabled, learningControl != nil || pendingLearningCapture != nil || isGuidedLearning {
      lastError = "请先完成或取消 HID 学习，再启用映射"
      return
    }
    if enabled, !duplicateSignatureGroups.isEmpty {
      lastError = "存在重复 HID 签名，映射保持关闭；请重新学习冲突槽位"
      return
    }
    profile.mappingEnabled = enabled
    scheduleSave()
    updateSuppressionSnapshot()
  }

  func setLaunchAtLogin(_ enabled: Bool) {
    do {
      try launchAtLogin.setEnabled(enabled)
      launchAtLoginEnabled = launchAtLogin.isEnabled
    } catch {
      launchAtLoginEnabled = launchAtLogin.isEnabled
      lastError = "无法更新开机启动：\(error.localizedDescription)"
    }
  }

  func setAutomaticCodexLaunchTakeoverEnabled(_ enabled: Bool) {
    automaticCodexLaunchTakeoverEnabled = enabled
    UserDefaults.standard.set(enabled, forKey: Self.automaticCodexLaunchTakeoverPreferenceKey)
    if enabled {
      automaticCodexLaunchTakeoverStatus = "已启用；等待下一次新启动的 Codex"
    } else {
      automaticCodexLaunchTakeoverTask?.cancel()
      automaticCodexLaunchTakeoverTask = nil
      automaticCodexLaunchTakeoverStatus = "已关闭；Codex 不会被自动重启"
    }
  }

  func checkForUpdates() {
    guard updateService.isConfigured else {
      lastError = "当前构建没有配置 Sparkle appcast URL 或 EdDSA 公钥"
      return
    }
    updateService.checkForUpdates()
  }

  func beginLearning(_ control: PhysicalControlID) {
    guidedLearningSession.cancel()
    prepareForLearning(clear: [control])
    armLearning(control)
  }

  func beginGuidedLearning() {
    guard connectedDevice?.transport == .bluetoothLE else {
      lastError = "请先通过 Bluetooth LE 连接 Air75 V3"
      return
    }
    prepareForLearning(clear: PhysicalControlID.allCases)
    guard let first = guidedLearningSession.start(PhysicalControlID.allCases) else { return }
    armLearning(first)
  }

  func continueGuidedLearning() {
    guard let next = guidedLearningSession.armNext() else { return }
    armLearning(next)
  }

  private func armLearning(_ control: PhysicalControlID) {
    learningTask?.cancel()
    pendingLearningCapture = nil
    learningCandidateEvents.removeAll()
    learningControl = control
    let progress = isGuidedLearning ? " · \(guidedLearningProgress)" : ""
    learningStatus = "请操作 \(control.displayName)\(progress)，将记录下一次非零 BLE HID 事件"
    selectedSection = .diagnostics
  }

  func cancelLearning() {
    learningTask?.cancel()
    learningControl = nil
    pendingLearningCapture = nil
    learningCandidateEvents.removeAll()
    guidedLearningSession.cancel()
    learningStatus = "学习已取消"
  }

  func confirmLearningCapture() {
    guard let capture = pendingLearningCapture else { return }
    let signature = HIDSignature(event: capture.event, deviceFingerprint: capture.device.fingerprint)
    if capture.device.isAir75, signature.conflictsWithBrightnessLayer {
      pendingLearningCapture = nil
      learningStatus =
        "(capture.control.displayName) 使用了 Air75 亮度冲突 usage；请在 NuPhyIO 将该键改为 F19/F20 等未占用键后重新学习"
      if guidedLearningSession.capturedControl == capture.control {
        _ = guidedLearningSession.retryCaptured()
      }
      armLearning(capture.control)
      return
    }
    if let conflict = profile.bindings.first(where: {
      $0.control != capture.control && $0.signature == signature
    }) {
      pendingLearningCapture = nil
      learningStatus = "签名与 \(conflict.control.displayName) 重复；请重新操作 \(capture.control.displayName)"
      if guidedLearningSession.capturedControl == capture.control {
        _ = guidedLearningSession.retryCaptured()
      }
      armLearning(capture.control)
      return
    }

    guard var binding = profile.binding(for: capture.control) else { return }
    binding.signature = signature
    binding.systemEventSignature = capture.systemEvent?.signature
    profile.device = capture.device
    profile.updateBinding(binding)
    pendingLearningCapture = nil
    learningStatus =
      capture.systemEvent == nil
      ? "\(capture.control.displayName) 已确认；未发现对应 CGEvent"
      : "\(capture.control.displayName) 已确认并关联系统事件"
    scheduleSave()
    updateSuppressionSnapshot()

    guard guidedLearningSession.capturedControl == capture.control else { return }
    let next = guidedLearningSession.confirmCaptured(capture.control)
    guard let next else {
      learningStatus =
        allControlsUnique
        ? "九项学习完成且签名唯一；映射保持关闭，请继续完成抑制与 Codex 动作验证"
        : "九项学习完成，但存在重复签名；映射保持关闭"
      if codexState.isRunning { refreshCodexState() }
      return
    }
    learningStatus += "；下一项：\(next.displayName)。点击“继续”后再操作"
  }

  func retryLearningCapture() {
    guard let capture = pendingLearningCapture else { return }
    pendingLearningCapture = nil
    if guidedLearningSession.capturedControl == capture.control {
      _ = guidedLearningSession.retryCaptured()
    }
    armLearning(capture.control)
  }

  private func prepareForLearning(clear controls: [PhysicalControlID]) {
    learningTask?.cancel()
    actionTask?.cancel()
    actionTask = nil
    pendingReasoningDelta = 0
    queuedAction = nil
    profile.mappingEnabled = false
    for control in controls {
      guard var binding = profile.binding(for: control) else { continue }
      binding.signature = nil
      binding.systemEventSignature = nil
      profile.updateBinding(binding)
    }
    pendingLearningCapture = nil
    learningCandidateEvents.removeAll()
    lastControlTimestamp.removeAll()
    mappedSuppressionObserved = false
    validatedActionKeys.removeAll()
    actionStatus = .idle
    lastError = nil
    scheduleSave()
    updateSuppressionSnapshot()
  }

  func clearSignature(for control: PhysicalControlID) {
    guard var binding = profile.binding(for: control) else { return }
    binding.signature = nil
    binding.systemEventSignature = nil
    profile.updateBinding(binding)
    scheduleSave()
    updateSuppressionSnapshot()
    learningStatus = "已清除 \(control.displayName) 的硬件签名"
  }

  func updateAction(for control: PhysicalControlID, action: CodexAction) {
    var binding =
      profile.binding(for: control)
      ?? ControlBinding(control: control, action: action)
    binding.action = action
    profile.updateBinding(binding)
    scheduleSave()
    updateSuppressionSnapshot()
  }

  func updateScope(for control: PhysicalControlID, scope: ActivationScope) {
    guard var binding = profile.binding(for: control) else { return }
    binding.activationScope = scope
    profile.updateBinding(binding)
    scheduleSave()
    updateSuppressionSnapshot()
  }

  func updateConsumption(for control: PhysicalControlID, policy: ConsumptionPolicy) {
    guard var binding = profile.binding(for: control) else { return }
    binding.consumptionPolicy = policy
    profile.updateBinding(binding)
    scheduleSave()
    updateSuppressionSnapshot()
  }

  func test(_ control: PhysicalControlID) {
    guard let binding = profile.binding(for: control) else { return }
    execute(binding.action, source: control)
  }

  func execute(_ action: CodexAction, source: PhysicalControlID? = nil) {
    guard action != .none else { return }
    if case .adjustReasoning(let delta) = action {
      pendingReasoningDelta += delta
    } else {
      // Keep at most one follow-up button action while a direct request is in flight.
      // Repeated presses replace the pending action instead of creating an unbounded queue.
      queuedAction = (action, source)
    }

    guard actionTask == nil else { return }
    actionTask = Task { [weak self] in
      await self?.drainActionQueue()
    }
  }

  private func drainActionQueue() async {
    defer { actionTask = nil }

    while !Task.isCancelled {
      if pendingReasoningDelta != 0 {
        do {
          // Coalesce one HID burst without adding perceptible latency. The Codex
          // editor handler itself is latest-value state and completes in milliseconds.
          try await Task.sleep(for: .milliseconds(30))
        } catch is CancellationError {
          return
        } catch {
          lastError = error.localizedDescription
          return
        }

        let combined = pendingReasoningDelta
        pendingReasoningDelta = 0
        await perform(.adjustReasoning(delta: combined), source: nil)
        continue
      }

      guard let pending = queuedAction else { return }
      queuedAction = nil
      await perform(pending.action, source: pending.source)
    }
  }

  func refreshCodexState() {
    codexRefreshTask?.cancel()
    let service = codexDirect
    let requiredModels = profile.modelCycle
    guard let application = runningCodexApplication() else {
      Task { await service.reset() }
      applyDirectSnapshot(
        CodexDirectSnapshot(
          status: .codexNotRunning,
          message: "Codex Desktop 未运行"
        )
      )
      return
    }
    directControl = CodexDirectSnapshot(
      status: .probing,
      message: "正在探测 Codex 直接控制能力…",
      codexRunning: true,
      codexFrontmost: application.isActive
    )
    codexState = directControl.codexState
    codexRefreshTask = Task { [weak self] in
      do {
        let snapshot = try await service.probe(requiredModels: requiredModels)
        guard !Task.isCancelled, let self else { return }
        self.applyDirectSnapshot(snapshot)
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled, let self else { return }
        self.applyDirectFailure(error)
      }
    }
  }

  func inspectCodexDirectBridge() {
    actionStatus = ActionExecutionStatus(kind: .running, message: "正在验证 Codex Direct Bridge…")
    refreshCodexState()
  }

  func restartCodexForDirectControl() {
    if directControl.isReady {
      refreshCodexState()
      return
    }
    let alert = NSAlert()
    alert.messageText = "从 AirCodex 重启 Codex？"
    alert.informativeText =
      "AirCodex 会关闭并重新打开 Codex，以启用仅限本机的直接控制端口。正在执行的任务可能中断；不会修改 Codex 配置或应用文件。"
    alert.alertStyle = .warning
    alert.addButton(withTitle: "重启 Codex")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn else { return }

    automaticCodexLaunchTakeoverTask?.cancel()
    automaticCodexLaunchTakeoverTask = nil
    directControlTask?.cancel()
    directControlTask = Task { [weak self] in
      guard let self else { return }
      self.actionStatus = ActionExecutionStatus(kind: .running, message: "正在以 Direct Bridge 模式重启 Codex…")
      self.codexLaunchTakeoverGate.beginManagedRelaunch()
      defer { self.codexLaunchTakeoverGate.endManagedRelaunch() }
      do {
        let snapshot = try await self.relaunchCodexForDirectControl(
          terminating: self.runningCodexApplication()
        )
        self.applyDirectSnapshot(snapshot)
        self.actionStatus = ActionExecutionStatus(kind: .success, message: "Codex Direct Bridge 已启用")
      } catch is CancellationError {
        return
      } catch {
        self.applyDirectFailure(error)
        self.actionStatus = ActionExecutionStatus(kind: .failure, message: error.localizedDescription)
      }
    }
  }

  func exportProfile() {
    let profileSnapshot = profile
    Task {
      do {
        let data = try await repository.exportData(profileSnapshot)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "air75-v3-ble-profile.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
          try data.write(to: url, options: .atomic)
          actionStatus = ActionExecutionStatus(kind: .success, message: "配置已导出")
        }
      } catch {
        lastError = error.localizedDescription
      }
    }
  }

  func exportDiagnostics() {
    directControlTask?.cancel()
    actionStatus = ActionExecutionStatus(kind: .running, message: "正在生成脱敏诊断包…")
    directControlTask = Task { [weak self] in
      guard let self else { return }
      do {
        let bundle = DiagnosticsExport(
          generatedAt: Date(),
          applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "development",
          profile: self.profile,
          devices: self.connectedDevices,
          recentHIDEvents: self.recentHIDEvents,
          recentSystemEvents: self.recentSystemEvents,
          codexState: self.codexState,
          directControl: self.directControl,
          phase0Assessment: self.phase0Assessment
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(bundle)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "aircodex-diagnostics.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
          try data.write(to: url, options: .atomic)
          self.actionStatus = ActionExecutionStatus(kind: .success, message: "脱敏诊断包已导出")
        }
      } catch is CancellationError {
        return
      } catch {
        self.lastError = error.localizedDescription
      }
    }
  }

  func armSuppressionTest() {
    eventTap.armSuppressNextEvent()
    eventTapStatus = "已武装：下一次按键按下事件将被拦截"
  }

  func dismissError() {
    lastError = nil
  }

  private func configureServiceCallbacks() {
    hidMonitor.onDevicesChanged = { [weak self] devices in
      Task { @MainActor [weak self] in
        self?.handleDevices(devices)
      }
    }
    hidMonitor.onEvent = { [weak self] event, device in
      Task { @MainActor [weak self] in
        self?.handleHIDEvent(event, device: device)
      }
    }
    hidMonitor.onError = { [weak self] message in
      Task { @MainActor [weak self] in
        self?.lastError = message
      }
    }
    eventTap.onEvent = { [weak self] event in
      Task { @MainActor [weak self] in
        self?.handleSystemEvent(event)
      }
    }
    eventTap.onStatus = { [weak self] active, status in
      Task { @MainActor [weak self] in
        self?.eventTapActive = active
        self?.eventTapStatus = status
      }
    }
  }

  private func installWorkspaceObservers() {
    let center = NSWorkspace.shared.notificationCenter
    let names: [Notification.Name] = [
      NSWorkspace.didLaunchApplicationNotification,
      NSWorkspace.didTerminateApplicationNotification,
      NSWorkspace.didActivateApplicationNotification,
    ]
    workspaceObservers = names.map { name in
      center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
        let launchedApplication =
          name == NSWorkspace.didLaunchApplicationNotification
          ? notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
          : nil
        let launchedBundleIdentifier = launchedApplication?.bundleIdentifier
        let launchedProcessIdentifier = launchedApplication?.processIdentifier
        Task { @MainActor [weak self] in
          if let launchedProcessIdentifier {
            self?.handleNewlyLaunchedCodex(
              bundleIdentifier: launchedBundleIdentifier,
              processIdentifier: launchedProcessIdentifier
            )
          }
          self?.refreshCodexState()
        }
      }
    }
  }

  private func handleNewlyLaunchedCodex(
    bundleIdentifier: String?,
    processIdentifier: pid_t
  ) {
    guard
      codexLaunchTakeoverGate.shouldHandleLaunch(
        bundleIdentifier: bundleIdentifier,
        processIdentifier: processIdentifier,
        isEnabled: automaticCodexLaunchTakeoverEnabled
      )
    else { return }
    guard
      let application = NSRunningApplication.runningApplications(
        withBundleIdentifier: CodexLaunchTakeoverGate.codexBundleIdentifier
      ).first(where: { $0.processIdentifier == processIdentifier })
    else { return }

    automaticCodexLaunchTakeoverTask?.cancel()
    automaticCodexLaunchTakeoverStatus = "检测到新启动的 Codex；正在确认 Direct Bridge…"
    let service = codexDirect
    automaticCodexLaunchTakeoverTask = Task { [weak self, weak application] in
      guard let self, let application else { return }
      do {
        for attempt in 0..<8 {
          try Task.checkCancellation()
          if await service.isDebuggingEndpointAvailable() {
            self.automaticCodexLaunchTakeoverStatus = "Codex 已自带 Direct Bridge；无需接管"
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(250)) }
            self.refreshCodexState()
            return
          }
          try await Task.sleep(for: .milliseconds(250))
        }

        try Task.checkCancellation()
        guard self.automaticCodexLaunchTakeoverEnabled, !application.isTerminated else {
          self.automaticCodexLaunchTakeoverStatus = "接管已取消；等待下一次新启动的 Codex"
          return
        }

        self.codexLaunchTakeoverGate.beginManagedRelaunch()
        defer { self.codexLaunchTakeoverGate.endManagedRelaunch() }
        self.automaticCodexLaunchTakeoverStatus = "正在以 Direct Bridge 参数重新打开 Codex…"
        let snapshot = try await self.relaunchCodexForDirectControl(terminating: application)
        self.applyDirectSnapshot(snapshot)
        self.automaticCodexLaunchTakeoverStatus = "已自动接管 Codex；Direct Bridge 可用"
        self.actionStatus = ActionExecutionStatus(kind: .success, message: "Codex 已自动启用直接控制")
      } catch is CancellationError {
        self.automaticCodexLaunchTakeoverStatus =
          self.automaticCodexLaunchTakeoverEnabled
          ? "接管已取消；等待下一次新启动的 Codex"
          : "已关闭；Codex 不会被自动重启"
      } catch {
        self.applyDirectFailure(error)
        self.automaticCodexLaunchTakeoverStatus = "自动接管失败：\(error.localizedDescription)"
        self.actionStatus = ActionExecutionStatus(kind: .failure, message: error.localizedDescription)
      }
    }
  }

  private func relaunchCodexForDirectControl(
    terminating application: NSRunningApplication?
  ) async throws -> CodexDirectSnapshot {
    if let application, !application.isTerminated {
      guard application.terminate() else {
        throw CodexDirectError.requestFailed("Codex 拒绝退出，请先结束正在执行的任务")
      }
      for _ in 0..<24 where !application.isTerminated {
        try await Task.sleep(for: .milliseconds(250))
      }
      guard application.isTerminated else {
        throw CodexDirectError.requestFailed("等待 Codex 退出超时")
      }
    }

    guard
      let applicationURL = NSWorkspace.shared.urlForApplication(
        withBundleIdentifier: CodexLaunchTakeoverGate.codexBundleIdentifier
      )
        ?? (FileManager.default.fileExists(atPath: "/Applications/ChatGPT.app")
          ? URL(fileURLWithPath: "/Applications/ChatGPT.app") : nil)
    else {
      throw CodexDirectError.requestFailed("未找到 Codex Desktop 应用")
    }

    await codexDirect.reset()
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.arguments = CodexDirectService.debuggingArguments
    configuration.activates = true
    _ = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)

    var lastFailure: Error = CodexDirectError.endpointUnavailable
    for _ in 0..<36 {
      try await Task.sleep(for: .milliseconds(250))
      do {
        return try await codexDirect.probe(requiredModels: profile.modelCycle)
      } catch {
        lastFailure = error
      }
    }
    throw lastFailure
  }

  private func handleDevices(_ devices: [DeviceIdentity]) {
    connectedDevices = devices
    if let device = devices.first {
      hidStatus = "已连接 \(device.product) · \(device.transport.displayName)"
      if profile.device?.fingerprint != device.fingerprint {
        profile.device = device
        scheduleSave()
      }
    } else {
      hidStatus = "未检测到 Air75 V3 · BLE"
    }
  }

  private func handleHIDEvent(_ event: HIDEventRecord, device: DeviceIdentity) {
    recentHIDEvents.insert(event, at: 0)
    if recentHIDEvents.count > 120 { recentHIDEvents.removeLast(recentHIDEvents.count - 120) }

    if let learningControl, event.isActuation {
      learningCandidateEvents.append((event, device))
      learningTask?.cancel()
      learningStatus = "已捕获 HID 事件组，正在选择稳定签名…"
      learningTask = Task { [weak self] in
        // BLE HID is observed before the corresponding CGEvent on some systems.
        // Leave enough time for the Event Tap callback, then correlate by event kind.
        try? await Task.sleep(for: .milliseconds(140))
        guard let self, self.learningControl == learningControl else { return }
        let samples = self.learningCandidateEvents
        guard
          let selected = HIDLearningCandidateSelector.best(
            in: samples.map(\.event),
            for: learningControl
          ),
          let sample = samples.first(where: { $0.event.id == selected.id })
        else {
          self.learningCandidateEvents.removeAll()
          self.learningStatus = "未找到适合 \(learningControl.displayName) 的稳定 HID 签名；请重新操作该控制"
          return
        }
        self.stageLearningCapture(control: learningControl, event: selected, device: sample.device)
      }
      return
    }

    guard let control = matcher.control(matching: event, device: device, profile: profile) else { return }
    let debounceNanoseconds: UInt64 =
      switch control {
      case .knobClockwise, .knobCounterClockwise: 8_000_000
      default: 35_000_000
      }
    if let last = lastControlTimestamp[control], event.timestamp > last,
      event.timestamp - last < debounceNanoseconds
    {
      return
    }
    lastControlTimestamp[control] = event.timestamp
    guard let binding = profile.binding(for: control) else { return }
    if eventTapActive, let signature = binding.effectiveSystemEventSignature {
      // Arm a short-lived token from the exact learned Air75 HID event. macOS
      // may translate built-in F1/F2 to the same CG keycodes as F14/F15; those
      // unrelated events have no token and therefore remain independent.
      eventTap.armMappedEvent(signature, timestamp: event.timestamp)
    }
    guard activationAllows(binding.activationScope) else { return }
    execute(binding.action, source: control)
  }

  private func handleSystemEvent(_ event: SystemEventRecord) {
    recentSystemEvents.insert(event, at: 0)
    if recentSystemEvents.count > 120 { recentSystemEvents.removeLast(recentSystemEvents.count - 120) }
    if event.wasSuppressed {
      if event.suppressionReason == .mappingRule {
        mappedSuppressionObserved = true
        eventTapStatus = "最近一次已映射事件已拦截"
      } else {
        eventTapStatus = "安全测试事件已拦截；映射抑制仍待验证"
      }
    }
  }

  private func stageLearningCapture(control: PhysicalControlID, event: HIDEventRecord, device: DeviceIdentity) {
    let nearestSystemEvent = SystemEventCorrelator.nearestKeyDown(
      to: event.timestamp,
      in: recentSystemEvents,
      expectedKind: event.usagePage == 0x07 ? .keyboard : .systemDefined
    )
    if guidedLearningSession.activeControl == control {
      guard guidedLearningSession.markCaptured(control) else { return }
    }
    pendingLearningCapture = PendingLearningCapture(
      control: control,
      event: event,
      device: device,
      systemEvent: nearestSystemEvent
    )
    learningControl = nil
    learningCandidateEvents.removeAll()
    let correlation = nearestSystemEvent == nil ? "无 CGEvent" : "已关联 CGEvent"
    learningStatus = "已捕获 \(control.displayName)：\(pendingLearningSummary ?? "未知签名") · \(correlation)。请确认或重试"
  }

  private func activationAllows(_ scope: ActivationScope) -> Bool {
    switch scope {
    case .codexFrontmost: codexState.isFrontmost
    case .codexRunning: codexState.isRunning
    case .always: true
    }
  }

  private func perform(_ action: CodexAction, source: PhysicalControlID?) async {
    guard action != .none else { return }
    actionStatus = ActionExecutionStatus(
      kind: .running, message: "正在执行 \(ActionCatalog.descriptor(for: action).title)…")
    do {
      if let shortcut = profile.shortcutOverrides[action.storageKey] ?? ActionCatalog.defaultShortcut(for: action) {
        try await ensureCodexFrontmost()
        try shortcutExecutor.post(shortcut)
        try await Task.sleep(for: .milliseconds(120))
      } else {
        let service = codexDirect
        let cycle = profile.modelCycle
        let snapshot: CodexDirectSnapshot
        switch action {
        case .cycleModels:
          snapshot = try await service.cycleModels(cycle)
        case .selectModel(let model):
          snapshot = try await service.selectModel(model, requiredModels: cycle)
        case .adjustReasoning(let delta):
          snapshot = try await service.adjustReasoning(delta: delta, requiredModels: cycle)
        case .cycleReasoning:
          snapshot = try await service.cycleReasoning(requiredModels: cycle)
        case .toggleFastMode:
          snapshot = try await service.toggleFastMode(requiredModels: cycle)
        case .manageGoal:
          try await ensureCodexFrontmost()
          snapshot = try await service.toggleGoalMode(requiredModels: cycle)
        default:
          throw CodexDirectError.incompatible("没有可用的直接动作适配器")
        }
        applyDirectSnapshot(snapshot)
      }
      validatedActionKeys.insert(action.storageKey)
      let sourceName = source.map { " · \($0.displayName)" } ?? ""
      let successDescription =
        switch action {
        case .toggleFastMode:
          directControl.fastModeEnabled == true ? "速度模式已开启" : "速度模式已关闭"
        case .manageGoal:
          directControl.hasGoal == true ? "目标模式已开启" : "目标模式已关闭"
        default:
          "已执行 \(ActionCatalog.descriptor(for: action).title)"
        }
      actionStatus = ActionExecutionStatus(
        kind: .success,
        message: "\(successDescription)\(sourceName)"
      )
    } catch is CancellationError {
      return
    } catch {
      logger.error("Action failed: \(error.localizedDescription, privacy: .public)")
      if let directError = error as? CodexDirectError, directError.invalidatesDirectControl {
        lastError = nil
        applyDirectFailure(error)
      } else if error is CodexDirectError {
        // A busy renderer can miss a short UI confirmation window. Keep the last
        // known-good bridge instead of forcing the next knob tick through probe.
        lastError = nil
      } else {
        lastError = error.localizedDescription
      }
      actionStatus = ActionExecutionStatus(kind: .failure, message: error.localizedDescription)
    }
  }

  private func ensureCodexFrontmost() async throws {
    guard let app = runningCodexApplication() else {
      throw CodexDirectError.requestFailed("Codex Desktop 未运行")
    }
    if !app.isActive {
      app.activate(options: [.activateAllWindows])
      try await Task.sleep(for: .milliseconds(180))
    }
  }

  private func runningCodexApplication() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first
  }

  private func applyDirectSnapshot(_ snapshot: CodexDirectSnapshot) {
    var snapshot = snapshot
    let application = runningCodexApplication()
    snapshot.codexRunning = application != nil
    snapshot.codexFrontmost = application?.isActive == true
    directControl = snapshot
    codexState = snapshot.codexState
    if actionStatus.kind == .running, actionStatus.message.contains("Direct Bridge") {
      actionStatus = ActionExecutionStatus(
        kind: snapshot.isReady ? .success : .failure,
        message: snapshot.message
      )
    }
    updateSuppressionSnapshot()
  }

  private func applyDirectFailure(_ error: Error) {
    let application = runningCodexApplication()
    let status = (error as? CodexDirectError)?.status ?? .incompatible
    applyDirectSnapshot(
      CodexDirectSnapshot(
        status: status,
        message: error.localizedDescription,
        codexRunning: application != nil,
        codexFrontmost: application?.isActive == true,
        bridgeReachable: status != .restartRequired && status != .codexNotRunning
      )
    )
  }

  private func updateSuppressionSnapshot() {
    let rules = profile.bindings.compactMap { binding -> SuppressionRuleRecord? in
      guard binding.action != .none,
        let signature = binding.effectiveSystemEventSignature,
        !(profile.device?.isAir75 == true && binding.signature?.conflictsWithBrightnessLayer == true)
      else { return nil }
      return SuppressionRuleRecord(
        signature: signature,
        scope: binding.activationScope,
        policy: binding.consumptionPolicy
      )
    }
    eventTap.update(
      rules: rules,
      mappingEnabled: profile.mappingEnabled,
      codexRunning: codexState.isRunning,
      codexFrontmost: codexState.isFrontmost
    )
  }

  private func scheduleSave() {
    saveTask?.cancel()
    let snapshot = profile
    saveTask = Task { [weak self, repository] in
      do {
        try await Task.sleep(for: .milliseconds(180))
        try await repository.save(snapshot)
      } catch is CancellationError {
        return
      } catch {
        self?.lastError = "保存配置失败：\(error.localizedDescription)"
      }
    }
  }

}

private struct DiagnosticsExport: Codable {
  var generatedAt: Date
  var applicationVersion: String
  var profile: MappingProfile
  var devices: [DeviceIdentity]
  var recentHIDEvents: [HIDEventRecord]
  var recentSystemEvents: [SystemEventRecord]
  var codexState: CodexState
  var directControl: CodexDirectSnapshot
  var phase0Assessment: Phase0Assessment
}
