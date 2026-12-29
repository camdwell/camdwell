import SwiftUI
import AppKit
import CamKit

/// One stretch of one camera's recording, as it comes from where it is kept: this Mac's own recording (the lighter
/// stream), or a Camdwell server's full-quality or small one.
struct RecordingPiece {
    let camera: UUID
    /// "mac" for this Mac's own recording, else the server's "full" or "small".
    let kind: String
    /// The server it is kept on; nil for this Mac.
    let base: String?
    /// The camera's name on that server.
    let serverID: String?
    let start: Double
    let end: Double
    let bytes: Double
}

/// A row of the Recordings window: a stretch of ten minutes, an hour or a day of one camera's recording.
struct RecordingRow: Identifiable {
    let id: String
    let camera: UUID
    let name: String
    let kind: String
    let base: String?
    let serverID: String?
    let start: Double
    let end: Double
    /// How much was recorded in it: less than end minus start where the recording stopped and started again.
    let length: Double
    let bytes: Double
    let events: Int

    /// Which recording, in words: "This Mac", or "Full quality" or "Small" with the server's name when there are several.
    let place: String
    var canSave: Bool { kind == "full" && end - start <= 3600 }
    var breaks: Bool { length < end - start - 5 }
}

/// Everything that is recorded, a row for each stretch of each camera, as on the server's web page: sort by a column,
/// narrow it down to days, a camera or a recording, play from a row, and save a stretch of full-quality footage.
struct RecordingsView: View {
    @EnvironmentObject var lib: Library
    /// Shows the row's camera playing from the start of the row.
    var play: (SavedCamera, RecordingRow) -> Void
    var close: () -> Void

    @State private var from = Calendar.current.startOfDay(for: Date())
    @State private var to = Calendar.current.startOfDay(for: Date())
    @State private var camera = ""
    /// "" for every recording, "mac", "full" or "small".
    @State private var which = ""
    /// "piece" (ten minutes), "hour" or "day".
    @AppStorage("recordingsRows") private var group = "hour"
    @State private var pieces = [RecordingPiece]()
    /// When each camera's events began, by camera and place ("<camera id> mac" or "<camera id> <server>").
    @State private var events = [String: [Double]]()
    @State private var rows = [RecordingRow]()
    @State private var sortOrder = [KeyPathComparator(\RecordingRow.start, order: .reverse)]
    @State private var selection: RecordingRow.ID?
    @State private var loading = false
    /// The answer is taking long enough to say why.
    @State private var slow = false
    @State private var notes = [String]()
    @State private var asked = 0
    @State private var saving = Set<String>()

    /// The cameras that have a recording to list: recorded on this Mac, or kept by a Camdwell server.
    private var listed: [SavedCamera] {
        lib.cameras.filter { (lib.alwaysOn($0) || lib.lookBackServer($0) != nil) && !lib.locked($0) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    /// Cameras looked back through their own recorder: what such a recorder holds is not listed.
    private var throughRecorder: Int {
        lib.cameras.filter { !lib.alwaysOn($0) && lib.lookBackServer($0) == nil && lib.canLookBack($0) && !lib.locked($0) }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recordings").font(.title2.weight(.semibold))
                Spacer()
                if loading, slow, !rows.isEmpty { Text("Still loading: the server is reading through its recordings.").font(.callout).foregroundStyle(.secondary) }
                if loading { ProgressView().controlSize(.small) }
                Button { load() } label: { Image(systemName: "arrow.clockwise") }.help("Look again").disabled(loading)
            }
            Text("Everything that is recorded, a row for each stretch of each camera. Click a column heading to sort by it; double-click a row to watch it.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                DatePicker("From", selection: $from, in: ...Date(), displayedComponents: .date).datePickerStyle(.field).fixedSize()
                DatePicker("To", selection: $to, in: ...Date(), displayedComponents: .date).datePickerStyle(.field).fixedSize()
                Picker("Camera", selection: $camera) {
                    Text("Every camera").tag("")
                    ForEach(listed) { Text($0.name).tag($0.id.uuidString) }
                }.labelsHidden().frame(width: 180).help("Which camera")
                Picker("Recording", selection: $which) {
                    Text("Every recording").tag("")
                    Text("This Mac").tag("mac")
                    Text("Server, full quality").tag("full")
                    Text("Server, small").tag("small")
                }.labelsHidden().frame(width: 170).help("Which recording")
                Picker("Rows", selection: $group) {
                    Text("Rows of 10 minutes").tag("piece")
                    Text("Rows of an hour").tag("hour")
                    Text("Rows of a day").tag("day")
                }.labelsHidden().frame(width: 170).help("How long a stretch each row covers")
            }
            ForEach(notes, id: \.self) { n in Label(n, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.yellow) }
            table
            HStack {
                if !rows.isEmpty {
                    Text("\(rows.count.formatted()) \(rows.count == 1 ? "row" : "rows") · \(RecordingsView.duration(rows.reduce(0) { $0 + $1.length })) recorded · \(RecordingsView.size(rows.reduce(0) { $0 + $1.bytes }))")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                if throughRecorder > 0 {
                    Text("Cameras looked back through their own recorder are not listed: open one and use its timeline.").font(.caption).foregroundStyle(.secondary)
                }
                Button("Close") { close() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(minWidth: 1000, minHeight: 600)
        .onAppear { load() }
        .onChange(of: from) { _, _ in load() }
        .onChange(of: to) { _, _ in load() }
        .onChange(of: camera) { _, _ in load() }
        .onChange(of: which) { _, _ in arrange() }
        .onChange(of: group) { _, _ in arrange() }
        .onChange(of: sortOrder) { _, _ in arrange() }
    }

    private var table: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Camera", value: \.name)
            TableColumn("Date", value: \.start) { r in Text(Date(timeIntervalSince1970: r.start), format: .dateTime.weekday(.abbreviated).day().month(.abbreviated)) }
                .width(min: 90, ideal: 110)
            TableColumn("From") { r in Text(Date(timeIntervalSince1970: r.start), format: .dateTime.hour().minute().second()).monospacedDigit() }.width(min: 70, ideal: 76)
            TableColumn("To") { r in Text(Date(timeIntervalSince1970: r.end), format: .dateTime.hour().minute().second()).monospacedDigit() }.width(min: 70, ideal: 76)
            TableColumn("Recorded", value: \.length) { r in
                HStack(spacing: 4) {
                    Text(RecordingsView.duration(r.length)).monospacedDigit()
                    if r.breaks { Text("with breaks").font(.caption).foregroundStyle(.secondary).help("The recording stopped and started again in this stretch") }
                }
            }.width(min: 110, ideal: 150)
            TableColumn("Recording", value: \.place).width(min: 90, ideal: 140)
            TableColumn("Size", value: \.bytes) { r in Text(RecordingsView.size(r.bytes)).monospacedDigit() }.width(min: 60, ideal: 70)
            TableColumn("Events", value: \.events) { r in Text(r.events > 0 ? r.events.formatted() : "").monospacedDigit() }.width(min: 50, ideal: 56)
            TableColumn("") { r in
                HStack(spacing: 6) {
                    Button("Play") { watch(r) }.help("Watch this camera from the start of this row")
                    if r.canSave {
                        if saving.contains(r.id) { ProgressView().controlSize(.small) }
                        else { Button("Save…") { save(r) }.help("Save this stretch as a video file, in full quality") }
                    }
                }
            }.width(min: 120, ideal: 130)
        }
        .contextMenu(forSelectionType: RecordingRow.ID.self) { ids in
            if let r = rows.first(where: { ids.contains($0.id) }) {
                Button("Play") { watch(r) }
                if r.canSave { Button("Save…") { save(r) } }
            }
        } primaryAction: { ids in
            if let r = rows.first(where: { ids.contains($0.id) }) { watch(r) }
        }
        .overlay {
            if rows.isEmpty {
                Text(loading ? (slow ? RecordingsView.slowWords : "Loading…") : "Nothing was recorded then.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 40)
            }
        }
    }

    #if DEVTOOLS
    static var devPlayed = false
    static var devSaved = false
    #endif

    private func watch(_ r: RecordingRow) {
        guard let cam = lib.cameras.first(where: { $0.id == r.camera }) else { return }
        play(cam, r)
    }

    /// Asks the server for a stretch of full-quality footage as a file, and saves it where the user chooses.
    private func save(_ r: RecordingRow) {
        guard let base = r.base, let sid = r.serverID, let id = sid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(r.name.replacingOccurrences(of: "/", with: "-")) \(f.string(from: Date(timeIntervalSince1970: r.start))).mp4"
        panel.allowedContentTypes = [.mpeg4Movie]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        saving.insert(r.id)
        let path = "/export/\(id).mp4?from=\(r.start)&to=\(r.end)"
        DispatchQueue.global(qos: .userInitiated).async {
            let why = ServerLink.shared.download(base, path, to: dest)
            DispatchQueue.main.async {
                saving.remove(r.id)
                if let why { CamdwellApp.report("The video could not be saved", NSError(domain: "Camdwell", code: 1, userInfo: [NSLocalizedDescriptionKey: why])) }
                else { NSWorkspace.shared.activateFileViewerSelecting([dest]) }
            }
        }
    }

    /// Said in place of "Loading…" once the wait is long.
    static let slowWords = "Still loading. The server is reading through its recordings, which can take a few minutes the first time."

    /// Asks every place that keeps a recording what it holds between the two days, off the main thread.
    private func load() {
        let cal = Calendar.current
        let a = min(from, to), b = max(from, to)
        let f = cal.startOfDay(for: a).timeIntervalSince1970
        let t = (cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: b)) ?? b).timeIntervalSince1970
        guard t - f <= 32 * 86_400 else { notes = ["Choose a month or less at a time."]; pieces = []; arrange(); return }
        let one = camera
        let cams = listed.filter { one.isEmpty || $0.id.uuidString == one }
        let here = cams.filter { lib.alwaysOn($0) }.map(\.id)
        var servers = [String: [(UUID, String)]]()
        for c in cams { if let s = lib.lookBackServer(c) { servers[s.base, default: []].append((c.id, s.id)) } }
        asked += 1
        let mine = asked
        loading = true
        slow = false
        if !servers.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if mine == asked, loading { slow = true } } }
        DispatchQueue.global(qos: .userInitiated).async {
            var out = [RecordingPiece](), ev = [String: [Double]](), problems = [String]()
            for id in here {
                let key = id.uuidString
                for p in Recorder.shared.pieces(key, from: f, to: t) where p.end > f && p.start < t {
                    out.append(RecordingPiece(camera: id, kind: "mac", base: nil, serverID: nil, start: p.start, end: p.end, bytes: Double(p.bytes)))
                }
                let e = Detection.shared.events.list(from: f, to: t, camera: key, limit: 100_000).map(\.start).sorted()
                if !e.isEmpty { ev["\(id) mac"] = e }
            }
            for (base, list) in servers {
                // one camera is asked for by its name there; otherwise the server lists them all
                let q = !one.isEmpty && list.count == 1 ? "&camera=" + (list[0].1.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") : ""
                // a server reads through its recording the first time it is asked, which can take minutes: it is waited for
                let r = ServerLink.shared.callPatiently(base, "/api/recordings?from=\(Int(f))&to=\(Int(t))" + q)
                let host = URL(string: base)?.host ?? base
                guard r.status == 200 else {
                    problems.append(r.status == 404 ? "\(host) is a Camdwell server too old to list its recordings: update it to see them here."
                                    : r.slow ? "\(host) is still working out what it holds, so its recordings are not listed yet. Look again in a minute."
                                    : r.status == 0 ? "\(host) did not answer, so its recordings are not listed." : "\(host) answered \(r.status), so its recordings are not listed.")
                    continue
                }
                var byID = [String: UUID]()
                for (c, sid) in list where byID[sid] == nil { byID[sid] = c }
                for row in r.json["rows"] as? [[String: Any]] ?? [] {
                    guard let sid = row["camera"] as? String, let c = byID[sid], let s = RecordingsView.number(row["start"]), let e = RecordingsView.number(row["end"]) else { continue }
                    let q = row["quality"] as? String == "small" ? "small" : "full"
                    out.append(RecordingPiece(camera: c, kind: q, base: base, serverID: sid, start: s, end: e, bytes: RecordingsView.number(row["bytes"]) ?? 0))
                }
                if r.json["more"] as? Bool == true { problems.append("\(host) has more than can be listed at once, so only the newest is here. Choose fewer days, or one camera.") }
                for (sid, l) in r.json["events"] as? [String: Any] ?? [:] {
                    if let c = byID[sid], let arr = l as? [Any] { ev["\(c) \(base)"] = arr.compactMap(RecordingsView.number).sorted() }
                }
            }
            DispatchQueue.main.async {
                guard mine == asked else { return }
                loading = false
                slow = false
                pieces = out; events = ev; notes = problems
                arrange()
            }
        }
    }

    /// Makes the rows from what was loaded: cut into the stretches chosen, counted, narrowed down and sorted.
    private func arrange() {
        let names = Dictionary(lib.cameras.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let servers = Set(pieces.compactMap(\.base))
        var out = RecordingsView.rows(pieces.filter { which.isEmpty || $0.kind == which }, group: group)
        out = out.map { r in
            let l = events["\(r.camera) \(r.base ?? "mac")"] ?? []
            let place = r.kind == "mac" ? "This Mac" : (r.kind == "full" ? "Full quality" : "Small") + (servers.count > 1 ? " · " + (URL(string: r.base ?? "")?.host ?? "") : "")
            return RecordingRow(id: r.id, camera: r.camera, name: names[r.camera] ?? "A camera that was removed", kind: r.kind, base: r.base, serverID: r.serverID,
                                start: r.start, end: r.end, length: r.length, bytes: r.bytes,
                                events: RecordingsView.firstAtOrAfter(l, r.end) - RecordingsView.firstAtOrAfter(l, r.start), place: place)
        }
        rows = out.sorted(using: sortOrder)
        #if DEVTOOLS
        print("dev: recordings rows=\(rows.count) mac=\(rows.filter { $0.kind == "mac" }.count) full=\(rows.filter { $0.kind == "full" }.count) small=\(rows.filter { $0.kind == "small" }.count) events=\(rows.reduce(0) { $0 + $1.events }) notes=\(notes)"); fflush(stdout)
        // `--dev-recordings-save <file>`: saves the newest full-quality row (an hour or less) to that file, once, as Save does
        if let path = DevTest.arg("--dev-recordings-save"), !RecordingsView.devSaved, let r = rows.filter(\.canSave).max(by: { $0.start < $1.start }),
           let base = r.base, let sid = r.serverID?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
            RecordingsView.devSaved = true
            DispatchQueue.global(qos: .userInitiated).async {
                let why = ServerLink.shared.download(base, "/export/\(sid).mp4?from=\(r.start)&to=\(r.end)", to: URL(fileURLWithPath: path))
                let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
                print("dev: recordings save \(why ?? "ok") bytes=\(size) span=\(Int(r.end - r.start))"); fflush(stdout)
            }
        }
        // `--dev-recordings-play <full|small|mac>`: presses Play on the newest row of that recording, once
        if let k = DevTest.arg("--dev-recordings-play"), !RecordingsView.devPlayed, let r = rows.filter({ $0.kind == k }).max(by: { $0.start < $1.start }) {
            RecordingsView.devPlayed = true
            print("dev: recordings play \(r.kind) \(r.name) from \(Int(r.start))"); fflush(stdout)
            watch(r)
        }
        #endif
        if let s = selection, !rows.contains(where: { $0.id == s }) { selection = nil }
    }

    /// Pieces cut into rows: each piece its own row, or pieces gathered into the hours (or days) they fall in. A piece
    /// that runs past the end of an hour or day is shared between the two rows, and so is its size.
    static func rows(_ pieces: [RecordingPiece], group: String, calendar cal: Calendar = .current) -> [RecordingRow] {
        var out = [RecordingRow](), at = [String: Int]()
        let unit: Calendar.Component? = group == "hour" ? .hour : group == "day" ? .day : nil
        for p in pieces where p.end > p.start {
            let key = "\(p.camera) \(p.kind) \(p.base ?? "")"
            guard let unit else {
                out.append(RecordingRow(id: "\(key) \(p.start)", camera: p.camera, name: "", kind: p.kind, base: p.base, serverID: p.serverID,
                                        start: p.start, end: p.end, length: p.end - p.start, bytes: p.bytes, events: 0, place: ""))
                continue
            }
            var a = p.start
            while a < p.end {
                guard let edge = cal.dateInterval(of: unit, for: Date(timeIntervalSince1970: a))?.end.timeIntervalSince1970, edge > a else { break }
                let b = min(p.end, edge), part = p.bytes * (b - a) / (p.end - p.start), k = "\(key) \(edge)"
                if let i = at[k] {
                    let g = out[i]
                    out[i] = RecordingRow(id: g.id, camera: g.camera, name: "", kind: g.kind, base: g.base, serverID: g.serverID,
                                          start: min(g.start, a), end: max(g.end, b), length: g.length + b - a, bytes: g.bytes + part, events: 0, place: "")
                } else {
                    at[k] = out.count
                    out.append(RecordingRow(id: k, camera: p.camera, name: "", kind: p.kind, base: p.base, serverID: p.serverID,
                                            start: a, end: b, length: b - a, bytes: part, events: 0, place: ""))
                }
                a = b
            }
        }
        return out
    }

    /// How many of the sorted moments come before `t`.
    static func firstAtOrAfter(_ l: [Double], _ t: Double) -> Int {
        var a = 0, b = l.count
        while a < b { let m = (a + b) / 2; if l[m] < t { a = m + 1 } else { b = m } }
        return a
    }

    static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d.isFinite ? d : nil }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    /// "1 h 05 min", "12 min 30 s", "45 s".
    static func duration(_ s: Double) -> String {
        let s = max(0, Int(s.rounded())), h = s / 3600, m = s % 3600 / 60
        return h > 0 ? "\(h) h \(String(format: "%02d", m)) min" : m > 0 ? "\(m) min \(String(format: "%02d", s % 60)) s" : "\(s) s"
    }

    static func size(_ b: Double) -> String {
        b >= 1e9 ? String(format: b >= 1e10 ? "%.0f GB" : "%.1f GB", b / 1e9)
            : b >= 1e6 ? String(format: b >= 1e7 ? "%.0f MB" : "%.1f MB", b / 1e6)
            : b > 0 ? "\(max(1, Int((b / 1e3).rounded()))) KB" : ""
    }
}
