import Foundation
import Testing

@testable import AirCodexCore

@Suite("AirCodex Core")
struct AirCodexCoreTests {
  private let device = DeviceIdentity(
    vendorID: 0x07D7,
    productID: 0,
    manufacturer: "Nuphy",
    product: "Air75 V3-1",
    registryID: 42,
    transport: .bluetoothLE
  )

  @Test("自动接管只处理启用后的新 Codex PID，并在托管重启期间防止循环")
  func codexLaunchTakeoverGateIsBounded() {
    var gate = CodexLaunchTakeoverGate()

    let disabled = gate.shouldHandleLaunch(
      bundleIdentifier: CodexLaunchTakeoverGate.codexBundleIdentifier,
      processIdentifier: 100,
      isEnabled: false
    )
    let wrongApplication = gate.shouldHandleLaunch(
      bundleIdentifier: "com.example.other",
      processIdentifier: 100,
      isEnabled: true
    )
    let firstLaunch = gate.shouldHandleLaunch(
      bundleIdentifier: CodexLaunchTakeoverGate.codexBundleIdentifier,
      processIdentifier: 100,
      isEnabled: true
    )
    let duplicateLaunch = gate.shouldHandleLaunch(
      bundleIdentifier: CodexLaunchTakeoverGate.codexBundleIdentifier,
      processIdentifier: 100,
      isEnabled: true
    )

    #expect(!disabled)
    #expect(!wrongApplication)
    #expect(firstLaunch)
    #expect(!duplicateLaunch)

    gate.beginManagedRelaunch()
    let relaunchNotification = gate.shouldHandleLaunch(
      bundleIdentifier: CodexLaunchTakeoverGate.codexBundleIdentifier,
      processIdentifier: 101,
      isEnabled: true
    )
    gate.endManagedRelaunch()
    let delayedDuplicate = gate.shouldHandleLaunch(
      bundleIdentifier: CodexLaunchTakeoverGate.codexBundleIdentifier,
      processIdentifier: 101,
      isEnabled: true
    )
    let nextLaunch = gate.shouldHandleLaunch(
      bundleIdentifier: CodexLaunchTakeoverGate.codexBundleIdentifier,
      processIdentifier: 102,
      isEnabled: true
    )

    #expect(!relaunchNotification)
    #expect(!delayedDuplicate)
    #expect(nextLaunch)
  }

  @Test("默认配置覆盖六键与旋钮三种手势")
  func defaultProfileCoversAllControls() {
    let profile = MappingProfile.defaultProfile
    #expect(profile.bindings.count == PhysicalControlID.allCases.count)
    #expect(profile.modelCycle == [.sol, .terra, .luna])
    #expect(profile.binding(for: .knobClockwise)?.action == .adjustReasoning(delta: 1))
    #expect(profile.binding(for: .knobCounterClockwise)?.action == .adjustReasoning(delta: -1))
  }

  @Test("F13 至 F18 是槽位名而不是默认动作")
  func keySlotsStartUnmapped() {
    let profile = MappingProfile.defaultProfile
    for control in PhysicalControlID.allCases.filter(\.isKeySlot) {
      #expect(profile.binding(for: control)?.action == CodexAction.none)
    }
  }

  @Test("HID 匹配要求设备、签名和非零动作一致")
  func matcherUsesLearnedSignature() {
    let actuation = event(value: 1)
    var profile = MappingProfile.defaultProfile
    var binding = profile.binding(for: .key1)!
    binding.signature = HIDSignature(event: actuation, deviceFingerprint: device.fingerprint)
    profile.updateBinding(binding)

    let matcher = InputMatcher()
    #expect(matcher.control(matching: actuation, device: device, profile: profile) == .key1)
    #expect(matcher.control(matching: event(value: 0), device: device, profile: profile) == nil)

    var other = device
    other.serialNumber = "other"
    #expect(matcher.control(matching: actuation, device: other, profile: profile) == nil)
  }

  @Test("重复 HID 签名会被检测")
  func duplicateSignaturesAreDetected() {
    let actuation = event(value: 1)
    let signature = HIDSignature(event: actuation, deviceFingerprint: device.fingerprint)
    var profile = MappingProfile.defaultProfile
    for control in [PhysicalControlID.key1, .key2] {
      var binding = profile.binding(for: control)!
      binding.signature = signature
      profile.updateBinding(binding)
    }
    let groups = InputMatcher().duplicateSignatureGroups(in: profile)
    #expect(groups == [[.key1, .key2]])
  }

  @Test("顺序学习确认后保持暂停，不会后台自动学习下一项")
  func guidedLearningRequiresExplicitNextArm() {
    var session = GuidedLearningSession()
    let first = session.start([.key1, .key2])
    let captured = session.markCaptured(.key1)
    let pendingNext = session.confirmCaptured(.key1)
    #expect(first == .key1)
    #expect(captured)
    #expect(pendingNext == .key2)
    #expect(session.activeControl == nil)
    #expect(session.nextControl == .key2)
    let armedNext = session.armNext()
    #expect(armedNext == .key2)
    #expect(session.activeControl == .key2)
  }

  @Test("学习候选会忽略零值并选择适合控制类型的稳定事件")
  func learningCandidateSelection() {
    let f13 = HIDEventRecord(
      timestamp: 100,
      deviceRegistryID: 42,
      usagePage: 0x07,
      usage: UInt32.max,
      reportID: 1,
      elementCookie: 10,
      value: 104,
      logicalMin: 0,
      logicalMax: 255
    )
    let consumer = HIDEventRecord(
      timestamp: 101,
      deviceRegistryID: 42,
      usagePage: 0x0C,
      usage: 0xE9,
      reportID: 2,
      elementCookie: 11,
      value: 1,
      logicalMin: 0,
      logicalMax: 1
    )
    var f21 = f13
    f21.timestamp = 102
    f21.value = 0x70
    var f24 = f13
    f24.timestamp = 103
    f24.value = 0x73
    var f12 = f13
    f12.timestamp = 104
    f12.value = 0x45
    var ordinaryKey = f13
    ordinaryKey.timestamp = 105
    ordinaryKey.value = 0x04
    var release = f13
    release.value = 0

    #expect(HIDLearningCandidateSelector.best(in: [release, consumer, f13], for: .key1) == f13)
    #expect(HIDLearningCandidateSelector.best(in: [release, f13, consumer], for: .knobClockwise) == f13)
    #expect(HIDLearningCandidateSelector.best(in: [release, ordinaryKey], for: .knobClockwise) == nil)
    #expect(HIDLearningCandidateSelector.best(in: [release, f12], for: .knobClockwise) == nil)
    #expect(HIDLearningCandidateSelector.best(in: [release, f13], for: .knobClockwise) == f13)
    #expect(HIDLearningCandidateSelector.best(in: [release, f21], for: .knobClockwise) == f21)
    #expect(HIDLearningCandidateSelector.best(in: [release, f24], for: .knobClockwise) == f24)
    #expect(HIDLearningCandidateSelector.best(in: [consumer, f21], for: .knobClockwise) == f21)
  }

  @Test("旋钮在窗口内合并并在超时后交付前一批")
  func knobAccumulatorCoalescesDetents() {
    var accumulator = KnobAccumulator(mergeWindowNanoseconds: 40)
    #expect(accumulator.push(delta: 1, timestamp: 100) == nil)
    #expect(accumulator.push(delta: 1, timestamp: 120) == nil)
    #expect(accumulator.push(delta: -1, timestamp: 200) == 2)
    #expect(accumulator.drain() == -1)
  }

  @Test("系统事件关联只选择窗口内最近的按下事件")
  func systemEventCorrelationUsesTightWindow() {
    let signatureA = SystemEventSignature(kind: .keyboard, code: 1, modifiers: 0)
    let signatureB = SystemEventSignature(kind: .keyboard, code: 2, modifiers: 0)
    let events = [
      SystemEventRecord(timestamp: 980, signature: signatureA, isKeyDown: true, wasSuppressed: false),
      SystemEventRecord(timestamp: 1_005, signature: signatureB, isKeyDown: true, wasSuppressed: false),
      SystemEventRecord(timestamp: 1_002, signature: signatureA, isKeyDown: false, wasSuppressed: false),
    ]

    #expect(
      SystemEventCorrelator.nearestKeyDown(to: 1_000, in: events, windowNanoseconds: 20)?.signature
        == signatureB
    )
    #expect(SystemEventCorrelator.nearestKeyDown(to: 1_100, in: events, windowNanoseconds: 20) == nil)
  }

  @Test("系统事件关联按硬件控制类型过滤")
  func systemEventCorrelationFiltersExpectedKind() {
    let keyboard = SystemEventRecord(
      timestamp: 1_010,
      signature: SystemEventSignature(kind: .keyboard, code: 105, modifiers: 0),
      isKeyDown: true,
      wasSuppressed: false
    )
    let media = SystemEventRecord(
      timestamp: 1_015,
      signature: SystemEventSignature(kind: .systemDefined, code: 0, modifiers: 0),
      isKeyDown: true,
      wasSuppressed: false
    )

    #expect(
      SystemEventCorrelator.nearestKeyDown(
        to: 1_000,
        in: [keyboard, media],
        expectedKind: .keyboard
      )?.signature == keyboard.signature
    )
    #expect(
      SystemEventCorrelator.nearestKeyDown(
        to: 1_000,
        in: [keyboard, media],
        expectedKind: .systemDefined
      )?.signature == media.signature
    )
  }

  @Test("Consumer 音量用法可推断对应的 macOS 系统事件")
  func consumerVolumeUsagesInferSystemEvents() {
    #expect(
      hidSignature(usagePage: 0x0C, usage: 0xE9).inferredSystemEventSignature
        == SystemEventSignature(kind: .systemDefined, code: 0, modifiers: 0)
    )
    #expect(
      hidSignature(usagePage: 0x0C, usage: 0xEA).inferredSystemEventSignature
        == SystemEventSignature(kind: .systemDefined, code: 1, modifiers: 0)
    )
    #expect(
      hidSignature(usagePage: 0x0C, usage: 0xE2).inferredSystemEventSignature
        == SystemEventSignature(kind: .systemDefined, code: 7, modifiers: 0)
    )
  }

  @Test("Air75 F13 至 F18 键盘数组可推断 macOS 虚拟键")
  func air75FunctionKeyArrayInfersMacVirtualKeys() {
    let mappings: [(hidUsage: Int, virtualKey: Int64)] = [
      (0x68, 0x69),
      (0x69, 0x6B),
      (0x6A, 0x71),
      (0x6B, 0x6A),
      (0x6C, 0x40),
      (0x6D, 0x4F),
    ]

    for mapping in mappings {
      #expect(
        hidSignature(
          usagePage: 0x07,
          usage: UInt32.max,
          value: mapping.hidUsage,
          logicalMax: 255
        ).inferredSystemEventSignature
          == SystemEventSignature(kind: .keyboard, code: mapping.virtualKey, modifiers: 0)
      )
    }
  }

  @Test("Air75 F14/F15 usage 被标记为亮度层冲突")
  func air75BrightnessCollisionSignatures() {
    #expect(hidSignature(usagePage: 0x07, usage: UInt32.max, value: 0x69, logicalMax: 255).conflictsWithBrightnessLayer)
    #expect(hidSignature(usagePage: 0x07, usage: UInt32.max, value: 0x6A, logicalMax: 255).conflictsWithBrightnessLayer)
    #expect(
      !hidSignature(usagePage: 0x07, usage: UInt32.max, value: 0x68, logicalMax: 255).conflictsWithBrightnessLayer)
  }

  @Test("Air75 亮度冲突签名不会触发自定义动作")
  func matcherRejectsAir75BrightnessCollision() {
    let event = HIDEventRecord(
      timestamp: 100,
      deviceRegistryID: device.registryID,
      usagePage: 0x07,
      usage: UInt32.max,
      reportID: 1,
      elementCookie: 180,
      value: 105,
      logicalMin: 0,
      logicalMax: 255
    )
    var profile = MappingProfile.defaultProfile
    var binding = profile.binding(for: .key2)!
    binding.action = .cycleModels
    binding.signature = HIDSignature(event: event, deviceFingerprint: device.fingerprint)
    profile.updateBinding(binding)
    #expect(InputMatcher().control(matching: event, device: device, profile: profile) == nil)
  }

  @Test("拦截 F14 和 F15 不会吞掉内置键盘亮度事件")
  func functionKeySuppressionDoesNotConsumeBrightnessEvents() {
    let f14 = hidSignature(usagePage: 0x07, usage: UInt32.max, value: 0x69, logicalMax: 255)
      .inferredSystemEventSignature!
    let f15 = hidSignature(usagePage: 0x07, usage: UInt32.max, value: 0x6A, logicalMax: 255)
      .inferredSystemEventSignature!
    let rules = [
      SuppressionRuleRecord(signature: f14, scope: .codexFrontmost, policy: .whenActionRuns),
      SuppressionRuleRecord(signature: f15, scope: .codexFrontmost, policy: .whenActionRuns),
    ]
    let activeContext = SuppressionContext(
      mappingEnabled: true,
      codexRunning: true,
      codexFrontmost: true
    )

    #expect(SuppressionEvaluator.shouldSuppress(f14, rules: rules, context: activeContext))
    #expect(SuppressionEvaluator.shouldSuppress(f15, rules: rules, context: activeContext))
    #expect(
      !SuppressionEvaluator.shouldSuppress(
        SystemEventSignature(kind: .systemDefined, code: 3, modifiers: 0),
        rules: rules,
        context: activeContext
      )
    )
    #expect(
      !SuppressionEvaluator.shouldSuppress(
        SystemEventSignature(kind: .systemDefined, code: 2, modifiers: 0),
        rules: rules,
        context: activeContext
      )
    )
  }

  @Test("Air75 确定键码优先于旧的亮度关联")
  func inferredAir75KeyWinsOverStaleBrightnessEvent() {
    let f14HID = hidSignature(usagePage: 0x07, usage: UInt32.max, value: 0x69, logicalMax: 255)
    let f14Event = SystemEventSignature(kind: .keyboard, code: 0x6B, modifiers: 0)
    var profile = MappingProfile.defaultProfile
    var binding = profile.binding(for: .key2)!
    binding.action = .cycleModels
    binding.signature = f14HID
    // A stale learned brightness event must not replace the deterministic F14
    // key event, otherwise the built-in F1/F2 controls would also be consumed.
    binding.systemEventSignature = SystemEventSignature(kind: .systemDefined, code: 3, modifiers: 0)
    profile.updateBinding(binding)

    #expect(binding.effectiveSystemEventSignature == f14Event)
  }

  @Test("系统事件只有紧随 Air75 HID 令牌时才匹配")
  func systemEventGateRequiresAir75Token() {
    let f14 = SystemEventSignature(kind: .keyboard, code: 0x6B, modifiers: 0)
    let f15 = SystemEventSignature(kind: .keyboard, code: 0x71, modifiers: 0)
    var gate = ArmedSystemEventGate()

    // An unarmed event can be the MacBook F1 brightness key translated to the
    // same virtual keycode, so it must remain independent.
    let unarmedF14 = gate.consume(f14, isKeyDown: true, at: 1_000)
    #expect(!unarmedF14)
    gate.arm(f14, at: 2_000, windowNanoseconds: 100)
    let wrongKey = gate.consume(f15, isKeyDown: true, at: 2_010)
    let armedPress = gate.consume(f14, isKeyDown: true, at: 2_020)
    let armedRelease = gate.consume(f14, isKeyDown: false, at: 2_030)
    let reusedToken = gate.consume(f14, isKeyDown: true, at: 2_040)
    #expect(!wrongKey)
    #expect(armedPress)
    #expect(armedRelease)
    #expect(!reusedToken)

    gate.arm(f14, at: 3_000, windowNanoseconds: 100)
    let expiredToken = gate.consume(f14, isKeyDown: true, at: 3_101)
    #expect(!expiredToken)
  }

  @Test("非 Consumer 页与未知用法不推断系统事件")
  func unrelatedHIDUsagesDoNotInferSystemEvents() {
    #expect(hidSignature(usagePage: 0x07, usage: 0xE9).inferredSystemEventSignature == nil)
    #expect(hidSignature(usagePage: 0x0C, usage: 0xCD).inferredSystemEventSignature == nil)
  }

  @Test("Phase 0 只有在全部实证通过时才返回 GO")
  func phase0GateRequiresEveryEvidenceItem() {
    var evidence = completePhase0Evidence()
    let complete = Phase0Gate.assess(evidence)
    #expect(complete.isGo)
    #expect(complete.checks.count == Phase0CheckID.allCases.count)

    evidence.suppressionObserved = false
    let incomplete = Phase0Gate.assess(evidence)
    #expect(!incomplete.isGo)
    #expect(incomplete.checks.first(where: { $0.id == .suppression })?.passed == false)
  }

  @Test("Phase 0 不把零个签名误判为唯一")
  func phase0GateDoesNotTreatEmptySignaturesAsUnique() {
    var evidence = completePhase0Evidence()
    evidence.learnedControlCount = 0
    let assessment = Phase0Gate.assess(evidence)
    #expect(assessment.checks.first(where: { $0.id == .hardwareLearned })?.passed == false)
    #expect(assessment.checks.first(where: { $0.id == .signaturesUnique })?.passed == false)
  }

  @Test("抑制规则尊重映射开关和 Codex 前台范围")
  func suppressionRespectsContext() {
    let signature = SystemEventSignature(kind: .systemDefined, code: 0, modifiers: 0)
    let rules = [SuppressionRuleRecord(signature: signature, scope: .codexFrontmost, policy: .whenActionRuns)]
    #expect(
      !SuppressionEvaluator.shouldSuppress(
        signature, rules: rules, context: .init(mappingEnabled: true, codexRunning: true, codexFrontmost: false)))
    #expect(
      SuppressionEvaluator.shouldSuppress(
        signature, rules: rules, context: .init(mappingEnabled: true, codexRunning: true, codexFrontmost: true)))
    #expect(
      !SuppressionEvaluator.shouldSuppress(
        signature, rules: rules, context: .init(mappingEnabled: false, codexRunning: true, codexFrontmost: true)))
  }

  @Test("Profile JSON 原子仓库可往返")
  func repositoryRoundTrip() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let repository = MappingRepository(directoryURL: directory)
    var profile = MappingProfile.defaultProfile
    profile.device = device
    profile.name = "Round Trip"
    try await repository.save(profile)
    let loaded = try await repository.loadActiveProfile()
    #expect(loaded == profile)
  }

  @Test("官方默认快捷键映射保持正确")
  func defaultShortcuts() {
    #expect(ActionCatalog.defaultShortcut(for: .newTask)?.displayName == "⌘N")
    #expect(ActionCatalog.defaultShortcut(for: .quickChat)?.displayName == "⌘⌥N")
    #expect(ActionCatalog.defaultShortcut(for: .toggleSidebar)?.displayName == "⌘B")
    #expect(ActionCatalog.defaultShortcut(for: .cycleModels) == nil)
  }

  @Test("语义动作只声明 Direct Bridge 能力")
  func semanticActionsUseDirectBridge() {
    #expect(ActionCatalog.descriptor(for: .cycleModels).capability == .direct)
    #expect(ActionCatalog.descriptor(for: .selectModel(.sol)).capability == .direct)
    #expect(ActionCatalog.descriptor(for: .adjustReasoning(delta: 1)).capability == .direct)
    #expect(ActionCatalog.descriptor(for: .toggleFastMode).capability == .direct)
    #expect(ActionCatalog.descriptor(for: .manageGoal).capability == .direct)
    #expect(ActionCatalog.descriptor(for: .manageGoal).title == "切换目标模式")
    #expect(!ActionCatalog.descriptor(for: .manageGoal).title.contains("规划"))
    #expect(!ActionCatalog.all.contains { $0.title.contains("选择器") })
  }

  @Test("速度与目标动作可持久化到映射配置")
  func fastAndGoalActionsRoundTrip() throws {
    let actions: [CodexAction] = [.toggleFastMode, .manageGoal]
    let data = try JSONEncoder().encode(actions)
    #expect(try JSONDecoder().decode([CodexAction].self, from: data) == actions)
  }

  @Test("只有 Ready 的 Direct Bridge 状态能确认 Codex 设置")
  func directSnapshotConfirmationRequiresReady() {
    let unavailable = CodexDirectSnapshot(
      status: .incompatible,
      message: "协议不兼容",
      codexRunning: true,
      threadID: "thread",
      model: "gpt-5.6-sol",
      reasoningEffort: "high"
    )
    #expect(!unavailable.codexState.isConfirmed)

    let ready = CodexDirectSnapshot(
      status: .ready,
      message: "ready",
      codexRunning: true,
      bridgeReachable: true,
      surfacePlacement: .side,
      threadID: "thread",
      model: "gpt-5.6-sol",
      reasoningEffort: "high",
      fastModeEnabled: true,
      fastModeToggleAvailable: true,
      goalEditorAvailable: true,
      hasGoal: false
    )
    #expect(ready.codexState.isConfirmed)
    #expect(ready.surfacePlacement == .side)
    #expect(ready.surfacePlacement?.displayName == "侧边对话")
    #expect(ready.fastModeEnabled == true)
    #expect(ready.goalEditorAvailable)

    let newTask = CodexDirectSnapshot(
      status: .ready,
      message: "new task ready",
      codexRunning: true,
      bridgeReachable: true,
      isNewTask: true,
      model: "gpt-5.6-sol",
      reasoningEffort: "high"
    )
    #expect(newTask.codexState.isConfirmed)
  }

  private func event(value: Int) -> HIDEventRecord {
    HIDEventRecord(
      timestamp: 100,
      deviceRegistryID: 42,
      usagePage: 1,
      usage: 104,
      reportID: 1,
      elementCookie: 9,
      value: value,
      logicalMin: 0,
      logicalMax: 1
    )
  }

  private func hidSignature(
    usagePage: UInt32,
    usage: UInt32,
    value: Int = 1,
    logicalMax: Int = 1
  ) -> HIDSignature {
    let hidEvent = HIDEventRecord(
      timestamp: 100,
      deviceRegistryID: 42,
      usagePage: usagePage,
      usage: usage,
      reportID: 2,
      elementCookie: 11,
      value: value,
      logicalMin: 0,
      logicalMax: logicalMax
    )
    return HIDSignature(event: hidEvent, deviceFingerprint: device.fingerprint)
  }

  private func completePhase0Evidence() -> Phase0Evidence {
    Phase0Evidence(
      bleDeviceConnected: true,
      inputMonitoringGranted: true,
      accessibilityGranted: true,
      eventTapActive: true,
      learnedControlCount: 9,
      totalControlCount: 9,
      duplicateSignatureGroupCount: 0,
      systemEventCorrelationCount: 3,
      suppressionObserved: true,
      codexRunning: true,
      directBridgeReady: true,
      modelActionConfirmed: true,
      reasoningActionConfirmed: true
    )
  }
}
