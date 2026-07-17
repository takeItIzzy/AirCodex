import AirCodexCore
import SwiftUI

struct RootView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    VStack(spacing: 0) {
      HeaderView()
      Divider().overlay(AirCodexTheme.hairline)
      HStack(spacing: 0) {
        NavigationRail()
        Divider().overlay(AirCodexTheme.hairline)
        Group {
          switch model.selectedSection {
          case .control:
            ControlDashboardView()
          case .diagnostics:
            DiagnosticsView()
          case .permissions:
            PermissionsView()
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(AirCodexTheme.background)
    .foregroundStyle(AirCodexTheme.textPrimary)
    .preferredColorScheme(.dark)
    .alert(
      "AirCodex",
      isPresented: Binding(
        get: { model.lastError != nil },
        set: { if !$0 { model.dismissError() } }
      ),
      actions: {
        Button("确定") { model.dismissError() }
      },
      message: {
        Text(model.lastError ?? "未知错误")
      }
    )
  }
}

private struct HeaderView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    HStack(spacing: 14) {
      Spacer().frame(width: 70)
      Image(systemName: "keyboard.badge.ellipsis")
        .font(.system(size: 16, weight: .medium))
        .foregroundStyle(AirCodexTheme.accent)
      Text("Air75 V3 / Codex Control")
        .font(.system(size: 13, weight: .medium, design: .monospaced))
        .tracking(1.5)
      Spacer()
      HStack(spacing: 8) {
        StatusDot(active: model.connectedDevice != nil)
        Text(model.connectedDevice == nil ? "Disconnected" : "BLE Connected")
          .font(.system(size: 11, weight: .medium, design: .monospaced))
          .tracking(1.2)
          .foregroundStyle(AirCodexTheme.textSecondary)
      }
      Toggle(
        "",
        isOn: Binding(
          get: { model.profile.mappingEnabled },
          set: { value in model.setMappingEnabled(value) }
        )
      )
      .toggleStyle(.switch)
      .controlSize(.small)
      .help(model.profile.mappingEnabled ? "暂停映射" : "启用映射")
    }
    .padding(.horizontal, 18)
    .frame(height: 52)
    .background(Color.black.opacity(0.15))
  }
}

private struct NavigationRail: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    VStack(spacing: 12) {
      Spacer().frame(height: 10)
      ForEach(AppSection.allCases) { section in
        Button {
          model.selectedSection = section
        } label: {
          VStack(spacing: 6) {
            Image(systemName: section.symbol)
              .font(.system(size: 17, weight: .medium))
            Text(section.rawValue)
              .font(.system(size: 9, weight: .medium))
              .lineLimit(1)
          }
          .foregroundStyle(model.selectedSection == section ? AirCodexTheme.accent : AirCodexTheme.textSecondary)
          .frame(width: 70, height: 58)
          .background(
            RoundedRectangle(cornerRadius: 9)
              .fill(model.selectedSection == section ? AirCodexTheme.accent.opacity(0.09) : .clear)
          )
        }
        .buttonStyle(.plain)
      }
      Spacer()
      StatusDot(active: model.permissions.inputMonitoringGranted && model.permissions.accessibilityGranted)
        .padding(.bottom, 18)
        .help("系统权限")
    }
    .frame(width: 86)
    .background(Color.black.opacity(0.08))
  }
}
