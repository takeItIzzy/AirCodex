import SwiftUI

struct PermissionsView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        VStack(alignment: .leading, spacing: 5) {
          Text("PERMISSIONS & STARTUP")
            .font(.system(size: 17, weight: .semibold, design: .monospaced))
            .tracking(1.7)
          Text("权限采用渐进降级；任何权限缺失都不会伪造成功状态")
            .font(.system(size: 12))
            .foregroundStyle(AirCodexTheme.textSecondary)
        }

        permissionRow(
          title: "Input Monitoring",
          explanation: "读取 Air75 V3 BLE HID 输入并建立按键与系统事件关联。运行时只过滤 NuPhy 设备。",
          granted: model.permissions.inputMonitoringGranted,
          request: { model.requestInputMonitoring() },
          open: { model.permissions.openSystemSettings(.inputMonitoring) }
        )
        permissionRow(
          title: "Accessibility",
          explanation: "仅用于投递公开快捷键和拦截已映射按键的系统副作用；模型与推理控制不读取或点击 Codex 界面。",
          granted: model.permissions.accessibilityGranted,
          request: { model.requestAccessibility() },
          open: { model.permissions.openSystemSettings(.accessibility) }
        )

        IndustrialPanel {
          HStack {
            VStack(alignment: .leading, spacing: 5) {
              SectionLabel(title: "Launch at Login", subtitle: "使用 SMAppService.mainApp，不安装独立后台守护进程")
              Text("关闭主窗口后应用仍可通过菜单栏保持运行；完全退出后不再处理键盘事件。")
                .font(.system(size: 10))
                .foregroundStyle(AirCodexTheme.textSecondary)
            }
            Spacer()
            Toggle(
              "",
              isOn: Binding(
                get: { model.launchAtLoginEnabled },
                set: { value in model.setLaunchAtLogin(value) }
              )
            )
            .toggleStyle(.switch)
          }
        }

        IndustrialPanel {
          HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 7) {
              SectionLabel(
                title: "Automatic Codex Takeover",
                subtitle: "新启动时自动注入仅限本机的 Direct Bridge 参数"
              )
              Text("只处理 AirCodex 已运行期间新创建的 Codex 进程；已有进程不会自动退出。检测到原生调试端口时也不会重复重启。")
                .font(.system(size: 10))
                .foregroundStyle(AirCodexTheme.textSecondary)
              Text(model.automaticCodexLaunchTakeoverStatus)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(
                  model.automaticCodexLaunchTakeoverStatus.hasPrefix("自动接管失败")
                    ? AirCodexTheme.warning
                    : model.automaticCodexLaunchTakeoverEnabled
                      ? AirCodexTheme.success : AirCodexTheme.textSecondary
                )
              if model.automaticCodexLaunchTakeoverEnabled, !model.launchAtLoginEnabled {
                Text("建议同时启用 Launch at Login，确保 AirCodex 先于 Codex 运行。")
                  .font(.system(size: 10))
                  .foregroundStyle(AirCodexTheme.warning)
              }
            }
            Spacer()
            Toggle(
              "自动接管新启动的 Codex",
              isOn: Binding(
                get: { model.automaticCodexLaunchTakeoverEnabled },
                set: { value in model.setAutomaticCodexLaunchTakeoverEnabled(value) }
              )
            )
            .labelsHidden()
            .toggleStyle(.switch)
          }
        }

        IndustrialPanel {
          HStack {
            VStack(alignment: .leading, spacing: 5) {
              SectionLabel(title: "Updates", subtitle: "Sparkle 2 · EdDSA 签名更新源")
              Text(model.updateStatus)
                .font(.system(size: 10))
                .foregroundStyle(AirCodexTheme.textSecondary)
            }
            Spacer()
            Button("检查更新") { model.checkForUpdates() }
              .buttonStyle(.bordered)
          }
        }

        IndustrialPanel {
          VStack(alignment: .leading, spacing: 12) {
            SectionLabel(title: "Privacy Boundary")
            privacyLine("非独占、只读打开 IOHIDManager；不发送 Feature/Output Report。")
            privacyLine("普通运行不保存文本输入，诊断日志只含 Usage、Report ID、Cookie 和数值。")
            privacyLine("不修改 Codex SQLite、config.toml、UserDefaults 或应用资源。")
            privacyLine("Direct Bridge 只监听 127.0.0.1，并以能力探测代替 Codex 版本锁定。")
            privacyLine("默认仅在 Codex 前台执行并拦截映射，避免影响其他应用。")
          }
        }

        HStack {
          Button("重新检查权限") { model.restartAfterPermissionChange() }
            .buttonStyle(.borderedProminent)
            .tint(AirCodexTheme.accent)
          Button("导出脱敏诊断包") { model.exportDiagnostics() }
            .buttonStyle(.bordered)
        }
      }
      .padding(28)
      .frame(maxWidth: 920)
      .frame(maxWidth: .infinity)
    }
    .background(AirCodexTheme.background)
  }

  private func permissionRow(
    title: String,
    explanation: String,
    granted: Bool,
    request: @escaping () -> Void,
    open: @escaping () -> Void
  ) -> some View {
    IndustrialPanel {
      HStack(spacing: 18) {
        Image(systemName: granted ? "checkmark.shield.fill" : "shield.lefthalf.filled.badge.checkmark")
          .font(.system(size: 24))
          .foregroundStyle(granted ? AirCodexTheme.success : AirCodexTheme.warning)
          .frame(width: 34)
        VStack(alignment: .leading, spacing: 5) {
          Text(title)
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
          Text(explanation)
            .font(.system(size: 10))
            .foregroundStyle(AirCodexTheme.textSecondary)
        }
        Spacer()
        if granted {
          Label("已授权", systemImage: "checkmark")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(AirCodexTheme.success)
          Button("系统设置", action: open)
            .buttonStyle(.bordered)
        } else {
          Button("请求授权", action: request)
            .buttonStyle(.borderedProminent)
            .tint(AirCodexTheme.orange)
          Button("系统设置", action: open)
            .buttonStyle(.bordered)
        }
      }
    }
  }

  private func privacyLine(_ text: String) -> some View {
    HStack(alignment: .top, spacing: 9) {
      Circle().fill(AirCodexTheme.accent).frame(width: 4, height: 4).padding(.top, 5)
      Text(text)
        .font(.system(size: 11))
        .foregroundStyle(AirCodexTheme.textSecondary)
    }
  }
}
