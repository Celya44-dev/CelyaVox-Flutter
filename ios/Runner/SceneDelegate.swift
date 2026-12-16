import Flutter
import UIKit
import AVFoundation
import UserNotifications
import Network

class SceneDelegate: FlutterSceneDelegate {
  // Store handler and channel to prevent garbage collection
  private var voipHandler: VoipChannelHandler?
  private var voipChannel: FlutterMethodChannel?
  private var voipEventSink: FlutterEventSink?
  private var healthChannel: FlutterMethodChannel?
  private let healthHandler = HealthChannelHandler()

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    print("[SceneDelegate] scene:willConnectTo called")
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    
    // Register VoIP channel once the scene is ready
    print("[SceneDelegate] Scheduling registerVoipChannel at +0.5s...")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
      self.registerVoipChannel()
      self.registerVoipEventChannel()
    }

    // App lancée par un rappel depuis le journal des appels / CarPlay.
    for activity in connectionOptions.userActivities {
      _ = CallKitManager.shared.handleStartCallActivity(activity)
    }
  }

  /// Rappel depuis le journal des appels de l'iPhone ou CarPlay (INStartCallIntent),
  /// app déjà lancée.
  override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if CallKitManager.shared.handleStartCallActivity(userActivity) {
      return
    }
    super.scene(scene, continue: userActivity)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    print("[SceneDelegate] sceneDidBecomeActive")
    super.sceneDidBecomeActive(scene)
  }

  private func registerVoipChannel() {
    print("[SceneDelegate.registerVoipChannel] Attempting to register voip_engine channel...")
    
    guard let window = self.window,
          let controller = window.rootViewController as? FlutterViewController else {
      print("[SceneDelegate.registerVoipChannel] ❌ Failed: window or FlutterViewController not found")
      print("[SceneDelegate.registerVoipChannel] window: \(self.window)")
      print("[SceneDelegate.registerVoipChannel] rootViewController: \(self.window?.rootViewController)")
      return
    }

    print("[SceneDelegate.registerVoipChannel] ✅ window and FlutterViewController found!")
    print("[SceneDelegate.registerVoipChannel] Creating voip_engine MethodChannel...")
    
    let channel = FlutterMethodChannel(name: "voip_engine", binaryMessenger: controller.binaryMessenger)
    self.voipChannel = channel
    self.voipHandler = VoipChannelHandler()
    
    channel.setMethodCallHandler { [weak self] call, result in
      print("[SceneDelegate.voipChannel] Method called: \(call.method)")
      self?.voipHandler?.handle(call, result: result)
    }
    
    print("[SceneDelegate.registerVoipChannel] ✅ VoIP channel 'voip_engine' registered successfully")

    // Écran « État de l'application » (valeurs brutes, rien n'est envoyé au serveur).
    let health = FlutterMethodChannel(name: "celyavox/health", binaryMessenger: controller.binaryMessenger)
    health.setMethodCallHandler { [weak self] call, result in
      self?.healthHandler.handle(call, result: result)
    }
    self.healthChannel = health
  }

  private func registerVoipEventChannel() {
    print("[SceneDelegate.registerVoipEventChannel] Attempting to register voip_events EventChannel...")
    
    guard let window = self.window,
          let controller = window.rootViewController as? FlutterViewController else {
      print("[SceneDelegate.registerVoipEventChannel] ❌ Failed: window or FlutterViewController not found")
      return
    }

    print("[SceneDelegate.registerVoipEventChannel] Creating voip_events EventChannel...")
    
    let eventChannel = FlutterEventChannel(name: "voip_events", binaryMessenger: controller.binaryMessenger)
    let streamHandler = VoipEventStreamHandler()
    self.voipEventSink = streamHandler.eventSink
    
    eventChannel.setStreamHandler(streamHandler)
    
    print("[SceneDelegate.registerVoipEventChannel] ✅ VoIP events channel 'voip_events' registered successfully")
    
    // Also register camera permission channel
    self.registerCameraPermissionChannel(controller: controller)
    
    // Also register microphone permission channel
    self.registerMicrophonePermissionChannel(controller: controller)
  }
  
  private func registerMicrophonePermissionChannel(controller: FlutterViewController) {
    print("[SceneDelegate.registerMicrophonePermissionChannel] Registering microphone permission channel...")
    
    let methodChannel = FlutterMethodChannel(
      name: "com.celyavox/microphone_permission",
      binaryMessenger: controller.binaryMessenger
    )
    
    methodChannel.setMethodCallHandler { call, result in
      print("[SceneDelegate.microphonePermissionChannel] Method called: \(call.method)")
      
      if call.method == "requestMicrophonePermission" {
        self.requestMicrophonePermissionNative(result: result)
      } else if call.method == "getMicrophonePermissionStatus" {
        self.getMicrophonePermissionStatusNative(result: result)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    
    print("[SceneDelegate.registerMicrophonePermissionChannel] ✅ Microphone permission channel registered")
  }
  
  private func requestMicrophonePermissionNative(result: @escaping FlutterResult) {
    print("[SceneDelegate.requestMicrophonePermissionNative] Requesting microphone permission...")
    
    AVAudioSession.sharedInstance().requestRecordPermission { granted in
      print("[SceneDelegate.requestMicrophonePermissionNative] Microphone permission result: \(granted)")
      result(granted)
    }
  }
  
  private func getMicrophonePermissionStatusNative(result: @escaping FlutterResult) {
    print("[SceneDelegate.getMicrophonePermissionStatusNative] Checking microphone permission status...")
    
    let status = AVAudioSession.sharedInstance().recordPermission
    print("[SceneDelegate.getMicrophonePermissionStatusNative] Status: \(status.rawValue)")
    
    let statusString: String
    switch status {
    case .granted:
      statusString = "granted"
    case .denied:
      statusString = "denied"
    case .undetermined:
      statusString = "undetermined"
    @unknown default:
      statusString = "unknown"
    }
    
    result(statusString)
  }
  
  private func registerCameraPermissionChannel(controller: FlutterViewController) {
    print("[SceneDelegate.registerCameraPermissionChannel] Registering camera permission channel...")
    
    let methodChannel = FlutterMethodChannel(
      name: "com.celyavox/camera_permission",
      binaryMessenger: controller.binaryMessenger
    )
    
    methodChannel.setMethodCallHandler { call, result in
      print("[SceneDelegate.cameraPermissionChannel] Method called: \(call.method)")
      
      if call.method == "requestCameraPermission" {
        self.requestCameraPermissionNative(result: result)
      } else if call.method == "getCameraPermissionStatus" {
        self.getCameraPermissionStatusNative(result: result)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    
    print("[SceneDelegate.registerCameraPermissionChannel] ✅ Camera permission channel registered")
  }
  
  private func requestCameraPermissionNative(result: @escaping FlutterResult) {
    print("[SceneDelegate.requestCameraPermissionNative] Requesting camera permission...")
    
    AVCaptureDevice.requestAccess(for: .video) { granted in
      print("[SceneDelegate.requestCameraPermissionNative] Camera permission result: \(granted)")
      result(granted)
    }
  }
  
  private func getCameraPermissionStatusNative(result: @escaping FlutterResult) {
    print("[SceneDelegate.getCameraPermissionStatusNative] Checking camera permission status...")
    
    let status = AVCaptureDevice.authorizationStatus(for: .video)
    print("[SceneDelegate.getCameraPermissionStatusNative] Status: \(status.rawValue)")
    
    let statusString: String
    switch status {
    case .authorized:
      statusString = "authorized"
    case .denied:
      statusString = "denied"
    case .restricted:
      statusString = "restricted"
    case .notDetermined:
      statusString = "notDetermined"
    @unknown default:
      statusString = "unknown"
    }
    
    result(statusString)
  }
}

// MARK: - VoIP Event Stream Handler
class VoipEventStreamHandler: NSObject, FlutterStreamHandler {
  var eventSink: FlutterEventSink?
  
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    print("[VoipEventStreamHandler] onListen called")
    self.eventSink = events
    // Les évènements natifs (enregistrement, appels, jeton VoIP) passent par VoipEventBridge.
    VoipEventBridge.shared.setSink(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    print("[VoipEventStreamHandler] onCancel called")
    self.eventSink = nil
    VoipEventBridge.shared.setSink(nil)
    return nil
  }
  
  func sendEvent(_ event: [String: Any]) {
    guard let sink = eventSink else {
      print("[VoipEventStreamHandler] ⚠️ No event sink available")
      return
    }
    print("[VoipEventStreamHandler] Sending event: \(event)")
    sink(event)
  }
}

// MARK: - Camera Permission Handler (Native)
class CameraPermissionHandler: NSObject, FlutterStreamHandler {
  static let channelName = "com.celyavox/camera_permission"
  var eventSink: FlutterEventSink?
  
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    return nil
  }
  
  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    return nil
  }
}

// MARK: - Health Channel Handler ("celyavox/health")
/// Valeurs brutes pour l'écran « État de l'application ». Les règles vert/orange/rouge
/// sont appliquées côté Flutter. Rien n'est envoyé au serveur.
final class HealthChannelHandler {
  private let monitorQueue = DispatchQueue(label: "fr.celya.celyavox.health")

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getHealthSnapshot":
      snapshot(result: result)
    case "getCallQualityHistory":
      result(CallQualityStore.list())
    case "forceRegister":
      result(PJSIPEngine.shared.forceRegister())
    case "openHealthSetting":
      let action = (call.arguments as? [String: Any])?["action"] as? String ?? ""
      openSetting(action: action, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func snapshot(result: @escaping FlutterResult) {
    let group = DispatchGroup()
    var notifications = "unknown"
    var network: [String: Any] = ["transport": "unknown"]

    group.enter()
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      switch settings.authorizationStatus {
      case .authorized: notifications = "authorized"
      case .denied: notifications = "denied"
      case .notDetermined: notifications = "not_determined"
      case .provisional: notifications = "provisional"
      case .ephemeral: notifications = "ephemeral"
      @unknown default: notifications = "unknown"
      }
      group.leave()
    }

    group.enter()
    let monitor = NWPathMonitor()
    var answered = false
    monitor.pathUpdateHandler = { path in
      // Seul le premier état nous intéresse (appelé sur monitorQueue, série).
      guard !answered else { return }
      answered = true
      let transport: String
      if path.status != .satisfied {
        transport = "none"
      } else if path.usesInterfaceType(.wifi) {
        transport = "wifi"
      } else if path.usesInterfaceType(.cellular) {
        transport = "cellular"
      } else if path.usesInterfaceType(.wiredEthernet) {
        transport = "ethernet"
      } else {
        transport = "other"
      }
      network = [
        "transport": transport,
        "validated": path.status == .satisfied,
        "vpn": path.usesInterfaceType(.other),
        "dataSaver": path.isConstrained,
        "expensive": path.isExpensive,
      ]
      monitor.cancel()
      group.leave()
    }
    monitor.start(queue: monitorQueue)

    group.notify(queue: .main) {
      let info = Bundle.main.infoDictionary ?? [:]
      let token = UserDefaults.standard.string(forKey: AppDelegate.voipTokenKey) ?? ""
      let mic: String
      switch AVAudioSession.sharedInstance().recordPermission {
      case .granted: mic = "granted"
      case .denied: mic = "denied"
      case .undetermined: mic = "undetermined"
      @unknown default: mic = "unknown"
      }
      result([
        "platform": "ios",
        "device": [
          "manufacturer": "Apple",
          "model": HealthChannelHandler.machineName(),
          "osVersion": UIDevice.current.systemVersion,
          "appVersion": info["CFBundleShortVersionString"] as? String ?? "",
          "appBuild": info["CFBundleVersion"] as? String ?? "",
        ],
        "reception": [
          "pushTokenPresent": !token.isEmpty,
          "notificationStatus": notifications,
        ],
        "audio": [
          "micStatus": mic,
        ],
        "network": network,
      ])
    }
  }

  private func openSetting(action: String, result: @escaping FlutterResult) {
    var urlString = UIApplication.openSettingsURLString
    if action == "notifications", #available(iOS 16.0, *) {
      urlString = UIApplication.openNotificationSettingsURLString
    }
    guard let url = URL(string: urlString) else {
      result(false)
      return
    }
    UIApplication.shared.open(url, options: [:]) { ok in
      result(ok)
    }
  }

  /// Identifiant du modèle (ex. "iPhone15,2").
  static func machineName() -> String {
    var systemInfo = utsname()
    uname(&systemInfo)
    let mirror = Mirror(reflecting: systemInfo.machine)
    return mirror.children.reduce("") { acc, element in
      guard let value = element.value as? Int8, value != 0 else { return acc }
      return acc + String(UnicodeScalar(UInt8(value)))
    }
  }
}
