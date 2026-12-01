import Flutter
import Foundation
import Security

// MARK: - Models
struct ProvisioningConfig {
    var entries: [String: String] = [:]
    func get(_ key: String) -> String? { entries[key] }
    mutating func set(_ key: String, _ value: String) { entries[key] = value }
}

struct SipAccountConfig {
    let username: String
    let password: String
    let domain: String
    let wssPort: Int
}

// MARK: - Secure Storage
final class SecureStorage {
    private let keychainService = "fr.celya.celyavoxFlutter"
    
    func saveSipPassword(_ password: String) throws {
        try save(key: "sip_password", value: password)
    }
    
    func saveApiKey(_ apiKey: String) throws {
        try save(key: "api_key", value: apiKey)
    }
    
    func saveLdapPassword(_ password: String) throws {
        try save(key: "ldap_password", value: password)
    }
    
    func getSipPassword() throws -> String { try get(key: "sip_password") }
    func getApiKey() throws -> String { try get(key: "api_key") }
    
    func getSipUsername() throws -> String {
        guard let username = UserDefaults.standard.string(forKey: "sip_username") else {
            throw NSError(domain: "Storage", code: -1, userInfo: [NSLocalizedDescriptionKey: "SIP username not found"])
        }
        return username
    }
    
    func getSipDomain() throws -> String {
        guard let domain = UserDefaults.standard.string(forKey: "sip_domain") else {
            throw NSError(domain: "Storage", code: -1, userInfo: [NSLocalizedDescriptionKey: "SIP domain not found"])
        }
        return domain
    }
    
    func getProvisioningDump() throws -> [String: String] {
        guard let dumpJson = UserDefaults.standard.string(forKey: "provisioning_dump") else {
            return [:]
        }
        guard let data = dumpJson.data(using: .utf8),
              let dict = try JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return [:]
        }
        return dict
    }
    
    func getApiPrefixe() throws -> String? {
        return UserDefaults.standard.string(forKey: "api_prefixe")
    }
    
    func resetProvisioning() throws {
        UserDefaults.standard.removeObject(forKey: "sip_username")
        UserDefaults.standard.removeObject(forKey: "sip_domain")
        UserDefaults.standard.removeObject(forKey: "api_prefixe")
        UserDefaults.standard.removeObject(forKey: "provisioning_dump")
        UserDefaults.standard.removeObject(forKey: "is_provisioned")
        
        for key in ["sip_password", "api_key", "ldap_password"] {
            deleteFromKeychain(key)
        }
    }
    
    private func save(key: String, value: String) throws {
        let data = value.data(using: .utf8)!
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
            // Lisible téléphone verrouillé (après le premier déverrouillage) : l'app réveillée
            // par un push VoIP doit lire le mot de passe SIP pour s'enregistrer.
            // Sans cet attribut, iOS applique "WhenUnlocked" et l'enregistrement échoue.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key
        ] as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "Keychain", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to save"])
        }
    }
    
    private func get(key: String) throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "Keychain", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to get"])
        }
        return value
    }
    
    private func deleteFromKeychain(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - XML Parser
final class ProvisioningXmlParser: NSObject, XMLParserDelegate {
    private var currentElement = ""
    private var currentEntryName = ""
    private var config = ProvisioningConfig()
    private var entryCount = 0
    
    func parse(data: Data) -> ProvisioningConfig {
        config = ProvisioningConfig()
        entryCount = 0
        // print("[ProvisioningXmlParser] ===== START XML PARSING =====")
        // print("[ProvisioningXmlParser] Data size: \(data.count) bytes")
        let parser = XMLParser(data: data)
        parser.delegate = self
        if !parser.parse() {
            print("[ProvisioningXmlParser] ❌ Parse error: \(parser.parserError?.localizedDescription ?? "Unknown")")
        } else {
            // print("[ProvisioningXmlParser] ✅ XML parsed successfully")
            // print("[ProvisioningXmlParser] Total entries parsed: \(config.entries.count)")
            // print("[ProvisioningXmlParser] ===== ALL PARSED ENTRIES =====")
            // for (key, value) in config.entries.sorted(by: { $0.key < $1.key }) {
            //     let displayValue = value.count > 60 ? String(value.prefix(60)) + "..." : value
            //     print("[ProvisioningXmlParser]   ✓ \(key) = \(displayValue)")
            // }
            // print("[ProvisioningXmlParser] ===== END ENTRIES =====")
        }
        return config
    }
    
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        currentElement = elementName
        // If this is an entry element, get the "name" attribute
        if elementName == "entry" {
            currentEntryName = attributeDict["name"] ?? ""
        }
    }
    
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && currentElement == "entry" && !currentEntryName.isEmpty {
            config.set(currentEntryName, trimmed)
            entryCount += 1
        }
    }
}

// MARK: - SIP Account Manager
final class SipAccountManager {
    func configureAccount(config: SipAccountConfig) throws {
        print("[SipAccountManager] Configuring: \(config.username)@\(config.domain)")
    }
}

// MARK: - Provisioning Manager
final class ProvisioningManager {
    private let storage = SecureStorage()
    private let parser = ProvisioningXmlParser()
    private let sipManager = SipAccountManager()
    
    func start(url: URL, completion: @escaping (Result<ProvisioningConfig, Error>) -> Void) {
        // print("[ProvisioningManager.start] ===== START PROVISIONING =====")
        // print("[ProvisioningManager.start] URL: \(url)")
        
        let task = URLSession.shared.dataTask(with: url) { [weak self] data, response, error in
            guard let self else {
                print("[ProvisioningManager.start] ERROR: self is nil")
                return
            }
            
            // print("[ProvisioningManager.start] Response received")
            
            if let error = error {
                print("[ProvisioningManager.start] ❌ Network error: \(error)")
                // print("[ProvisioningManager.start] Error domain: \(error._domain), code: \(error._code)")
                completion(.failure(error))
                return
            }
            
            if let httpResponse = response as? HTTPURLResponse {
                // print("[ProvisioningManager.start] HTTP Status: \(httpResponse.statusCode)")
                if !(200...299).contains(httpResponse.statusCode) {
                    print("[ProvisioningManager.start] ❌ HTTP Error: \(httpResponse.statusCode)")
                    completion(.failure(NSError(domain: "HTTP", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResponse.statusCode)"])))
                    return
                }
            }
            
            guard let data = data else {
                print("[ProvisioningManager.start] ❌ No data received")
                completion(.failure(NSError(domain: "Provisioning", code: -1, userInfo: [NSLocalizedDescriptionKey: "No data received"])))
                return
            }
            
            // print("[ProvisioningManager.start] ✅ Data received: \(data.count) bytes")
            
            if let xmlString = String(data: data, encoding: .utf8) {
                print("[ProvisioningManager.start] XML string length: \(xmlString.count) characters")
                print("[ProvisioningManager.start] XML has config element: \(xmlString.contains("<config"))")
                print("[ProvisioningManager.start] XML has closing tag: \(xmlString.contains("</config>"))")
                // Count entry elements
                let entryCount = xmlString.components(separatedBy: "<entry").count - 1
                print("[ProvisioningManager.start] XML contains approximately \(entryCount) entry elements")
            }
            
            do {
                print("[ProvisioningManager.start] Parsing XML...")
                let config = self.parser.parse(data: data)
                print("[ProvisioningManager.start] ✓ XML parsed successfully")
                
                print("[ProvisioningManager.start] Storing configuration...")
                try self.store(config)
                print("[ProvisioningManager.start] ✓ Configuration stored")
                
                print("[ProvisioningManager.start] Configuring SIP...")
                try self.configureSip(config)
                print("[ProvisioningManager.start] ✓ SIP configured")
                
                UserDefaults.standard.set(true, forKey: "is_provisioned")
                print("[ProvisioningManager.start] ✓ Marked as provisioned")
                print("[ProvisioningManager.start] ===== SUCCESS =====")
                completion(.success(config))
            } catch {
                print("[ProvisioningManager.start] ❌ Processing error: \(error)")
                print("[ProvisioningManager.start] Error domain: \(error._domain), code: \(error._code)")
                print("[ProvisioningManager.start] Error description: \(error.localizedDescription)")
                completion(.failure(error))
            }
        }
        task.resume()
    }
    
    private func store(_ config: ProvisioningConfig) throws {
        // print("[ProvisioningManager.store] ===== START STORE =====")
        // print("[ProvisioningManager.store] Config entries count: \(config.entries.count)")
        // print("[ProvisioningManager.store] All entries:")
        // for (key, value) in config.entries {
        //     print("[ProvisioningManager.store]   - \(key) = \(value)")
        // }
        
        if let sipPassword = first(config, keys: ["sip_password", "SipPassword"]) {
            // print("[ProvisioningManager.store] ✓ Found sip_password: \(sipPassword)")
            try storage.saveSipPassword(sipPassword)
            // print("[ProvisioningManager.store] ✓ Saved sip_password to keychain")
        } else {
            print("[ProvisioningManager.store] ⚠️ sip_password not found in entries")
        }
        
        if let apiKey = config.get("api_key") {
            // print("[ProvisioningManager.store] ✓ Found api_key: \(apiKey)")
            try storage.saveApiKey(apiKey)
            // print("[ProvisioningManager.store] ✓ Saved api_key to keychain")
        } else {
            // print("[ProvisioningManager.store] ⚠️ api_key not found")
        }
        
        if let ldapPassword = config.get("ldap_password") {
            // print("[ProvisioningManager.store] ✓ Found ldap_password: \(ldapPassword)")
            try storage.saveLdapPassword(ldapPassword)
            // print("[ProvisioningManager.store] ✓ Saved ldap_password to keychain")
        } else {
            // print("[ProvisioningManager.store] ⚠️ ldap_password not found")
        }
        
        if let sipUsername = first(config, keys: ["sip_username", "SipUsername"]) {
            // print("[ProvisioningManager.store] ✓ Found sip_username: \(sipUsername)")
            UserDefaults.standard.set(sipUsername, forKey: "sip_username")
            // print("[ProvisioningManager.store] ✓ Saved sip_username to UserDefaults")
        } else {
            print("[ProvisioningManager.store] ❌ sip_username not found - REQUIRED!")
            // print("[ProvisioningManager.store] Available keys: \(config.entries.keys.joined(separator: ", "))")
        }
        
        if let sipDomain = first(config, keys: ["sip_domain", "SipDomaine", "SipDomain"]) {
            // print("[ProvisioningManager.store] ✓ Found sip_domain: \(sipDomain)")
            UserDefaults.standard.set(sipDomain, forKey: "sip_domain")
            // print("[ProvisioningManager.store] ✓ Saved sip_domain to UserDefaults")
        } else {
            print("[ProvisioningManager.store] ❌ sip_domain not found - REQUIRED!")
            // print("[ProvisioningManager.store] Available keys: \(config.entries.keys.joined(separator: ", "))")
        }
        
        if let apiPrefixe = first(config, keys: ["api_prefixe", "api_prefix", "ApiPrefixe"]) {
            // print("[ProvisioningManager.store] ✓ Found api_prefixe: \(apiPrefixe)")
            UserDefaults.standard.set(apiPrefixe, forKey: "api_prefixe")
        } else {
            // print("[ProvisioningManager.store] ⚠️ api_prefixe not found")
        }
        
        var provisioningData: [String: String] = [:]
        for key in config.entries.keys {
            if let value = config.get(key) {
                provisioningData[key] = value
            }
        }
        
        // print("[ProvisioningManager.store] ===== SAVING TO USERDEFAULTS =====")
        // print("[ProvisioningManager.store] Saving \(provisioningData.count) entries to provisioning_dump")
        // for (key, value) in provisioningData.sorted(by: { $0.key < $1.key }) {
        //     let displayValue = value.count > 60 ? String(value.prefix(60)) + "..." : value
        //     print("[ProvisioningManager.store]   → \(key) = \(displayValue)")
        // }
        
        if let jsonData = try? JSONSerialization.data(withJSONObject: provisioningData),
           let jsonString = String(data: jsonData, encoding: .utf8) {
            UserDefaults.standard.set(jsonString, forKey: "provisioning_dump")
            // print("[ProvisioningManager.store] ✓ Saved provisioning_dump to UserDefaults")
        }
        // print("[ProvisioningManager.store] ===== USERDEFAULTS SAVE COMPLETE =====")
    }
    
    private func configureSip(_ config: ProvisioningConfig) throws {
        // print("[ProvisioningManager.configureSip] ===== START CONFIGURE SIP =====")
        // print("[ProvisioningManager.configureSip] Available config entries: \(config.entries.count)")
        
        // print("[ProvisioningManager.configureSip] Searching for username in keys: [sip_username, SipUsername]")
        guard let username = first(config, keys: ["sip_username", "SipUsername"]) else {
            print("[ProvisioningManager.configureSip] ❌ username not found")
            // print("[ProvisioningManager.configureSip] Available keys: \(config.entries.keys.joined(separator: ", "))")
            throw NSError(domain: "Provisioning", code: -2, userInfo: [NSLocalizedDescriptionKey: "Missing username"])
        }
        // print("[ProvisioningManager.configureSip] ✓ username: \(username)")
        
        // print("[ProvisioningManager.configureSip] Searching for password in keys: [sip_password, SipPassword]")
        guard let password = first(config, keys: ["sip_password", "SipPassword"]) else {
            print("[ProvisioningManager.configureSip] ❌ password not found")
            throw NSError(domain: "Provisioning", code: -2, userInfo: [NSLocalizedDescriptionKey: "Missing password"])
        }
        // print("[ProvisioningManager.configureSip] ✓ password: ****")
        
        // print("[ProvisioningManager.configureSip] Searching for domain in keys: [sip_domain, SipDomaine, SipDomain]")
        guard let domain = first(config, keys: ["sip_domain", "SipDomaine", "SipDomain"]) else {
            print("[ProvisioningManager.configureSip] ❌ domain not found")
            throw NSError(domain: "Provisioning", code: -2, userInfo: [NSLocalizedDescriptionKey: "Missing domain"])
        }
        // print("[ProvisioningManager.configureSip] ✓ domain: \(domain)")
        
        let port = Int(config.get("sip_wss_port") ?? "") ?? 443
        // print("[ProvisioningManager.configureSip] Port: \(port)")
        let accountConfig = SipAccountConfig(username: username, password: password, domain: domain, wssPort: port)
        try sipManager.configureAccount(config: accountConfig)
        // print("[ProvisioningManager.configureSip] ✓ SIP configured successfully")
    }
    
    private func first(_ config: ProvisioningConfig, keys: [String]) -> String? {
        for key in keys {
            if let value = config.get(key), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }
    
    func isProvisioned() -> Bool {
        UserDefaults.standard.bool(forKey: "is_provisioned")
    }
}

// MARK: - Provisioning Plugin
public class ProvisioningPlugin: NSObject, FlutterPlugin {
    private let storage = SecureStorage()
    private let provisioningManager = ProvisioningManager()
    
    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: "com.celya.voip/provisioning",
            binaryMessenger: registrar.messenger()
        )
        let instance = ProvisioningPlugin()
        registrar.addMethodCallDelegate(instance, channel: channel)
    }
    
    public func dummyMethodToEnforceBundling(forClass: AnyClass) {}
    
    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "start":
            handleStart(call, result)
        case "getSipUsername":
            do {
                result(try storage.getSipUsername())
            } catch {
                result(FlutterError(code: "STORAGE", message: error.localizedDescription, details: nil))
            }
        case "getSipDomain":
            do {
                result(try storage.getSipDomain())
            } catch {
                result(FlutterError(code: "STORAGE", message: error.localizedDescription, details: nil))
            }
        case "getApiKey":
            do {
                result(try storage.getApiKey())
            } catch {
                result(FlutterError(code: "STORAGE", message: error.localizedDescription, details: nil))
            }
        case "getProvisioningDump":
            do {
                result(try storage.getProvisioningDump())
            } catch {
                result(FlutterError(code: "STORAGE", message: error.localizedDescription, details: nil))
            }
        case "getApiPrefixe":
            do {
                result(try storage.getApiPrefixe())
            } catch {
                result(FlutterError(code: "STORAGE", message: error.localizedDescription, details: nil))
            }
        case "resetProvisioning":
            do {
                try storage.resetProvisioning()
                result(nil)
            } catch {
                result(FlutterError(code: "STORAGE", message: error.localizedDescription, details: nil))
            }
        default:
            result(FlutterMethodNotImplemented)
        }
    }
    
    private func handleStart(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let urlString = args["url"] as? String,
              let url = URL(string: urlString) else {
            result(FlutterError(code: "ARGS", message: "Missing url", details: nil))
            return
        }
        
        print("[Provisioning] Starting from: \(urlString)")
        provisioningManager.start(url: url) { provisioningResult in
            switch provisioningResult {
            case .success:
                print("[Provisioning] ✓ Success")
                result(nil)
            case .failure(let error):
                print("[Provisioning] ✗ Failed: \(error.localizedDescription)")
                result(FlutterError(code: "PROVISIONING", message: error.localizedDescription, details: nil))
            }
        }
    }
}
