import Foundation
import CamKit

// camdwell-scan: the command-line front end used to test CamKit.
//   camdwell-scan [--json] [--no-sweep]                    find cameras and recorders on the local network
//   camdwell-scan login <ip> <login> [--brand B] [--json]  log in and list the device's streams
//   camdwell-scan watch <ip> <login> [--seconds N] [--main] play a stream and report how it runs
// <login> is one of:  --homestead-key K   (the PTZ entry K of the Homestead app's config.json)
//                     --user U            (password taken from the CAMDWELL_PASSWORD environment variable)
// Passwords are never printed.

let argv = Array(CommandLine.arguments.dropFirst())
let flags = Set(argv)
func value(_ name: String) -> String? { argv.firstIndex(of: name).flatMap { $0 + 1 < argv.count ? argv[$0 + 1] : nil } }
func err(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

func credentials() -> Credentials? {
    if let k = value("--homestead-key") {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Homestead/config.json")
        guard let d = try? Data(contentsOf: url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let e = (o["ptz"] as? [String: Any])?[k] as? [String: Any], let u = e["user"] as? String, let p = e["pass"] as? String else { return nil }
        return Credentials(user: u, password: p)
    }
    if let u = value("--user"), let p = ProcessInfo.processInfo.environment["CAMDWELL_PASSWORD"] { return Credentials(user: u, password: p) }
    return nil
}

/// A stream address safe to show: some cameras write the login into the part after "?".
func shown(_ url: String) -> String {
    guard let q = url.firstIndex(of: "?") else { return url }
    let l = url.lowercased()
    return l.contains("password") || l.contains("pwd") || l.contains("passwd") ? String(url[..<q]) + "?<login hidden>" : url
}

func encode<T: Encodable>(_ v: T) -> String {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: (try? enc.encode(v)) ?? Data("null".utf8), as: UTF8.self)
}

func loginOrExit(_ ip: String) -> (CameraDetails, Credentials) {
    guard let c = credentials() else { err("No login given. Use --homestead-key K, or --user U with CAMDWELL_PASSWORD set."); exit(2) }
    let dev = FoundDevice(ip: ip, brand: value("--brand"), rtspPort: Int(value("--rtsp-port") ?? "554") ?? 554)
    switch CameraLogin.login(dev, c) {
    case .ok(let d): return (d, c)
    case .wrongPassword: err("\(ip): the device refused the username or password."); exit(3)
    case .noVideo(let why): err("\(ip): no video found. \(why)"); exit(4)
    case .unreachable: err("\(ip): no answer."); exit(5)
    }
}

if flags.contains("--help") || flags.contains("-h") {
    print("usage: camdwell-scan [--json] [--no-sweep] | login <ip> <login> | watch <ip> <login> [--seconds N] [--main]")
    exit(0)
}

// camdwell-scan motion-test <file> <width> <height> [low|medium|high]
// Replays grey pictures (one a second, width*height bytes each) through the movement detector and says what it would
// have reported. For measuring a change to the detector on the same footage.
if argv.first == "motion-test", argv.count > 3, let w = Int(argv[2]), let h = Int(argv[3]), let d = FileManager.default.contents(atPath: argv[1]) {
    let det = MotionDetector(width: w, height: h, sensitivity: MotionDetector.Sensitivity(rawValue: argv.count > 4 ? argv[4] : "medium") ?? .medium)
    let tracker = EventTracker(camera: "t")
    var events = 0, seconds = 0.0, moving = 0, t = 0.0
    let n = d.count / (w * h)
    d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
        for i in 0..<n {
            let frame = UnsafeBufferPointer(start: p.baseAddress!.advanced(by: i * w * h).assumingMemoryBound(to: UInt8.self), count: w * h)
            let r = det.feed(frame)
            if r.moving { moving += 1 }
            if argv.contains("-v"), r.moving, let b = r.box { print(String(format: "%d share %.3f box x%.2f y%.2f w%.2f h%.2f", i, r.changed, b.0, b.1, b.2, b.3)) }
            t += 1
            if case .ended(let e) = tracker.feed(r, at: t) { events += 1; seconds += e.end - e.start }
        }
    }
    if let e = tracker.finish(at: t) { events += 1; seconds += e.end - e.start }
    print(String(format: "%d pictures  %d events  %.0f%% of the time in an event  %d pictures with movement", n, events, n > 0 ? 100 * seconds / Double(n) : 0, moving))
    exit(0)
}

if argv.first == "login", argv.count > 1 {
    let (d, _) = loginOrExit(argv[1])
    if flags.contains("--json") { print(encode(d)); exit(0) }
    print("\(d.manufacturer ?? "?") \(d.model ?? "") · firmware \(d.firmware ?? "?") · found via \(d.via)")
    for (i, ch) in d.channels.enumerated() {
        print("  picture \(i + 1):")
        for s in ch.all {
            let role = s == ch.main && s == ch.sub ? "only" : s == ch.main ? "main" : s == ch.sub ? "wall" : "    "
            print("    [\(role)] \(s.name)  \(s.codec) \(s.width)×\(s.height)\(s.fps.map { " \($0) fps" } ?? "")  \(shown(s.url))")
        }
    }
    exit(0)
}

if argv.first == "ptz", argv.count > 1 {
    // lists what can be steered and its saved views; with --nudge, turns right for 0.4 s and back again
    let (d, c) = loginOrExit(argv[1])
    guard let svc = d.ptzService.flatMap({ URL(string: $0) }), let client = OnvifClient(ip: argv[1], onvif: nil, c) else { print("no turn-and-zoom on this device"); exit(0) }
    for (i, ch) in d.channels.enumerated() {
        guard let p = ch.ptzProfile else { print("picture \(i + 1): fixed"); continue }
        let presets = client.presets(service: svc, profile: p)
        print("picture \(i + 1): can turn and zoom · \(presets.count) saved views\(presets.isEmpty ? "" : ": " + presets.prefix(6).map { $0.name }.joined(separator: ", "))")
        if flags.contains("--nudge") {
            let a = client.move(service: svc, profile: p, pan: 0.3, tilt: 0, zoom: 0); usleep(400_000)
            let b = client.stop(service: svc, profile: p); usleep(300_000)
            let e = client.move(service: svc, profile: p, pan: -0.3, tilt: 0, zoom: 0); usleep(400_000)
            let f = client.stop(service: svc, profile: p)
            print("  nudge right and back: move \(a) stop \(b) move \(e) stop \(f)")
        }
    }
    exit(0)
}

if (argv.first == "watch" || argv.first == "watch-url"), argv.count > 1 {
    // watch <ip> <login> logs in and plays the device's stream; watch-url <rtsp address> plays an address as it is
    let seconds = Double(value("--seconds") ?? "8") ?? 8
    var s = StreamInfo(name: "", codec: "?", width: 0, height: 0, fps: nil, url: argv[1], source: "0")
    var c: Credentials? = credentials()
    if argv.first == "watch" {
        let (d, cr) = loginOrExit(argv[1])
        let index = max(0, (Int(value("--picture") ?? "1") ?? 1) - 1)
        let ch = d.channels[min(index, d.channels.count - 1)]
        s = flags.contains("--main") ? ch.main : ch.sub
        c = cr
    }
    guard let url = URL(string: s.url) else { err("bad stream address"); exit(6) }
    let q = DispatchQueue(label: "watch")
    let client = RTSPClient(url: url, credentials: c, queue: q)
    var frames = 0, keys = [Double](), bytes = 0, codec = "?", closed: String?
    let t0 = Date()
    client.onParams = { k, _ in codec = k.rawValue }
    client.onAU = { _, key in frames += 1; if key { keys.append(Date().timeIntervalSince(t0)) } }
    client.onBytes = { bytes += $0 }
    client.onClose = { closed = $0 }
    client.start()
    Thread.sleep(forTimeInterval: seconds)
    q.sync {
        client.stop()
        let gaps = zip(keys, keys.dropFirst()).map { $1 - $0 }
        let first = keys.first.map { String(format: "%.1f s", $0) } ?? "never"
        // (no "%@" here: on Linux that format only takes Objective-C objects)
        let every = gaps.isEmpty ? "?" : String(format: "%.1f s", gaps.reduce(0, +) / Double(gaps.count))
        let rate = String(format: "%d frames in %.0f s (%.1f fps)  %.0f kbps", frames, seconds, Double(frames) / seconds, Double(bytes) * 8 / 1000 / seconds)
        print("\(shown(s.url))  \(codec)  \(rate)  first picture after \(first)  keyframes every \(every)")
        if let closed { print("stream ended: \(closed)") }
    }
    exit(frames > 0 ? 0 : 7)
}

var opt = ScanOptions()
opt.sweep = !flags.contains("--no-sweep")
if !flags.contains("--quiet") { opt.log = { err($0) } }
let t0 = Date()
let found = CamDiscovery.scan(opt)
if flags.contains("--json") { print(encode(found)); exit(0) }

func pad(_ s: String, _ n: Int) -> String { s.count >= n ? String(s.prefix(n - 1)) + " " : s + String(repeating: " ", count: n - s.count) }
print("")
print(pad("ADDRESS", 17) + pad("WHAT", 10) + pad("MAKER", 16) + pad("MODEL / NAME", 30) + pad("VIDEO", 12) + "FOUND BY")
for d in found {
    let model = [d.model, d.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    let video = d.rtspPorts.isEmpty ? (d.onvif != nil ? "ONVIF" : "-") : "RTSP " + d.rtspPorts.map(String.init).joined(separator: ",")
    print(pad(d.ip, 17) + pad(d.kind.rawValue, 10) + pad(d.brand ?? "?", 16) + pad(model.isEmpty ? "-" : model, 30) + pad(video, 12) + d.foundBy.joined(separator: ", "))
}
let cams = found.filter { $0.kind == .camera }.count, recs = found.filter { $0.kind == .recorder }.count, maybe = found.filter { $0.kind == .possible }.count
print(String(format: "\n%d cameras, %d recorders, %d possible · %.1f s", cams, recs, maybe, Date().timeIntervalSince(t0)))
