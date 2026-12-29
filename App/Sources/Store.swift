import Foundation
import os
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
    /// For a camera that can turn and zoom: where it takes those commands, and the profile to steer.
    var onvif: String?
    var ptzService: String?
    var ptzProfile: String?
    /// For a camera shown through a relay or recorder: the camera's own address, where turn-and-zoom commands go.
    /// Its login is kept in the Keychain apart from everything else.
    var ptzHost: String?
    /// The wall this camera belongs to. nil or empty = the main "Home" wall.
    var group: String?
    /// A view-only camera (already recorded elsewhere, e.g. on an NVR): it streams only while its wall is shown and is never recorded here.
    var liveOnly: Bool?
    /// Stream addresses for a camera that needs no login (for example one reached through a local relay); when set, the Keychain is not used.
    var mainURL: String?
    var subURL: String?
    /// The recorder (NVR/DVR) that keeps this camera's footage, for looking back: its address, this camera's track on it, and its make.
    var nvrHost: String?
    var nvrTrack: String?
    var nvrVendor: String?          // "hik" (Hikvision ISAPI) or "uniview"
    /// A camera watched through a Camdwell server's web address (for viewing away from home): the server's address,
    /// the camera's name there, and whether the server records it.
    var server: String?
    var serverID: String?
    var serverRecords: Bool?
    /// The server plays this camera's recording from its own disk, so it can play it faster or slower and one picture
    /// at a time. False when it only passes on what the camera's recorder plays, at the recorder's pace.
    var serverOwnPace: Bool?
    var serverHD: Bool?             // the server has a full-quality stream of this camera apart from the lighter one
    /// For a camera this device reaches directly: a Camdwell server that records the same camera, and its name there,
    /// so that looking back plays the server's recording.
    var recServer: String?
    var recID: String?
    /// What the server last called this camera and the wall it gave it: a name or wall changed on this device since
    /// then is the user's own, and is kept.
    var serverName: String?
    var serverWall: String?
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
    #if DEVTOOLS
    /// A test copy run beside the real app keeps its logins apart (CAMDWELL_TEST_KEYCHAIN_SERVICE), so it neither reads
    /// nor changes the real ones, and the system never asks the user to let it.
    static let service = ProcessInfo.processInfo.environment["CAMDWELL_TEST_KEYCHAIN_SERVICE"].flatMap { $0.isEmpty ? nil : $0 } ?? "Camdwell"
    #elseif STORE
    /// Not the name the website's copy uses: with both on one Mac, a camera removed here would take its login away there.
    static let service = "Camdwell (App Store)"
    #else
    static let service = "Camdwell"
    #endif

    #if STORE
    /// Copies what the website's copy of Camdwell keeps for this account, if this copy has nothing. Only ever read there.
    static func borrow(_ account: String) {
        guard service != "Camdwell", load(account) == nil else { return }
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "Camdwell", kSecAttrAccount: account,
                                  kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data { _ = save(account, d) }
    }
    #endif

    static func save(_ account: String, _ data: Data) -> Bool {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        // a login already kept is changed in place, so that a save that fails leaves the old one where it was
        let had = SecItemUpdate(q as CFDictionary, [kSecValueData: data] as CFDictionary)
        if had == errSecSuccess { return true }
        if had != errSecItemNotFound { return false }
        var add = q
        add[kSecValueData] = data
        add[kSecAttrLabel] = "Camdwell camera login (\(account))"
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
    /// How many cameras have no picture right now.
    @Published var offline = 0
    /// The wall now on screen. "Home" is the main wall of the user's own, recorded cameras.
    @Published var wall = UserDefaults.standard.string(forKey: "wall") ?? "Home"

    /// The wall a camera belongs to ("Home" when it has none).
    func group(of c: SavedCamera) -> String {
        let g = (c.group ?? "").trimmingCharacters(in: .whitespaces)
        return g.isEmpty ? "Home" : g
    }
    /// A camera that streams all the time and is recorded here (not a view-only wall from a recorder).
    func alwaysOn(_ c: SavedCamera) -> Bool {
        #if os(iOS)
        return false            // a phone records nothing: only the wall on screen is connected
        #else
        return !(c.liveOnly ?? false)
        #endif
    }
    /// Every wall, Home first, then the others in the order they first appear.
    var walls: [String] {
        var out = [String]()
        for c in cameras { let g = group(of: c); if !out.contains(g) { out.append(g) } }
        // Home leads when it has cameras; an empty Home is not offered beside walls that have some
        if let i = out.firstIndex(of: "Home") { out.remove(at: i); out.insert("Home", at: 0) }
        return out.isEmpty ? ["Home"] : out
    }
    /// After cameras come or go: a wall that no longer exists gives way to the first that does.
    private func settleWall() {
        if !walls.contains(wall) { wall = walls[0]; UserDefaults.standard.set(wall, forKey: "wall") }
    }
    /// The cameras shown on the wall now selected.
    var visible: [SavedCamera] { cameras.filter { group(of: $0) == wall } }
    /// Cameras whose players should be running: the always-on ones plus whatever wall is on screen.
    private var activeIDs: Set<UUID> { Set(cameras.filter { (alwaysOn($0) || group(of: $0) == wall) && !locked($0) }.map { $0.id }) }

    /// False in the Mac App Store's copy while more than four cameras need Camdwell Plus. Always true in the copy
    /// downloaded from the website, which has no limit. (The iPhone app asks `Plus` itself.)
    @Published var plusOpen = true { didSet { if plusOpen != oldValue { startStreams() } } }
    /// Past the free cameras: neither connected, shown nor recorded.
    func locked(_ cam: SavedCamera) -> Bool { !plusOpen && beyondFree(cam, free: 4) }

    /// Switch the wall on screen: start that wall's view-only cameras and stop the ones left behind (the always-on cameras keep running and recording).
    func show(wall name: String) {
        guard name != wall else { return }
        wall = name
        UserDefaults.standard.set(name, forKey: "wall")
        startStreams()
    }
    private var secrets = [String: DeviceSecret]()
    #if os(iOS)
    private static let unseenCountsAsDown = false       // a tile that is off screen is simply resting
    #else
    private static let unseenCountsAsDown = true
    #endif
    private var watch: Timer?
    private var lastSearch = 0.0
    private var searching = false
    private let file: URL

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Camdwell", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("cameras.json")
        if let d = try? Data(contentsOf: file), let c = try? JSONDecoder().decode([SavedCamera].self, from: d) { cameras = c }
        if let d = try? Data(contentsOf: hintFile), let h = try? JSONDecoder().decode([String: SavedCamera].self, from: d) { hints = h }
        settleWall()
        startStreams()
        watch = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.check() }
    }

    /// The wall player for a camera. Players are made once and keep running, so recording does not depend on what is on screen.
    func player(_ cam: SavedCamera) -> LivePlayer {
        if let p = Players.wall[cam.id] { return p }
        let p = LivePlayer()
        #if os(iOS)
        p.listens = false            // a tile is never heard: the large view has a player of its own
        #endif
        if UserDefaults.standard.bool(forKey: "record"), alwaysOn(cam) { p.recordAs = cam.id.uuidString }
        Players.wall[cam.id] = p
        if let (url, c) = stream(cam, main: false) { p.play(url, c) }
        else {
            #if os(iOS)
            p.halt("This camera's login is not saved on this device. Change its login to type it again.")
            #else
            p.status = "This camera's login is not saved on this Mac. Remove it and add it again."
            #endif
        }
        return p
    }

    private func startStreams() {
        let active = activeIDs
        for (id, p) in Players.wall where !active.contains(id) { p.stop(); Players.wall[id] = nil }
        #if !os(iOS)
        for c in cameras where active.contains(c.id) { _ = player(c) }      // on a phone a tile connects when it comes on screen
        #endif
    }

    /// Lets go of a camera whose tile has left the screen (the phone and tablet app).
    func rest(_ cam: SavedCamera) {
        guard let p = Players.wall[cam.id] else { return }
        p.stop(); Players.wall[cam.id] = nil
    }

    /// Adds cameras that need no login from a camera list saved by another copy of Camdwell (its cameras.json). Cameras whose
    /// login is in that other device's Keychain cannot come across this way. Returns how many were added and how many were left out.
    /// `nil` when the file is not a camera list at all, so the caller can say so.
    @discardableResult func importList(_ data: Data) -> (added: Int, skipped: Int)? {
        guard let list = try? JSONDecoder().decode([SavedCamera].self, from: data) else { return nil }
        var added = 0, skipped = 0, renamed = false
        for var c in list {
            if Library.isDemo(c) { continue }           // each copy of Camdwell adds its own demonstration cameras
            #if STORE
            for a in [c.ip, c.ptzHost.map { "ptz:" + $0 }, c.nvrHost.map { "nvr:" + $0 }].compactMap({ $0 }) where !a.isEmpty { Keychain.borrow(a) }
            #endif
            guard let m = c.mainURL, !m.isEmpty else {
                #if !os(iOS)
                // a list from another copy of Camdwell on this same Mac: its logins are in this Mac's Keychain already
                if !cameras.contains(where: { $0.ip == c.ip && $0.picture == c.picture && $0.mainURL == nil }), let s = secret(c.ip), c.picture < s.streams.count {
                    if cameras.contains(where: { $0.id == c.id }) { c.id = UUID() }
                    cameras.append(c); added += 1; continue
                }
                #endif
                // Its login stays on the other device, but its name, wall and where it answers are remembered, so that
                // signing in to it here (Find Cameras) gives the same camera under the same name.
                skipped += 1
                hints["\(c.ip)#\(c.picture)"] = c
                if let i = cameras.firstIndex(where: { $0.ip == c.ip && $0.picture == c.picture && $0.mainURL == nil }) {
                    cameras[i].name = c.name; cameras[i].group = c.group; renamed = true
                }
                continue
            }
            if cameras.contains(where: { $0.mainURL == m }) { continue }
            if cameras.contains(where: { $0.id == c.id }) { c.id = UUID() }
            cameras.append(c); added += 1
        }
        saveHints()
        if added > 0 || renamed { save(); settleWall(); startStreams() }
        return (added, skipped)
    }

    /// What another device's camera list said about cameras whose login it kept: "address#picture" to its entry there.
    private var hints = [String: SavedCamera]()
    private var hintFile: URL { file.deletingLastPathComponent().appendingPathComponent("known-cameras.json") }
    private func saveHints() { if let d = try? JSONEncoder().encode(hints) { try? d.write(to: hintFile, options: .atomic) } }
    /// Cameras named in another device's list and not signed in to here yet: their address and where they answer ONVIF.
    var hinted: [String: String?] {
        var out = [String: String?]()
        for h in hints.values where !cameras.contains(where: { $0.ip == h.ip && $0.mainURL == nil }) { out[h.ip] = h.onvif }
        return out
    }

    // MARK: demonstration cameras and the free limit

    static func isDemo(_ c: SavedCamera) -> Bool { c.mainURL?.hasPrefix("demo://") == true && c.subURL?.hasPrefix("demo://") != false }
    var hasDemo: Bool { cameras.contains { Library.isDemo($0) } }

    /// Puts the demonstration cameras that ship inside the app on a wall called Demo. On a Mac the first is recorded, as
    /// a camera of one's own is, so that the timeline, the events and the recordings have something to show.
    func addDemo() {
        guard !hasDemo else { show(wall: "Demo"); return }
        for i in 1...6 {
            var c = SavedCamera(name: "Demo Camera \(i)", ip: "demo", picture: 0, width: 640, height: 360)
            c.group = "Demo"; c.liveOnly = true; c.mainURL = "demo://demo\(i)"; c.subURL = c.mainURL
            #if !os(iOS)
            if i == 1 { c.liveOnly = false }
            #endif
            cameras.append(c)
        }
        save(); show(wall: "Demo"); startStreams()
    }

    func removeDemo() {
        #if !os(iOS)
        for c in cameras where Library.isDemo(c) { FloatWindow.shared.closeIfShowing(c.id); Detection.shared.forget(camera: c.id.uuidString) }
        #endif
        cameras.removeAll { Library.isDemo($0) }
        save(); settleWall(); startStreams()
    }

    /// The free cameras, once chosen, stay the same ones.
    private var freeKept: [UUID] = (UserDefaults.standard.stringArray(forKey: "freeCameras") ?? []).compactMap { UUID(uuidString: $0) }

    /// Whether a camera is past the free limit. The free ones are chosen the first time the limit applies, starting
    /// with the wall on screen, so the wall being looked at is never all locks; a place freed by a removed camera
    /// is filled the same way. Demonstration cameras do not count.
    func beyondFree(_ cam: SavedCamera, free: Int) -> Bool {
        guard !Library.isDemo(cam) else { return false }
        let real = cameras.filter { !Library.isDemo($0) }
        guard !real.isEmpty else { return false }
        var kept = Array(freeKept.filter { id in real.contains { $0.id == id } }.prefix(free))
        for c in visible + real where kept.count < free && !Library.isDemo(c) && !kept.contains(c.id) { kept.append(c.id) }
        if kept != freeKept { freeKept = kept; UserDefaults.standard.set(kept.map { $0.uuidString }, forKey: "freeCameras") }
        return !kept.contains(cam.id)
    }

    // MARK: cameras watched through a Camdwell server

    /// The servers whose cameras are on the walls.
    var servers: [String] { var out = [String](); for c in cameras { if let s = c.server, !out.contains(s) { out.append(s) } }; return out }

    /// Makes the walls match what the server at `base` has now: new cameras appear, removed ones go, names follow.
    /// A camera on the server's main wall goes on a wall called Remote here, so it does not mix with this device's own.
    @discardableResult func syncServer(_ base: String, _ list: [[String: Any]]) -> (added: Int, removed: Int) {
        var added = 0, seen = Set<String>()
        let host = URL(string: base)?.host ?? base
        for e in list {
            guard let id = e["id"] as? String, !id.isEmpty else { continue }
            seen.insert(id)
            let name = e["name"] as? String ?? "Camera"
            let wall = (e["group"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            // the address carries what the player needs to know about the camera's sound
            let kind = e["audio"] as? String ?? "", rate = e["audioRate"] as? Int ?? 0
            let live = "\(base)/live/\(id).mp4" + (kind.isEmpty ? "" : "?a=\(kind)&r=\(rate)")
            var c = cameras.first { $0.server == base && $0.serverID == id }
                ?? SavedCamera(name: name, ip: host, picture: 0, width: 0, height: 0)
            let new = c.server == nil
            let itsWall = wall.isEmpty ? "Remote" : "Remote · " + wall
            // a name or wall the user changed here stays; one still as the server gave it follows the server
            if new || c.serverName == nil || c.name == c.serverName { c.name = name }
            if new || c.serverWall == nil || c.group == c.serverWall { c.group = itsWall }
            c.serverName = name; c.serverWall = itsWall
            c.ip = host
            c.maker = (e["maker"] as? String).flatMap { $0.isEmpty ? nil : $0 }; c.model = (e["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            c.width = e["width"] as? Int ?? c.width; c.height = e["height"] as? Int ?? c.height
            c.liveOnly = true
            c.mainURL = live; c.subURL = live
            c.server = base; c.serverID = id
            c.serverHD = e["hd"] as? Bool
            c.serverRecords = e["lookBack"] as? Bool ?? !(e["liveOnly"] as? Bool ?? false)
            c.serverOwnPace = !((e["liveOnly"] as? Bool ?? false) && !(e["recorder"] as? String ?? "").isEmpty)
            let turns = e["ptz"] as? Bool ?? false
            c.ptzService = turns ? "server" : nil; c.ptzProfile = turns ? id : nil
            if new { cameras.append(c); added += 1 } else if let i = cameras.firstIndex(where: { $0.id == c.id }) { cameras[i] = c }
        }
        // A camera this device also reaches directly gets its look-back from the server's recording of it.
        // A camera found on the network is known by its address. One added by its stream address (through a relay,
        // where many cameras share one address) is known by its address and its name together, and takes the server's
        // look-back whatever the server does with that camera itself (it may only show it, and look back through
        // another recorder's files).
        func plain(_ s: String) -> String { s.lowercased().split(separator: " ").joined(separator: " ") }
        for i in cameras.indices where cameras[i].server == nil {
            let mine = cameras[i]
            let match = mine.mainURL == nil
                ? list.first { ($0["ip"] as? String) == mine.ip && !($0["liveOnly"] as? Bool ?? false) }
                : list.first { ($0["ip"] as? String) == mine.ip && ($0["lookBack"] as? Bool ?? false) && plain($0["name"] as? String ?? "") == plain(mine.name) }
            if let id = match?["id"] as? String { cameras[i].recServer = base; cameras[i].recID = id }
            else if cameras[i].recServer == base { cameras[i].recServer = nil; cameras[i].recID = nil }
        }
        let gone = cameras.filter { $0.server == base && !seen.contains($0.serverID ?? "") }
        cameras.removeAll { c in gone.contains { $0.id == c.id } }
        save(); settleWall(); startStreams()
        return (added, gone.count)
    }

    /// Takes a server's cameras off the walls and forgets its password.
    func removeServer(_ base: String) {
        cameras.removeAll { $0.server == base }
        for i in cameras.indices where cameras[i].recServer == base { cameras[i].recServer = nil; cameras[i].recID = nil }
        ServerLink.shared.forget(base)
        save(); settleWall(); startStreams()
    }

    // MARK: turn and zoom for a camera shown through a relay

    /// The same camera as a connected Camdwell server offers it, when the server can turn it: used when this device
    /// cannot reach the camera itself.
    func serverTwin(of cam: SavedCamera) -> SavedCamera? {
        guard cam.server == nil else { return nil }
        return cameras.first { $0.server != nil && $0.ptzService == "server" && $0.name == cam.name && ($0.group == "Remote · " + group(of: cam) || (group(of: cam) == "Home" && $0.group == "Remote")) }
    }

    /// The login used to turn and zoom: the camera's own, or the one saved for a relayed camera's real address.
    func ptzLogin(_ cam: SavedCamera) -> Credentials? {
        guard let h = cam.ptzHost else { return login(cam) }
        return secret("ptz:" + h).map { Credentials(user: $0.user, password: $0.password, allowPlain: $0.allowPlain ?? false) }
    }

    enum PTZSetup { case ok, refused, cannotMove(String), unreachable, notSaved }

    /// Asks the camera at `address` (its own address, optionally with ":port") once whether it accepts the login and
    /// can turn, and if so attaches that to `cam`. Waits on the network: call it off the main thread.
    func setUpPTZ(_ cam: SavedCamera, address: String, user: String, password: String) -> PTZSetup {
        let host = address.trimmingCharacters(in: .whitespaces).split(separator: ":").first.map(String.init) ?? ""
        switch PTZProbe.ask(address: address, user: user, password: password) {
        case .refused: return .refused
        case .cannotMove(let why): return .cannotMove(why)
        case .unreachable: return .unreachable
        case .found(let device, let service, let profile):
            let sec = DeviceSecret(user: user, password: password, allowPlain: false, streams: [])
            var ok = false
            DispatchQueue.main.sync {
                guard let d = try? JSONEncoder().encode(sec), Keychain.save("ptz:" + host, d),
                      let i = self.cameras.firstIndex(where: { $0.id == cam.id }) else { return }
                self.secrets["ptz:" + host] = sec
                self.cameras[i].ptzHost = host; self.cameras[i].onvif = device
                self.cameras[i].ptzService = service; self.cameras[i].ptzProfile = profile
                self.save(); ok = true
            }
            return ok ? .ok : .notSaved
        }
    }

    func removePTZ(_ cam: SavedCamera) {
        guard let i = cameras.firstIndex(where: { $0.id == cam.id }), let h = cameras[i].ptzHost else { return }
        cameras[i].ptzHost = nil; cameras[i].onvif = nil; cameras[i].ptzService = nil; cameras[i].ptzProfile = nil
        if !cameras.contains(where: { $0.ptzHost == h }) { Keychain.delete("ptz:" + h); secrets["ptz:" + h] = nil }
        save()
    }

    /// Adds one stream by its address (no login in the Keychain; a login may be written into the address itself).
    func addStream(name: String, main: String, sub: String, wall: String) {
        let w = wall.trimmingCharacters(in: .whitespaces)
        cameras.append(SavedCamera(name: name, ip: URL(string: main)?.host ?? "", picture: 0, width: 0, height: 0,
                                   group: w.isEmpty || w == "Home" ? nil : wallNamed(w), liveOnly: true, mainURL: main, subURL: sub.isEmpty ? main : sub))
        save(); settleWall(); startStreams()
        #if os(iOS)
        if let c = cameras.last { show(wall: group(of: c)) }
        #endif
    }

    enum RecorderCheck { case ok, refused, unknown }
    /// The track and make of a camera on that recorder, for `checkRecorder`. Main thread.
    func recorderFacts(host: String) -> (track: String?, vendor: String?) {
        let cam = cameras.first { $0.nvrHost == host }
        return (cam?.nvrTrack, cam?.nvrVendor)
    }
    /// The user name saved for a recorder, if any.
    func recorderUser(host: String) -> String? { nvrSecret(host)?.user }
    /// Asks the recorder once whether it accepts a login (by asking it to describe one live stream). Call off the main thread.
    /// `track` and `vendor` are what the cameras say of that recorder, read with `recorderFacts` on the main thread
    /// (the camera list belongs to the main thread, so this call, which waits on the network, does not read it).
    func checkRecorder(host: String, user: String, password: String, track: String? = nil, vendor: String? = nil) -> RecorderCheck {
        let track = track ?? "101"
        let path = vendor == "uniview" ? "/unicast/c\(track)/s0/live" : "/Streaming/Channels/\(track)"
        let r = CameraLogin.describe("rtsp://\(host):554\(path)", Credentials(user: user, password: password, allowPlain: true))
        return r.status == 200 ? .ok : (r.status == 401 || r.status == 403 || r.status == -401) ? .refused : .unknown
    }

    /// A copy of the camera list for another device: names, walls and addresses, never a login from the Keychain.
    func exportList() -> Data? {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        // an address may carry its login (rtsp://user:password@…): the list keeps the address only, and the camera
        // that comes of it on the other device asks for its login again
        func bare(_ u: String?) -> String? {
            guard let u, var c = URLComponents(string: u), c.user != nil || c.password != nil else { return u }
            c.user = nil; c.password = nil
            return c.string ?? u
        }
        return try? e.encode(cameras.filter { !Library.isDemo($0) }.map { var c = $0; c.mainURL = bare(c.mainURL); c.subURL = bare(c.subURL); return c })
    }

    /// The recorders the cameras name, and whether a login is saved for each.
    var recorders: [(host: String, saved: Bool)] {
        var seen = [String]()
        for c in cameras { if let h = c.nvrHost, !h.isEmpty, !seen.contains(h) { seen.append(h) } }
        return seen.sorted().map { ($0, nvrSecret($0) != nil) }
    }

    private func check() {
        let now = Date().timeIntervalSince1970
        // a camera counts as not connected only after ten seconds without a picture, so starting up is not reported as a fault
        let active = activeIDs
        let down = cameras.filter { c in
            guard active.contains(c.id) else { return false }
            guard let p = Players.wall[c.id] else { return Library.unseenCountsAsDown }
            return !p.live && (p.downSince.map { now - $0 > 10 } ?? false)
        }
        if down.count != offline { offline = down.count }
        // A camera that has been gone for a minute may have been given a new address by the router: look for it by its
        // hardware address, at most once every five minutes.
        #if os(iOS)
        return          // a phone cannot read hardware addresses, so it cannot follow a camera to a new address
        #else
        let lost = down.filter { c in c.mac != nil && (Players.wall[c.id]?.downSince).map { now - $0 > 60 } == true }
        guard !lost.isEmpty, !searching, now - lastSearch > 300 else { return }
        searching = true; lastSearch = now
        DispatchQueue.global(qos: .utility).async {
            let found = CamDiscovery.scan()
            DispatchQueue.main.async {
                self.searching = false
                for c in lost {
                    if let d = found.first(where: { $0.mac != nil && $0.mac == c.mac }), d.ip != c.ip { self.moved(from: c.ip, to: d.ip) }
                }
            }
        }
        #endif
    }

    /// A device turned up at a new address: its login and stream addresses follow it.
    private func moved(from old: String, to new: String) {
        guard var s = secret(old), !cameras.contains(where: { $0.ip == new }) else { return }
        func swap(_ u: String?) -> String? {
            guard let u, var c = URLComponents(string: u) else { return u }
            if c.host == old { c.host = new }
            return c.string ?? u
        }
        s.streams = s.streams.map { $0.map { swap($0) ?? $0 } }
        guard let data = try? JSONEncoder().encode(s), Keychain.save(new, data) else { return }
        Keychain.delete(old); secrets[old] = nil; secrets[new] = s
        for i in cameras.indices where cameras[i].ip == old {
            cameras[i].ip = new
            cameras[i].onvif = swap(cameras[i].onvif); cameras[i].ptzService = swap(cameras[i].ptzService)
            if let p = Players.wall[cameras[i].id], let (url, c) = stream(cameras[i], main: false) { p.play(url, c) }
        }
        save()
    }

    /// A name a person would recognise. Cameras often report only "IPC" or their model number as their name.
    static func niceName(_ d: FoundDevice, _ det: CameraDetails, picture i: Int, of n: Int) -> String {
        let tail = String(d.ip.split(separator: ".").last ?? "")
        let given = (d.name ?? "").trimmingCharacters(in: .whitespaces)
        let dull = given.isEmpty || given == det.model || given == d.model
            || given.range(of: "^(onvif|ipc|ipnc|ip.?camera|camera|nvr|dvr|hikvision|uniview|dahua|embedded)[ _\\-]?", options: [.regularExpression, .caseInsensitive]) != nil
            || given.range(of: "^[A-Z0-9]+[-_][A-Z0-9\\-_]+$", options: .regularExpression) != nil          // looks like a model number
        let base = dull ? (d.kind == .recorder ? "Recorder" : "Camera") + " " + tail : given
        return n == 1 ? base : "\(base) · \(i + 1)"
    }

    /// The name a picture would be given: the one it has, one another device's list gave it, or a plain one.
    func proposedName(_ d: FoundDevice, _ det: CameraDetails, picture i: Int) -> String {
        cameras.first { $0.ip == d.ip && $0.picture == i }?.name ?? hints["\(d.ip)#\(i)"]?.name ?? Library.niceName(d, det, picture: i, of: det.channels.count)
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
    /// `only` names the pictures wanted (all when nil), `names` what to call them, `wall` where new ones go.
    @discardableResult func add(_ d: FoundDevice, _ det: CameraDetails, _ c: Credentials, only: Set<Int>? = nil, names: [Int: String] = [:], wall: String? = nil) -> Bool {
        let s = DeviceSecret(user: c.user, password: c.password, allowPlain: c.allowPlain, streams: det.channels.map { [$0.main.url, $0.sub.url] })
        guard let data = try? JSONEncoder().encode(s), Keychain.save(d.ip, data) else { return false }
        secrets[d.ip] = s
        // Adding a device again (a new password, say) starts from the record already kept for each picture and changes
        // only what the new login defines: its names, place, turn-and-zoom host, recorder and server fields all stay.
        // Streams given by address and server cameras at the same address are other cameras and are never touched.
        let mine: (SavedCamera) -> Bool = { $0.ip == d.ip && $0.mainURL == nil && $0.server == nil }
        let n = det.channels.count
        cameras.removeAll { mine($0) && $0.picture >= n }
        var firstNew: SavedCamera?
        for (i, ch) in det.channels.enumerated() {
            let old = cameras.firstIndex { mine($0) && $0.picture == i }
            if old == nil, let only, !only.contains(i) { continue }
            let hint = hints["\(d.ip)#\(i)"]
            let typed = names[i]?.trimmingCharacters(in: .whitespaces) ?? ""
            if let k = old {
                if !typed.isEmpty { cameras[k].name = typed }
                cameras[k].maker = det.manufacturer ?? d.brand ?? cameras[k].maker
                cameras[k].model = det.model ?? d.model ?? cameras[k].model
                cameras[k].width = ch.main.width; cameras[k].height = ch.main.height
                cameras[k].mac = d.mac ?? cameras[k].mac
                cameras[k].onvif = d.onvif ?? cameras[k].onvif
                cameras[k].ptzService = det.ptzService ?? cameras[k].ptzService
                cameras[k].ptzProfile = ch.ptzProfile ?? cameras[k].ptzProfile
                continue
            }
            let name = !typed.isEmpty ? typed : hint?.name ?? Library.niceName(d, det, picture: i, of: n)
            var cam = SavedCamera(name: name, ip: d.ip, maker: det.manufacturer ?? d.brand, model: det.model ?? d.model,
                                  picture: i, width: ch.main.width, height: ch.main.height, mac: d.mac,
                                  onvif: d.onvif, ptzService: det.ptzService, ptzProfile: ch.ptzProfile)
            let w = (wall ?? "").trimmingCharacters(in: .whitespaces)
            cam.group = w.isEmpty ? hint?.group : (w == "Home" ? nil : wallNamed(w))
            cameras.append(cam)
            if firstNew == nil { firstNew = cam }
        }
        save()
        settleWall()
        #if os(iOS)
        if let f = firstNew { show(wall: group(of: f)) }      // the wall the new cameras went to is the one shown
        #endif
        startStreams()
        for c in cameras where c.ip == d.ip { if let (url, cr) = stream(c, main: false) { Players.wall[c.id]?.play(url, cr) } }
        return true
    }

    /// Where to play a camera from. `main` is the full picture, otherwise the light one for the wall.
    func stream(_ cam: SavedCamera, main: Bool) -> (URL, Credentials)? {
        if let direct = main ? cam.mainURL : cam.subURL, let u = URL(string: direct) {
            // a Camdwell server sends a camera's lighter stream unless the full-quality one is asked for by name
            if main, cam.server != nil, cam.serverHD == true, var c = URLComponents(url: u, resolvingAgainstBaseURL: false) {
                c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: "q", value: "hd")]
                if let hd = c.url { return (hd, Credentials(user: "", password: "", allowPlain: true)) }
            }
            return (u, Credentials(user: "", password: "", allowPlain: true))
        }
        guard let s = secret(cam.ip), cam.picture < s.streams.count, let u = URL(string: s.streams[cam.picture][main ? 0 : 1]) else { return nil }
        return (u, Credentials(user: s.user, password: s.password, allowPlain: s.allowPlain ?? false))
    }

    /// For a camera on a Hikvision recorder whose login is saved here: what asks that recorder to send a complete
    /// picture on the stream being watched, now rather than at its next turn (see `KeyWatch`). nil for any other camera.
    func keyAsk(_ cam: SavedCamera, main: Bool) -> (() -> Void)? {
        guard cam.server == nil, cam.nvrVendor == "hik", let host = cam.nvrHost, let full = cam.nvrTrack, let s = nvrSecret(host),
              let track = main ? full : RecorderPlayback.lighterTrack(vendor: cam.nvrVendor, track: full),
              let key = RecorderKey(host: host, track: track, Credentials(user: s.user, password: s.password, allowPlain: s.allowPlain ?? false)) else { return nil }
        return {
            DispatchQueue.global(qos: .userInitiated).async {
                let status = key.status()
                // kept in the system log (no logins in it), so that whether a recorder honours the request can be seen
                Logger(subsystem: "com.stephentemkin.camdwell", category: "stream").notice("\(host, privacy: .public) stream \(track, privacy: .public): asked for a full picture, recorder answered \(status)")
            }
        }
    }

    /// Whether a camera has a full-quality stream and a lighter one to choose between.
    func twoStreams(_ cam: SavedCamera) -> Bool {
        guard let a = stream(cam, main: true)?.0, let b = stream(cam, main: false)?.0 else { return false }
        return a != b
    }

    /// Whether a camera's recorded footage can be asked for in full quality or lighter. A recorder found to keep no
    /// lighter footage is not asked for it again.
    func twoRecorded(_ cam: SavedCamera) -> Bool {
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        guard let a = lookBack(cam, from: t, main: true)?.0, let b = lookBack(cam, from: t, main: false)?.0, a != b else { return false }
        return !(a.scheme == "rtsp" && StreamChoice.noLighter.contains(cam.nvrHost ?? ""))
    }

    func login(_ cam: SavedCamera) -> Credentials? { secret(cam.ip).map { Credentials(user: $0.user, password: $0.password, allowPlain: $0.allowPlain ?? false) } }

    /// Whether this camera's recorder can be asked for old footage.
    func canLookBack(_ cam: SavedCamera) -> Bool { if cam.server != nil { return cam.serverRecords == true }; if cam.recServer != nil, cam.recID != nil { return true }; return cam.nvrHost != nil && cam.nvrTrack != nil && nvrSecret(cam.nvrHost ?? "") != nil }

    /// The Camdwell server whose recording is played when this camera is looked back through, and the camera's name
    /// there; nil for a camera that looks back another way (or not at all).
    func lookBackServer(_ cam: SavedCamera) -> (base: String, id: String)? {
        let direct = cam.server == nil && cam.nvrHost != nil && cam.nvrTrack != nil && cam.nvrHost.flatMap({ nvrSecret($0) }) != nil
        guard !direct, let base = cam.server ?? cam.recServer, let id = cam.server != nil ? cam.serverID : cam.recID else { return nil }
        return (base, id)
    }

    /// Whether this camera's recording can be played faster or slower and stepped through one picture at a time:
    /// only one that a Camdwell server plays from its own disk. A recorder plays at its own pace.
    func variableSpeed(_ cam: SavedCamera) -> Bool {
        guard let (base, id) = lookBackServer(cam) else { return false }
        let entry = cam.server != nil ? cam : cameras.first { $0.server == base && $0.serverID == id }
        return entry?.serverOwnPace ?? true
    }

    /// The recorded-video stream for a time, straight from the camera's recorder. `span` seconds are asked for.
    /// `main`: the full-quality footage (true), the lighter (false), or whichever the source gives by itself (nil). A
    /// source that does not hold the one asked for plays the other.
    func lookBack(_ cam: SavedCamera, from: Date, span: TimeInterval = 7200, main: Bool? = nil) -> (URL, Credentials)? {
        // A camera this device reaches itself, with a recorder whose login is saved here, is looked back through that
        // recorder directly: its footage comes with its sound, which a server passing the footage on does not carry.
        if let (base, id) = lookBackServer(cam) {
            // the server's own recording, from the nearest complete picture at or before that moment. (`gaps=1`: each
            // picture comes with its true length, a break in the recording included, so the clock here keeps to the picture.)
            guard let u = URL(string: "\(base)/play/\(id).mp4?t=\(Int(from.timeIntervalSince1970))&tz=\(TimeZone.current.secondsFromGMT(for: from))" + (main.map { $0 ? "&q=hd" : "&q=sd" } ?? "")
                              + "&\(PictureLength.asking)=1") else { return nil }
            return (u, Credentials(user: "", password: ""))
        }
        guard let host = cam.nvrHost, let full = cam.nvrTrack, let s = nvrSecret(host) else { return nil }
        let track = main == false ? RecorderPlayback.lighterTrack(vendor: cam.nvrVendor, track: full) ?? full : full
        guard let u = RecorderPlayback.url(host: host, vendor: cam.nvrVendor, track: track, from: from, span: span) else { return nil }
        return (u, Credentials(user: s.user, password: s.password, allowPlain: s.allowPlain ?? false))
    }

    /// A recorder's login. Kept apart from camera logins ("nvr:" in front), so a recorder that is also on the wall as a device keeps both.
    private func nvrSecret(_ host: String) -> DeviceSecret? {
        guard !host.isEmpty else { return nil }
        if let s = secret("nvr:" + host) { return s }
        // logins saved by 0.3.0 were kept under the bare address: move them across once
        if let old = secret(host), old.streams.isEmpty, let d = try? JSONEncoder().encode(old), Keychain.save("nvr:" + host, d) {
            Keychain.delete(host); secrets[host] = nil; secrets["nvr:" + host] = old
            return old
        }
        return nil
    }

    /// Save a recorder's login so its footage can be played (used by the one-off setup hook).
    @discardableResult func saveNVRLogin(host: String, user: String, password: String) -> Bool {
        let sec = DeviceSecret(user: user, password: password, allowPlain: true, streams: [])
        guard let d = try? JSONEncoder().encode(sec), Keychain.save("nvr:" + host, d) else { return false }
        secrets["nvr:" + host] = sec
        objectWillChange.send()            // screens that say whether a login is saved show it at once
        return true
    }

    /// Puts a camera on another wall ("Home" or an empty name = the main wall).
    func move(_ cam: SavedCamera, toWall name: String) {
        guard let i = cameras.firstIndex(where: { $0.id == cam.id }) else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        cameras[i].group = n.isEmpty || n.lowercased() == "home" ? nil : wallNamed(String(n.prefix(40)))
        save()
        settleWall()
        startStreams()
    }

    /// A wall name as it is already written, when one differs only in capitals ("shop" joins "Shop").
    func wallNamed(_ n: String) -> String { walls.first { $0.lowercased() == n.lowercased() } ?? n }

    /// Gives a wall another name. Home, the main wall, keeps its name.
    func renameWall(_ old: String, to name: String) {
        let n = String(name.trimmingCharacters(in: .whitespaces).prefix(40))
        guard old != "Home", !n.isEmpty, n != old else { return }
        let target: String? = n.lowercased() == "home" ? nil : wallNamed(n)
        for i in cameras.indices where group(of: cameras[i]) == old { cameras[i].group = target }
        if wall == old { wall = target ?? "Home"; UserDefaults.standard.set(wall, forKey: "wall") }
        save(); settleWall(); startStreams()
    }

    /// Puts one tile in front of another on its wall.
    func reorder(_ id: UUID, before target: UUID) {
        guard id != target, let from = cameras.firstIndex(where: { $0.id == id }) else { return }
        let c = cameras.remove(at: from)
        guard let to = cameras.firstIndex(where: { $0.id == target }) else { cameras.insert(c, at: min(from, cameras.count)); return }
        cameras.insert(c, at: to)
        save()
    }

    /// Forgets a recorder's login.
    func removeNVRLogin(host: String) {
        Keychain.delete("nvr:" + host); secrets["nvr:" + host] = nil
        objectWillChange.send()
    }

    func rename(_ cam: SavedCamera, _ name: String) {
        guard let i = cameras.firstIndex(where: { $0.id == cam.id }), !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        cameras[i].name = name
        save()
    }

    #if DEVTOOLS
    /// For the tests: records a camera (and its login) under another address, as if that were where it used to be.
    func pretendMoved(from real: String, to fake: String) -> Bool {
        moved(from: real, to: fake)
        return cameras.contains { $0.ip == fake }
    }
    #endif

    func remove(_ cam: SavedCamera) {
        Detection.shared.forget(camera: cam.id.uuidString)
        cameras.removeAll { $0.id == cam.id }
        if !cameras.contains(where: { $0.ip == cam.ip }) { Keychain.delete(cam.ip); secrets[cam.ip] = nil }
        if let h = cam.ptzHost, !cameras.contains(where: { $0.ptzHost == h }) { Keychain.delete("ptz:" + h); secrets["ptz:" + h] = nil }
        if let h = cam.nvrHost, !cameras.contains(where: { $0.nvrHost == h }) { Keychain.delete("nvr:" + h); secrets["nvr:" + h] = nil }
        save()
        settleWall()
        startStreams()
    }

    func removeAll() {
        for ip in Set(cameras.map { $0.ip }) { Keychain.delete(ip) }
        for h in Set(cameras.compactMap { $0.ptzHost }) { Keychain.delete("ptz:" + h) }
        for h in Set(cameras.compactMap { $0.nvrHost }) { Keychain.delete("nvr:" + h) }
        for s in servers { ServerLink.shared.forget(s) }
        cameras = []; secrets = [:]
        save()
        settleWall()
        startStreams()
    }
}

/// The choice between a camera's full-quality stream (HD) and its lighter one (SD) where one camera fills the view.
enum StreamChoice {
    /// Recorders that sent nothing when asked for lighter footage, and when (main thread). One that was only slow
    /// is asked again after ten minutes.
    private static var refusedLighter = [String: Date]()
    static var noLighter: Set<String> { Set(refusedLighter.filter { Date().timeIntervalSince($0.value) < 600 }.keys) }
    static func noteNoLighter(_ host: String) { refusedLighter[host] = Date() }

    /// `pref` is the choice kept from one camera to the next: "hd", "sd", or nothing while it has never been made. Until
    /// then a camera this device reaches itself is shown in full quality, and one that comes through a server (often
    /// over the internet) in the lighter stream.
    static func wantsHD(_ pref: String, _ cam: SavedCamera) -> Bool { pref == "hd" || (pref.isEmpty && cam.server == nil) }

    /// What is said about the stream on screen: "HD · 1920×1080 · 3.2 Mbit/s".
    static func words(quality: String, picture: String, kbps: Int) -> String {
        [quality.uppercased(), picture, kbps > 0 ? RateMeter.words(kbps) : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
