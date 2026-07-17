import Foundation

public enum WirelessTransport: Codable, Hashable, Sendable {
  case bluetoothLE
  case wirelessReceiver
  case unknown(String)

  public init(hidValue: String) {
    let normalized = hidValue.lowercased()
    if normalized.contains("bluetooth") {
      self = .bluetoothLE
    } else if normalized.contains("usb") || normalized.contains("receiver") {
      self = .wirelessReceiver
    } else {
      self = .unknown(hidValue)
    }
  }

  public var displayName: String {
    switch self {
    case .bluetoothLE: "Bluetooth LE"
    case .wirelessReceiver: "2.4G Wireless"
    case .unknown(let value): value.isEmpty ? "Wireless" : value
    }
  }
}

public struct DeviceIdentity: Codable, Hashable, Sendable {
  public var vendorID: Int
  public var productID: Int
  public var manufacturer: String
  public var product: String
  public var serialNumber: String?
  public var locationID: Int?
  public var registryID: UInt64
  public var transport: WirelessTransport

  public init(
    vendorID: Int,
    productID: Int,
    manufacturer: String,
    product: String,
    serialNumber: String? = nil,
    locationID: Int? = nil,
    registryID: UInt64,
    transport: WirelessTransport
  ) {
    self.vendorID = vendorID
    self.productID = productID
    self.manufacturer = manufacturer
    self.product = product
    self.serialNumber = serialNumber
    self.locationID = locationID
    self.registryID = registryID
    self.transport = transport
  }

  public var fingerprint: String {
    [
      String(vendorID),
      String(productID),
      serialNumber ?? "no-serial",
      locationID.map(String.init) ?? "no-location",
      transport.displayName,
    ].joined(separator: ":")
  }

  public var isAir75: Bool {
    let haystack = "\(manufacturer) \(product)".lowercased()
    return vendorID == 0x07D7 || haystack.contains("nuphy") || haystack.contains("air75")
  }
}

public struct HIDEventRecord: Codable, Hashable, Identifiable, Sendable {
  public let id: UUID
  public var timestamp: UInt64
  public var deviceRegistryID: UInt64
  public var usagePage: UInt32
  public var usage: UInt32
  public var reportID: UInt32
  public var elementCookie: UInt64
  public var value: Int
  public var logicalMin: Int
  public var logicalMax: Int

  public init(
    id: UUID = UUID(),
    timestamp: UInt64,
    deviceRegistryID: UInt64,
    usagePage: UInt32,
    usage: UInt32,
    reportID: UInt32,
    elementCookie: UInt64,
    value: Int,
    logicalMin: Int,
    logicalMax: Int
  ) {
    self.id = id
    self.timestamp = timestamp
    self.deviceRegistryID = deviceRegistryID
    self.usagePage = usagePage
    self.usage = usage
    self.reportID = reportID
    self.elementCookie = elementCookie
    self.value = value
    self.logicalMin = logicalMin
    self.logicalMax = logicalMax
  }

  public var isActuation: Bool { value != 0 }
}

public struct HIDSignature: Codable, Hashable, Sendable {
  public var usagePage: UInt32
  public var usage: UInt32
  public var reportID: UInt32
  public var elementCookie: UInt64
  public var value: Int
  public var logicalMin: Int
  public var logicalMax: Int
  public var deviceFingerprint: String

  public init(event: HIDEventRecord, deviceFingerprint: String) {
    usagePage = event.usagePage
    usage = event.usage
    reportID = event.reportID
    elementCookie = event.elementCookie
    value = event.value
    logicalMin = event.logicalMin
    logicalMax = event.logicalMax
    self.deviceFingerprint = deviceFingerprint
  }

  public func matches(_ event: HIDEventRecord, deviceFingerprint: String) -> Bool {
    self.deviceFingerprint == deviceFingerprint
      && usagePage == event.usagePage
      && usage == event.usage
      && reportID == event.reportID
      && elementCookie == event.elementCookie
      && value == event.value
  }
}

public enum SystemEventKind: String, Codable, Hashable, Sendable {
  case keyboard
  case systemDefined
}

public struct SystemEventSignature: Codable, Hashable, Sendable {
  public var kind: SystemEventKind
  public var code: Int64
  public var modifiers: UInt64

  public init(kind: SystemEventKind, code: Int64, modifiers: UInt64) {
    self.kind = kind
    self.code = code
    self.modifiers = modifiers
  }
}

extension HIDSignature {
  /// Converts stable Air75 HID signatures into the CGEvent signature emitted by
  /// macOS. Keyboard-array reports carry the pressed USB usage in `value`, so
  /// F13-F18 need the non-linear macOS virtual-key translation below. Consumer
  /// volume usages arrive as `NX_KEYTYPE_*` system-defined events.
  public var inferredSystemEventSignature: SystemEventSignature? {
    if usagePage == 0x07 {
      let keyboardUsage: UInt32?
      if usage == UInt32.max {
        keyboardUsage = UInt32(exactly: value)
      } else {
        keyboardUsage = usage
      }

      let virtualKeyCode: Int64? =
        switch keyboardUsage {
        case 0x68: 0x69  // USB F13 -> kVK_F13
        case 0x69: 0x6B  // USB F14 -> kVK_F14
        case 0x6A: 0x71  // USB F15 -> kVK_F15
        case 0x6B: 0x6A  // USB F16 -> kVK_F16
        case 0x6C: 0x40  // USB F17 -> kVK_F17
        case 0x6D: 0x4F  // USB F18 -> kVK_F18
        default: nil
        }

      guard let virtualKeyCode else { return nil }
      return SystemEventSignature(kind: .keyboard, code: virtualKeyCode, modifiers: 0)
    }

    guard usagePage == 0x0C else { return nil }

    let nxKeyType: Int64? =
      switch usage {
      case 0xE9: 0  // NX_KEYTYPE_SOUND_UP
      case 0xEA: 1  // NX_KEYTYPE_SOUND_DOWN
      case 0xE2: 7  // NX_KEYTYPE_MUTE
      default: nil
      }

    guard let nxKeyType else { return nil }
    return SystemEventSignature(kind: .systemDefined, code: nxKeyType, modifiers: 0)
  }

  /// Air75's top-row brightness layer reuses the same reports as F14/F15.
  /// Such a signature cannot identify a physical source in the host app.
  public var conflictsWithBrightnessLayer: Bool {
    guard usagePage == 0x07 else { return false }
    let keyboardUsage = usage == UInt32.max ? UInt32(exactly: value) : usage
    return keyboardUsage == 0x69 || keyboardUsage == 0x6A
  }
}

public enum SystemEventSuppressionReason: String, Codable, Hashable, Sendable {
  case none
  case armedTest
  case mappingRule
}

public struct SystemEventRecord: Codable, Hashable, Identifiable, Sendable {
  public let id: UUID
  public var timestamp: UInt64
  public var signature: SystemEventSignature
  public var isKeyDown: Bool
  public var suppressionReason: SystemEventSuppressionReason

  public var wasSuppressed: Bool { suppressionReason != .none }

  public init(
    id: UUID = UUID(),
    timestamp: UInt64,
    signature: SystemEventSignature,
    isKeyDown: Bool,
    wasSuppressed: Bool = false,
    suppressionReason: SystemEventSuppressionReason? = nil
  ) {
    self.id = id
    self.timestamp = timestamp
    self.signature = signature
    self.isKeyDown = isKeyDown
    self.suppressionReason = suppressionReason ?? (wasSuppressed ? .mappingRule : .none)
  }
}

public enum PhysicalControlID: String, Codable, CaseIterable, Identifiable, Sendable {
  case key1
  case key2
  case key3
  case key4
  case key5
  case key6
  case knobClockwise
  case knobCounterClockwise
  case knobPress

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .key1: "F13"
    case .key2: "F14"
    case .key3: "F15"
    case .key4: "F16"
    case .key5: "F17"
    case .key6: "F18"
    case .knobClockwise: "旋钮顺时针"
    case .knobCounterClockwise: "旋钮逆时针"
    case .knobPress: "旋钮按下"
    }
  }

  public var isKeySlot: Bool {
    switch self {
    case .key1, .key2, .key3, .key4, .key5, .key6: true
    default: false
    }
  }
}

public struct ModelReference: Codable, Hashable, Identifiable, Sendable {
  public var id: String
  public var displayName: String
  public var aliases: [String]

  public init(id: String, displayName: String, aliases: [String] = []) {
    self.id = id
    self.displayName = displayName
    self.aliases = aliases
  }

  public static let sol = ModelReference(id: "sol", displayName: "Sol", aliases: ["GPT-5.6 Sol"])
  public static let terra = ModelReference(id: "terra", displayName: "Terra", aliases: ["GPT-5.6 Terra"])
  public static let luna = ModelReference(id: "luna", displayName: "Luna", aliases: ["GPT-5.6 Luna"])
}

public enum CodexAction: Codable, Hashable, Sendable {
  case none
  case newTask
  case quickChat
  case toggleSidebar
  case openReview
  case toggleTerminal
  case searchTasks
  case findInTask
  case cycleModels
  case selectModel(ModelReference)
  case adjustReasoning(delta: Int)
  case cycleReasoning
  case toggleFastMode
  case manageGoal

  public var storageKey: String {
    switch self {
    case .none: "none"
    case .newTask: "new-task"
    case .quickChat: "quick-chat"
    case .toggleSidebar: "toggle-sidebar"
    case .openReview: "open-review"
    case .toggleTerminal: "toggle-terminal"
    case .searchTasks: "search-tasks"
    case .findInTask: "find-in-task"
    case .cycleModels: "cycle-models"
    case .selectModel(let model): "select-model-\(model.id)"
    case .adjustReasoning(let delta): "reasoning-\(delta)"
    case .cycleReasoning: "cycle-reasoning"
    case .toggleFastMode: "toggle-fast-mode"
    case .manageGoal: "manage-goal"
    }
  }
}

public enum ActivationScope: String, Codable, CaseIterable, Sendable {
  case codexFrontmost
  case codexRunning
  case always

  public var displayName: String {
    switch self {
    case .codexFrontmost: "仅 Codex 在前台"
    case .codexRunning: "Codex 运行时"
    case .always: "始终"
    }
  }
}

public enum ConsumptionPolicy: String, Codable, CaseIterable, Sendable {
  case never
  case whenActionRuns
  case always

  public var displayName: String {
    switch self {
    case .never: "保留原按键"
    case .whenActionRuns: "动作执行时拦截"
    case .always: "始终拦截"
    }
  }
}

public struct ShortcutModifiers: OptionSet, Codable, Hashable, Sendable {
  public let rawValue: UInt8

  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let command = Self(rawValue: 1 << 0)
  public static let option = Self(rawValue: 1 << 1)
  public static let control = Self(rawValue: 1 << 2)
  public static let shift = Self(rawValue: 1 << 3)
}

public struct KeyboardShortcut: Codable, Hashable, Sendable {
  public var keyCode: UInt16
  public var modifiers: ShortcutModifiers
  public var displayName: String

  public init(keyCode: UInt16, modifiers: ShortcutModifiers, displayName: String) {
    self.keyCode = keyCode
    self.modifiers = modifiers
    self.displayName = displayName
  }
}

public struct ControlBinding: Codable, Hashable, Identifiable, Sendable {
  public var id: PhysicalControlID { control }
  public var control: PhysicalControlID
  public var action: CodexAction
  public var signature: HIDSignature?
  public var systemEventSignature: SystemEventSignature?
  public var activationScope: ActivationScope
  public var consumptionPolicy: ConsumptionPolicy

  public init(
    control: PhysicalControlID,
    action: CodexAction,
    signature: HIDSignature? = nil,
    systemEventSignature: SystemEventSignature? = nil,
    activationScope: ActivationScope = .codexFrontmost,
    consumptionPolicy: ConsumptionPolicy = .whenActionRuns
  ) {
    self.control = control
    self.action = action
    self.signature = signature
    self.systemEventSignature = systemEventSignature
    self.activationScope = activationScope
    self.consumptionPolicy = consumptionPolicy
  }

  public var effectiveSystemEventSignature: SystemEventSignature? {
    signature?.inferredSystemEventSignature ?? systemEventSignature
  }
}

public struct MappingProfile: Codable, Hashable, Sendable {
  public static let currentSchemaVersion = 1

  public var schemaVersion: Int
  public var id: UUID
  public var name: String
  public var device: DeviceIdentity?
  public var bindings: [ControlBinding]
  public var modelCycle: [ModelReference]
  public var shortcutOverrides: [String: KeyboardShortcut]
  public var mappingEnabled: Bool

  public init(
    schemaVersion: Int = currentSchemaVersion,
    id: UUID = UUID(),
    name: String = "Air75 V3 · BLE",
    device: DeviceIdentity? = nil,
    bindings: [ControlBinding],
    modelCycle: [ModelReference] = [.sol, .terra, .luna],
    shortcutOverrides: [String: KeyboardShortcut] = [:],
    mappingEnabled: Bool = true
  ) {
    self.schemaVersion = schemaVersion
    self.id = id
    self.name = name
    self.device = device
    self.bindings = bindings
    self.modelCycle = modelCycle
    self.shortcutOverrides = shortcutOverrides
    self.mappingEnabled = mappingEnabled
  }

  public static var defaultProfile: MappingProfile {
    MappingProfile(bindings: [
      ControlBinding(control: .key1, action: .none),
      ControlBinding(control: .key2, action: .none),
      ControlBinding(control: .key3, action: .none),
      ControlBinding(control: .key4, action: .none),
      ControlBinding(control: .key5, action: .none),
      ControlBinding(control: .key6, action: .none),
      ControlBinding(control: .knobClockwise, action: .adjustReasoning(delta: 1)),
      ControlBinding(control: .knobCounterClockwise, action: .adjustReasoning(delta: -1)),
      ControlBinding(control: .knobPress, action: .cycleReasoning),
    ])
  }

  public func binding(for control: PhysicalControlID) -> ControlBinding? {
    bindings.first { $0.control == control }
  }

  public mutating func updateBinding(_ binding: ControlBinding) {
    if let index = bindings.firstIndex(where: { $0.control == binding.control }) {
      bindings[index] = binding
    } else {
      bindings.append(binding)
    }
  }
}

public struct CodexState: Codable, Hashable, Sendable {
  public var isRunning: Bool
  public var isFrontmost: Bool
  public var model: String?
  public var reasoningEffort: String?
  public var isConfirmed: Bool
  public var statusMessage: String

  public init(
    isRunning: Bool = false,
    isFrontmost: Bool = false,
    model: String? = nil,
    reasoningEffort: String? = nil,
    isConfirmed: Bool = false,
    statusMessage: String = "等待 Codex"
  ) {
    self.isRunning = isRunning
    self.isFrontmost = isFrontmost
    self.model = model
    self.reasoningEffort = reasoningEffort
    self.isConfirmed = isConfirmed
    self.statusMessage = statusMessage
  }
}
