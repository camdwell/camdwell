import Foundation
#if canImport(Network)
import Network
#endif

/// One device on the local network that looks like a camera or a video recorder.
public struct FoundDevice: Codable {
    public enum Kind: String, Codable { case camera, recorder, possible }
    public var ip: String
    public var mac: String?
    public var kind: Kind
    public var brand: String?
    public var model: String?
    public var name: String?
    /// ONVIF service address, when the device answered ONVIF discovery or an ONVIF request.
    public var onvif: String?
    /// Ports that speak RTSP (video streaming).
    public var rtspPorts: [Int]
    public var openPorts: [Int]
    /// How it was found, in the order the evidence came in. For people, not for parsing.
    public var foundBy: [String]
    /// True when the device asked for a login before describing its video. Nearly all do.
    public var needsLogin: Bool
}

public struct ScanOptions {
    public var sweep = true
    public var timeout = 0.6
    /// Called with short progress messages.
    public var log: (String) -> Void = { _ in }
    public init() {}
}

private final class Evidence {
    var open = Set<UInt16>()
    var onvif: String?
    var onvifConfirmed = false
    var nvt = false
    var scopes = [String]()
    var rtsp = Set<UInt16>()
    var texts = [String]()          // server headers, page titles, realms: anything that may name the maker
    var foundBy = [String]()
    var needsLogin = false
    func by(_ s: String) { if !foundBy.contains(s) { foundBy.append(s) } }
}

private func firstMatch(_ pattern: String, _ text: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
          let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), m.numberOfRanges > 1,
          let r = Range(m.range(at: 1), in: text) else { return nil }
    return text[r].trimmingCharacters(in: .whitespacesAndNewlines)
}

private func header(_ name: String, _ text: String) -> String? { firstMatch("(?:^|\\n)" + name + ":[ \\t]*([^\\r\\n]*)", text) }

/// Makers recognised by a word in what the device says about itself. The first word is what is shown.
private let makers: [(String, [String])] = [
    ("Hikvision", ["hikvision", "hik-", "webs/hik", "app-webs", "dnvrs-webs", "dvrdvs", "ds-2", "ds-7", "ds-9", "embedded net dvr", "embedded net nvr"]), ("Dahua", ["dahua", "dh-ipc", "dhip"]),
    ("Uniview", ["uniview", "unv", "ipc_unv", "nvr_unv"]), ("Axis", ["axis"]), ("Reolink", ["reolink"]), ("Amcrest", ["amcrest"]),
    ("TP-Link", ["tp-link", "tplink", "tapo", "vigi"]), ("Hanwha", ["hanwha", "wisenet", "samsung techwin"]),
    ("Ubiquiti", ["ubiquiti", "unifi", "ubnt"]), ("Foscam", ["foscam"]), ("Vivotek", ["vivotek"]), ("Bosch", ["bosch"]),
    ("EZVIZ", ["ezviz"]), ("Imou", ["imou"]), ("Tiandy", ["tiandy"]), ("Xiongmai", ["xiongmai", "xmeye", "netsurveillance"]),
    ("Avigilon", ["avigilon"]), ("Mobotix", ["mobotix"]), ("Lorex", ["lorex"]), ("Annke", ["annke"]), ("Wyze", ["wyze"]),
    ("Synology", ["synology"]), ("Aqara", ["aqara"]), ("go2rtc", ["go2rtc"]), ("Milesight", ["milesight"]), ("Geovision", ["geovision"]), ("Sony", ["sony"]),
    ("Panasonic", ["panasonic", "i-pro"]), ("Longse", ["longse"]), ("Sunell", ["sunell"]),
]

private func scopeValue(_ scopes: [String], _ key: String) -> String? {
    for s in scopes {
        guard let r = s.range(of: "onvif://www.onvif.org/" + key + "/", options: .caseInsensitive) else { continue }
        let v = String(s[r.upperBound...]).removingPercentEncoding ?? String(s[r.upperBound...])
        if !v.isEmpty { return v }
    }
    return nil
}

public enum CamDiscovery {
    static let wsdGroup: UInt32 = 239 << 24 | 255 << 16 | 255 << 8 | 250
    /// 554 and 8554 are RTSP; 80, 8080, 8899 and 2020 are where ONVIF usually answers; 8000 (Hikvision), 37777 (Dahua)
    /// and 34567 (Xiongmai) are the makers' own service ports.
    static let ports: [UInt16] = [554, 8554, 80, 8080, 8899, 2020, 5000, 8000, 37777, 34567]

    private static func probe() -> Data {
        let id = UUID().uuidString.lowercased()
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?><e:Envelope xmlns:e="http://www.w3.org/2003/05/soap-envelope" \
        xmlns:w="http://schemas.xmlsoap.org/ws/2004/08/addressing" xmlns:d="http://schemas.xmlsoap.org/ws/2005/04/discovery" \
        xmlns:dn="http://www.onvif.org/ver10/network/wsdl"><e:Header><w:MessageID>uuid:\(id)</w:MessageID>\
        <w:To e:mustUnderstand="true">urn:schemas-xmlsoap-org:ws:2005:04:discovery</w:To>\
        <w:Action e:mustUnderstand="true">http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</w:Action></e:Header>\
        <e:Body><d:Probe><d:Types>dn:NetworkVideoTransmitter</d:Types></d:Probe></e:Body></e:Envelope>
        """.utf8)
    }

    /// Looks for cameras and recorders on every local network this Mac is on. Nothing is logged in to and no password is tried.
    public static func scan(_ opt: ScanOptions = ScanOptions()) -> [FoundDevice] {
        let nets = localNetworks()
        var ev = [UInt32: Evidence]()
        let lock = NSLock()
        func at(_ ip: UInt32) -> Evidence {
            lock.lock(); defer { lock.unlock() }
            if let e = ev[ip] { return e }
            let e = Evidence(); ev[ip] = e; return e
        }
        let mine = Set(nets.map { $0.address })
        guard !nets.isEmpty else { opt.log("This Mac is not on a local network."); return [] }
        opt.log("Networks: " + nets.map { "\($0.name) \(ipString($0.network))/\($0.prefix)" }.joined(separator: ", "))

        // 1. Ask. ONVIF cameras answer a discovery question sent to the whole network; some also announce themselves.
        let group = DispatchGroup()
        let q = DispatchQueue(label: "scan", attributes: .concurrent)
        for n in nets {
            q.async(group: group) {
                for (ip, d) in multicastQuery(from: n.address, group: wsdGroup, port: 3702, payload: probe(), wait: 3.0) {
                    let text = String(decoding: d, as: UTF8.self)
                    guard text.contains("ProbeMatch") else { continue }
                    let e = at(ip)
                    lock.lock()
                    e.by("ONVIF discovery")
                    if let x = firstMatch("XAddrs>([^<]*)<", text) {
                        // several addresses may be listed; the one on this network is the useful one
                        let all = x.split(separator: " ").map(String.init)
                        e.onvif = all.first { $0.contains(ipString(ip)) } ?? all.first
                    }
                    if let s = firstMatch("Scopes[^>]*>([^<]*)<", text) { e.scopes = s.split(separator: " ").map(String.init) }
                    if (firstMatch("Types>([^<]*)<", text) ?? "").contains("NetworkVideoTransmitter") { e.nvt = true }
                    lock.unlock()
                }
            }
            q.async(group: group) {
                let msearch = Data("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: ssdp:all\r\n\r\n".utf8)
                for (ip, d) in multicastQuery(from: n.address, group: wsdGroup, port: 1900, payload: msearch, wait: 2.6) {
                    let text = String(decoding: d, as: UTF8.self)
                    let said = [header("SERVER", text), header("ST", text), header("USN", text)].compactMap { $0 }.joined(separator: " ")
                    let low = said.lowercased()
                    // routers, TVs and printers answer too: keep only answers that name a camera or a recorder
                    guard ["camera", "ipc", "nvr", "dvr", "onvif", "networkvideo"].contains(where: { low.contains($0) })
                            || makers.contains(where: { $0.1.contains { low.contains($0) } }) else { continue }
                    let e = at(ip)
                    lock.lock(); e.by("UPnP announcement"); e.texts.append(said); lock.unlock()
                }
            }
        }
        q.async(group: group) {
            for (ip, type, name) in bonjour(wait: 3.0) {
                let e = at(ip)
                lock.lock(); e.by("Bonjour (\(type))"); e.texts.append(name); lock.unlock()
            }
        }

        // 2. Look. Cameras that do not answer are still found by the ports they keep open.
        if opt.sweep {
            var hosts = Set<UInt32>()
            for n in nets {
                // a very large network is not walked end to end: only the 256 addresses around this Mac
                let mask: UInt32 = n.prefix >= 22 ? n.mask : 0xffff_ff00
                let base = n.address & mask, count = ~mask
                if n.prefix < 22 { opt.log("\(n.name) is a large network (/\(n.prefix)); looking at \(ipString(base))/24 only.") }
                if count >= 2 { for i in 1..<count { hosts.insert(base + i) } }
            }
            hosts.subtract(mine)
            opt.log("Looking at \(hosts.count) addresses…")
            let found = sweep(hosts: hosts.sorted(), ports: ports, timeout: opt.timeout)
            for (ip, ps) in found { let e = at(ip); lock.lock(); e.open.formUnion(ps); lock.unlock() }
        }
        group.wait()
        for ip in mine { ev[ip] = nil }

        // 3. Listen to what each candidate says about itself, without logging in.
        let list = ev.keys.sorted()
        opt.log("Asking \(list.count) devices what they are…")
        // mostly waiting on the network, so far more at once than there are processor cores
        let asking = OperationQueue()
        asking.maxConcurrentOperationCount = 40
        for i in list.indices { asking.addOperation {
            let ip = list[i]
            let e = ev[ip]!
            let host = ipString(ip)
            for port in [554, 8554] as [UInt16] where e.open.contains(port) || (!opt.sweep && e.onvif != nil && port == 554) {
                let base = "rtsp://\(host):\(port)/"
                let r = exchange(ip, port, [Data("OPTIONS \(base) RTSP/1.0\r\nCSeq: 1\r\nUser-Agent: Camdwell\r\n\r\n".utf8),
                                            Data("DESCRIBE \(base) RTSP/1.0\r\nCSeq: 2\r\nAccept: application/sdp\r\nUser-Agent: Camdwell\r\n\r\n".utf8)])
                let texts = r.map { String(decoding: $0, as: UTF8.self) }
                guard let first = texts.first, first.hasPrefix("RTSP/") else { continue }
                lock.lock()
                e.rtsp.insert(port)
                e.by("RTSP on port \(port)")
                for t in texts {
                    if let s = header("Server", t) { e.texts.append(s) }
                    if let w = header("WWW-Authenticate", t) { e.texts.append(w); e.needsLogin = true }
                    if t.hasPrefix("RTSP/1.0 401") { e.needsLogin = true }
                }
                lock.unlock()
            }
            // ONVIF's clock question is answered without a login, which makes it a safe way to confirm ONVIF
            var onvifPorts = [80, 8080, 8899, 2020, 5000].filter { e.open.contains(UInt16($0)) }
            if let x = e.onvif, let u = URL(string: x), let p = u.port ?? Optional(80), !onvifPorts.contains(p) { onvifPorts.insert(p, at: 0) }
            for port in onvifPorts where !e.onvifConfirmed {
                let path = e.onvif.flatMap { URL(string: $0) }.flatMap { ($0.port ?? 80) == port ? $0.path : nil } ?? "/onvif/device_service"
                let body = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><s:Envelope xmlns:s=\"http://www.w3.org/2003/05/soap-envelope\"><s:Body><GetSystemDateAndTime xmlns=\"http://www.onvif.org/ver10/device/wsdl\"/></s:Body></s:Envelope>"
                let req = "POST \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nContent-Type: application/soap+xml; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                let t = exchange(ip, UInt16(port), [Data(req.utf8)], whole: true).first.map { String(decoding: $0, as: UTF8.self) } ?? ""
                if t.contains("GetSystemDateAndTimeResponse") {
                    lock.lock()
                    e.onvifConfirmed = true
                    if e.onvif == nil { e.onvif = "http://\(host):\(port)\(path)"; e.by("ONVIF on port \(port)") }
                    lock.unlock()
                }
            }
            for port in [80, 8080] as [UInt16] where e.open.contains(port) {
                let t = exchange(ip, port, [Data("GET / HTTP/1.0\r\nHost: \(host)\r\nUser-Agent: Camdwell\r\n\r\n".utf8)], whole: true).first.map { String(decoding: $0, as: UTF8.self) } ?? ""
                guard t.hasPrefix("HTTP/") else { continue }
                lock.lock()
                if let s = header("Server", t) { e.texts.append(s) }
                if let ti = firstMatch("<title>([^<]{1,80})</title>", t) { e.texts.append(ti) }
                if let w = header("WWW-Authenticate", t) { e.texts.append(w) }
                lock.unlock()
            }
        } }
        asking.waitUntilAllOperationsAreFinished()

        // 4. Decide what each one is.
        let macs = arpTable()
        var out = [FoundDevice]()
        for ip in list {
            let e = ev[ip]!
            let vendorPort = !e.open.isDisjoint(with: [8000, 37777, 34567])
            let isVideo = e.nvt || e.onvifConfirmed || !e.rtsp.isEmpty || e.foundBy.contains { $0.hasPrefix("UPnP") || $0.hasPrefix("Bonjour") }
            guard isVideo || vendorPort else { continue }          // a web page alone is a router or a printer, not a camera
            let hw = scopeValue(e.scopes, "hardware"), nm = scopeValue(e.scopes, "name")
            let all = (e.scopes + e.texts + [hw ?? "", nm ?? ""]).joined(separator: " ").lowercased()
            var brand = makers.first { $0.1.contains { all.contains($0) } }?.0
            if brand == nil, e.open.contains(37777) { brand = "Dahua (by its service port)" }
            if brand == nil, e.open.contains(34567) { brand = "Xiongmai (by its service port)" }
            let recorderWords = ["nvr", "dvr", "xvr", "recorder", "synology", "surveillance station", "networkvideostorage", "network_video_storage"]
            var kind: FoundDevice.Kind = isVideo ? .camera : .possible
            if recorderWords.contains(where: { all.contains($0) }) { kind = .recorder }
            if e.foundBy.isEmpty, vendorPort { e.by("maker's service port") }
            out.append(FoundDevice(ip: ipString(ip), mac: macs[ip], kind: kind, brand: brand, model: hw, name: nm,
                                   onvif: e.onvif, rtspPorts: e.rtsp.sorted().map(Int.init), openPorts: e.open.sorted().map(Int.init),
                                   foundBy: e.foundBy, needsLogin: e.needsLogin))
        }
        return out
    }

    #if canImport(Network)
    /// Devices that announce a video service over Bonjour, with the address each one resolves to.
    static func bonjour(wait: Double) -> [(UInt32, String, String)] {
        let types = ["_rtsp._tcp", "_onvif._tcp", "_axis-video._tcp", "_psia._tcp", "_camera._tcp"]
        let q = DispatchQueue(label: "bonjour")
        var browsers = [NWBrowser]()
        var seen = [(NWEndpoint, String, String)]()
        for t in types {
            let b = NWBrowser(for: .bonjour(type: t, domain: nil), using: .tcp)
            b.browseResultsChangedHandler = { results, _ in
                for r in results {
                    if case let .service(name, type, _, _) = r.endpoint, !seen.contains(where: { $0.1 == type && $0.2 == name }) {
                        seen.append((r.endpoint, type, name))
                    }
                }
            }
            b.start(queue: q)
            browsers.append(b)
        }
        Thread.sleep(forTimeInterval: wait * 0.6)
        var found = [(NWEndpoint, String, String)]()
        q.sync { found = seen }
        browsers.forEach { $0.cancel() }
        var out = [(UInt32, String, String)]()
        let done = DispatchGroup()
        var conns = [NWConnection]()
        for (ep, type, name) in found {
            let c = NWConnection(to: ep, using: .tcp)
            done.enter()
            var left = false
            c.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    if case let .hostPort(host, _)? = c.currentPath?.remoteEndpoint, case let .ipv4(a) = host,
                       let ip = ipValue("\(a)".split(separator: "%").first.map(String.init) ?? "") { out.append((ip, type, name)) }
                    if !left { left = true; done.leave() }
                    c.cancel()
                case .failed, .cancelled:
                    if !left { left = true; done.leave() }
                default: break
                }
            }
            c.start(queue: q)
            conns.append(c)
        }
        _ = done.wait(timeout: .now() + wait * 0.4)
        conns.forEach { $0.cancel() }
        var result = [(UInt32, String, String)]()
        q.sync { result = out }
        return result
    }
    #else
    /// Bonjour is asked through Apple's Network framework; on Linux the other three ways of finding cameras are used.
    static func bonjour(wait: Double) -> [(UInt32, String, String)] { [] }
    #endif
}

extension FoundDevice {
    /// A device named by hand ("add by address") rather than found by a scan.
    public init(ip: String, brand: String? = nil, onvif: String? = nil, rtspPort: Int = 554) {
        self.init(ip: ip, mac: nil, kind: .camera, brand: brand, model: nil, name: nil, onvif: onvif, rtspPorts: [rtspPort], openPorts: [rtspPort],
                  foundBy: ["added by address"], needsLogin: true)
    }
}
