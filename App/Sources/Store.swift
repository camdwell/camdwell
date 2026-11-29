import Foundation
import Security
import CamKit

/// One picture on the wall: a camera, one lens of a multi-lens camera, or one channel of a recorder.
struct SavedCamera: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var ip: String
    var maker: String?
    var model: String?
    /// Which picture of the device this is (0 for an ordinary camera).
    var picture: Int
    var width: Int
    var height: Int
    /// The device's hardware address, which stays the same when its network address changes.
    var mac: String?
}

/// What is kept in the Keychain for one device: its login and its stream addresses (some cameras write the login into those).
struct DeviceSecret: Codable {
    var user: String
    var password: String
    var allowPlain: Bool?
    /// [main, light] for each picture.
    var streams: [[String]]
}

/// Passwords live in the Mac's Keychain, never in a file.
enum Keychain {
    static let service = "Homestead Cameras"

    static func save(_ account: String, _ data: Data) -> Bool {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData] = data
        add[kSecAttrLabel] = "Homestead camera login (\(account))"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func load(_ account: String) -> Data? {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
                                  kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func delete(_ account: String) {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as CFDictionary)
    }
}

/// The user's cameras. Names and layout are in a small file; logins are in the Keychain.
final class Library: ObservableObject {
    @Published var cameras: [SavedCamera] = []
    private var secrets = [String: DeviceSecret]()
    private let file: URL

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Homestead Cameras", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("cameras.json")
        if let d = try? Data(contentsOf: file), let c = try? JSONDecoder().decode([SavedCamera].self, from: d) { cameras = c }
    }

    private func save() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(cameras) { try? d.write(to: file, options: .atomic) }
    }

    private func secret(_ ip: String) -> DeviceSecret? {
        if let s = secrets[ip] { return s }
        guard let d = Keychain.load(ip), let s = try? JSONDecoder().decode(DeviceSecret.self, from: d) else { return nil }
        secrets[ip] = s
        return s
    }

    /// Adds every picture of a device that was just logged in to. Returns false when the Keychain refused to keep the login.
    @discardableResult func add(_ d: FoundDevice, _ det: CameraDetails, _ c: Credentials) -> Bool {
        let s = DeviceSecret(user: c.user, password: c.password, allowPlain: c.allowPlain, streams: det.channels.map { [$0.main.url, $0.sub.url] })
        guard let data = try? JSONEncoder().encode(s), Keychain.save(d.ip, data) else { return false }
        secrets[d.ip] = s
        cameras.removeAll { $0.ip == d.ip }
        let base = d.name.flatMap { $0.isEmpty ? nil : $0 } ?? det.model ?? d.model ?? "Camera"
        for (i, ch) in det.channels.enumerated() {
            let name = det.channels.count == 1 ? "\(base) (\(d.ip.split(separator: ".").last ?? ""))" : "\(base) \(i + 1)"
            cameras.append(SavedCamera(name: name, ip: d.ip, maker: det.manufacturer ?? d.brand, model: det.model ?? d.model,
                                       picture: i, width: ch.main.width, height: ch.main.height, mac: d.mac))
        }
        save()
        return true
    }

    /// Where to play a camera from. `main` is the full picture, otherwise the light one for the wall.
    func stream(_ cam: SavedCamera, main: Bool) -> (URL, Credentials)? {
        guard let s = secret(cam.ip), cam.picture < s.streams.count, let u = URL(string: s.streams[cam.picture][main ? 0 : 1]) else { return nil }
        return (u, Credentials(user: s.user, password: s.password, allowPlain: s.allowPlain ?? false))
    }

    func rename(_ cam: SavedCamera, _ name: String) {
        guard let i = cameras.firstIndex(where: { $0.id == cam.id }), !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        cameras[i].name = name
        save()
    }

    func remove(_ cam: SavedCamera) {
        cameras.removeAll { $0.id == cam.id }
        if !cameras.contains(where: { $0.ip == cam.ip }) { Keychain.delete(cam.ip); secrets[cam.ip] = nil }
        save()
    }

    func removeAll() {
        for ip in Set(cameras.map { $0.ip }) { Keychain.delete(ip) }
        cameras = []; secrets = [:]
        save()
    }
}
