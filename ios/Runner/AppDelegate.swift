import UIKit
import Flutter
import PushKit
import AVFoundation
import CallKit
import Foundation
import Security

@main
class AppDelegate: FlutterAppDelegate, PKPushRegistryDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    print("[AppDelegate] ===== APPLICATION LAUNCH START =====")
    print("[AppDelegate] Calling super.application()...")
    let result = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    print("[AppDelegate] super.application() returned: \(result)")
    
    // Explicitly register all plugins
    print("[AppDelegate] ===== PLUGIN REGISTRATION =====")
    print("[AppDelegate] About to call GeneratedPluginRegistrant.register(with: self)...")
    do {
      GeneratedPluginRegistrant.register(with: self)
      print("[AppDelegate] ✅ GeneratedPluginRegistrant.register() completed successfully")
    } catch {
      print("[AppDelegate] ❌ GeneratedPluginRegistrant.register() threw error: \(error)")
    }
    print("[AppDelegate] ===== PLUGIN REGISTRATION END =====")
    
    // Notifications d'appel manqué : délégué en place dès le lancement (appui qui ouvre l'app).
    MissedCallNotifier.shared.attach()

    // Secrets du provisioning lisibles téléphone verrouillé (réveil par push VoIP).
    ProvisioningManagerStub.shared.migrateKeychainAccessibility()
    NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { _ in
      ProvisioningManagerStub.shared.migrateKeychainAccessibility()
      // Autorisation des notifications demandée app au premier plan (une seule fois).
      MissedCallNotifier.shared.requestAuthorizationIfNeeded()
    }

    // VoIP Push : à configurer dès le lancement, car quand l'app est lancée par un push,
    // iOS délivre ce push dès que le registre a un délégué.
    setupVoIPPush()

    print("[AppDelegate] ===== APPLICATION LAUNCH END =====")
    return result
  }

  /// Rappel depuis le journal des appels / CarPlay (INStartCallIntent) quand iOS le
  /// transmet à l'app et non à sa scène (ex. app lancée en arrière-plan).
  override func application(
    _ application: UIApplication,
    continue userActivity: NSUserActivity,
    restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void
  ) -> Bool {
    if CallKitManager.shared.handleStartCallActivity(userActivity) {
      return true
    }
    return super.application(application, continue: userActivity, restorationHandler: restorationHandler)
  }

  /// Doit rester référencé : un PKPushRegistry libéré ne délivre plus aucun push.
  private var voipRegistry: PKPushRegistry?

  /// Clé UserDefaults du jeton VoIP (lu par getFcmToken côté Flutter).
  static let voipTokenKey = "voip_push_token"

  private func setupVoIPPush() {
    print("[AppDelegate.setupVoIPPush] Setting up VoIP Push...")
    let registry = PKPushRegistry(queue: .main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    voipRegistry = registry
    print("[AppDelegate.setupVoIPPush] VoIP Push registry configured")
  }

  public func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
    guard type == .voIP else { return }
    let token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
    print("[AppDelegate.pushRegistry] VoIP Push token updated (\(token.count) chars)")
    UserDefaults.standard.set(token, forKey: AppDelegate.voipTokenKey)
    // Même évènement que le jeton FCM Android : FcmTokenSync l'envoie au serveur.
    VoipEventBridge.shared.emit([
      "type": "fcm_token",
      "token": token,
      "updatedAt": Int(Date().timeIntervalSince1970 * 1000),
    ])
  }

  public func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    guard type == .voIP else { return }
    print("[AppDelegate.pushRegistry] VoIP Push token invalidated")
    UserDefaults.standard.removeObject(forKey: AppDelegate.voipTokenKey)
  }

  public func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
    guard type == .voIP else {
      print("[AppDelegate.pushRegistry] Non-VoIP push received, ignoring")
      completion()
      return
    }

    // Même format que le push FCM Android : { "type": "incoming_call", "callId": ..., "callerId": ... }
    let data = payload.dictionaryPayload
    let pushType = data["type"] as? String ?? "unknown"
    // "callId" = identifiant du SERVEUR, recopié dans l'en-tête X-Push-Call-Id de l'INVITE.
    let pushCallId = (data["callId"] as? String) ?? (data["callId"].map { "\($0)" } ?? "")
    let callerId = data["callerId"] as? String ?? ""
    print("[AppDelegate.pushRegistry] VoIP push received: type=\(pushType) pushCallId=\(pushCallId) callerId=\(callerId)")

    // iOS 13+ : chaque push VoIP DOIT être signalé à CallKit immédiatement,
    // sinon iOS tue l'app et finit par ne plus lui délivrer de push.
    CallKitManager.shared.reportIncomingCallFromPush(
      pushCallId: pushCallId, callerId: callerId, completion: completion)

    // S'enregistre pour recevoir l'INVITE ; unregister automatique une fois l'appel terminé.
    PJSIPEngine.shared.registerForIncomingPush()
  }
}

// MARK: - VoIP Channel Handler
class VoipChannelHandler {
  private let sipManager: SipAccountManager
  
  init() {
    self.sipManager = SipAccountManager.shared
  }
  
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      self.handleVoipMethod(call, result: result)
    }
  }
  
  private func handleVoipMethod(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    do {
      switch call.method {
      case "init":
        try handleInit(result: result)
      case "register":
        try handleRegister(call, result: result)
      case "registerProvisioned":
        try handleRegisterProvisioned(result: result)
      case "unregister":
        try handleUnregister(result: result)
      case "makeCall":
        try handleMakeCall(call, result: result)
      case "acceptCall":
        try handleAcceptCall(call, result: result)
      case "hangupCall":
        try handleHangupCall(call, result: result)
      case "sendDtmf":
        try handleSendDtmf(call, result: result)
      case "setSpeakerphone":
        try handleSetSpeakerphone(call, result: result)
      case "setBluetooth":
        try handleSetBluetooth(call, result: result)
      case "isBluetoothAvailable":
        try handleIsBluetoothAvailable(result: result)
      case "setMuted":
        try handleSetMuted(call, result: result)
      case "refreshAudio":
        try handleRefreshAudio(result: result)
      case "startInAppRinging":
        try handleStartInAppRinging(call, result: result)
      case "stopInAppRinging":
        try handleStopInAppRinging(result: result)
      case "getFcmToken":
        try handleGetFcmToken(result: result)
      case "canDrawOverlays":
        result(true)
      case "openOverlaySettings":
        result(nil)
      case "subscribePresence":
        try handleSubscribePresence(call, result: result)
      case "unsubscribePresence":
        try handleUnsubscribePresence(call, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    } catch let error as NSError {
      result(FlutterError(code: "voip_error", message: "VoIP operation failed: \(error.localizedDescription)", details: nil))
    } catch {
      result(FlutterError(code: "voip_error", message: "VoIP operation failed: \(error)", details: nil))
    }
  }
  
  private func handleInit(result: @escaping FlutterResult) throws {
    try sipManager.initializeIfNeeded()
    result(nil)
  }
  
  private func handleRegister(_ call: FlutterMethodCall, result: @escaping FlutterResult) throws {
    guard let args = call.arguments as? [String: Any],
          let username = args["username"] as? String,
          let password = args["password"] as? String,
          let domain = args["domain"] as? String,
          let proxy = args["proxy"] as? String else {
      throw NSError(domain: "voip", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing required parameters"])
    }
    let config = SipAccountConfig(username: username, password: password, domain: domain, wssPort: 443)
    try sipManager.configureAccount(config: config)
    result(nil)
  }
  
  private func handleRegisterProvisioned(result: @escaping FlutterResult) throws {
    print("[handleRegisterProvisioned] ===== START =====")
    let provisioning = ProvisioningManagerStub.shared
    
    print("[handleRegisterProvisioned] Fetching username...")
    guard let username = provisioning.getUsername() else {
      print("[handleRegisterProvisioned] ❌ username is nil")
      throw NSError(domain: "voip", code: -1, userInfo: [NSLocalizedDescriptionKey: "No provisioning data available (username)"])
    }
    print("[handleRegisterProvisioned] ✓ username: \(username)")
    
    print("[handleRegisterProvisioned] Fetching password...")
    guard let password = provisioning.getPassword() else {
      print("[handleRegisterProvisioned] ❌ password is nil")
      throw NSError(domain: "voip", code: -1, userInfo: [NSLocalizedDescriptionKey: "No provisioning data available (password)"])
    }
    print("[handleRegisterProvisioned] ✓ password: ****")
    
    print("[handleRegisterProvisioned] Fetching domain...")
    guard let domain = provisioning.getDomain() else {
      print("[handleRegisterProvisioned] ❌ domain is nil")
      throw NSError(domain: "voip", code: -1, userInfo: [NSLocalizedDescriptionKey: "No provisioning data available (domain)"])
    }
    print("[handleRegisterProvisioned] ✓ domain: \(domain)")
    
    print("[handleRegisterProvisioned] Fetching proxy...")
    guard let proxy = provisioning.getProxy() else {
      print("[handleRegisterProvisioned] ⚠️ proxy is nil (optional)")
      print("[handleRegisterProvisioned] Creating SipAccountConfig without proxy")
      let config = SipAccountConfig(username: username, password: password, domain: domain, wssPort: 443)
      try sipManager.configureAccount(config: config)
      print("[handleRegisterProvisioned] ===== SUCCESS =====")
      result(nil)
      return
    }
    print("[handleRegisterProvisioned] ✓ proxy: \(proxy)")
    
    let config = SipAccountConfig(username: username, password: password, domain: domain, wssPort: 443)
    try sipManager.configureAccount(config: config)
    print("[handleRegisterProvisioned] ===== SUCCESS =====")
    result(nil)
  }
  
  private func handleUnregister(result: @escaping FlutterResult) throws {
    try sipManager.unregister()
    result(nil)
  }
  
  private func handleMakeCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) throws {
    guard let args = call.arguments as? [String: Any],
          let callee = args["callee"] as? String else {
      throw NSError(domain: "voip", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing callee"])
    }
    let callId = try sipManager.makeCall(to: callee)
    result(callId)
  }
  
  private func handleAcceptCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) throws {
    guard let args = call.arguments as? [String: Any],
          let callId = args["callId"] as? String else {
      throw NSError(domain: "voip", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing callId"])
    }
    try sipManager.acceptCall(callId: callId)
    result(nil)
  }
  
  private func handleHangupCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) throws {
    guard let args = call.arguments as? [String: Any],
          let callId = args["callId"] as? String else {
      throw NSError(domain: "voip", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing callId"])
    }
    try sipManager.hangupCall(callId: callId)
    result(nil)
  }
  
  private func handleSendDtmf(_ call: FlutterMethodCall, result: @escaping FlutterResult) throws {
    guard let args = call.arguments as? [String: Any],
          let callId = args["callId"] as? String,
          let digits = args["digits"] as? String else {
      throw NSError(domain: "voip", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing callId or digits"])
    }
    try sipManager.sendDtmf(callId: callId, digits: digits)
    result(nil)
  }
  
  private func handleSetSpeakerphone(_ call: FlutterMethodCall, result: @escaping FlutterResult) throws {
    guard let args = call.arguments as? [String: Any],
          let enabled = args["enabled"] as? Bool else {
      throw NSError(domain: "voip", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing enabled parameter"])
    }
    try sipManager.setSpeakerphone(enabled: enabled)
    result(nil)
  }
  
  private func handleSetBluetooth(_ call: FlutterMethodCall, result: @escaping FlutterResult) throws {
    guard let args = call.arguments as? [String: Any],
          let enabled = args["enabled"] as? Bool else {
      throw NSError(domain: "voip", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing enabled parameter"])
    }
    try sipManager.setBluetooth(enabled: enabled)
    result(nil)
  }
  
  private func handleIsBluetoothAvailable(result: @escaping FlutterResult) throws {
    let available = try sipManager.isBluetoothAvailable()
    result(available)
  }
  
  private func handleSetMuted(_ call: FlutterMethodCall, result: @escaping FlutterResult) throws {
    // Flutter envoie "enabled" (voir lib/voip/voip_engine.dart) ; "muted" gardé par compatibilité.
    guard let args = call.arguments as? [String: Any],
          let muted = (args["enabled"] as? Bool) ?? (args["muted"] as? Bool) else {
      throw NSError(domain: "voip", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing muted parameter"])
    }
    try sipManager.setMuted(muted: muted)
    result(nil)
  }
  
  private func handleRefreshAudio(result: @escaping FlutterResult) throws {
    try sipManager.refreshAudio()
    result(nil)
  }
  
  private func handleStartInAppRinging(_ call: FlutterMethodCall, result: @escaping FlutterResult) throws {
    result(nil)
  }
  
  private func handleStopInAppRinging(result: @escaping FlutterResult) throws {
    result(nil)
  }
  
  private func handleGetFcmToken(result: @escaping FlutterResult) throws {
    // Sur iOS, c'est le jeton PushKit (VoIP) qui sert à réveiller l'app.
    result(UserDefaults.standard.string(forKey: AppDelegate.voipTokenKey))
  }
  
  private func handleSubscribePresence(_ call: FlutterMethodCall, result: @escaping FlutterResult) throws {
    result(nil)
  }
  
  private func handleUnsubscribePresence(_ call: FlutterMethodCall, result: @escaping FlutterResult) throws {
    result(nil)
  }
}

// MARK: - SIP Account Manager
class SipAccountManager {
  static let shared = SipAccountManager()
  private let pjsipEngine = PJSIPEngine.shared
  
  func initializeIfNeeded() throws {
    print("[SipAccountManager] Initializing PJSIP Engine...")
    let success = pjsipEngine.initializeEngine()
    if !success {
      throw NSError(domain: "SipAccountManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to initialize PJSIP"])
    }
  }
  
  func configureAccount(config: SipAccountConfig) throws {
    print("[SipAccountManager] Configuring account: \(config.username)@\(config.domain)")
    
    // Initialize engine if needed
    try initializeIfNeeded()
    
    // Register the account
    let success = pjsipEngine.register(
      username: config.username,
      password: config.password,
      domain: config.domain,
      proxy: ""
    )
    
    if !success {
      throw NSError(domain: "SipAccountManager", code: -2, userInfo: [NSLocalizedDescriptionKey: "Failed to register SIP account"])
    }
    
    print("[SipAccountManager] ✓ Account configured and registered")
  }
  
  func unregister() throws {
    print("[SipAccountManager] Unregistering...")
    let success = pjsipEngine.unregister()
    if !success {
      throw NSError(domain: "SipAccountManager", code: -3, userInfo: [NSLocalizedDescriptionKey: "Failed to unregister"])
    }
  }
  
  func makeCall(to callee: String) throws -> String {
    print("[SipAccountManager] Making call to: \(callee)")
    let callId = pjsipEngine.makeCall(to: callee)
    if callId == "-1" {
      throw NSError(domain: "SipAccountManager", code: -4, userInfo: [NSLocalizedDescriptionKey: "Failed to make call"])
    }
    return callId
  }
  
  func acceptCall(callId: String) throws {
    print("[SipAccountManager] Accepting call: \(callId)")
    let success = pjsipEngine.acceptCall(callId: callId)
    if !success {
      throw NSError(domain: "SipAccountManager", code: -5, userInfo: [NSLocalizedDescriptionKey: "Failed to accept call"])
    }
  }
  
  func hangupCall(callId: String) throws {
    print("[SipAccountManager] Hanging up call: \(callId)")
    let success = pjsipEngine.hangupCall(callId: callId)
    if !success {
      throw NSError(domain: "SipAccountManager", code: -6, userInfo: [NSLocalizedDescriptionKey: "Failed to hangup call"])
    }
  }
  
  func sendDtmf(callId: String, digits: String) throws {
    print("[SipAccountManager] Sending DTMF: \(digits) for call: \(callId)")
    let success = pjsipEngine.sendDtmf(callId: callId, digits: digits)
    if !success {
      throw NSError(domain: "SipAccountManager", code: -7, userInfo: [NSLocalizedDescriptionKey: "Failed to send DTMF"])
    }
  }
  
  func setSpeakerphone(enabled: Bool) throws {
    print("[SipAccountManager] Setting speakerphone: \(enabled)")
  }
  
  func setBluetooth(enabled: Bool) throws {
    print("[SipAccountManager] Setting Bluetooth: \(enabled)")
  }
  
  func isBluetoothAvailable() throws -> Bool {
    return false
  }
  
  func setMuted(muted: Bool) throws {
    print("[SipAccountManager] Setting muted: \(muted)")
    pjsipEngine.setMuted(muted)
  }
  
  func refreshAudio() throws {
    print("[SipAccountManager] Refreshing audio...")
    try pjsipEngine.refreshAudio()
  }
}

// MARK: - SIP Account Config
struct SipAccountConfig {
  let username: String
  let password: String
  let domain: String
  let wssPort: Int
}

// MARK: - Provisioning Manager Stub
class ProvisioningManagerStub {
  static let shared = ProvisioningManagerStub()

  private static let keychainService = "fr.celya.celyavoxFlutter"

  /// Les secrets enregistrés par d'anciennes versions du plugin de provisioning ont
  /// l'accessibilité par défaut "WhenUnlocked" : illisibles téléphone verrouillé, donc
  /// impossible de s'enregistrer en SIP après un push. On les passe en "AfterFirstUnlock".
  /// Ne fonctionne que téléphone déverrouillé : appelée au lancement et au retour au
  /// premier plan, elle finit par aboutir ; sans effet une fois la migration faite.
  func migrateKeychainAccessibility() {
    for account in ["sip_password", "api_key", "ldap_password"] {
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: ProvisioningManagerStub.keychainService,
        kSecAttrAccount as String: account,
      ]
      let update: [String: Any] = [
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
      ]
      let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
      if status != errSecSuccess && status != errSecItemNotFound {
        print("[ProvisioningManagerStub] Keychain accessibility update for \(account) failed: \(status)")
      }
    }
  }

  func getUsername() -> String? {
    return UserDefaults.standard.string(forKey: "sip_username")
  }
  
  func getPassword() -> String? {
    do {
      let keychainService = "fr.celya.celyavoxFlutter"
      var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: keychainService,
        kSecAttrAccount as String: "sip_password",
        kSecReturnData as String: true
      ]
      
      var result: AnyObject?
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      
      if status == errSecSuccess, let data = result as? Data {
        return String(data: data, encoding: .utf8)
      }
      // -25308 (errSecInteractionNotAllowed) : téléphone verrouillé et secret "WhenUnlocked".
      print("[ProvisioningManagerStub] SIP password not readable from keychain: status=\(status)")
    } catch {
      print("[ProvisioningManagerStub] Error getting password from keychain: \(error)")
    }
    return nil
  }
  
  func getDomain() -> String? {
    return UserDefaults.standard.string(forKey: "sip_domain")
  }
  
  func getProxy() -> String? {
    if let dump = UserDefaults.standard.string(forKey: "provisioning_dump") {
      if let data = dump.data(using: .utf8),
         let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        if let proxy = dict["proxy"] as? String {
          return proxy
        }
      }
    }
    return nil
  }
}
