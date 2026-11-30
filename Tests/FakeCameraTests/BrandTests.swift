import Foundation
import Testing
@testable import CamKit

// Each brand profile is played back by a fake camera on 127.0.0.1 and CamKit's real code is run against it:
// CameraLogin.login, RTSPClient, PTZProbe, OnvifClient. One test per profile; one line per capability.
// The outcome of every line is also written to .build/fake-camera-results/<id>.tsv, which Tests/COMPATIBILITY.md
// is made from (Tests/make-compatibility-table.py).

struct Finding {
    var capability: Capability
    /// "PASS", "FAIL" or "NOT SIMULATED"
    var result: String
    var detail: String
    var ok: Bool { result != "FAIL" }
}

private func outcomeText(_ o: LoginOutcome) -> String {
    switch o {
    case .ok(let d): return "ok via \(d.via), \(d.channels.count) channel(s)"
    case .wrongPassword: return "wrongPassword"
    case .noVideo(let w): return "noVideo: \(w)"
    case .unreachable: return "unreachable"
    }
}

/// Runs every capability check for one profile. Blocking; call through `offThread`.
func exercise(_ p: BrandProfile) -> [Finding] {
    var out = [Finding]()
    func add(_ c: Capability, _ ok: Bool?, _ detail: String) { out.append(Finding(capability: c, result: ok == nil ? "NOT SIMULATED" : ok! ? "PASS" : "FAIL", detail: detail)) }
    let cam = FakeCamera(p)
    defer { cam.stop() }
    let needsLogin = !p.rtsp.challenges.isEmpty
    let creds: Credentials? = needsLogin ? cam.creds() : nil
    let mainStream = p.rtsp.streams.first { $0.key == (p.onvif?.streams.first?.rtspKey ?? "main") } ?? p.rtsp.streams[0]
    let subKey = p.onvif.map { o in o.streams.dropFirst().first { $0.reportedEncoding != "JPEG" && $0.sourceToken == o.streams[0].sourceToken }?.rtspKey ?? mainStream.key }
        ?? (p.rtsp.streams.contains { $0.key == "sub" } ? "sub" : mainStream.key)
    let subStream = p.rtsp.streams.first { $0.key == subKey } ?? mainStream
    var mainURL = cam.url(mainStream.key), subURL = cam.url(subStream.key)

    // --- login, and the list of streams it brings back
    if p.needsPlainLogin {
        // a camera that only takes the password unscrambled must not be sent it unless the user allowed that
        let o = CameraLogin.login(cam.device, cam.creds(plain: false))
        var refusedPlain = false
        if case .noVideo = o { refusedPlain = true }
        if !(refusedPlain && cam.rtsp.stats.loginAttempts == 0) {
            add(.login, false, "password sent unscrambled without leave: \(outcomeText(o)), \(cam.rtsp.stats.loginAttempts) login(s) sent")
        }
    }
    let login = CameraLogin.login(cam.device, creds ?? Credentials(user: "", password: ""))
    if p.shareLinkOnly {
        // nothing to find by address alone: the stream is a link with a secret in it, added by hand
        let d = CameraLogin.describe(mainURL, nil)
        add(.login, d.status == 200 && d.codec == mainStream.codec.rawValue.uppercased(), "share link asked directly: RTSP \(d.status) \(d.codec ?? "-"); by address alone: \(outcomeText(login))")
    } else if case .ok(let det) = login {
        var problems = [String]()
        if let o = p.onvif {
            if det.via != "ONVIF" { problems.append("streams learned by \(det.via), not ONVIF") }
            // a maker's name that says nothing ("NONE" on a Uniview) is shown as the maker the scan found instead
            let maker = ["", "none", "n/a", "unknown"].contains(o.manufacturer.lowercased()) ? (p.discoveryBrand ?? "-") : o.manufacturer
            if det.manufacturer != maker || det.model != o.model { problems.append("named \(det.manufacturer ?? "-") \(det.model ?? "-")") }
            let sources = Set(o.streams.map { $0.sourceToken }).count
            if det.channels.count != sources { problems.append("\(det.channels.count) channels for \(sources) picture sources") }
        }
        if let ch = det.channels.first {
            if ch.main.url != mainURL { problems.append("main is \(ch.main.url), expected \(mainURL)") }
            if ch.sub.url != subURL { problems.append("sub is \(ch.sub.url), expected \(subURL)") }
            if ch.main.codec != mainStream.codec.rawValue.uppercased() { problems.append("main codec given as \(ch.main.codec)") }
            mainURL = ch.main.url; subURL = ch.sub.url
        }
        add(.login, problems.isEmpty, problems.isEmpty ? outcomeText(login) : problems.joined(separator: "; "))
    } else {
        add(.login, false, outcomeText(login))
    }

    // --- live video, main stream: sign-in, DESCRIBE, SETUP, PLAY, first keyframe, and a decoder's verdict on it
    let wantSound = mainStream.audio != .none
    let w = watch(mainURL, creds) { $0.gotPicture && (!wantSound || $0.audioPackets > 0) }
    func picture(_ w: Watched, _ st: RTSPBehaviour.Stream) -> (Bool, String) {
        let clip = FakeClip.load(st.codec, st.quality)
        guard w.gotPicture, let t = w.track else { return (false, "no keyframe: \(w.closed ?? "timed out after \(Int(w.seconds)) s")") }
        var problems = [String]()
        if w.codec?.rawValue != st.codec.rawValue { problems.append("codec read as \(w.codec?.rawValue ?? "-")") }
        if t.width != clip.width || t.height != clip.height { problems.append("size read as \(t.width)x\(t.height), sent \(clip.width)x\(clip.height)") }
        let dec = systemDecodes(w)
        if dec == false { problems.append("the system decoder refused the first keyframe") }
        return (problems.isEmpty, problems.isEmpty ? "\(st.codec.rawValue) \(t.width)x\(t.height), keyframe \(dec == true ? "decoded" : "parsed (no decoder to ask)")" : problems.joined(separator: "; "))
    }
    let (mainOK, mainDetail) = picture(w, mainStream)
    add(.liveMain, mainOK, mainDetail)

    // --- sub stream
    if subStream.key == mainStream.key {
        add(.subStream, mainOK, "one stream only: the wall uses the main stream")
    } else {
        let s = watch(subURL, creds, wantAudio: false)
        let (ok, detail) = picture(s, subStream)
        add(.subStream, ok, detail)
    }

    // --- sound
    if wantSound {
        let expect: AudioFormat.Kind = mainStream.audio == .aac ? .aac : mainStream.audio == .pcma ? .pcma : .pcmu
        var problems = [String]()
        if w.audioFormat?.kind != expect { problems.append("format read as \(w.audioFormat.map { "\($0.kind)" } ?? "none")") }
        if w.audioPackets == 0 { problems.append("no sound packets") }
        if let a = w.firstAudio, expect == .aac, a.count > 1, a[a.startIndex] == 0xff, a[a.startIndex + 1] & 0xf0 == 0xf0 { problems.append("AAC frame still has its ADTS header") }
        add(.sound, problems.isEmpty, problems.isEmpty ? "\(mainStream.audio.rawValue) \(w.audioFormat?.rate ?? 0) Hz" : problems.joined(separator: "; "))
    } else {
        add(.sound, nil, "this profile's main stream has no sound track")
    }

    // --- turn and zoom
    if let o = p.onvif, let onv = cam.onvif {
        let probe = PTZProbe.ask(address: "127.0.0.1:\(onv.port)", user: p.user, password: p.password)
        if o.ptzPath != nil, o.streams.contains(where: { $0.ptz }) {
            if case .found(let device, let service, let profile) = probe, let client = OnvifClient(ip: "127.0.0.1", onvif: device, cam.creds()), let s = URL(string: service) {
                let presets = client.presets(service: s, profile: profile)
                let moved = client.move(service: s, profile: profile, pan: 0.5, tilt: 0, zoom: 0), stopped = client.stop(service: s, profile: profile)
                let wentTo = presets.first.map { client.goto(service: s, profile: profile, preset: $0.id) } ?? true
                let st = onv.stats
                var problems = [String]()
                if !moved || st.moves != 1 { problems.append("move not accepted") }
                if !stopped || st.stops != 1 { problems.append("stop not accepted") }
                if !wentTo { problems.append("saved view not accepted") }
                if o.presets.count <= 32, presets.count != o.presets.count { problems.append("\(presets.count) saved views read, camera has \(o.presets.count)") }
                if !st.wrongPath.isEmpty { problems.append("asked at the wrong address: \(st.wrongPath.joined(separator: ", "))") }
                add(.turnAndZoom, problems.isEmpty, problems.isEmpty ? "move, stop, \(presets.count) saved view(s)" : problems.joined(separator: "; "))
            } else {
                add(.turnAndZoom, false, "a camera that can turn was read as \(probe)")
            }
        } else {
            var cannot = false
            if case .cannotMove = probe { cannot = true }
            add(.turnAndZoom, cannot ? nil : false, cannot ? "fixed camera: correctly read as unable to turn" : "a fixed camera was read as \(probe)")
        }
    } else {
        add(.turnAndZoom, nil, "no ONVIF on this make, so nothing to steer it with")
    }

    // --- wrong password: refused cleanly, and tried no more than once per door
    if needsLogin {
        let cam2 = FakeCamera(p)
        defer { cam2.stop() }
        let bad = cam2.creds(wrong: true)
        let o = CameraLogin.login(cam2.device, bad)
        let onvifTries = cam2.onvif?.stats.failedLogins ?? 0, rtspTries = cam2.rtsp.stats.failedLogins
        var problems = [String]()
        if case .wrongPassword = o {} else { problems.append("reported as \(outcomeText(o))") }
        if onvifTries > 1 { problems.append("\(onvifTries) wrong logins sent over ONVIF") }
        if rtspTries > 1 { problems.append("\(rtspTries) wrong logins sent over RTSP") }
        let before = cam2.rtsp.stats.failedLogins
        let r = watch(cam2.url(mainStream.key), bad, timeout: 8) { _ in false }
        let playTries = cam2.rtsp.stats.failedLogins - before
        if !r.refused || r.closed == nil { problems.append("the player did not report a refused login (\(r.closed ?? "still open"))") }
        if playTries != 1 { problems.append("the player sent the wrong login \(playTries) times") }
        add(.wrongPassword, problems.isEmpty, problems.isEmpty ? "refused; scan sent it \(onvifTries + rtspTries)x (ONVIF \(onvifTries), RTSP \(rtspTries)), player 1x" : problems.joined(separator: "; "))
    } else {
        add(.wrongPassword, nil, "this make asks for no login")
    }
    return out
}

/// The same device when the scan did not learn its ONVIF address: only CameraLogin's list of usual stream
/// addresses is left. Returns whether a stream was found and a note.
func guessWithoutOnvif(_ p: BrandProfile) -> (found: Bool, expected: Bool, note: String) {
    let cam = FakeCamera(p)
    defer { cam.stop() }
    let served = Set(p.rtsp.streams.flatMap { [$0.path] + $0.aliases })
    let expected = CameraLogin.usual.contains { served.contains($0.main) }
    let o = CameraLogin.login(cam.deviceWithoutOnvif, p.rtsp.challenges.isEmpty ? Credentials(user: "", password: "") : cam.creds())
    if case .ok(let d) = o { return (true, expected, d.channels[0].main.url.replacingOccurrences(of: "rtsp://127.0.0.1:\(cam.rtsp.port)", with: "")) }
    return (false, expected, outcomeText(o))
}

let resultsFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/fake-camera-results")

/// FAKE_ONLY=tapo,axis runs just those profiles (by id); unset runs all.
let selectedProfiles: [BrandProfile] = {
    guard let only = ProcessInfo.processInfo.environment["FAKE_ONLY"], !only.isEmpty else { return allProfiles }
    let ids = Set(only.split(separator: ",").map(String.init))
    return allProfiles.filter { ids.contains($0.id) }
}()

@Suite("Brand profiles against CamKit")
struct BrandTests {
    @Test("brand", .timeLimit(.minutes(3)), arguments: selectedProfiles)
    func brand(_ p: BrandProfile) async {
        let findings = await offThread { exercise(p) }
        let guess: (found: Bool, expected: Bool, note: String)? = p.onvif == nil ? nil : await offThread { guessWithoutOnvif(p) }
        var lines = ["name\t\(p.name)", "confidence\t\(p.confidence) (\(p.sourcedCount) of \(p.facts.count) facts sourced)", "oem\t\(p.oemOf ?? "")",
                     "ports\tONVIF \(p.onvif.map { "\($0.nominalPort)" } ?? "none"), RTSP \(p.rtsp.nominalPort)"]
        for f in findings {
            lines.append("\(f.capability.rawValue)\t\(f.result)\t\(f.detail)")
            if let why = p.knownIssues[f.capability] {
                withKnownIssue("\(why)") { #expect(f.ok, "\(p.id) \(f.capability.rawValue): \(f.detail)") }
            } else {
                #expect(f.ok, "\(p.id) \(f.capability.rawValue): \(f.detail)")
            }
        }
        #expect(Set(findings.map { $0.capability }).count == Capability.allCases.count, "every capability reported once")
        if let g = guess {
            lines.append("guess\t\(g.found ? "PASS" : "FAIL")\t\(g.note)")
            // not a defect either way: with ONVIF working the guesses are never needed. The expectation only keeps the table honest.
            #expect(g.found == g.expected, "\(p.id): stream-address guess \(g.found ? "worked" : "failed") (\(g.note)), expected \(g.expected ? "to work" : "to fail")")
        }
        try? FileManager.default.createDirectory(at: resultsFolder, withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n").write(to: resultsFolder.appendingPathComponent(p.id + ".tsv"), atomically: true, encoding: .utf8)
    }

    /// A profile is only as good as its evidence: each one must say where its facts come from.
    @Test("every profile lists its evidence", arguments: allProfiles)
    func evidence(_ p: BrandProfile) {
        #expect(!p.facts.isEmpty)
        for f in p.facts {
            switch f.evidence {
            case .sourced(let url): #expect(url.hasPrefix("https://"), "\(p.id): \(f.what)")
            case .assumed(let why): #expect(!why.isEmpty, "\(p.id): \(f.what)")
            }
        }
        // every ONVIF stream points at an RTSP stream the fake really serves
        for s in p.onvif?.streams ?? [] where s.reportedEncoding != "JPEG" {
            let st = p.rtsp.streams.first { $0.key == s.rtspKey }
            #expect(st != nil, "\(p.id): no RTSP stream \(s.rtspKey)")
            if let st { #expect(s.uri.hasSuffix(st.path), "\(p.id): \(s.uri) is not \(st.path)") }
        }
    }
}
