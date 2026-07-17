import AppKit
import SwiftUI

enum AppResources {
  static let keyboardImage: NSImage = {
    if let url = Bundle.main.url(forResource: "air75-v3-black-clean-plate", withExtension: "png"),
      let image = NSImage(contentsOf: url)
    {
      return image
    }
    if let url = Bundle.module.url(forResource: "air75-v3-black-clean-plate", withExtension: "png"),
      let image = NSImage(contentsOf: url)
    {
      return image
    }
    return NSImage(size: NSSize(width: 2_160, height: 2_700))
  }()
}

enum AirCodexTheme {
  static let background = Color(red: 0.035, green: 0.045, blue: 0.055)
  static let surface = Color(red: 0.065, green: 0.078, blue: 0.09)
  static let surfaceRaised = Color(red: 0.085, green: 0.10, blue: 0.115)
  static let hairline = Color.white.opacity(0.105)
  static let textPrimary = Color.white.opacity(0.92)
  static let textSecondary = Color.white.opacity(0.56)
  static let accent = Color(red: 0.03, green: 0.84, blue: 0.91)
  static let orange = Color(red: 1.0, green: 0.31, blue: 0.14)
  static let success = Color(red: 0.32, green: 0.86, blue: 0.45)
  static let warning = Color(red: 1.0, green: 0.72, blue: 0.23)
  static let danger = Color(red: 1.0, green: 0.32, blue: 0.32)
}

struct IndustrialPanel<Content: View>: View {
  var padding: CGFloat = 18
  @ViewBuilder var content: Content

  var body: some View {
    content
      .padding(padding)
      .background(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(AirCodexTheme.surface.opacity(0.86))
          .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .stroke(AirCodexTheme.hairline, lineWidth: 1)
          )
      )
  }
}

struct SectionLabel: View {
  var title: String
  var subtitle: String? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(title)
        .font(.system(size: 12, weight: .semibold, design: .monospaced))
        .tracking(1.7)
        .foregroundStyle(AirCodexTheme.textPrimary)
      if let subtitle {
        Text(subtitle)
          .font(.system(size: 11))
          .foregroundStyle(AirCodexTheme.textSecondary)
      }
    }
  }
}

struct StatusDot: View {
  var active: Bool
  var color: Color = AirCodexTheme.accent

  var body: some View {
    Circle()
      .fill(active ? color : Color.white.opacity(0.18))
      .frame(width: 7, height: 7)
      .shadow(color: active ? color.opacity(0.55) : .clear, radius: 5)
  }
}

extension View {
  func industrialButtonStyle() -> some View {
    buttonStyle(.plain)
      .padding(.horizontal, 11)
      .padding(.vertical, 8)
      .background(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(Color.white.opacity(0.055))
          .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
              .stroke(AirCodexTheme.hairline, lineWidth: 1)
          )
      )
  }
}
