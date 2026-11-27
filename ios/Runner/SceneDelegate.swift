import Flutter
import UIKit
import AVFoundation

class SceneDelegate: FlutterSceneDelegate {
  // Store handler and channel to prevent garbage collection
  private var voipHandler: VoipChannelHandler?
  private var voipChannel: FlutterMethodChannel?
  private var voipEventSink: FlutterEventSink?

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
