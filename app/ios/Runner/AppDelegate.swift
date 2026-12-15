import AudioToolbox
import CoreBluetooth
import Flutter
import UIKit
import UniformTypeIdentifiers
import UserNotifications

// All Trekking Flow native bridges live in this single file on purpose: the project is edited
// on Windows without Xcode, and keeping one Swift source avoids hand-editing project.pbxproj.
//
// Channels (must match the Dart side and MainActivity.kt / MeshNativeBridge.kt on Android):
//   MethodChannel "vn.trekkingflow/file_io"        -> TFFileIoBridge
//   MethodChannel "vn.trekkingflow/alarm"          -> TFAlarmBridge
//   MethodChannel "vn.trekkingflow/ble_mesh"       -> TFBleMeshBridge
//   EventChannel  "vn.trekkingflow/ble_mesh_rx"    -> TFBleMeshBridge (["frame": bytes, "rssi": Int])
//   EventChannel  "vn.trekkingflow/ble_mesh_state" -> TFBleMeshBridge (["enabled": Bool])

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var fileIoBridge: TFFileIoBridge?
  private var alarmBridge: TFAlarmBridge?
  private var bleMeshBridge: TFBleMeshBridge?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()
    fileIoBridge = TFFileIoBridge(messenger: messenger)
    alarmBridge = TFAlarmBridge(messenger: messenger)
    bleMeshBridge = TFBleMeshBridge(messenger: messenger)
  }
}

// MARK: - Helpers

enum TFViewControllerLocator {
  /// Top-most view controller of the foreground window scene (for presenting pickers).
  static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
    var top = window?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }
}

/// Minimal FlutterStreamHandler that keeps the current sink.
final class TFEventSinkHandler: NSObject, FlutterStreamHandler {
  private(set) var sink: FlutterEventSink?
  var listenCallback: (() -> Void)?
  var cancelCallback: (() -> Void)?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    listenCallback?()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    cancelCallback?()
    return nil
  }

  func send(_ event: Any) {
    if Thread.isMainThread {
      sink?(event)
    } else {
      DispatchQueue.main.async { [weak self] in self?.sink?(event) }
    }
  }
}

// MARK: - File IO (pick .gpx/.mbtiles into offline_packs, export field log)

final class TFFileIoBridge: NSObject, UIDocumentPickerDelegate {
  private enum PendingOp {
    case pick(result: FlutterResult, targetDir: String)
    case export(result: FlutterResult, tempURL: URL)
  }

  private let channel: FlutterMethodChannel
  private var pending: PendingOp?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "vn.trekkingflow/file_io", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "pickAndCopyFile":
      guard let targetDir = args["targetDir"] as? String, !targetDir.isEmpty else {
        result(FlutterError(code: "ARG_ERROR", message: "Missing targetDir", details: nil))
        return
      }
      guard pending == nil else {
        result(FlutterError(code: "BUSY", message: "File picker already open", details: nil))
        return
      }
      DispatchQueue.main.async {
        guard let presenter = TFViewControllerLocator.topViewController() else {
          result(FlutterError(code: "NO_UI", message: "No view controller to present picker", details: nil))
          return
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .data], asCopy: false)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        self.pending = .pick(result: result, targetDir: targetDir)
        presenter.present(picker, animated: true)
      }

    case "exportFile":
      guard let sourcePath = args["sourcePath"] as? String,
            FileManager.default.fileExists(atPath: sourcePath) else {
        result(FlutterError(code: "ARG_ERROR", message: "Missing or invalid sourcePath", details: nil))
        return
      }
      guard pending == nil else {
        result(FlutterError(code: "BUSY", message: "Export dialog already open", details: nil))
        return
      }
      let suggested = (args["suggestedName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        ?? URL(fileURLWithPath: sourcePath).lastPathComponent
      do {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("tf_export", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempURL = tempDir.appendingPathComponent(suggested)
        if FileManager.default.fileExists(atPath: tempURL.path) {
          try FileManager.default.removeItem(at: tempURL)
        }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: sourcePath), to: tempURL)

        DispatchQueue.main.async {
          guard let presenter = TFViewControllerLocator.topViewController() else {
            result(FlutterError(code: "NO_UI", message: "No view controller to present exporter", details: nil))
            return
          }
          let picker = UIDocumentPickerViewController(forExporting: [tempURL], asCopy: true)
          picker.delegate = self
          self.pending = .export(result: result, tempURL: tempURL)
          presenter.present(picker, animated: true)
        }
      } catch {
        result(FlutterError(code: "IO_ERR", message: error.localizedDescription, details: nil))
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let op = pending else { return }
    pending = nil

    switch op {
    case let .pick(result, targetDir):
      guard let url = urls.first else {
        result(nil)
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
          if accessing { url.stopAccessingSecurityScopedResource() }
        }
        do {
          let fm = FileManager.default
          let dirURL = URL(fileURLWithPath: targetDir, isDirectory: true)
          try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
          let fileName = url.lastPathComponent
          let destURL = dirURL.appendingPathComponent(fileName)
          if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
          }
          // Coordinated read: works for iCloud Drive / Files providers that are not yet local.
          var coordError: NSError?
          var copyError: Error?
          NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
            do {
              try fm.copyItem(at: readURL, to: destURL)
            } catch {
              copyError = error
            }
          }
          if let err = coordError ?? (copyError as NSError?) {
            throw err
          }
          let attrs = try fm.attributesOfItem(atPath: destURL.path)
          let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
          DispatchQueue.main.async {
            result(["name": fileName, "path": destURL.path, "size": NSNumber(value: size)])
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "IO_ERR", message: error.localizedDescription, details: nil))
          }
        }
      }

    case let .export(result, tempURL):
      guard let saved = urls.first else {
        result(nil)
        return
      }
      result(["name": saved.lastPathComponent, "uri": saved.absoluteString])
      try? FileManager.default.removeItem(at: tempURL)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard let op = pending else { return }
    pending = nil
    switch op {
    case let .pick(result, _):
      result(nil)
    case let .export(result, tempURL):
      try? FileManager.default.removeItem(at: tempURL)
      result(nil)
    }
  }
}

// MARK: - Alarm (local notifications + repeating vibration/sound for SOS)

/// No `.criticalAlert` / time-sensitive entitlements: they cannot be signed with a free Apple ID.
/// SOS therefore = banner with sound + a repeating vibrate/alarm-sound loop while the app runs,
/// plus a short series of follow-up notifications so the phone keeps buzzing if iOS suspends us.
final class TFAlarmBridge: NSObject, UNUserNotificationCenterDelegate {
  static let prefix = "tf_alarm_"
  private static let sosRepeatCount = 12
  private static let sosRepeatEverySec: TimeInterval = 20
  private static let sosLoopMaxSec: TimeInterval = 15 * 60

  private let channel: FlutterMethodChannel
  private let center = UNUserNotificationCenter.current()
  private weak var previousDelegate: UNUserNotificationCenterDelegate?
  private var sosTimers: [Int: Timer] = [:]
  private var sosStartedAt: [Int: Date] = [:]

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "vn.trekkingflow/alarm", binaryMessenger: messenger)
    super.init()
    previousDelegate = center.delegate
    center.delegate = self
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
  }

  private func identifiers(for id: Int) -> [String] {
    let base = "\(TFAlarmBridge.prefix)\(id)"
    return [base] + (1...TFAlarmBridge.sosRepeatCount).map { "\(base)_r\($0)" }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "raise":
      let id = (args["id"] as? NSNumber)?.intValue ?? 1
      let title = args["title"] as? String ?? "Trekking Flow"
      let body = args["body"] as? String ?? ""
      let isSos = (args["level"] as? String) == "sos"
      raise(id: id, title: title, body: body, isSos: isSos, result: result)

    case "cancel":
      let id = (args["id"] as? NSNumber)?.intValue ?? 1
      cancel(id: id)
      result(nil)

    case "cancelAll":
      cancelAll()
      result(nil)

    case "notificationsEnabled":
      center.getNotificationSettings { settings in
        let ok: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
          ok = true
        default:
          ok = false
        }
        DispatchQueue.main.async { result(ok) }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func raise(id: Int, title: String, body: String, isSos: Bool, result: @escaping FlutterResult) {
    center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, _ in
      DispatchQueue.main.async {
        guard let self = self else {
          result(false)
          return
        }
        let ids = self.identifiers(for: id)
        self.center.removePendingNotificationRequests(withIdentifiers: ids)
        self.center.removeDeliveredNotifications(withIdentifiers: ids)

        if granted {
          let content = UNMutableNotificationContent()
          content.title = title
          content.body = body
          content.sound = .default
          content.threadIdentifier = "tf_alarm"
          self.center.add(UNNotificationRequest(identifier: ids[0], content: content, trigger: nil))

          if isSos {
            // Follow-up reminders: keep alerting even if iOS suspends the app.
            for k in 1...TFAlarmBridge.sosRepeatCount {
              let repeatContent = UNMutableNotificationContent()
              repeatContent.title = "🆘 " + title
              repeatContent.body = body
              repeatContent.sound = .default
              repeatContent.threadIdentifier = "tf_alarm"
              let trigger = UNTimeIntervalNotificationTrigger(
                timeInterval: TFAlarmBridge.sosRepeatEverySec * Double(k),
                repeats: false
              )
              self.center.add(UNNotificationRequest(identifier: ids[k], content: repeatContent, trigger: trigger))
            }
          }
        }

        if isSos {
          self.startSosLoop(id: id)
        } else {
          self.stopSosLoop(id: id)
          AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
        // true = notification posted, or at least the vibration fallback fired.
        result(true)
      }
    }
  }

  private func startSosLoop(id: Int) {
    stopSosLoop(id: id)
    sosStartedAt[id] = Date()
    let fire: () -> Void = {
      AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
      AudioServicesPlayAlertSound(SystemSoundID(1005)) // system "alarm" sound
    }
    fire()
    let timer = Timer(timeInterval: 2.5, repeats: true) { [weak self] t in
      guard let self = self else {
        t.invalidate()
        return
      }
      if let start = self.sosStartedAt[id], Date().timeIntervalSince(start) > TFAlarmBridge.sosLoopMaxSec {
        self.stopSosLoop(id: id) // battery safety cap
        return
      }
      fire()
    }
    RunLoop.main.add(timer, forMode: .common)
    sosTimers[id] = timer
  }

  private func stopSosLoop(id: Int) {
    sosTimers[id]?.invalidate()
    sosTimers[id] = nil
    sosStartedAt[id] = nil
  }

  private func cancel(id: Int) {
    stopSosLoop(id: id)
    let ids = identifiers(for: id)
    center.removePendingNotificationRequests(withIdentifiers: ids)
    center.removeDeliveredNotifications(withIdentifiers: ids)
  }

  private func cancelAll() {
    for id in Array(sosTimers.keys) {
      stopSosLoop(id: id)
    }
    let prefix = TFAlarmBridge.prefix
    center.getPendingNotificationRequests { [weak self] requests in
      let ids = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
      self?.center.removePendingNotificationRequests(withIdentifiers: ids)
    }
    center.getDeliveredNotifications { [weak self] notes in
      let ids = notes.map(\.request.identifier).filter { $0.hasPrefix(prefix) }
      self?.center.removeDeliveredNotifications(withIdentifiers: ids)
    }
  }

  // Show our alarms as banner + sound even while the app is in the foreground.
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if notification.request.identifier.hasPrefix(TFAlarmBridge.prefix) {
      completionHandler([.banner, .list, .sound])
      return
    }
    if let prev = previousDelegate,
       prev.responds(to: #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:withCompletionHandler:))) {
      prev.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: completionHandler)
    } else {
      completionHandler([])
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if response.notification.request.identifier.hasPrefix(TFAlarmBridge.prefix) {
      completionHandler()
      return
    }
    if let prev = previousDelegate,
       prev.responds(to: #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:didReceive:withCompletionHandler:))) {
      prev.userNotificationCenter?(center, didReceive: response, withCompletionHandler: completionHandler)
    } else {
      completionHandler()
    }
  }
}

// MARK: - BLE mesh (CoreBluetooth)

/// iOS cannot advertise Manufacturer Data, so an iPhone takes part in the mesh like this:
/// * RX from Android: scan and read Manufacturer Data 0xCAFE (first 24B) + 0xCAFF (rest),
///   exactly the chunking used by MeshNativeBridge.kt.
/// * TX: expose GATT service 0xCAFE with characteristic 0xCAFF (read + notify) holding the
///   latest 23B/27B frame, and advertise the service UUID.
/// * RX from another iPhone: discover the service UUID (no Manufacturer Data, connectable),
///   connect, read + subscribe to 0xCAFF.
final class TFBleMeshBridge: NSObject, CBCentralManagerDelegate, CBPeripheralManagerDelegate, CBPeripheralDelegate {
  static let serviceUUID = CBUUID(string: "0000CAFE-0000-1000-8000-00805F9B34FB")
  static let frameCharUUID = CBUUID(string: "0000CAFF-0000-1000-8000-00805F9B34FB")
  private static let mfgPrimary: UInt16 = 0xCAFE
  private static let mfgExt: UInt16 = 0xCAFF
  private static let legacyChunkLimit = 24
  private static let chunkPairWindow: TimeInterval = 1.5
  private static let maxGattPeers = 8
  private static let gattRetryAfter: TimeInterval = 5

  private struct ChunkAssembly {
    var part1: Data?
    var part1At: Date?
    var part2: Data?
    var part2At: Date?
  }

  private let methodChannel: FlutterMethodChannel
  private let rxChannel: FlutterEventChannel
  private let stateChannel: FlutterEventChannel
  private let rxHandler = TFEventSinkHandler()
  private let stateHandler = TFEventSinkHandler()

  private var central: CBCentralManager?
  private var peripheralManager: CBPeripheralManager?
  private var frameCharacteristic: CBMutableCharacteristic?
  private var serviceAdded = false

  private var wantScan = false
  private var wantAdvertise = false
  private var latestFrame: Data?
  private var pendingNotify = false
  private var lastEmittedState: Bool?

  private var assemblies: [UUID: ChunkAssembly] = [:]
  private var lastEmittedFrame: [UUID: Data] = [:]
  private var lastRssi: [UUID: Int] = [:]
  private var gattPeers: [UUID: CBPeripheral] = [:]
  private var gattLastAttempt: [UUID: Date] = [:]

  init(messenger: FlutterBinaryMessenger) {
    methodChannel = FlutterMethodChannel(name: "vn.trekkingflow/ble_mesh", binaryMessenger: messenger)
    rxChannel = FlutterEventChannel(name: "vn.trekkingflow/ble_mesh_rx", binaryMessenger: messenger)
    stateChannel = FlutterEventChannel(name: "vn.trekkingflow/ble_mesh_state", binaryMessenger: messenger)
    super.init()

    rxChannel.setStreamHandler(rxHandler)
    stateChannel.setStreamHandler(stateHandler)
    stateHandler.listenCallback = { [weak self] in
      guard let self = self else { return }
      self.ensureManagers()
      self.emitStateIfKnown(force: true)
    }

    methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }

    let nc = NotificationCenter.default
    nc.addObserver(self, selector: #selector(appStateChanged), name: UIApplication.didEnterBackgroundNotification, object: nil)
    nc.addObserver(self, selector: #selector(appStateChanged), name: UIApplication.willEnterForegroundNotification, object: nil)
  }

  // Lazily created: instantiating CoreBluetooth managers shows the Bluetooth permission prompt,
  // which should only happen once the user picks the BLE mesh mode.
  private func ensureManagers() {
    if central == nil {
      central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }
    if peripheralManager == nil {
      peripheralManager = CBPeripheralManager(delegate: self, queue: nil, options: nil)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "startScan":
      ensureManagers()
      wantScan = true
      switch central?.state ?? .unknown {
      case .poweredOn:
        beginScan()
        result(true)
      case .unknown, .resetting:
        result(true) // scanning starts automatically once the radio reports poweredOn
      case .unauthorized:
        wantScan = false
        result(FlutterError(code: "NO_PERM", message: "Bluetooth permission denied", details: nil))
      default:
        result(FlutterError(code: "BT_OFF", message: "Bluetooth is disabled or unavailable", details: nil))
      }

    case "stopScan":
      wantScan = false
      central?.stopScan()
      disconnectAllPeers()
      result(nil)

    case "advertiseFrame":
      guard let typed = args["frame"] as? FlutterStandardTypedData, !typed.data.isEmpty else {
        result(FlutterError(code: "ARG_ERROR", message: "Missing frame bytes", details: nil))
        return
      }
      ensureManagers()
      latestFrame = typed.data
      wantAdvertise = true
      switch peripheralManager?.state ?? .unknown {
      case .poweredOn:
        startAdvertisingIfNeeded()
        pushLatestFrameToSubscribers()
        result(true)
      case .unknown, .resetting:
        result(true)
      case .unauthorized:
        result(FlutterError(code: "NO_PERM", message: "Bluetooth permission denied", details: nil))
      default:
        result(FlutterError(code: "BT_OFF", message: "Bluetooth is disabled or unavailable", details: nil))
      }

    case "stopAdvertise":
      // BleTransport calls stopAdvertise after every 1.2 s TX window. On iOS other phones need
      // time to connect & read the GATT frame, so we keep advertising while the mesh runs and
      // only stop when scanning was stopped too (BleTransport.stop()).
      if !wantScan {
        wantAdvertise = false
        peripheralManager?.stopAdvertising()
      }
      result(nil)

    case "isBluetoothEnabled":
      result(central?.state == .poweredOn)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: State

  private func emitStateIfKnown(force: Bool = false) {
    guard let state = central?.state, state != .unknown, state != .resetting else { return }
    let enabled = state == .poweredOn
    if force || lastEmittedState != enabled {
      lastEmittedState = enabled
      stateHandler.send(["enabled": enabled])
    }
  }

  @objc private func appStateChanged() {
    guard wantScan, central?.state == .poweredOn else { return }
    central?.stopScan()
    beginScan()
  }

  // MARK: Central (RX)

  private func beginScan() {
    guard let central = central, central.state == .poweredOn else { return }
    let inForeground = UIApplication.shared.applicationState != .background
    // Foreground: scan everything so Android Manufacturer-Data frames are visible.
    // Background: iOS only delivers results for explicitly listed service UUIDs.
    central.scanForPeripherals(
      withServices: inForeground ? nil : [TFBleMeshBridge.serviceUUID],
      options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
    )
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    emitStateIfKnown()
    if central.state == .poweredOn {
      if wantScan { beginScan() }
    } else {
      disconnectAllPeers()
      assemblies.removeAll()
    }
  }

  func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi RSSI: NSNumber
  ) {
    let rssi = RSSI.intValue == 127 ? -100 : RSSI.intValue
    let id = peripheral.identifier
    lastRssi[id] = rssi

    if let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, mfg.count >= 2 {
      let bytes = [UInt8](mfg)
      let company = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8) // little-endian company id
      let payload = Data(bytes[2...])
      if company == TFBleMeshBridge.mfgPrimary {
        handlePrimaryChunk(payload, from: id, rssi: rssi)
        return
      }
      if company == TFBleMeshBridge.mfgExt {
        handleExtChunk(payload, from: id, rssi: rssi)
        return
      }
    }

    // Another iPhone running Trekking Flow: service UUID, no Manufacturer Data, connectable.
    let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
    let overflow = advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? []
    let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? false
    if connectable && (services.contains(TFBleMeshBridge.serviceUUID) || overflow.contains(TFBleMeshBridge.serviceUUID)) {
      connectForFrames(peripheral)
    }
  }

  private func handlePrimaryChunk(_ part1: Data, from id: UUID, rssi: Int) {
    // 23B position frames fit entirely in the primary chunk.
    if part1.count < TFBleMeshBridge.legacyChunkLimit {
      emitFrame(part1, from: id, rssi: rssi)
      return
    }
    var asm = assemblies[id] ?? ChunkAssembly()
    if let part2 = asm.part2, let at = asm.part2At, Date().timeIntervalSince(at) < TFBleMeshBridge.chunkPairWindow {
      emitFrame(part1 + part2, from: id, rssi: rssi)
      asm.part2 = nil
      asm.part2At = nil
    }
    asm.part1 = part1
    asm.part1At = Date()
    assemblies[id] = asm
  }

  private func handleExtChunk(_ part2: Data, from id: UUID, rssi: Int) {
    var asm = assemblies[id] ?? ChunkAssembly()
    if let part1 = asm.part1, let at = asm.part1At, Date().timeIntervalSince(at) < TFBleMeshBridge.chunkPairWindow {
      emitFrame(part1 + part2, from: id, rssi: rssi)
    }
    asm.part2 = part2
    asm.part2At = Date()
    assemblies[id] = asm
  }

  /// Advertisements repeat ~10x per second: forward each distinct frame once per sender.
  private func emitFrame(_ frame: Data, from id: UUID, rssi: Int) {
    if lastEmittedFrame[id] == frame { return }
    lastEmittedFrame[id] = frame
    rxHandler.send(["frame": FlutterStandardTypedData(bytes: frame), "rssi": rssi])
  }

  private func connectForFrames(_ peripheral: CBPeripheral) {
    let id = peripheral.identifier
    guard gattPeers[id] == nil, gattPeers.count < TFBleMeshBridge.maxGattPeers else { return }
    if let last = gattLastAttempt[id], Date().timeIntervalSince(last) < TFBleMeshBridge.gattRetryAfter { return }
    gattLastAttempt[id] = Date()
    gattPeers[id] = peripheral // CoreBluetooth requires a strong reference while connecting
    peripheral.delegate = self
    central?.connect(peripheral, options: nil)
  }

  private func disconnectAllPeers() {
    for peer in gattPeers.values {
      central?.cancelPeripheralConnection(peer)
    }
    gattPeers.removeAll()
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    peripheral.discoverServices([TFBleMeshBridge.serviceUUID])
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    gattPeers[peripheral.identifier] = nil
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    gattPeers[peripheral.identifier] = nil
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    guard error == nil,
          let service = peripheral.services?.first(where: { $0.uuid == TFBleMeshBridge.serviceUUID }) else {
      central?.cancelPeripheralConnection(peripheral)
      return
    }
    peripheral.discoverCharacteristics([TFBleMeshBridge.frameCharUUID], for: service)
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    guard error == nil,
          let ch = service.characteristics?.first(where: { $0.uuid == TFBleMeshBridge.frameCharUUID }) else {
      central?.cancelPeripheralConnection(peripheral)
      return
    }
    peripheral.readValue(for: ch)
    if ch.properties.contains(.notify) {
      peripheral.setNotifyValue(true, for: ch)
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    guard error == nil, characteristic.uuid == TFBleMeshBridge.frameCharUUID,
          let value = characteristic.value, !value.isEmpty else { return }
    let rssi = lastRssi[peripheral.identifier] ?? -70
    emitFrame(value, from: peripheral.identifier, rssi: rssi)
  }

  // MARK: Peripheral (TX)

  func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
    if peripheral.state == .poweredOn {
      addServiceIfNeeded()
      if wantAdvertise { startAdvertisingIfNeeded() }
    } else {
      serviceAdded = false
      frameCharacteristic = nil
    }
  }

  private func addServiceIfNeeded() {
    guard let pm = peripheralManager, pm.state == .poweredOn, !serviceAdded else { return }
    // value = nil => dynamic value served from didReceiveRead / pushed via notify.
    let ch = CBMutableCharacteristic(
      type: TFBleMeshBridge.frameCharUUID,
      properties: [.read, .notify],
      value: nil,
      permissions: [.readable]
    )
    let service = CBMutableService(type: TFBleMeshBridge.serviceUUID, primary: true)
    service.characteristics = [ch]
    frameCharacteristic = ch
    serviceAdded = true
    pm.add(service)
  }

  private func startAdvertisingIfNeeded() {
    guard let pm = peripheralManager, pm.state == .poweredOn else { return }
    addServiceIfNeeded()
    if !pm.isAdvertising {
      pm.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [TFBleMeshBridge.serviceUUID]])
    }
  }

  func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
    if error != nil {
      serviceAdded = false
      frameCharacteristic = nil
    }
  }

  private func pushLatestFrameToSubscribers() {
    guard let pm = peripheralManager, let ch = frameCharacteristic, let frame = latestFrame else { return }
    pendingNotify = !pm.updateValue(frame, for: ch, onSubscribedCentrals: nil)
  }

  func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
    if pendingNotify { pushLatestFrameToSubscribers() }
  }

  func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
    pushLatestFrameToSubscribers()
  }

  func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
    guard request.characteristic.uuid == TFBleMeshBridge.frameCharUUID else {
      peripheral.respond(to: request, withResult: .attributeNotFound)
      return
    }
    let frame = latestFrame ?? Data()
    guard request.offset <= frame.count else {
      peripheral.respond(to: request, withResult: .invalidOffset)
      return
    }
    request.value = frame.subdata(in: request.offset..<frame.count)
    peripheral.respond(to: request, withResult: .success)
  }
}
