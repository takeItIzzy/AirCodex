import AirCodexCore
import SwiftUI

enum DashboardLayout {
  static let contentInset: CGFloat = 48
  static let sidebarWidth: CGFloat = 398
}

struct ControlDashboardView: View {
  var body: some View {
    HStack(spacing: 0) {
      ControlSidebarView()
        .frame(width: DashboardLayout.sidebarWidth)
      KeyboardStageView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

private struct ControlSidebarView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        modelSelector
        reasoningControl
        keyMap
        statusPanel
      }
      .padding(DashboardLayout.contentInset)
    }
    .background(
      LinearGradient(
        colors: [Color.black.opacity(0.13), Color.clear],
        startPoint: .leading,
        endPoint: .trailing
      )
    )
  }

  private var modelSelector: some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionLabel(title: "Model")
      HStack(spacing: 0) {
        ForEach(model.profile.modelCycle) { item in
          let selected = model.codexState.model?.localizedCaseInsensitiveContains(item.displayName) == true
          Button {
            model.execute(.selectModel(item))
          } label: {
            VStack(spacing: 9) {
              Text(item.displayName)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .tracking(1.2)
              Rectangle()
                .fill(selected ? AirCodexTheme.accent : Color.clear)
                .frame(height: 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
          }
          .buttonStyle(.plain)
          .disabled(!model.directControl.isReady)
          if item.id != model.profile.modelCycle.last?.id {
            Divider().frame(height: 24).overlay(AirCodexTheme.hairline)
          }
        }
      }
      .background(
        RoundedRectangle(cornerRadius: 8)
          .fill(Color.black.opacity(0.18))
          .overlay(RoundedRectangle(cornerRadius: 8).stroke(AirCodexTheme.hairline))
      )
    }
  }

  private var reasoningControl: some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionLabel(title: "Reasoning")
      HStack(spacing: 12) {
        Button {
          model.execute(.adjustReasoning(delta: -1))
        } label: {
          Image(systemName: "minus")
            .frame(width: 30, height: 30)
        }
        .industrialButtonStyle()
        .disabled(!model.directControl.isReady)
        reasoningTrack
        Button {
          model.execute(.adjustReasoning(delta: 1))
        } label: {
          Image(systemName: "plus")
            .frame(width: 30, height: 30)
        }
        .industrialButtonStyle()
        .disabled(!model.directControl.isReady)
      }
    }
  }

  private var reasoningTrack: some View {
    VStack(spacing: 7) {
      ZStack(alignment: .leading) {
        Capsule().fill(Color.white.opacity(0.16)).frame(height: 3)
        Capsule().fill(AirCodexTheme.accent.opacity(0.8)).frame(width: reasoningProgress * 150, height: 3)
        Circle()
          .fill(AirCodexTheme.orange)
          .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1))
          .frame(width: 16, height: 16)
          .offset(x: max(0, reasoningProgress * 142))
      }
      .frame(width: 158, height: 18, alignment: .leading)
      HStack {
        Text("Low")
        Spacer()
        Text("Medium")
        Spacer()
        Text("High")
      }
      .font(.system(size: 8, weight: .medium, design: .monospaced))
      .foregroundStyle(AirCodexTheme.textSecondary)
    }
  }

  private var reasoningProgress: CGFloat {
    guard
      let currentModel = model.codexState.model,
      let currentEffort = model.codexState.reasoningEffort,
      let option = model.directControl.availableModels.first(where: { $0.model == currentModel }),
      let index = option.reasoningEfforts.firstIndex(of: currentEffort),
      option.reasoningEfforts.count > 1
    else { return 0.5 }
    return CGFloat(index) / CGFloat(option.reasoningEfforts.count - 1)
  }

  private var keyMap: some View {
    VStack(alignment: .leading, spacing: 14) {
      SectionLabel(title: "Key Map")
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 16) {
        ForEach(PhysicalControlID.allCases.filter(\.isKeySlot)) { control in
          MappingSlotButton(control: control, compact: true)
        }
      }
    }
  }

  private var statusPanel: some View {
    IndustrialPanel(padding: 14) {
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          StatusDot(active: model.actionStatus.kind == .success, color: statusColor)
          Text(model.actionStatus.message)
            .font(.system(size: 11, design: .monospaced))
            .lineLimit(2)
          Spacer()
        }
        Divider().overlay(AirCodexTheme.hairline)
        HStack {
          StatusDot(
            active: model.directControl.isReady,
            color: model.directControl.status == .incompatible ? AirCodexTheme.danger : AirCodexTheme.warning
          )
          Text(model.directControl.message)
            .lineLimit(3)
          Spacer()
          if model.directControl.status == .restartRequired {
            Button("启用直接控制") { model.restartCodexForDirectControl() }
              .buttonStyle(.borderedProminent)
              .tint(AirCodexTheme.accent)
              .controlSize(.small)
          } else {
            Button("重新探测") { model.refreshCodexState() }
              .buttonStyle(.plain)
              .foregroundStyle(AirCodexTheme.accent)
          }
        }
        .font(.system(size: 10))
        .foregroundStyle(AirCodexTheme.textSecondary)
      }
    }
  }

  private var statusColor: Color {
    switch model.actionStatus.kind {
    case .success: AirCodexTheme.success
    case .failure: AirCodexTheme.danger
    case .running: AirCodexTheme.warning
    case .idle: AirCodexTheme.accent
    }
  }
}
