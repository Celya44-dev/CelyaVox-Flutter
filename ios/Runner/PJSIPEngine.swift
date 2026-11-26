import Foundation

class PJSIPEngine {
    static let shared = PJSIPEngine()
    
    private var isInitialized = false
    private var isRegistered = false
    private var lastRegisteredDomain = ""
    
    var onEvent: ((String, String) -> Void)?
    
    init() {
        print("[PJSIPEngine] Initializing...")
    }
    
    // MARK: - Initialization
    
    @discardableResult
    func initializeEngine() -> Bool {
        if isInitialized {
            print("[PJSIPEngine] Already initialized")
            return true
        }
        
        print("[PJSIPEngine] Starting initialization...")
        
        let status = PJSIPInit()
        guard status == 0 else {
            print("[PJSIPEngine] ❌ PJSIPInit failed: \(status)")
            return false
        }
        
        print("[PJSIPEngine] ✓ Engine initialized successfully")
        isInitialized = true
        return true
    }
    
    // MARK: - Registration
    
    @discardableResult
    func register(username: String, password: String, domain: String, proxy: String = "") -> Bool {
        print("[PJSIPEngine] Registering: \(username)@\(domain)")
        
        // Check if already registered to the same account
        let currentAccount = "\(username)@\(domain)"
        if isRegistered && lastRegisteredDomain == currentAccount {
            print("[PJSIPEngine] ⚠️ Already registered to \(currentAccount), skipping duplicate registration")
            return true
        }
        
        // If registered to different account, unregister first
        if isRegistered && lastRegisteredDomain != currentAccount {
            print("[PJSIPEngine] Unregistering previous account: \(lastRegisteredDomain)")
            let _ = unregister()
        }
        
        // Ensure initialized
        if !isInitialized {
            let _ = initializeEngine()
        }
        
        let status = PJSIPRegisterAccount(
            username,
            password,
            domain,
            proxy.isEmpty ? "" : proxy
        )
        
        guard status == 0 else {
            print("[PJSIPEngine] ❌ PJSIPRegisterAccount failed: \(status)")
            isRegistered = false
            return false
        }
        
        print("[PJSIPEngine] ✓ Account registered successfully")
        isRegistered = true
        lastRegisteredDomain = currentAccount
        
        onEvent?("registration", "200 OK")
        return true
    }
    
    @discardableResult
    func unregister() -> Bool {
        print("[PJSIPEngine] Unregistering...")
        
        guard isInitialized else {
            print("[PJSIPEngine] ❌ Engine not initialized")
            return false
        }
        
        let status = PJSIPUnregister()
        if status == 0 {
            print("[PJSIPEngine] ✓ Unregistration sent")
            isRegistered = false
            onEvent?("registration", "unregistered")
            return true
        } else {
            print("[PJSIPEngine] ❌ PJSIPUnregister failed: \(status)")
            return false
        }
    }
    
    // MARK: - Call Management
    
    func makeCall(to number: String) -> String {
        print("[PJSIPEngine] Making call to: \(number)")
        
        guard isInitialized else {
            print("[PJSIPEngine] ❌ Engine not initialized")
            return "-1"
        }
        
        let callId = PJSIPMakeCall(number)
        
        if callId >= 0 {
            print("[PJSIPEngine] ✓ Call initiated, call ID: \(callId)")
            return String(callId)
        } else {
            print("[PJSIPEngine] ❌ PJSIPMakeCall failed")
            return "-1"
        }
    }
    
    func acceptCall(callId: String) -> Bool {
        guard let call_id = Int32(callId) else {
            print("[PJSIPEngine] ❌ Invalid call ID: \(callId)")
            return false
        }
        
        print("[PJSIPEngine] Accepting call: \(call_id)")
        
        let status = PJSIPAcceptCall(call_id)
        
        if status == 0 {
            print("[PJSIPEngine] ✓ Call accepted")
            return true
        } else {
            print("[PJSIPEngine] ❌ PJSIPAcceptCall failed: \(status)")
            return false
        }
    }
    
    func hangupCall(callId: String) -> Bool {
        guard let call_id = Int32(callId) else {
            print("[PJSIPEngine] ❌ Invalid call ID: \(callId)")
            return false
        }
        
        print("[PJSIPEngine] Hanging up call: \(call_id)")
        
        let status = PJSIPHangupCall(call_id)
        
        if status == 0 {
            print("[PJSIPEngine] ✓ Call hung up")
            return true
        } else {
            print("[PJSIPEngine] ❌ PJSIPHangupCall failed: \(status)")
            return false
        }
    }
    
    func sendDtmf(callId: String, digits: String) -> Bool {
        guard let call_id = Int32(callId) else {
            print("[PJSIPEngine] ❌ Invalid call ID: \(callId)")
            return false
        }
        
        print("[PJSIPEngine] Sending DTMF: \(digits)")
        
        let status = PJSIPSendDTMF(call_id, digits)
        
        if status == 0 {
            print("[PJSIPEngine] ✓ DTMF sent")
            return true
        } else {
            print("[PJSIPEngine] ❌ PJSIPSendDTMF failed: \(status)")
            return false
        }
    }
    
    // MARK: - Audio Management
    
    func refreshAudio() throws {
        print("[PJSIPEngine] Refreshing audio devices...")
        
        guard isInitialized else {
            print("[PJSIPEngine] ❌ Engine not initialized")
            throw NSError(domain: "PJSIPEngine", code: -1, userInfo: [NSLocalizedDescriptionKey: "Engine not initialized"])
        }
        
        let status = PJSIPRefreshAudio()
        
        guard status == 0 else {
            print("[PJSIPEngine] ❌ PJSIPRefreshAudio failed: \(status)")
            throw NSError(domain: "PJSIPEngine", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to refresh audio devices"])
        }
        
        print("[PJSIPEngine] ✓ Audio devices refreshed")
    }
}
