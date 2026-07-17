import AirCodexCore
import Foundation
import IOKit.hid
import os

final class HIDMonitor: @unchecked Sendable {
  enum MonitorError: LocalizedError {
    case openFailed(IOReturn)

    var errorDescription: String? {
      switch self {
      case .openFailed(let code):
        "无法打开 HID Manager（\(code)）。请检查 Input Monitoring 权限。"
      }
    }
  }

  var onEvent: (@Sendable (HIDEventRecord, DeviceIdentity) -> Void)?
  var onDevicesChanged: (@Sendable ([DeviceIdentity]) -> Void)?
  var onError: (@Sendable (String) -> Void)?

  private let logger = Logger(subsystem: "com.zhaoyuxuan.aircodex", category: "HID")
  private let manager: IOHIDManager
  private let lock = NSLock()
  private var devices: [UInt64: DeviceIdentity] = [:]
  private var started = false

  init() {
    manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
  }

  deinit {
    stop()
  }

  func start() throws {
    lock.lock()
    if started {
      lock.unlock()
      return
    }
    started = true
    lock.unlock()

    let matching: [[String: Any]] = [
      [kIOHIDVendorIDKey as String: 0x07D7],
      [kIOHIDProductKey as String: "Air75 V3-1"],
      [kIOHIDProductKey as String: "Air75 V3"],
    ]
    IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)

    let context = Unmanaged.passUnretained(self).toOpaque()
    IOHIDManagerRegisterDeviceMatchingCallback(manager, Self.deviceMatched, context)
    IOHIDManagerRegisterDeviceRemovalCallback(manager, Self.deviceRemoved, context)
    IOHIDManagerRegisterInputValueCallback(manager, Self.inputValue, context)
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)

    let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    guard result == kIOReturnSuccess else {
      lock.lock()
      started = false
      lock.unlock()
      IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
      throw MonitorError.openFailed(result)
    }
    logger.info("HID monitor started in non-exclusive read-only mode")
  }

  func stop() {
    lock.lock()
    guard started else {
      lock.unlock()
      return
    }
    started = false
    devices.removeAll()
    lock.unlock()

    IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
  }

  func currentDevices() -> [DeviceIdentity] {
    lock.withLock { Array(devices.values).sorted { $0.product < $1.product } }
  }

  private static let deviceMatched: IOHIDDeviceCallback = { context, result, _, device in
    guard result == kIOReturnSuccess, let context else { return }
    let monitor = Unmanaged<HIDMonitor>.fromOpaque(context).takeUnretainedValue()
    monitor.handleMatched(device)
  }

  private static let deviceRemoved: IOHIDDeviceCallback = { context, _, _, device in
    guard let context else { return }
    let monitor = Unmanaged<HIDMonitor>.fromOpaque(context).takeUnretainedValue()
    monitor.handleRemoved(device)
  }

  private static let inputValue: IOHIDValueCallback = { context, result, _, value in
    guard result == kIOReturnSuccess, let context else { return }
    let monitor = Unmanaged<HIDMonitor>.fromOpaque(context).takeUnretainedValue()
    monitor.handle(value)
  }

  private func handleMatched(_ device: IOHIDDevice) {
    let identity = makeIdentity(device)
    guard identity.isAir75, identity.transport == .bluetoothLE else {
      logger.debug("Ignoring non-BLE/non-Air75 HID device: \(identity.product, privacy: .public)")
      return
    }
    lock.withLock { devices[identity.registryID] = identity }
    logger.info(
      "Connected \(identity.product, privacy: .public) via \(identity.transport.displayName, privacy: .public)")
    emitDevices()
  }

  private func handleRemoved(_ device: IOHIDDevice) {
    let registryID = registryID(for: device)
    lock.withLock { _ = devices.removeValue(forKey: registryID) }
    emitDevices()
  }

  private func handle(_ value: IOHIDValue) {
    let element = IOHIDValueGetElement(value)
    let device = IOHIDElementGetDevice(element)
    let identity = makeIdentity(device)
    guard identity.isAir75, identity.transport == .bluetoothLE else { return }

    let record = HIDEventRecord(
      timestamp: DispatchTime.now().uptimeNanoseconds,
      deviceRegistryID: identity.registryID,
      usagePage: IOHIDElementGetUsagePage(element),
      usage: IOHIDElementGetUsage(element),
      reportID: UInt32(clamping: IOHIDElementGetReportID(element)),
      elementCookie: UInt64(bitPattern: Int64(IOHIDElementGetCookie(element))),
      value: IOHIDValueGetIntegerValue(value),
      logicalMin: IOHIDElementGetLogicalMin(element),
      logicalMax: IOHIDElementGetLogicalMax(element)
    )
    onEvent?(record, identity)
  }

  private func emitDevices() {
    onDevicesChanged?(currentDevices())
  }

  private func makeIdentity(_ device: IOHIDDevice) -> DeviceIdentity {
    DeviceIdentity(
      vendorID: intProperty(kIOHIDVendorIDKey, device: device),
      productID: intProperty(kIOHIDProductIDKey, device: device),
      manufacturer: stringProperty(kIOHIDManufacturerKey, device: device),
      product: stringProperty(kIOHIDProductKey, device: device),
      serialNumber: optionalStringProperty(kIOHIDSerialNumberKey, device: device),
      locationID: optionalIntProperty(kIOHIDLocationIDKey, device: device),
      registryID: registryID(for: device),
      transport: WirelessTransport(hidValue: stringProperty(kIOHIDTransportKey, device: device))
    )
  }

  private func registryID(for device: IOHIDDevice) -> UInt64 {
    var value: UInt64 = 0
    let service = IOHIDDeviceGetService(device)
    if service != 0 {
      IORegistryEntryGetRegistryEntryID(service, &value)
    }
    return value
  }

  private func property(_ key: String, device: IOHIDDevice) -> CFTypeRef? {
    IOHIDDeviceGetProperty(device, key as CFString)
  }

  private func intProperty(_ key: String, device: IOHIDDevice) -> Int {
    (property(key, device: device) as? NSNumber)?.intValue ?? 0
  }

  private func optionalIntProperty(_ key: String, device: IOHIDDevice) -> Int? {
    (property(key, device: device) as? NSNumber)?.intValue
  }

  private func stringProperty(_ key: String, device: IOHIDDevice) -> String {
    property(key, device: device) as? String ?? ""
  }

  private func optionalStringProperty(_ key: String, device: IOHIDDevice) -> String? {
    property(key, device: device) as? String
  }
}

extension NSLock {
  fileprivate func withLock<T>(_ body: () throws -> T) rethrows -> T {
    lock()
    defer { unlock() }
    return try body()
  }
}
