import Foundation

final class ProvisioningManager {
    static let shared = ProvisioningManager()
    
    private let storage: SecureStorage
    private let parser: ProvisioningXmlParser
    private let sipManager: SipAccountManager
    private let userDefaults: UserDefaults

    init(
        storage: SecureStorage = SecureStorage(),
        parser: ProvisioningXmlParser = ProvisioningXmlParser(),
        sipManager: SipAccountManager = SipAccountManager.shared,
        userDefaults: UserDefaults = .standard
    ) {
        self.storage = storage
        self.parser = parser
        self.sipManager = sipManager
        self.userDefaults = userDefaults
    }

    func start(url: URL, completion: @escaping (Result<ProvisioningConfig, Error>) -> Void) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30

        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }

            // Check for network errors
            if let error = error {
                completion(.failure(error))
                return
            }

            // Check HTTP response
            if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
                let error = NSError(
                    domain: "ProvisioningHTTP",
                    code: httpResponse.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP Error: \(httpResponse.statusCode)"]
                )
                completion(.failure(error))
                return
            }

            guard let data = data else {
                completion(.failure(NSError(
                    domain: "Provisioning",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Empty response from server"]
                )))
                return
            }

            do {
                let config = self.parser.parse(data: data)
                try self.store(config)
                try self.configureSip(config)
                self.userDefaults.set(true, forKey: Self.provisionedKey)
                NSLog("[ProvisioningManager] ✓ Provisioning stored and SIP configured")
                completion(.success(config))
            } catch {
                NSLog("[ProvisioningManager] ✗ Error storing/configuring: \(error.localizedDescription)")
                completion(.failure(error))
            }
        }
        task.resume()
    }

    private func store(_ config: ProvisioningConfig) throws {
        // Store SIP password
        if let sipPassword = first(config, keys: ["sip_password", "SipPassword"]) {
            try storage.saveSipPassword(sipPassword)
        }

        // Store API key
        if let apiKey = config.get("api_key") {
            try storage.saveApiKey(apiKey)
        }

        // Store LDAP password if present
        if let ldapPassword = config.get("ldap_password") {
            try storage.saveLdapPassword(ldapPassword)
        }

        // Store SIP username and domain
        if let sipUsername = first(config, keys: ["sip_username", "SipUsername"]) {
            UserDefaults.standard.set(sipUsername, forKey: "sip_username")
        }

        if let sipDomain = first(config, keys: ["sip_domain", "SipDomaine", "SipDomain"]) {
            UserDefaults.standard.set(sipDomain, forKey: "sip_domain")
        }

        // Store all provisioning data for dump
        var provisioningData: [String: String] = [:]
        for key in config.entries.keys {
            if let value = config.get(key) {
                provisioningData[key] = value
            }
        }
        if let jsonData = try? JSONSerialization.data(withJSONObject: provisioningData),
           let jsonString = String(data: jsonData, encoding: .utf8) {
            UserDefaults.standard.set(jsonString, forKey: "provisioning_dump")
        }
    }

    private func configureSip(_ config: ProvisioningConfig) throws {
        guard let username = first(config, keys: ["sip_username", "SipUsername"]),
              let password = first(config, keys: ["sip_password", "SipPassword"]),
              let domain = first(config, keys: ["sip_domain", "SipDomaine", "SipDomain"]) else {
            throw NSError(
                domain: "Provisioning",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Missing SIP credentials in provisioning"]
            )
        }

        let port = Int(config.get("sip_wss_port") ?? "") ?? 443
        let accountConfig = SipAccountConfig(username: username, password: password, domain: domain, wssPort: port)
        try sipManager.configureAccount(config: accountConfig)
    }

    private func first(_ config: ProvisioningConfig, keys: [String]) -> String? {
        for key in keys {
            if let value = config.get(key), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }

    func getSipUsername() -> String? {
        UserDefaults.standard.string(forKey: "sip_username")
    }

    func getSipDomain() -> String? {
        UserDefaults.standard.string(forKey: "sip_domain")
    }

    func getUsername() -> String? {
        getSipUsername()
    }

    func getPassword() -> String? {
        try? storage.retrieveSipPassword()
    }

    func getDomain() -> String? {
        getSipDomain()
    }

    func getProxy() -> String? {
        UserDefaults.standard.string(forKey: "sip_proxy") ?? getDomain()
    }

    func isProvisioned() -> Bool {
        UserDefaults.standard.bool(forKey: Self.provisionedKey)
    }

    private static let provisionedKey = "is_provisioned"
}
