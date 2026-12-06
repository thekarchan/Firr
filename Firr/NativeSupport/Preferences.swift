import Foundation
import SwiftUI
import Combine
import os

/// Property-list codecs preserve the existing keys and on-disk settings formats.
nonisolated protocol PreferenceValue: Equatable, Sendable {
  static func readPreference(_ object: Any) -> Self?
  var preferenceObject: Any { get }
}

nonisolated extension PreferenceValue where Self: RawRepresentable, RawValue == String {
  static func readPreference(_ object: Any) -> Self? {
    (object as? String).flatMap(Self.init(rawValue:))
  }
  var preferenceObject: Any { rawValue }
}

nonisolated extension PreferenceValue where Self: Codable {
  static func readPreference(_ object: Any) -> Self? {
    guard let string = object as? String, let data = string.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }
  var preferenceObject: Any {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let data = try? encoder.encode(self), let string = String(data: data, encoding: .utf8) else {
      preconditionFailure("Invalid preference encoding")
    }
    return string
  }
}

nonisolated extension Bool: PreferenceValue {
  static func readPreference(_ object: Any) -> Bool? {
    if let number = object as? NSNumber { return number.boolValue }
    if let string = object as? String {
      switch string.lowercased() {
      case "true", "yes", "1": return true
      case "false", "no", "0": return false
      default: return nil
      }
    }
    return nil
  }
  var preferenceObject: Any { self }
}
nonisolated extension Int: PreferenceValue {
  static func readPreference(_ object: Any) -> Int? {
    (object as? NSNumber)?.intValue ?? (object as? String).flatMap(Int.init)
  }
  var preferenceObject: Any { self }
}
nonisolated extension Double: PreferenceValue {
  static func readPreference(_ object: Any) -> Double? {
    (object as? NSNumber)?.doubleValue ?? (object as? String).flatMap(Double.init)
  }
  var preferenceObject: Any { self }
}
nonisolated extension CGFloat: PreferenceValue {
  static func readPreference(_ object: Any) -> CGFloat? { Double.readPreference(object).map { CGFloat($0) } }
  var preferenceObject: Any { Double(self) }
}
nonisolated extension String: PreferenceValue {
  static func readPreference(_ object: Any) -> String? { object as? String }
  var preferenceObject: Any { self }
}
nonisolated extension Date: PreferenceValue {
  static func readPreference(_ object: Any) -> Date? { object as? Date }
  var preferenceObject: Any { self }
}
nonisolated extension Array: PreferenceValue where Element: PreferenceValue {
  static func readPreference(_ object: Any) -> [Element]? {
    guard let objects = object as? [Any] else { return nil }
    let values = objects.compactMap(Element.readPreference)
    return values.count == objects.count ? values : nil
  }
  var preferenceObject: Any { map(\.preferenceObject) }
}
nonisolated extension Set: PreferenceValue where Element: PreferenceValue {
  static func readPreference(_ object: Any) -> Set<Element>? {
    [Element].readPreference(object).map(Set.init)
  }
  var preferenceObject: Any { map(\.preferenceObject).sorted { String(describing: $0) < String(describing: $1) } }
}
nonisolated extension Dictionary: PreferenceValue where Key == String, Value: PreferenceValue {
  static func readPreference(_ object: Any) -> [String: Value]? {
    guard let objects = object as? [String: Any] else { return nil }
    var result: [String: Value] = [:]
    for (key, object) in objects {
      guard let value = Value.readPreference(object) else { return nil }
      result[key] = value
    }
    return result
  }
  var preferenceObject: Any { mapValues(\.preferenceObject) }
}

/// UserDefaults is thread-safe; keep each access inside the lock and only return decoded Sendable values.
nonisolated final class PreferenceStore: Sendable {
  private enum Backing {
    case defaults(UserDefaults)
    case memory(values: [String: Data], pending: [String: UInt64])
  }
  private let storage: OSAllocatedUnfairLock<Backing>
  private let inProcessDefaultsWriteDepth = OSAllocatedUnfairLock(initialState: 0)
  private let onWrite: (@Sendable (String, Data?) -> UInt64?)?
  init(_ defaults: UserDefaults) {
    storage = OSAllocatedUnfairLock(uncheckedState: .defaults(defaults)); onWrite = nil
  }
  init(memory: [String: Data], onWrite: (@Sendable (String, Data?) -> UInt64?)? = nil) {
    storage = OSAllocatedUnfairLock(uncheckedState: .memory(values: memory, pending: [:]))
    self.onWrite = onWrite
  }
  var isPerformingInProcessDefaultsWrite: Bool {
    inProcessDefaultsWriteDepth.withLock { $0 > 0 }
  }
  func defaultsNotificationPublisher() -> NotificationCenter.Publisher? {
    storage.withLockUnchecked { backing in
      switch backing {
      case .defaults(let defaults):
        return NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
      case .memory:
        return nil
      }
    }
  }
  func read<Value: PreferenceValue>(_ name: String, fallback: Value) -> Value {
    storage.withLock { backing in
      let object: Any?
      switch backing {
      case .defaults(let defaults): object = defaults.object(forKey: name)
      case .memory(let values, _):
        object = values[name].flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) }
      }
      return object.flatMap(Value.readPreference) ?? fallback
    }
  }
  func write<Value: PreferenceValue>(_ value: Value, name: String) {
    inProcessDefaultsWriteDepth.withLock { $0 += 1 }
    defer { inProcessDefaultsWriteDepth.withLock { $0 -= 1 } }
    storage.withLock { backing in
      switch backing {
      case .defaults(let defaults): defaults.set(value.preferenceObject, forKey: name)
      case .memory(var values, var pending):
        guard let data = try? PropertyListSerialization.data(fromPropertyList: value.preferenceObject, format: .binary, options: 0) else { return }
        if let onWrite {
          guard let sequence = onWrite(name, data) else { return }
          pending[name] = sequence
        }
        values[name] = data
        backing = .memory(values: values, pending: pending)
      }
    }
  }
  func remove(_ name: String) {
    inProcessDefaultsWriteDepth.withLock { $0 += 1 }
    defer { inProcessDefaultsWriteDepth.withLock { $0 -= 1 } }
    storage.withLock { backing in
      switch backing {
      case .defaults(let defaults): defaults.removeObject(forKey: name)
      case .memory(var values, var pending):
        if let onWrite {
          guard let sequence = onWrite(name, nil) else { return }
          pending[name] = sequence
        }
        values.removeValue(forKey: name)
        backing = .memory(values: values, pending: pending)
      }
    }
  }
  /// Applying an acknowledgement never sends another mutation back to the parent.
  func applySnapshot(_ incoming: [String: Data], acknowledged: UInt64) {
    storage.withLock { backing in
      guard case .memory(var values, var pending) = backing else { return }
      for name in Set(values.keys).union(incoming.keys).union(pending.keys) {
        guard (pending[name] ?? 0) <= acknowledged else { continue }
        values[name] = incoming[name]
        pending.removeValue(forKey: name)
      }
      backing = .memory(values: values, pending: pending)
    }
  }
}

nonisolated enum Preferences {
  typealias Serializable = PreferenceValue
  class Keys {}
  struct Key<Value: PreferenceValue>: Sendable {
    let name: String
    let defaultValue: Value
    let store: PreferenceStore
    init(_ name: String, default defaultValue: Value, suite: UserDefaults = .standard) {
      self.name = name
      self.defaultValue = defaultValue
      store = PreferenceStore(suite)
    }
    init(_ name: String, default defaultValue: Value, store: PreferenceStore) {
      self.name = name
      self.defaultValue = defaultValue
      self.store = store
    }
  }
  static let changedKeyUserInfoKey = "key"

  static subscript<Value: PreferenceValue>(_ key: Key<Value>) -> Value {
    get { key.store.read(key.name, fallback: key.defaultValue) }
    set {
      guard self[key] != newValue else { return }
      key.store.write(newValue, name: key.name)
      NotificationCenter.default.post(
        name: .preferenceValueChanged,
        object: nil,
        userInfo: [changedKeyUserInfoKey: key.name]
      )
    }
  }
  static func reset<Value>(_ key: Key<Value>) {
    key.store.remove(key.name)
    NotificationCenter.default.post(
      name: .preferenceValueChanged,
      object: nil,
      userInfo: [changedKeyUserInfoKey: key.name]
    )
  }

  @MainActor final class Observation {
    private var tokens: [AnyCancellable] = []
    init(_ tokens: [AnyCancellable]) { self.tokens = tokens }
    func invalidate() { tokens.removeAll() }
  }
  struct Change<Value: Sendable>: Sendable { let newValue: Value }

  @MainActor private final class ObservationState<Value: Sendable> {
    var previous: Value
    init(_ previous: Value) { self.previous = previous }
  }

  @MainActor static func observe<Value>(_ key: Key<Value>, _ action: @escaping @MainActor (Change<Value>) -> Void) -> Observation {
    let state = ObservationState(self[key])
    return Observation(subscribe(key: key) {
      // UserDefaults notifications may originate on any thread.
      Task { @MainActor in
        let value = self[key]
        guard value != state.previous else { return }
        state.previous = value
        action(Change(newValue: value))
      }
    })
  }

  private static func subscribe<Value>(
    key: Key<Value>,
    emitIfChanged: @escaping @Sendable () -> Void
  ) -> [AnyCancellable] {
    var tokens: [AnyCancellable] = []
    let keyName = key.name
    let nativeToken = NotificationCenter.default.publisher(for: .preferenceValueChanged, object: nil)
      .sink { notification in
        if let changedKey = notification.userInfo?[changedKeyUserInfoKey] as? String,
           changedKey != keyName {
          return
        }
        emitIfChanged()
      }
    tokens.append(nativeToken)
    if let defaultsPublisher = key.store.defaultsNotificationPublisher() {
      let store = key.store
      let defaultsToken = defaultsPublisher.sink { _ in
        guard !store.isPerformingInProcessDefaultsWrite else { return }
        emitIfChanged()
      }
      tokens.append(defaultsToken)
    }
    return tokens
  }

  @MainActor static func updates<Value>(_ key: Key<Value>, initial: Bool = true) -> AsyncStream<Value> {
    let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let observation = observe(key) { continuation.yield($0.newValue) }
    if initial { continuation.yield(self[key]) }
    continuation.onTermination = { _ in Task { @MainActor in observation.invalidate() } }
    return stream
  }

  @MainActor struct Toggle<Label: View>: View {
    @Preference private var value: Bool
    let label: () -> Label
    init(key: Key<Bool>, @ViewBuilder label: @escaping () -> Label) {
      _value = Preference(key)
      self.label = label
    }
    var body: some View { SwiftUI.Toggle(isOn: $value, label: label) }
    func onChange(_ action: @escaping @MainActor (Bool) -> Void) -> some View {
      SwiftUI.Toggle(isOn: $value, label: label).onChange(of: value) { _, value in action(value) }
    }
  }
}

nonisolated extension Notification.Name {
  static let preferenceValueChanged = Notification.Name("FirrPreferenceValueChanged")
}

@MainActor private final class PreferenceObserver<Value: PreferenceValue>: ObservableObject {
  @Published var value: Value
  let key: Preferences.Key<Value>
  private var observation: Preferences.Observation?
  init(_ key: Preferences.Key<Value>) {
    self.key = key
    value = Preferences[key]
    observation = Preferences.observe(key) { [weak self] in self?.value = $0.newValue }
  }
}

@MainActor @propertyWrapper struct Preference<Value: PreferenceValue>: DynamicProperty {
  @StateObject private var observer: PreferenceObserver<Value>
  init(_ key: Preferences.Key<Value>) { _observer = StateObject(wrappedValue: PreferenceObserver(key)) }
  var wrappedValue: Value {
    get { observer.value }
    nonmutating set {
      observer.value = newValue
      Preferences[observer.key] = newValue
    }
  }
  var defaultValue: Value { observer.key.defaultValue }
  func reset() { Preferences.reset(observer.key); observer.value = defaultValue }
  var projectedValue: Binding<Value> { Binding(get: { wrappedValue }, set: { wrappedValue = $0 }) }
}
