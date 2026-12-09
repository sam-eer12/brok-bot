import Foundation
import Security

public protocol SecretStorePort: Sendable {
  func setSecret(_ value: String, forAccount account: String) async throws
  func getSecret(forAccount account: String) async throws -> String?
  func deleteSecret(forAccount account: String) async throws
  func allSecretValues() async -> [String]
}

public enum SecretVaultError: Error, LocalizedError, Sendable {
  case keychainFailure(status: OSStatus)

  public var errorDescription: String? {
    switch self {
    case .keychainFailure(let status):
      return "macOS Keychain operation failed with status \(status)."
    }
  }
}

/// In-memory secret store used for unit tests and ephemeral non-Keychain environments.
public actor InMemorySecretVault: SecretStorePort {
  private var storage: [String: String] = [:]

  public init(initial: [String: String] = [:]) {
    self.storage = initial
  }

  public func setSecret(_ value: String, forAccount account: String) async throws {
    storage[account] = value
  }

  public func getSecret(forAccount account: String) async throws -> String? {
    storage[account]
  }

  public func deleteSecret(forAccount account: String) async throws {
    storage.removeValue(forKey: account)
  }

  public func allSecretValues() async -> [String] {
    Array(storage.values)
  }
}

/// Production macOS Keychain secret store (`com.brokbot.mac.vault`).
public actor KeychainSecretVault: SecretStorePort {
  private let service: String
  private var knownAccounts: Set<String> = []

  public init(service: String = "com.brokbot.mac.vault") {
    self.service = service
  }

  public func setSecret(_ value: String, forAccount account: String) async throws {
    let data = Data(value.utf8)
    let baseQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    SecItemDelete(baseQuery as CFDictionary)

    var addQuery = baseQuery
    addQuery[kSecValueData as String] = data
    addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    let status = SecItemAdd(addQuery as CFDictionary, nil)
    guard status == errSecSuccess else {
      throw SecretVaultError.keychainFailure(status: status)
    }
    knownAccounts.insert(account)
  }

  public func getSecret(forAccount account: String) async throws -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound {
      return nil
    }
    guard status == errSecSuccess, let data = item as? Data else {
      throw SecretVaultError.keychainFailure(status: status)
    }
    knownAccounts.insert(account)
    return String(decoding: data, as: UTF8.self)
  }

  public func deleteSecret(forAccount account: String) async throws {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    let status = SecItemDelete(query as CFDictionary)
    if status != errSecSuccess && status != errSecItemNotFound {
      throw SecretVaultError.keychainFailure(status: status)
    }
    knownAccounts.remove(account)
  }

  public func allSecretValues() async -> [String] {
    var values: [String] = []
    for account in knownAccounts {
      if let secret = try? await getSecret(forAccount: account), !secret.isEmpty {
        values.append(secret)
      }
    }
    return values
  }
}

/// Scrubs known secrets (length >= 6) from logs, errors, and transcripts.
public enum SecretRedactor {
  public static func redact(_ text: String, secrets: [String]) -> String {
    var output = text
    let ordered = secrets
      .filter { $0.count >= 6 }
      .sorted { $0.count > $1.count }
    for secret in ordered {
      output = output.replacingOccurrences(of: secret, with: "[REDACTED]")
    }
    return output
  }
}
