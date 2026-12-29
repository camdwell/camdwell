import SwiftUI
import CoreImage.CIFilterBuiltins

/// Looking in from outside the home. Three ways, simplest first:
///  - a quick link: Cloudflare gives a temporary web address, no account needed (it changes every time it is started);
///  - your own Cloudflare tunnel: a permanent address on a domain you have with Cloudflare, set up with one pasted token;
///  - your own way: a reverse proxy or port forward you run yourself, pointed at this Mac.
/// Whichever is used, visitors must type the passcode, and only still pictures of the cameras are served.
/// The Mac App Store's copy has only the last of the three: Cloudflare's connector brings encryption of its own, which
/// needs papers the App Store asks for first.
final class RemoteAccess: ObservableObject {
    #if STORE
    enum Way: String { case own }
    enum State: Equatable { case off, starting, on(String), failed(String) }
    static let usual = Way.own
    #else
    enum Way: String, CaseIterable, Identifiable { case quick, tunnel, own; var id: String { rawValue } }
    enum State: Equatable { case off, needsConnector, downloading, starting, on(String), failed(String) }
    static let usual = Way.quick
    #endif

    @Published var enabled = UserDefaults.standard.bool(forKey: "remoteOn") { didSet { UserDefaults.standard.set(enabled, forKey: "remoteOn"); apply() } }
    @Published var way = Way(rawValue: UserDefaults.standard.string(forKey: "remoteWay") ?? "") ?? RemoteAccess.usual { didSet { UserDefaults.standard.set(way.rawValue, forKey: "remoteWay"); apply() } }
    @Published var hostname = UserDefaults.standard.string(forKey: "remoteHost") ?? "" { didSet { UserDefaults.standard.set(hostname, forKey: "remoteHost") } }
    @Published private(set) var state = State.off
    @Published private(set) var passcode = ""
    let server = WebServer()
    private var gen = 0
    #if !STORE
    @Published private(set) var hasToken = false
    private var process: Process?
    private var refusedForNow = false
    private var restarts = 0
    private let binDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Camdwell/bin", isDirectory: true)
    #endif

    init() {
        passcode = Keychain.load("remote-passcode").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        if passcode.isEmpty { newPasscode() }
        #if !STORE
        hasToken = Keychain.load("remote-tunnel-token") != nil
        #endif
        server.passcode = { [weak self] in self?.passcode ?? "" }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in self?.stopConnector() }
    }

    /// Twelve letters and digits in three groups: long enough not to be guessed, short enough to type on a phone.
    func newPasscode() {
        let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")            // no look-alikes (0/o, 1/l/i)
        var bytes = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let raw = bytes.map { letters[Int($0) % letters.count] }
        passcode = stride(from: 0, to: 12, by: 4).map { String(raw[$0..<$0 + 4]) }.joined(separator: "-")
        _ = Keychain.save("remote-passcode", Data(passcode.utf8))
        server.signEveryoneOut()                                           // a new passcode ends every old sign-in
    }

    #if !STORE
    func setToken(_ t: String) {
        // people paste either the token or the whole "cloudflared ... --token eyJ..." line from Cloudflare's page
        let token = t.split(whereSeparator: { $0 == " " || $0 == "\n" }).last.map(String.init) ?? ""
        if token.count > 40 { _ = Keychain.save("remote-tunnel-token", Data(token.utf8)); hasToken = true } else { Keychain.delete("remote-tunnel-token"); hasToken = false }
        apply()
    }

    private var connector: URL { binDir.appendingPathComponent("cloudflared") }
    var connectorInstalled: Bool { FileManager.default.isExecutableFile(atPath: connector.path) }
    #endif

    /// The address to open from outside, when one is known.
    var link: String? {
        if case .on(let u) = state, !u.isEmpty { return u }
        return nil
    }

    func start() { apply() }

    private func stopConnector() {
        gen += 1
        #if !STORE
        process?.terminate(); process = nil; refusedForNow = false
        #endif
    }

    private func apply() {
        stopConnector()
        guard enabled else { server.stop(); state = .off; return }
        state = .starting
        let g = gen
        server.start(lan: way == .own) { [weak self] up in
            guard let self, g == self.gen, self.enabled else { return }
            guard up else { self.state = .failed("Another program on this Mac is using port \(WebServer.port), so Camdwell cannot answer there. Quit it, then switch Remote Access off and on again."); return }
            self.pageIsUp()
        }
    }

    /// The page answers on this Mac: only now is it given a way in from outside.
    private func pageIsUp() {
        switch way {
        case .own:
            state = .on(hostname.isEmpty ? "" : (hostname.hasPrefix("http") ? hostname : "https://" + hostname))
        #if !STORE
        case .quick, .tunnel:
            guard connectorInstalled else { state = .needsConnector; return }
            if way == .tunnel, !hasToken { state = .failed("Paste the tunnel token from Cloudflare below."); return }
            restarts = 0
            launch()
        #endif
        }
    }

    #if !STORE
    private func launch() {
        let g = gen
        // A connector left running by a copy of Camdwell that was stopped abruptly would keep an old link alive: end it first.
        let sweep = Process()
        sweep.executableURL = URL(fileURLWithPath: "/usr/bin/pkill"); sweep.arguments = ["-f", connector.path + " tunnel"]
        try? sweep.run(); sweep.waitUntilExit()
        let p = Process()
        p.executableURL = connector
        var env = ProcessInfo.processInfo.environment
        // The connector gets a home folder of its own: a quick link refuses to start if it finds an existing
        // Cloudflare configuration, and Camdwell must not disturb one the user already has.
        let home = binDir.deletingLastPathComponent().appendingPathComponent("cloudflared-home", isDirectory: true)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        env["HOME"] = home.path
        if way == .tunnel {
            // the token goes in through the environment, never on the command line where other programs could read it
            env["TUNNEL_TOKEN"] = Keychain.load("remote-tunnel-token").flatMap { String(data: $0, encoding: .utf8) } ?? ""
            p.arguments = ["tunnel", "--no-autoupdate", "run"]
        } else {
            p.arguments = ["tunnel", "--no-autoupdate", "--url", "http://127.0.0.1:\(WebServer.port)"]
        }
        p.environment = env
        let pipe = Pipe()
        p.standardError = pipe; p.standardOutput = pipe
        state = .starting
        let tunnel = way == .tunnel
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let text = String(decoding: h.availableData, as: UTF8.self)
            guard !text.isEmpty else { h.readabilityHandler = nil; return }          // the connector has ended
            var found: String?
            if !tunnel, let r = text.range(of: "https://[a-z0-9-]+\\.trycloudflare\\.com", options: .regularExpression) { found = String(text[r]) }
            if tunnel, text.contains("Registered tunnel connection") { found = "" }
            let bad = text.contains("Unauthorized") || text.contains("Invalid tunnel secret") || text.contains("failed to unmarshal")
            DispatchQueue.main.async {
                guard let self, g == self.gen else { return }
                if let found {
                    let host = self.hostname.isEmpty ? "" : (self.hostname.hasPrefix("http") ? self.hostname : "https://" + self.hostname)
                    self.state = .on(tunnel ? host : found); self.restarts = 0
                } else if !tunnel, text.contains("status 429") { self.refusedForNow = true
                } else if bad { self.state = .failed("Cloudflare did not accept the tunnel token. Copy it again from Cloudflare.") }
            }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, g == self.gen else { return }
                // the connector stopped by itself: try again, more slowly each time, and say so
                self.restarts += 1
                if case .failed = self.state { return }
                // Cloudflare gives a network only so many quick links in a while, and asking again at once makes it longer
                let wait = self.refusedForNow ? 300.0 : min(5.0 * Double(self.restarts), 60)
                self.state = .failed(self.refusedForNow ? "Cloudflare is not giving out another quick link just now. Camdwell asks again in five minutes." : "The connection to Cloudflare dropped. Trying again…")
                self.refusedForNow = false
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { if g == self.gen { self.launch() } }
            }
        }
        do {
            try p.run(); process = p
        } catch { state = .failed("Cloudflare's connector could not be started: \(error.localizedDescription)") }
    }

    /// Fetches Cloudflare's connector (their own signed program, about 40 MB) from Cloudflare's releases page.
    func downloadConnector() {
        state = .downloading
        let url = URL(string: "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-darwin-arm64.tgz")!
        URLSession.shared.downloadTask(with: url) { [weak self] tmp, resp, err in
            guard let self else { return }
            func fail(_ why: String) { DispatchQueue.main.async { self.state = .failed(why) } }
            guard let tmp, (resp as? HTTPURLResponse)?.statusCode == 200 else { fail("The download did not work\(err.map { " (\($0.localizedDescription))" } ?? ""). Check the internet connection and try again."); return }
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("cf-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: work) }
            func run(_ exe: String, _ args: [String]) -> (Int32, String) {
                let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
                let out = Pipe(); p.standardOutput = out; p.standardError = out
                guard (try? p.run()) != nil else { return (-1, "") }
                let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
                return (p.terminationStatus, String(decoding: d, as: UTF8.self))
            }
            guard run("/usr/bin/tar", ["-xzf", tmp.path, "-C", work.path]).0 == 0 else { fail("The downloaded file could not be opened."); return }
            let bin = work.appendingPathComponent("cloudflared")
            // only a program signed by Cloudflare itself is ever run
            let sig = run("/usr/bin/codesign", ["-dv", "--verbose=2", bin.path])
            guard run("/usr/bin/codesign", ["--verify", "--strict", bin.path]).0 == 0, sig.1.contains("Authority=Developer ID Application: Cloudflare") else {
                fail("The downloaded connector is not signed by Cloudflare, so it was not installed."); return
            }
            try? fm.createDirectory(at: self.binDir, withIntermediateDirectories: true)
            try? fm.removeItem(at: self.connector)
            guard (try? fm.moveItem(at: bin, to: self.connector)) != nil else { fail("The connector could not be saved."); return }
            DispatchQueue.main.async { self.apply() }
        }.resume()
    }
    #endif
}

struct RemoteSettings: View {
    @ObservedObject var remote: RemoteAccess
    #if !STORE
    @State private var token = ""
    #endif
    @State private var showCode = false

    private func qr(_ s: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size); img.addRepresentation(rep)
        return img
    }

    #if STORE
    private let ownWay = "This needs a web address of your own. With a reverse proxy, or a port forwarded on your router"
    #else
    private let ownWay = "If you already run a reverse proxy or forward a port on your router"
    #endif

    /// Up, but the address it is reached at is not known yet.
    private var waiting: String {
        let own = "Camdwell is answering on this Mac, port \(WebServer.port). Type your web address above to get a link and a code to scan."
        #if STORE
        return own
        #else
        return remote.way == .own ? own : "Connected to Cloudflare. Type the web address you gave the tunnel above to get a link and a code to scan."
        #endif
    }

    @ViewBuilder private var status: some View {
        switch remote.state {
        case .off: EmptyView()
        #if STORE
        case .starting: HStack { ProgressView().controlSize(.small); Text("Starting…") }
        #else
        case .needsConnector:
            VStack(alignment: .leading, spacing: 6) {
                Text("This needs Cloudflare's connector, a small program made and signed by Cloudflare (about 40 MB). Camdwell downloads it from Cloudflare's own release page and checks the signature before using it.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Download Cloudflare's Connector") { remote.downloadConnector() }
            }
        case .downloading: HStack { ProgressView().controlSize(.small); Text("Downloading Cloudflare's connector…") }
        case .starting: HStack { ProgressView().controlSize(.small); Text("Connecting to Cloudflare…") }
        #endif
        case .failed(let why): Label(why, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        case .on(let link):
            if link.isEmpty {
                Label(waiting, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .top, spacing: 14) {
                    if let img = qr(link) { Image(nsImage: img).interpolation(.none).resizable().frame(width: 110, height: 110).background(.white).clipShape(.rect(cornerRadius: 6)) }
                    VStack(alignment: .leading, spacing: 6) {
                        // whether an address of the person's own leads here, only they can see: it is not claimed
                        Label(remote.way == .own ? "Camdwell is answering for this address" : "Reachable from anywhere", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(link).font(.callout.monospaced()).textSelection(.enabled).lineLimit(2)
                        HStack {
                            Button("Copy Link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link, forType: .string) }
                            Button("Open") { if let u = URL(string: link) { NSWorkspace.shared.open(u) } }
                        }
                        Text(remote.way == .own ? "To try it, scan the code with a phone that is not on your Wi-Fi, then type the passcode." : "Scan the code with a phone's camera, then type the passcode.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Let me see my cameras away from home", isOn: $remote.enabled)
                if remote.enabled {
                    #if !STORE
                    Picker("How", selection: $remote.way) {
                        Text("Quick link (no account needed)").tag(RemoteAccess.Way.quick)
                        Text("My own Cloudflare address").tag(RemoteAccess.Way.tunnel)
                        Text("My own domain, set up myself").tag(RemoteAccess.Way.own)
                    }
                    .pickerStyle(.radioGroup)
                    #endif
                    switch remote.way {
                    #if !STORE
                    case .quick:
                        Text("Cloudflare gives you a web address straight away, free and without an account. The address is a random one and changes every time Camdwell starts, and Cloudflare offers it for trying things out, not as a permanent service. For an address that stays the same, use one of the other two ways.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    case .tunnel:
                        VStack(alignment: .leading, spacing: 6) {
                            Text("For a permanent address on a domain you have at Cloudflare (a free Cloudflare account is enough):\n1. At one.dash.cloudflare.com open Networks → Tunnels and create a tunnel of the “Cloudflared” kind.\n2. Copy the token Cloudflare shows and paste it here.\n3. In the tunnel's Public Hostname tab, add a hostname (say cameras.example.com) with the service http://localhost:\(String(WebServer.port)).\n4. Type that hostname below.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                SecureField(remote.hasToken ? "Token saved in your Keychain" : "Paste the tunnel token", text: $token)
                                Button(remote.hasToken && token.isEmpty ? "Forget" : "Save") { remote.setToken(token); token = "" }.disabled(!remote.hasToken && token.isEmpty)
                            }
                            TextField("Your address, e.g. cameras.example.com", text: $remote.hostname)
                        }
                    #endif
                    case .own:
                        VStack(alignment: .leading, spacing: 6) {
                            // the port as text of its own: a number inside a Text is written with a gap or a comma ("8 719")
                            Text("\(ownWay), point it at this Mac on port \(String(WebServer.port)). Camdwell then also answers other devices on your home network. Use HTTPS on the outside: without it the passcode travels in the clear.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            TextField("Your address, e.g. cameras.example.com", text: $remote.hostname)
                        }
                    }
                    status
                }
            } header: { Text("Remote Access") } footer: {
                if !remote.enabled {
                    #if STORE
                    let how = "While this is on, still pictures from your cameras travel through your own router or proxy, which you set up yourself."
                    #else
                    let how = "While this is on, still pictures from your cameras travel through Cloudflare's network, or through your own router if you set that up yourself."
                    #endif
                    Text("Camdwell makes a private web page of your cameras that you open on a phone or another computer with a passcode. \(how) While it is off, nothing does.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if remote.enabled {
                Section {
                    LabeledContent("Passcode") {
                        HStack {
                            Text(showCode ? remote.passcode : "••••-••••-••••").font(.body.monospaced()).textSelection(.enabled)
                            Button(showCode ? "Hide" : "Show") { showCode.toggle() }
                            Button("New Passcode") { remote.newPasscode() }.help("Makes a new passcode and signs out every phone and browser")
                        }
                    }
                } footer: {
                    Text("Anyone who opens your link must type this passcode. After five wrong guesses nobody can try again for five minutes. Away from home you see still pictures that refresh every two seconds; your cameras' logins and the recording are never offered over the link. Camdwell has to be open on this Mac, and the Mac awake, for the link to work.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }
}
