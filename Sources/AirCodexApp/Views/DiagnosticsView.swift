import AirCodexCore
import SwiftUI

struct DiagnosticsView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        pageHeader
        statusCards
        phase0GatePanel
        learningPanel
        suppressionPanel
        directBridgePanel
        eventLog
      }
      .padding(26)
      .frame(maxWidth: 1_180)
      .frame(maxWidth: .infinity)
    }
    .background(AirCodexTheme.background)
  }

  private var phase0GatePanel: some View {
    let assessment = model.phase0Assessment
    return IndustrialPanel {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          SectionLabel(
            title: "Phase 0 · Go / No-go",
            subtitle: "所有检查都必须来自本次运行的真实 BLE、Event Tap 与 Direct Bridge 证据"
          )
          Spacer()
          Label(
            assessment.isGo ? "Go" : "No-go",
            systemImage: assessment.isGo ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
          )
          .font(.system(size: 12, weight: .semibold, design: .monospaced))
          .foregroundStyle(assessment.isGo ? AirCodexTheme.success : AirCodexTheme.warning)
        }

        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
          ForEach(assessment.checks) { check in
            HStack(spacing: 9) {
              Image(systemName: check.passed ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(check.passed ? AirCodexTheme.success : AirCodexTheme.textSecondary)
              VStack(alignment: .leading, spacing: 2) {
                Text(check.id.title)
                  .font(.system(size: 10, weight: .semibold, design: .monospaced))
                Text(check.detail)
                  .font(.system(size: 9))
                  .foregroundStyle(AirCodexTheme.textSecondary)
                  .lineLimit(1)
              }
              Spacer(minLength: 0)
            }
            .padding(9)
            .background(
              RoundedRectangle(cornerRadius: 7)
                .fill(check.passed ? AirCodexTheme.success.opacity(0.045) : Color.black.opacity(0.12))
                .overlay(
                  RoundedRectangle(cornerRadius: 7)
                    .stroke(check.passed ? AirCodexTheme.success.opacity(0.22) : AirCodexTheme.hairline)
                )
            )
          }
        }

        HStack(spacing: 9) {
          Button(guidedLearningButtonTitle) {
            model.isGuidedLearning ? model.continueGuidedLearning() : model.beginGuidedLearning()
          }
          .buttonStyle(.borderedProminent)
          .tint(AirCodexTheme.accent)
          .disabled(
            model.connectedDevice == nil
              || model.learningControl != nil
              || model.hasPendingLearningCapture
          )

          Button("验证模型循环") { model.execute(.cycleModels) }
            .industrialButtonStyle()
            .disabled(!model.directControl.isReady)
          Button("验证推理循环") { model.execute(.cycleReasoning) }
            .industrialButtonStyle()
            .disabled(!model.directControl.isReady)
          Button("验证 Direct Bridge") { model.inspectCodexDirectBridge() }
            .industrialButtonStyle()
            .disabled(!model.codexState.isRunning)
          Spacer()
          Text("Session Evidence")
            .font(.system(size: 8, weight: .medium, design: .monospaced))
            .tracking(1.1)
            .foregroundStyle(AirCodexTheme.textSecondary)
        }
      }
    }
  }

  private var pageHeader: some View {
    HStack(alignment: .top) {
      VStack(alignment: .leading, spacing: 5) {
        Text("Device Diagnostics")
          .font(.system(size: 17, weight: .semibold, design: .monospaced))
          .tracking(1.7)
        Text("BLE 输入学习、系统事件关联与 Codex Direct Bridge 验证")
          .font(.system(size: 12))
          .foregroundStyle(AirCodexTheme.textSecondary)
      }
      Spacer()
      Button("导出配置") { model.exportProfile() }
        .industrialButtonStyle()
      Button("导出诊断包") { model.exportDiagnostics() }
        .industrialButtonStyle()
    }
  }

  private var statusCards: some View {
    HStack(spacing: 12) {
      DiagnosticStatusCard(
        title: "Air75 V3",
        value: model.connectedDevice?.product ?? "Not Found",
        detail: model.hidStatus,
        active: model.connectedDevice != nil
      )
      DiagnosticStatusCard(
        title: "Event Tap",
        value: model.eventTapActive ? "Active" : "Offline",
        detail: model.eventTapStatus,
        active: model.eventTapActive
      )
      DiagnosticStatusCard(
        title: "Direct Bridge",
        value: model.directControl.status.displayName,
        detail: model.directControl.message,
        active: model.directControl.isReady
      )
    }
  }

  private var learningPanel: some View {
    IndustrialPanel {
      VStack(alignment: .leading, spacing: 15) {
        HStack {
          SectionLabel(
            title: "BLE HID Learning",
            subtitle: "\(model.learnedCount)/\(model.totalLearnableControls) 个控制已学习；只验证当前 Bluetooth LE 模式"
          )
          Spacer()
          if model.allControlsUnique {
            Label("全部唯一", systemImage: "checkmark.seal.fill")
              .foregroundStyle(AirCodexTheme.success)
              .font(.system(size: 11, weight: .medium))
          }
        }
        Text(model.learningStatus)
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(model.learningControl == nil ? AirCodexTheme.textSecondary : AirCodexTheme.accent)

        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
          ForEach(PhysicalControlID.allCases) { control in
            learningCell(control)
          }
        }

        if !model.duplicateSignatureGroups.isEmpty {
          Label(
            "重复签名："
              + model.duplicateSignatureGroups.map { $0.map(\.displayName).joined(separator: "/") }.joined(
                separator: ", "),
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.system(size: 11))
          .foregroundStyle(AirCodexTheme.warning)
        }
        if !model.brightnessCollisionControls.isEmpty {
          Label(
            "Air75 亮度冲突："
              + model.brightnessCollisionControls.map(\.displayName).joined(separator: "/")
              + "；请在 NuPhyIO 改为 F19/F20 等未占用键后重新学习",
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.system(size: 11))
          .foregroundStyle(AirCodexTheme.warning)
        }
      }
    }
  }

  private func learningCell(_ control: PhysicalControlID) -> some View {
    let binding = model.profile.binding(for: control)
    let learned = binding?.signature != nil
    let isLearning = model.learningControl == control
    let isPending = model.pendingLearningControl == control
    return HStack(spacing: 10) {
      StatusDot(active: learned)
      VStack(alignment: .leading, spacing: 3) {
        Text(control.displayName)
          .font(.system(size: 11, weight: .semibold, design: .monospaced))
        Text(signatureSummary(binding?.signature))
          .font(.system(size: 9, design: .monospaced))
          .foregroundStyle(AirCodexTheme.textSecondary)
          .lineLimit(1)
      }
      Spacer()
      if isPending {
        Button("重试") { model.retryLearningCapture() }
          .buttonStyle(.bordered)
          .controlSize(.mini)
        Button("确认") { model.confirmLearningCapture() }
          .buttonStyle(.borderedProminent)
          .tint(AirCodexTheme.accent)
          .controlSize(.mini)
      } else {
        Button(isLearning ? "取消" : "学习") {
          isLearning ? model.cancelLearning() : model.beginLearning(control)
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
      }
    }
    .padding(11)
    .background(
      RoundedRectangle(cornerRadius: 8)
        .fill(isLearning || isPending ? AirCodexTheme.accent.opacity(0.08) : Color.black.opacity(0.12))
        .overlay(
          RoundedRectangle(cornerRadius: 8)
            .stroke(isLearning || isPending ? AirCodexTheme.accent : AirCodexTheme.hairline)
        )
    )
  }

  private var guidedLearningButtonTitle: String {
    if let control = model.learningControl {
      return "正在采集 · \(control.displayName)"
    }
    if let control = model.pendingLearningControl {
      return "等待确认 · \(control.displayName)"
    }
    if model.isGuidedLearning, let next = model.nextGuidedControl {
      return "继续 · \(next.displayName) · \(model.guidedLearningProgress)"
    }
    return "开始九项顺序学习"
  }

  private var suppressionPanel: some View {
    IndustrialPanel {
      HStack(spacing: 18) {
        VStack(alignment: .leading, spacing: 5) {
          SectionLabel(title: "Suppression Test", subtitle: "安全测试 Event Tap 是否能丢弃旋钮或按键的系统副作用")
          Text("点击后只拦截下一次按下事件，随后自动解除；不会持续锁住键盘。")
            .font(.system(size: 10))
            .foregroundStyle(AirCodexTheme.textSecondary)
        }
        Spacer()
        Button("拦截下一事件") { model.armSuppressionTest() }
          .buttonStyle(.borderedProminent)
          .tint(AirCodexTheme.orange)
          .disabled(!model.eventTapActive)
      }
    }
  }

  private var directBridgePanel: some View {
    IndustrialPanel {
      VStack(alignment: .leading, spacing: 13) {
        HStack {
          SectionLabel(
            title: "Codex Direct Bridge",
            subtitle: "能力探测 + 编辑器语义控制器；不点击控件，不打开 popover，不锁定版本"
          )
          Spacer()
          Button("重新探测") { model.refreshCodexState() }
            .industrialButtonStyle()
          if model.directControl.status == .restartRequired {
            Button("启用直接控制") { model.restartCodexForDirectControl() }
              .buttonStyle(.borderedProminent)
              .tint(AirCodexTheme.accent)
          }
        }
        HStack(spacing: 22) {
          valuePair("状态", model.directControl.status.displayName)
          valuePair("模型", model.codexState.model ?? "未知")
          valuePair("推理", model.codexState.reasoningEffort ?? "未知")
          valuePair(
            "速度",
            model.directControl.fastModeEnabled.map { $0 ? "Fast" : "Normal" } ?? "N/A"
          )
          valuePair(
            "目标",
            model.directControl.goalEditorAvailable
              ? (model.directControl.hasGoal == true ? "Active" : "Ready")
              : "N/A"
          )
          valuePair("确认", model.codexState.isConfirmed ? "Yes" : "No")
          valuePair("模型数", "\(model.directControl.availableModels.count)")
          valuePair("界面", model.directControl.surfacePlacement?.displayName ?? "None")
          valuePair(
            "任务",
            model.directControl.isNewTask
              ? "New"
              : model.directControl.threadID.map { String($0.suffix(8)) } ?? "None"
          )
        }
        Divider().overlay(AirCodexTheme.hairline)
        Text(model.directControl.message)
          .font(.system(size: 10, design: .monospaced))
          .foregroundStyle(
            model.directControl.status == .incompatible ? AirCodexTheme.danger : AirCodexTheme.textSecondary)
      }
    }
  }

  private var eventLog: some View {
    IndustrialPanel {
      VStack(alignment: .leading, spacing: 12) {
        SectionLabel(title: "Recent HID Events", subtitle: "仅显示 NuPhy Air75 V3 BLE；不记录文本内容")
        if model.recentHIDEvents.isEmpty {
          Text("等待硬件输入…")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(AirCodexTheme.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
        } else {
          VStack(spacing: 0) {
            ForEach(model.recentHIDEvents.prefix(14)) { event in
              HStack {
                Text(String(format: "UP 0x%02X", event.usagePage))
                Text(String(format: "U 0x%02X", event.usage))
                Text("R \(event.reportID)")
                Text("COOKIE \(event.elementCookie)")
                Spacer()
                Text("VALUE \(event.value)")
                  .foregroundStyle(event.value == 0 ? AirCodexTheme.textSecondary : AirCodexTheme.accent)
              }
              .font(.system(size: 9, design: .monospaced))
              .padding(.vertical, 5)
              if event.id != model.recentHIDEvents.prefix(14).last?.id {
                Divider().overlay(AirCodexTheme.hairline)
              }
            }
          }
        }
      }
    }
  }

  private func signatureSummary(_ signature: HIDSignature?) -> String {
    guard let signature else { return "Not Learned" }
    return String(
      format: "P%02X U%02X R%d V%d", signature.usagePage, signature.usage, signature.reportID, signature.value)
  }

  private func valuePair(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(.system(size: 8, weight: .medium, design: .monospaced))
        .foregroundStyle(AirCodexTheme.textSecondary)
      Text(value)
        .font(.system(size: 12, weight: .medium, design: .monospaced))
    }
  }
}

extension CodexDirectStatus {
  fileprivate var displayName: String {
    switch self {
    case .codexNotRunning: "Codex Not Running"
    case .restartRequired: "Restart Required"
    case .probing: "Probing"
    case .ready: "Ready"
    case .noActiveThread: "No Active Thread"
    case .incompatible: "Incompatible"
    }
  }
}

private struct DiagnosticStatusCard: View {
  var title: String
  var value: String
  var detail: String
  var active: Bool

  var body: some View {
    IndustrialPanel(padding: 14) {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text(title)
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .tracking(1.2)
            .foregroundStyle(AirCodexTheme.textSecondary)
          Spacer()
          StatusDot(active: active)
        }
        Text(value)
          .font(.system(size: 13, weight: .semibold, design: .monospaced))
          .lineLimit(1)
        Text(detail)
          .font(.system(size: 9))
          .foregroundStyle(AirCodexTheme.textSecondary)
          .lineLimit(2)
      }
      .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
    }
  }
}
