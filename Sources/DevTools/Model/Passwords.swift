import AppKit
import CryptoKit
import DevToolsCore
import LocalAuthentication
import Observation

@MainActor
enum Unlock {
    /// Touch ID, or the password of the Mac.
    static func ask(_ reason: String) async -> Bool {
        let c = LAContext()
        return (try? await c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

/// Logins in one encrypted file. Its key can only be rebuilt by this Mac's Secure Enclave, which asks for Touch ID or the Mac password itself.
@MainActor @Observable
final class Passwords {
    static let shared = Passwords()
    private struct Lock: Codable { let key: Data, other: Data, salt: Data }
    private(set) var items: [Login] = []
    private(set) var open = false
    private(set) var error: String?
    @ObservationIgnored private var key: SymmetricKey?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private static let folder = URL.applicationSupportDirectory.appending(path: "DevTools/Vault")
    private static var lockFile: URL { folder.appending(path: "lock.json") }
    private static var dataFile: URL { folder.appending(path: "logins.bin") }
    static var exists: Bool { FileManager.default.fileExists(atPath: lockFile.path) }

    func unlock() async -> Bool {
        if open { touch(); return true }
        guard !busy else { return false }
        busy = true; defer { busy = false }
        error = nil
        do {
            let k: SymmetricKey
            if Self.exists {
                let l = try JSONDecoder().decode(Lock.self, from: Data(contentsOf: Self.lockFile))
                let c = LAContext(); c.localizedReason = "open your passwords"
                k = try await Task.detached {
                    let mine = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: l.key, authenticationContext: c)
                    return VaultBox.wrapKey(try mine.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(rawRepresentation: l.other)), salt: l.salt)
                }.value
                items = FileManager.default.fileExists(atPath: Self.dataFile.path) ? try VaultBox.open(Data(contentsOf: Self.dataFile), key: k) : []
            } else {
                guard SecureEnclave.isAvailable, let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil) else { error = "This Mac has no Secure Enclave."; return false }
                guard await Unlock.ask("create your password vault") else { return false }
                let mine = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: ac), other = P256.KeyAgreement.PrivateKey()
                let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                k = VaultBox.wrapKey(try other.sharedSecretFromKeyAgreement(with: mine.publicKey), salt: salt)
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try VaultBox.seal([], key: k).write(to: Self.dataFile, options: .atomic)
                try JSONEncoder().encode(Lock(key: mine.dataRepresentation, other: other.publicKey.rawRepresentation, salt: salt)).write(to: Self.lockFile, options: .atomic)
                items = []
            }
            key = k; open = true; touch(); watch()
            return true
        } catch {
            if (error as? LAError)?.code != .userCancel, (error as NSError).code != -128 { self.error = "Could not unlock. \(error.localizedDescription)" }
            return false
        }
    }
    func lock() {
        key = nil; items = []; open = false; timer?.invalidate(); timer = nil
        tokens.forEach { $0.0.removeObserver($0.1) }; tokens = []
    }
    /// Locks after three quiet minutes, and at once when the screen locks or sleeps.
    func touch() { timer?.invalidate(); timer = .scheduledTimer(withTimeInterval: 180, repeats: false) { _ in MainActor.assumeIsolated { Passwords.shared.lock() } } }
    private func watch() {
        guard tokens.isEmpty else { return }
        for (c, n) in [(DistributedNotificationCenter.default() as NotificationCenter, Notification.Name("com.apple.screenIsLocked")), (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidSleepNotification)] {
            tokens.append((c, c.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Passwords.shared.lock() } }))
        }
    }

    private func store(_ new: [Login]) {
        guard let key else { return }
        do {
            // The previous state stays next to it until the next change.
            if let old = try? Data(contentsOf: Self.dataFile) { try old.write(to: Self.dataFile.appendingPathExtension("old"), options: .atomic) }
            try VaultBox.seal(new, key: key).write(to: Self.dataFile, options: .atomic)
            items = new; error = nil; touch()
        } catch { self.error = "Not saved. \(error.localizedDescription)" }
    }
    func save(_ l: Login) { var l = l; l.changed = .now; store(items.contains { $0.id == l.id } ? items.map { $0.id == l.id ? l : $0 } : items + [l]) }
    func delete(_ l: Login) { store(items.filter { $0.id != l.id }) }
    func importCSV(_ u: URL) {
        guard let t = try? String(contentsOf: u, encoding: .utf8) else { error = "This file is not readable text."; return }
        let new = LoginCSV.parse(t).filter { n in !items.contains { $0.url == n.url && $0.user == n.user && $0.password == n.password } }
        store(items + new); HUD.show("\(new.count) logins added", "key")
    }
    func export(to u: URL) -> Bool { FileManager.default.createFile(atPath: u.path, contents: Data(LoginCSV.write(items).utf8), attributes: [.posixPermissions: 0o600]) }

    /// Hidden from clipboard managers, and gone after 30 seconds.
    func copy(_ s: String, secret: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents(); pb.setString(s, forType: .string)
        if secret {
            pb.setString("", forType: .init("org.nspasteboard.ConcealedType"))
            let n = pb.changeCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { if NSPasteboard.general.changeCount == n { NSPasteboard.general.clearContents() } }
        }
        touch(); HUD.show(secret ? "Copied for 30 seconds" : "Copied", "checkmark")
    }
    #if DEBUG
    func debugOpen(_ l: [Login]) { items = l; open = true }
    #endif
}
