import AirCodexCore
import AppKit
import CoreGraphics
import Foundation
import os

final class EventTapService: @unchecked Sendable {
  var onEvent: (@Sendable (SystemEventRecord) -> Void)?
  var onStatus: (@Sendable (Bool, String) -> Void)?

  private struct Snapshot {
    var rules: [SuppressionRuleRecord] = []
    var mappedEventGate = ArmedSystemEventGate()
    var mappingEnabled = true
    var codexRunning = false
    var codexFrontmost = false
    var suppressNextEvent = false
  }

  private let logger = Logger(subsystem: "com.zhaoyuxuan.aircodex", category: "EventTap")
  private let lock = NSLock()
  private var snapshot = Snapshot()
  private var tap: CFMachPort?
  private var source: CFRunLoopSource?

  deinit {
    stop()
  }

  @discardableResult
  func start() -> Bool {
    guard tap == nil else { return true }
    let systemDefinedType = CGEventType(rawValue: 14)!
    let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, systemDefinedType]
    let mask = types.reduce(CGEventMask(0)) { partial, type in
      partial | (CGEventMask(1) << type.rawValue)
    }
    let context = Unmanaged.passUnretained(self).toOpaque()
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap,
        place: .headInsertEventTap,
        options: .defaultTap,
        eventsOfInterest: mask,
        callback: Self.callback,
        userInfo: context
      )
    else {
      onStatus?(false, "无法创建 Event Tap，请授予 Input Monitoring 与 Accessibility 权限")
      return false
    }
    let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
    tap = port
    source = runLoopSource
    onStatus?(true, "Event Tap 已启用")
    logger.info("Active event tap started")
    return true
  }

  func stop() {
    if let tap {
      CGEvent.tapEnable(tap: tap, enable: false)
      CFMachPortInvalidate(tap)
    }
    if let source {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
    }
    tap = nil
    source = nil
  }

  func update(rules: [SuppressionRuleRecord], mappingEnabled: Bool, codexRunning: Bool, codexFrontmost: Bool) {
    lock.withLock {
      snapshot.rules = rules
      snapshot.mappingEnabled = mappingEnabled
      snapshot.codexRunning = codexRunning
      snapshot.codexFrontmost = codexFrontmost
      if !mappingEnabled { snapshot.mappedEventGate.reset() }
    }
  }

  func armMappedEvent(_ signature: SystemEventSignature, timestamp: UInt64) {
    lock.withLock {
      snapshot.mappedEventGate.arm(signature, at: timestamp)
    }
  }

  func armSuppressNextEvent() {
    lock.withLock { snapshot.suppressNextEvent = true }
  }

  private static let callback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let service = Unmanaged<EventTapService>.fromOpaque(userInfo).takeUnretainedValue()
    return service.handle(type: type, event: event)
  }

  private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let tap {
        CGEvent.tapEnable(tap: tap, enable: true)
      }
      onStatus?(true, "Event Tap 已自动恢复")
      return Unmanaged.passUnretained(event)
    }

    guard let parsed = parse(type: type, event: event) else {
      return Unmanaged.passUnretained(event)
    }
    var suppressionReason = SystemEventSuppressionReason.none
    lock.withLock {
      let isArmedMappedEvent = snapshot.mappedEventGate.consume(
        parsed.signature,
        isKeyDown: parsed.isKeyDown,
        at: DispatchTime.now().uptimeNanoseconds
      )
      if snapshot.suppressNextEvent, parsed.isKeyDown {
        snapshot.suppressNextEvent = false
        suppressionReason = .armedTest
      } else if isArmedMappedEvent {
        let matchedMapping = SuppressionEvaluator.shouldSuppress(
          parsed.signature,
          rules: snapshot.rules,
          context: SuppressionContext(
            mappingEnabled: snapshot.mappingEnabled,
            codexRunning: snapshot.codexRunning,
            codexFrontmost: snapshot.codexFrontmost
          )
        )
        if matchedMapping {
          suppressionReason = .mappingRule
        }
      }
    }

    let record = SystemEventRecord(
      timestamp: DispatchTime.now().uptimeNanoseconds,
      signature: parsed.signature,
      isKeyDown: parsed.isKeyDown,
      suppressionReason: suppressionReason
    )
    onEvent?(record)
    return record.wasSuppressed ? nil : Unmanaged.passUnretained(event)
  }

  private func parse(type: CGEventType, event: CGEvent) -> (signature: SystemEventSignature, isKeyDown: Bool)? {
    switch type {
    case .keyDown, .keyUp, .flagsChanged:
      let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
      let modifiers = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).rawValue
      return (
        SystemEventSignature(kind: .keyboard, code: keyCode, modifiers: modifiers),
        type == .keyDown
      )
    case let value where value.rawValue == 14:
      guard let nsEvent = NSEvent(cgEvent: event) else { return nil }
      let systemKeyCode = Int64((nsEvent.data1 & 0xFFFF_0000) >> 16)
      let keyState = nsEvent.data1 & 0x0000_FF00
      let isDown = keyState == 0x0A00 || keyState == 0
      return (
        SystemEventSignature(kind: .systemDefined, code: systemKeyCode, modifiers: 0),
        isDown
      )
    default:
      return nil
    }
  }
}

extension NSLock {
  fileprivate func withLock<T>(_ body: () throws -> T) rethrows -> T {
    lock()
    defer { unlock() }
    return try body()
  }
}
