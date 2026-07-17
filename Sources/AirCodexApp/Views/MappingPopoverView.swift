import AirCodexCore
import SwiftUI

struct MappingPopoverView: View {
  @Environment(AppModel.self) private var model
  let control: PhysicalControlID

  private var binding: ControlBinding {
    model.profile.binding(for: control) ?? ControlBinding(control: control, action: .none)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("Assign Action")
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .tracking(1.4)
          Text("\(control.displayName) · \(binding.signature == nil ? "硬件签名未学习" : "BLE 签名已学习")")
            .font(.system(size: 10))
            .foregroundStyle(AirCodexTheme.textSecondary)
        }
        Spacer()
        StatusDot(active: binding.signature != nil)
      }
      .padding(16)
      Divider().overlay(AirCodexTheme.hairline)

      ScrollView {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
          ForEach(ActionCatalog.all) { descriptor in
            actionButton(descriptor)
          }
        }
        .padding(12)
      }
      .frame(height: 290)

      Divider().overlay(AirCodexTheme.hairline)
      VStack(spacing: 10) {
        Picker(
          "生效范围",
          selection: Binding(
            get: { binding.activationScope },
            set: { model.updateScope(for: control, scope: $0) }
          )
        ) {
          ForEach(ActivationScope.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        Picker(
          "原按键行为",
          selection: Binding(
            get: { binding.consumptionPolicy },
            set: { model.updateConsumption(for: control, policy: $0) }
          )
        ) {
          ForEach(ConsumptionPolicy.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        HStack {
          Button("学习硬件") { model.beginLearning(control) }
          Button("测试动作") { model.test(control) }
            .disabled(binding.action == .none)
          Spacer()
          if binding.signature != nil {
            Button("清除签名", role: .destructive) { model.clearSignature(for: control) }
          }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }
      .font(.system(size: 11))
      .padding(14)
    }
    .frame(width: 510)
    .background(AirCodexTheme.surfaceRaised)
  }

  private func actionButton(_ descriptor: ActionDescriptor) -> some View {
    let selected = binding.action == descriptor.action
    return Button {
      model.updateAction(for: control, action: descriptor.action)
    } label: {
      HStack(spacing: 10) {
        Image(systemName: descriptor.symbolName)
          .font(.system(size: 16))
          .frame(width: 22)
        VStack(alignment: .leading, spacing: 2) {
          Text(descriptor.title)
            .font(.system(size: 11, weight: .medium))
          Text(descriptor.subtitle)
            .font(.system(size: 9))
            .foregroundStyle(AirCodexTheme.textSecondary)
            .lineLimit(1)
        }
        Spacer(minLength: 4)
        if selected {
          Image(systemName: "checkmark")
            .foregroundStyle(AirCodexTheme.accent)
        }
      }
      .padding(10)
      .frame(maxWidth: .infinity, minHeight: 52)
      .background(
        RoundedRectangle(cornerRadius: 8)
          .fill(selected ? AirCodexTheme.accent.opacity(0.09) : Color.white.opacity(0.025))
          .overlay(
            RoundedRectangle(cornerRadius: 8)
              .stroke(selected ? AirCodexTheme.accent.opacity(0.7) : AirCodexTheme.hairline)
          )
      )
    }
    .buttonStyle(.plain)
  }
}
