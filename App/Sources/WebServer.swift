import Foundation
import Network
import CryptoKit

/// A small web page of the cameras, for looking in from a phone or another computer. It is only reachable
/// through the ways the user switches on in Settings, and always asks for the passcode first.
final class WebServer {
    #if STORE
    static let port: UInt16 = 8729          // not the port of the website's copy or of a Camdwell server on this Mac
    #else
    static let port: UInt16 = 8719
    #endif
    private var listener: NWListener?
    private let q = DispatchQueue(label: "web")
    private var sessions = Set<String>()          // SHA-256 of each signed-in browser's token
    private var failures = 0
    private var lockedUntil = 0.0
    /// The cameras to show, asked for on every request (main thread).
    var cameras: () -> [(id: UUID, name: String)] = { [] }
    var passcode: () -> String = { "" }
    private(set) var running = false

    init() { sessions = Set(UserDefaults.standard.stringArray(forKey: "webSessions") ?? []) }

    /// `lan` also accepts connections from other devices on the local network (needed for a router's port forward
    /// or a reverse proxy on another machine). Otherwise only this Mac itself, which is all a tunnel needs.
    /// `ready` is told once, on the main thread, whether the page is up.
    func start(lan: Bool, ready: @escaping (Bool) -> Void = { _ in }) {
        stop()
        open(lan: lan, tries: 20, ready: ready)
    }

    /// The server that was just stopped (a setting changed) holds the port a moment longer: tried again until it has let go.
    private func open(lan: Bool, tries: Int, ready: @escaping (Bool) -> Void) {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if !lan { params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: WebServer.port)!) }
        guard let l = try? (lan ? NWListener(using: params, on: NWEndpoint.Port(rawValue: WebServer.port)!) : NWListener(using: params)) else { DispatchQueue.main.async { ready(false) }; return }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { [weak self, weak l] state in
            if case .ready = state { DispatchQueue.main.async { if let self, let l, self.listener === l { ready(true) } } }
            guard case .failed = state else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard let self, let l, self.listener === l else { return }
                l.cancel(); self.listener = nil; self.running = false
                if tries > 0 { self.open(lan: lan, tries: tries - 1, ready: ready) } else { ready(false) }
            }
        }
        l.start(queue: q)
        listener = l
        running = true
    }

    func stop() { listener?.cancel(); listener = nil; running = false }

    func signEveryoneOut() { q.async { self.sessions = []; UserDefaults.standard.set([String](), forKey: "webSessions") } }

    // MARK: one request

    private func accept(_ c: NWConnection) {
        c.start(queue: q)
        read(c, Data())
    }

    private func read(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, err in
            guard let self else { return }
            var buf = sofar
            if let data { buf.append(data) }
            if buf.count > 65536 || err != nil { c.cancel(); return }
            guard let r = buf.range(of: Data("\r\n\r\n".utf8)) else { if done { c.cancel() } else { self.read(c, buf) }; return }
            let head = String(decoding: buf[..<r.lowerBound], as: UTF8.self)
            var headers = [String: String]()
            let lines = head.components(separatedBy: "\r\n")
            for l in lines.dropFirst() { if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
            let need = min(Int(headers["content-length"] ?? "0") ?? 0, 4096)
            let body = buf[r.upperBound...]
            if body.count < need, !done { self.read(c, buf); return }
            let parts = (lines.first ?? "").split(separator: " ")
            guard parts.count >= 2 else { c.cancel(); return }
            self.route(c, method: String(parts[0]), target: String(parts[1]), headers: headers, body: String(decoding: body.prefix(need), as: UTF8.self))
        }
    }

    private func send(_ c: NWConnection, _ status: String, type: String = "text/html; charset=utf-8", extra: [String] = [], _ body: Data) {
        var h = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        h += "X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\nX-Robots-Tag: noindex, nofollow\r\n"
        for e in extra { h += e + "\r\n" }
        var out = Data((h + "\r\n").utf8)
        out.append(body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    private func hash(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

    private func signedIn(_ headers: [String: String]) -> Bool {
        for part in (headers["cookie"] ?? "").split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0] == "hs", sessions.contains(hash(String(kv[1]))) { return true }
        }
        return false
    }

    /// Equal or not, without the time taken giving away how much of a guess was right.
    private func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<max(x.count, y.count) { diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0) }
        return diff == 0
    }

    private func route(_ c: NWConnection, method: String, target: String, headers: [String: String], body: String) {
        let path = String(target.split(separator: "?").first ?? "")
        let secure = (headers["x-forwarded-proto"] ?? "").lowercased() == "https" || headers["cf-connecting-ip"] != nil
        if path == "/login", method == "POST" {
            let now = Date().timeIntervalSince1970
            if now < lockedUntil { send(c, "429 Too Many Requests", Data(WebPages.login(note: "Too many wrong passcodes. Wait five minutes and try again.").utf8)); return }
            var typed = ""
            for kv in body.split(separator: "&") {
                let p = kv.split(separator: "=", maxSplits: 1)
                if p.count == 2, p[0] == "passcode" { typed = String(p[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" }
            }
            let code = DispatchQueue.main.sync { self.passcode() }
            if !code.isEmpty, same(typed.trimmingCharacters(in: .whitespaces).lowercased(), code.lowercased()) {
                failures = 0
                var bytes = [UInt8](repeating: 0, count: 32)
                _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
                let token = bytes.map { String(format: "%02x", $0) }.joined()
                sessions.insert(hash(token))
                UserDefaults.standard.set(Array(sessions), forKey: "webSessions")
                send(c, "303 See Other", extra: ["Location: /", "Set-Cookie: hs=\(token); Path=/; Max-Age=2592000; HttpOnly; SameSite=Strict\(secure ? "; Secure" : "")"], Data())
            } else {
                failures += 1
                if failures >= 5 { failures = 0; lockedUntil = now + 300 }      // five guesses, then a five-minute wait
                send(c, "401 Unauthorized", Data(WebPages.login(note: "That passcode is not right.").utf8))
            }
            return
        }
        guard signedIn(headers) else {
            if path == "/" || path == "/login" { send(c, "200 OK", Data(WebPages.login(note: "").utf8)) }
            else { send(c, "401 Unauthorized", type: "text/plain", Data("sign in first".utf8)) }
            return
        }
        if path == "/" { send(c, "200 OK", Data(WebPages.wall.utf8)); return }
        if path == "/api/cameras" {
            let cams = DispatchQueue.main.sync { self.cameras() }
            let json = (try? JSONSerialization.data(withJSONObject: cams.map { ["id": $0.id.uuidString, "name": $0.name] })) ?? Data("[]".utf8)
            send(c, "200 OK", type: "application/json", json)
            return
        }
        if path.hasPrefix("/snap/"), path.hasSuffix(".jpg"), let id = UUID(uuidString: String(path.dropFirst(6).dropLast(4))) {
            let big = target.contains("size=big")
            let player = DispatchQueue.main.sync { Players.wall[id] }
            if let p = player, let jpg = Snapshotter.shared.jpeg(id, p, width: big ? 1600 : 640) { send(c, "200 OK", type: "image/jpeg", jpg) }
            else { send(c, "503 Service Unavailable", type: "text/plain", Data("no picture yet".utf8)) }
            return
        }
        if path == "/logout" {
            send(c, "303 See Other", extra: ["Location: /", "Set-Cookie: hs=; Path=/; Max-Age=0"], Data())
            return
        }
        send(c, "404 Not Found", type: "text/plain", Data("not found".utf8))
    }
}

/// The two pages a visitor sees. Self-contained: nothing is loaded from anywhere else.
enum WebPages {
    static let style = """
    <meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex">
    <style>
    :root{color-scheme:dark}body{margin:0;background:#0b0c0e;color:#e8eaed;font:15px -apple-system,system-ui,sans-serif}
    header{display:flex;align-items:center;gap:12px;padding:12px 14px}header b{font-size:17px}header span{color:#9aa0a6}header a{margin-left:auto;color:#8ab4f8;text-decoration:none}
    .grid{display:grid;gap:8px;padding:0 8px 16px;grid-template-columns:repeat(auto-fill,minmax(300px,1fr))}
    .tile{position:relative;background:#000;border-radius:10px;overflow:hidden;aspect-ratio:16/9;cursor:pointer}
    .tile img{width:100%;height:100%;object-fit:contain;display:block}.tile div{position:absolute;left:8px;bottom:8px;background:#000a;padding:2px 9px;border-radius:99px;font-size:12px;font-weight:600}
    .tile.stale img{opacity:.35}
    #big{position:fixed;inset:0;background:#000e;display:none;align-items:center;justify-content:center}#big img{max-width:100%;max-height:100%}
    form{max-width:320px;margin:18vh auto;padding:0 20px;text-align:center}input,button{font:inherit;width:100%;box-sizing:border-box;padding:11px;border-radius:9px;border:1px solid #3c4043;background:#17181b;color:inherit;margin-top:10px}
    button{background:#8ab4f8;color:#0b0c0e;border:0;font-weight:600}.note{color:#f6ae5c;min-height:1.3em;margin-top:12px}
    </style>
    """

    static func login(note: String) -> String {
        "<!doctype html><title>Camdwell</title>\(style)<form method=post action=/login><h2>Camdwell</h2><p style=\"color:#9aa0a6\">Type the passcode shown in Camdwell's settings on the Mac.</p><input name=passcode autocomplete=off autocapitalize=off autofocus placeholder=Passcode><button>See my cameras</button><div class=note>\(note)</div></form>"
    }

    static let wall = """
    <!doctype html><title>Camdwell</title>\(style)
    <header><b>Camdwell</b><span id=count></span><a href=/logout>Sign out</a></header>
    <div class=grid id=grid></div><div id=big><img></div>
    <script>
    const grid=document.getElementById('grid'),big=document.getElementById('big'),bigImg=big.querySelector('img');let open=null;
    function tile(c){const t=document.createElement('div');t.className='tile';const i=new Image();const n=document.createElement('div');n.textContent=c.name;t.append(i,n);
      // each picture asks for its next one only when the last has arrived, so a slow connection is never flooded
      const next=()=>{const s=new Image();s.onload=()=>{i.src=s.src;t.classList.remove('stale');setTimeout(next,2000)};s.onerror=()=>{t.classList.add('stale');setTimeout(next,5000)};s.src='/snap/'+c.id+'.jpg?t='+Date.now()};next();
      t.onclick=()=>{open=c.id;big.style.display='flex';bigNext()};return t}
    function bigNext(){if(!open)return;const s=new Image();s.onload=()=>{if(open){bigImg.src=s.src;setTimeout(bigNext,1000)}};s.onerror=()=>setTimeout(bigNext,3000);s.src='/snap/'+open+'.jpg?size=big&t='+Date.now()}
    big.onclick=()=>{open=null;big.style.display='none'};
    fetch('/api/cameras').then(r=>r.json()).then(cs=>{document.getElementById('count').textContent=cs.length+(cs.length==1?' camera':' cameras')+' · pictures refresh every 2 seconds';cs.forEach(c=>grid.append(tile(c)))});
    </script>
    """
}
