import AirCodexCore
import SwiftUI

private struct HotspotDefinition: Identifiable {
  var id: PhysicalControlID
  var center: CGPoint
  var size: CGSize

  static let all: [HotspotDefinition] = [
    // Normalized against the 2160 × 2700 clean plate. Keeping both the image
    // and hit targets in this source coordinate space prevents resize drift.
    // These rectangles trace the inset top faces, not the larger keycap skirts.
    .init(id: .key1, center: CGPoint(x: 0.455, y: 0.148), size: CGSize(width: 0.142, height: 0.119)),
    .init(id: .key2, center: CGPoint(x: 0.634, y: 0.148), size: CGSize(width: 0.142, height: 0.119)),
    .init(id: .key3, center: CGPoint(x: 0.813, y: 0.299), size: CGSize(width: 0.142, height: 0.120)),
    .init(id: .key4, center: CGPoint(x: 0.813, y: 0.453), size: CGSize(width: 0.142, height: 0.120)),
    .init(id: .key5, center: CGPoint(x: 0.813, y: 0.607), size: CGSize(width: 0.142, height: 0.120)),
    .init(id: .key6, center: CGPoint(x: 0.813, y: 0.759), size: CGSize(width: 0.142, height: 0.120)),
  ]
}

struct KeyboardStageView: View {
  var body: some View {
    GeometryReader { geometry in
      let imageFrame = renderedFrame(in: geometry.size)
      ZStack {
        AirCodexTheme.background
        keyboardLayer(frame: imageFrame, blurred: true)
          .opacity(0.48)
        keyboardLayer(frame: imageFrame, blurred: false)
        ForEach(HotspotDefinition.all) { hotspot in
          MappingSlotButton(control: hotspot.id, compact: false)
            .frame(
              width: hotspot.size.width * imageFrame.width,
              height: hotspot.size.height * imageFrame.height
            )
            .position(
              x: imageFrame.minX + hotspot.center.x * imageFrame.width,
              y: imageFrame.minY + hotspot.center.y * imageFrame.height
            )
        }
      }
      .clipped()
    }
    .background(AirCodexTheme.background)
  }

  private func renderedFrame(in container: CGSize) -> CGRect {
    let imageSize = CGSize(width: 2_160, height: 2_700)
    // Show the source through 90% of its height. F18 ends near 84%, leaving room
    // for the code-generated bottom fade instead of being clipped by the stage.
    let visibleSourceFraction: CGFloat = 0.90
    let availableSize = CGSize(
      width: max(1, container.width - DashboardLayout.contentInset),
      height: max(1, container.height - DashboardLayout.contentInset)
    )
    let verticalScale = availableSize.height / (imageSize.height * visibleSourceFraction)
    let horizontalFloor = (availableSize.width * 0.74) / imageSize.width
    let scale = max(verticalScale, horizontalFloor)
    let rendered = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    return CGRect(
      x: container.width - DashboardLayout.contentInset - rendered.width,
      y: DashboardLayout.contentInset,
      width: rendered.width,
      height: rendered.height
    )
  }

  private func keyboardLayer(frame: CGRect, blurred: Bool) -> some View {
    Image(nsImage: AppResources.keyboardImage)
      .resizable()
      .interpolation(.high)
      .frame(width: frame.width, height: frame.height)
      .blur(radius: blurred ? 26 : 0)
      .mask {
        if blurred {
          blurMask
        } else {
          sharpMask
        }
      }
      .position(x: frame.midX, y: frame.midY)
  }

  private var sharpMask: some View {
    Rectangle()
      .fill(.white)
      .mask(
        LinearGradient(
          stops: [
            .init(color: .clear, location: 0),
            .init(color: .white.opacity(0.12), location: 0.04),
            .init(color: .white.opacity(0.62), location: 0.12),
            .init(color: .white, location: 0.22),
            .init(color: .white, location: 1),
          ],
          startPoint: .leading,
          endPoint: .trailing
        )
      )
      .mask(
        LinearGradient(
          stops: [
            .init(color: .white, location: 0),
            .init(color: .white, location: 0.82),
            .init(color: .white.opacity(0.72), location: 0.85),
            .init(color: .white.opacity(0.18), location: 0.88),
            .init(color: .clear, location: 0.90),
            .init(color: .clear, location: 1),
          ],
          startPoint: .top,
          endPoint: .bottom
        )
      )
  }

  private var blurMask: some View {
    Rectangle()
      .fill(.white)
      .mask(
        LinearGradient(
          stops: [
            .init(color: .clear, location: 0),
            .init(color: .white.opacity(0.82), location: 0.035),
            .init(color: .white, location: 0.13),
            .init(color: .white.opacity(0.36), location: 0.24),
            .init(color: .clear, location: 0.34),
          ],
          startPoint: .leading,
          endPoint: .trailing
        )
      )
      .mask(
        LinearGradient(
          stops: [
            .init(color: .white, location: 0),
            .init(color: .white, location: 0.82),
            .init(color: .white.opacity(0.55), location: 0.86),
            .init(color: .clear, location: 0.90),
            .init(color: .clear, location: 1),
          ],
          startPoint: .top,
          endPoint: .bottom
        )
      )
      .overlay {
        LinearGradient(
          stops: [
            .init(color: .clear, location: 0),
            .init(color: .clear, location: 0.79),
            .init(color: .white.opacity(0.25), location: 0.81),
            .init(color: .white.opacity(0.95), location: 0.85),
            .init(color: .white.opacity(0.55), location: 0.88),
            .init(color: .clear, location: 0.90),
            .init(color: .clear, location: 1),
          ],
          startPoint: .top,
          endPoint: .bottom
        )
      }
  }

}

struct MappingSlotButton: View {
  @Environment(AppModel.self) private var model
  let control: PhysicalControlID
  var compact: Bool
  @State private var showPopover = false
  @State private var hovering = false

  private var binding: ControlBinding? { model.profile.binding(for: control) }
  private var descriptor: ActionDescriptor { ActionCatalog.descriptor(for: binding?.action ?? .none) }
  private var isConfigured: Bool { binding?.action != CodexAction.none }
  private var isLearned: Bool { binding?.signature != nil }

  var body: some View {
    Button {
      showPopover.toggle()
    } label: {
      Group {
        if isConfigured {
          Image(systemName: descriptor.symbolName)
            .font(.system(size: compact ? 16 : 25, weight: .medium))
        } else {
          Text(control.displayName)
            .font(.system(size: compact ? 12 : 17, weight: .medium, design: .monospaced))
            .tracking(0.7)
        }
      }
      .foregroundStyle(isConfigured ? Color.white.opacity(0.82) : Color.white.opacity(0.68))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(
        RoundedRectangle(cornerRadius: compact ? 26 : 22, style: .continuous)
          .fill(compact ? Color.white.opacity(hovering ? 0.08 : 0.035) : Color.black.opacity(hovering ? 0.24 : 0.04))
          .overlay(
            RoundedRectangle(cornerRadius: compact ? 26 : 22, style: .continuous)
              .stroke(
                showPopover || hovering ? AirCodexTheme.accent : Color.white.opacity(compact ? 0.14 : 0.05),
                lineWidth: showPopover ? 2 : 1
              )
          )
      )
      .overlay(alignment: .bottomTrailing) {
        StatusDot(active: isLearned)
          .padding(compact ? 5 : 7)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .frame(width: compact ? 54 : nil, height: compact ? 54 : nil)
    .onHover { hovering = $0 }
    .popover(isPresented: $showPopover, arrowEdge: .bottom) {
      MappingPopoverView(control: control)
        .environment(model)
    }
    .help(isConfigured ? descriptor.title : "配置 \(control.displayName)")
    .accessibilityLabel(isConfigured ? "\(control.displayName)，\(descriptor.title)" : "\(control.displayName)，未映射")
  }
}
