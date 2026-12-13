import SwiftUI
import CamKit

/// Asks the camera opened large to play its recorder's or server's footage from a moment (the Recordings window
/// does this). The view that shows that camera takes the request when it appears, or at once if it is already open.
enum LookBackRequest {
    static let note = Notification.Name("camdwellLookBackRequest")
    private static var pending: (camera: UUID, at: Date)?

    static func ask(_ camera: UUID, _ at: Date) {
        pending = (camera, at)
        NotificationCenter.default.post(name: note, object: nil)
    }

    /// The moment asked for this camera, once: nil when nothing was asked for it.
    static func take(_ camera: UUID) -> Date? {
        guard let p = pending, p.camera == camera else { return nil }
        pending = nil
        return p.at
    }
}

/// Looking back through a camera's recorder or Camdwell server, as on the iPhone: a strip of the last hours to click
/// or drag along (brighter where the server says it has footage), buttons for how much the strip shows, steps of a
/// minute or ten, and an exact date and time.
struct LookBackStrip: View {
    @EnvironmentObject var lib: Library
    let cam: SavedCamera
    /// True while recorded footage (not the live picture) is on screen.
    let recorded: Bool
    /// Where in the recording the picture is at a given moment (the present while live).
    let position: (Date) -> Date
    /// Plays the recording from a moment.
    let play: (Date) -> Void
    /// Back to the live picture.
    let live: () -> Void

    /// How much of the recording the strip shows, ending now (kept with the iPhone's own setting name).
    @AppStorage("lookRange") private var hours = 6
    /// The moment under the pointer while the handle is being dragged.
    @State private var scrubbing: Date?
    /// The strip's stretch of time, held still while the handle is dragged.
    @State private var dragWindow: (begin: Date, end: Date)?
    /// The moment under the pointer while it is over the strip.
    @State private var hover: Date?
    /// Where the server that keeps this camera's recording has footage of it, and which camera and span that was asked for.
    @State private var footage = [ClosedRange<Double>]()
    @State private var footageFor = ""
    @State private var picking = false
    @State private var exact = Date().addingTimeInterval(-3600)
    /// The stretch marked to be saved as a clip, what is said about it, and whether one is being fetched now.
    @State private var marks = ClipMarks()
    @State private var clipNote = ""
    @State private var clipSaving = false

    static let ranges = [(1, "1 Hour"), (6, "6 Hours"), (24, "24 Hours")]
    static let steps = [("−10 min", -600.0), ("−1 min", -60.0), ("+1 min", 60.0), ("+10 min", 600.0)]

    var body: some View {
        VStack(spacing: 6) {
            timeline
            HStack(spacing: 8) {
                if recorded {
                    Button { live() } label: { Label("Live", systemImage: "dot.radiowaves.left.and.right") }.buttonStyle(.borderedProminent)
                        .help("Back to the live picture")
                    ForEach(LookBackStrip.steps, id: \.0) { label, dt in
                        Button(label) { skip(dt) }.buttonStyle(.bordered).monospacedDigit()
                            .help(dt < 0 ? "Back \(Int(-dt / 60)) minute\(dt == -60 ? "" : "s") in the recording" : "Forward \(Int(dt / 60)) minute\(dt == 60 ? "" : "s") in the recording")
                            .accessibilityLabel(dt < 0 ? "Back \(Int(-dt / 60)) minutes" : "Forward \(Int(dt / 60)) minutes")
                    }
                }
                Spacer(minLength: 8)
                // each does two things, as on the iPhone: the strip shows that much time, and the picture goes back that far and plays
                HStack(spacing: 4) {
                    ForEach(LookBackStrip.ranges, id: \.0) { h, label in
                        Toggle(label, isOn: Binding(get: { hours == h }, set: { _ in jumpBack(hours: h) })).toggleStyle(.button)
                            .help("Show the last \(label.lowercased()) on the strip, and play from near its start")
                            .accessibilityLabel("Look back \(label.lowercased())")
                    }
                }.fixedSize()
                Button { exact = recorded ? position(Date()) : Date().addingTimeInterval(-3600); picking = true } label: {
                    Label("Go to…", systemImage: "calendar.badge.clock")
                }
                .help("Play the recording from a date and time you choose")
                .popover(isPresented: $picking, arrowEdge: .bottom) { exactPanel.foregroundStyle(.primary) }
            }
            // a Camdwell server hands a stretch of its full-quality recording over as a file
            if recorded || !marks.isEmpty, lib.lookBackServer(cam) != nil { clipRow }
        }
        .onChange(of: cam.id) { _, _ in marks.clear(); clipNote = "" }
        #if DEVTOOLS
        .onReceive(NotificationCenter.default.publisher(for: DevTest.clipNote)) { n in
            guard let path = n.object as? String, recorded else { print("dev: clip not looking back"); fflush(stdout); return }
            let t = position(Date()).timeIntervalSince1970
            marks.markStart(t - 20); marks.markEnd(t)
            print("dev: clip marks \(clipWords)"); fflush(stdout)
            fetch(to: URL(fileURLWithPath: path), reveal: false)
        }
        #endif
        // asked when the camera or the span shown changes, and again every minute while this is on screen
        .task(id: "\(cam.id) \(hours) \(footageFrom())") {
            while !Task.isCancelled { askFootage(); try? await Task.sleep(nanoseconds: 60_000_000_000) }
        }
    }

    /// The stretch of time the strip shows: `hours` long, with the moment being played in the middle so the handle
    /// can be dragged either way, except that it never runs past now (so for a recent moment the right-hand end is now).
    private func window(at now: Date) -> (begin: Date, end: Date) {
        let span = TimeInterval(hours) * 3600
        let mid = recorded ? position(now) : now
        let end = min(mid.addingTimeInterval(span / 2), now)
        return (end.addingTimeInterval(-span), end)
    }

    private var timeline: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            let span = TimeInterval(hours) * 3600
            // while the handle is held the strip stays where it was when the drag began, so the moment under the
            // pointer is the moment it will go to
            let (begin, end) = dragWindow ?? window(at: t.date)
            let atEnd = end.timeIntervalSince(t.date) > -60
            let at = scrubbing ?? position(t.date)
            let isLive = scrubbing == nil && !recorded
            let fraction = min(max(at.timeIntervalSince(begin) / span, 0), 1)
            VStack(spacing: 3) {
                HStack {
                    Text(isLive ? "Live" : LookBackStrip.clock(at, now: t.date)).font(.headline).monospacedDigit()
                        .foregroundStyle(isLive ? Color.green : .white)
                    Spacer()
                    if scrubbing != nil { Text("Let go to see it").font(.caption).foregroundStyle(.secondary) }
                    else if let h = hover { Text(LookBackStrip.clock(h, now: t.date)).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                }
                GeometryReader { g in
                    let w = max(g.size.width, 1)
                    let moment = { (x: CGFloat) in begin.addingTimeInterval(span * Double(min(max(x / w, 0), 1))) }
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.14)).frame(height: 6)
                        // where the server has recordings of this camera: brighter stretches, and the breaks left dim
                        let parts = FootageBand.parts(footage, from: begin.timeIntervalSince1970, to: end.timeIntervalSince1970)
                        ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                            Rectangle().fill(.white.opacity(0.3)).frame(width: max(w * CGFloat(p.length), 1), height: 6).offset(x: w * CGFloat(p.start))
                        }
                        // an hour mark for a short span, three-hourly for a long one
                        ForEach(LookBackStrip.marks(from: begin, to: end, every: hours > 6 ? 3 : 1), id: \.self) { m in
                            Rectangle().fill(.white.opacity(0.3)).frame(width: 1, height: 12).offset(x: w * CGFloat(m.timeIntervalSince(begin) / span))
                        }
                        // the colour up to the handle: over the recorded stretches only when the server says where they are
                        if footage.isEmpty {
                            Capsule().fill(.tint.opacity(0.5)).frame(width: max(w * CGFloat(fraction), 0), height: 6)
                        } else {
                            ForEach(Array(FootageBand.before(parts, upTo: fraction).enumerated()), id: \.offset) { _, p in
                                Rectangle().fill(.tint.opacity(0.5)).frame(width: max(w * CGFloat(p.length), 1), height: 6).offset(x: w * CGFloat(p.start))
                            }
                        }
                        // the stretch marked for a clip, or its one mark so far
                        if let b = marks.band(from: begin.timeIntervalSince1970, to: end.timeIntervalSince1970) {
                            Rectangle().fill(Color.yellow.opacity(0.75)).frame(width: max(w * CGFloat(b.length), 2), height: 10).offset(x: w * CGFloat(b.start))
                        } else if let m = marks.lone(from: begin.timeIntervalSince1970, to: end.timeIntervalSince1970) {
                            Rectangle().fill(Color.yellow).frame(width: 2, height: 16).offset(x: min(max(w * CGFloat(m) - 1, 0), w - 2))
                        }
                        Circle().fill(isLive ? Color.green : Color.white).frame(width: 16, height: 16)
                            .shadow(radius: 2).offset(x: min(max(w * CGFloat(fraction) - 8, 0), w - 16))
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p): hover = moment(p.x)
                        case .ended: hover = nil
                        }
                    }
                    // a click goes to that moment; a drag shows the moment under the pointer and goes there when let go
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            if dragWindow == nil { dragWindow = (begin, end) }
                            scrubbing = moment(v.location.x)
                        }
                        .onEnded { v in
                            let to = moment(v.location.x)
                            scrubbing = nil; dragWindow = nil
                            go(to: to)
                        })
                }
                .frame(height: 24)
                HStack {
                    Text(LookBackStrip.short(begin, now: t.date)).font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    if !footage.isEmpty { Text("Brighter where there is a recording").font(.caption2).foregroundStyle(.secondary).lineLimit(1); Spacer() }
                    Text(atEnd ? "Now" : LookBackStrip.short(end, now: t.date)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .help("Click or drag to look back through \(cam.name)'s recording")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recording timeline")
            .accessibilityValue(isLive ? "Live" : LookBackStrip.clock(at, now: t.date))
            .accessibilityHint("Increment or decrement to go forward or back a minute")
            .accessibilityAdjustableAction { dir in skip(dir == .increment ? 60 : -60) }
        }
    }

    /// Start Here, End Here and Save Clip, with a line that says what is marked.
    private var clipRow: some View {
        HStack(spacing: 8) {
            Button { mark(start: true) } label: { Label("Start Here", systemImage: "arrow.right.to.line") }.buttonStyle(.bordered).disabled(!recorded)
                .help("The clip starts at the moment now on screen")
            Button { mark(start: false) } label: { Label("End Here", systemImage: "arrow.left.to.line") }.buttonStyle(.bordered).disabled(!recorded)
                .help("The clip ends at the moment now on screen")
            Button { saveClip() } label: { Label("Save Clip…", systemImage: "square.and.arrow.down") }.buttonStyle(.bordered).disabled(marks.length == nil || clipSaving)
                .help("Save the marked stretch as a video file, in full quality with its sound, up to an hour")
            if !marks.isEmpty, !clipSaving { Button("Clear") { marks.clear(); clipNote = "" }.buttonStyle(.bordered).help("Take the marks away") }
            if clipSaving { ProgressView().controlSize(.small) }
            Text(clipNote.isEmpty ? (marks.isEmpty ? "Mark a start and an end to save a clip." : clipWords) : clipNote)
                .font(.callout).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// What is marked, in words: "Clip: 14:32:05 to 14:34:15 · 2 minutes 10 seconds".
    private var clipWords: String {
        let now = Date()
        func when(_ t: Double) -> String { LookBackStrip.clock(Date(timeIntervalSince1970: t), now: now) }
        if let f = marks.from, let t = marks.to { return "Clip: \(when(f)) to \(when(t)) · \(ClipMarks.words(t - f))" }
        if let f = marks.from { return "The clip starts at \(when(f)). Go to where it should end and click End Here." }
        if let t = marks.to { return "The clip ends at \(when(t)). Go to where it should start and click Start Here." }
        return ""
    }

    private func mark(start: Bool) {
        let t = position(Date()).timeIntervalSince1970
        if start { marks.markStart(t) } else { marks.markEnd(t) }
        clipNote = ""
        // said aloud too: the line beside the buttons is all that otherwise shows a mark was made
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: clipWords, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// Asks where to keep the clip, then fetches it from the server.
    private func saveClip() {
        if let p = marks.problem(.fetched) { clipNote = p; return }
        guard let f = marks.from else { return }
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(cam.name.replacingOccurrences(of: "/", with: "-")) \(df.string(from: Date(timeIntervalSince1970: f))).mp4"
        panel.allowedContentTypes = [.mpeg4Movie]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        fetch(to: dest, reveal: true)
    }

    private func fetch(to dest: URL, reveal: Bool) {
        guard let f = marks.from, let t = marks.to, let s = lib.lookBackServer(cam),
              let id = s.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return }
        clipSaving = true
        clipNote = "Fetching the clip from the server…"
        let words = ClipMarks.words(t - f)
        DispatchQueue.global(qos: .userInitiated).async {
            let why = ServerLink.shared.download(s.base, "/export/\(id).mp4?from=\(String(format: "%.3f", f))&to=\(String(format: "%.3f", t))", to: dest)
            DispatchQueue.main.async {
                clipSaving = false
                clipNote = why.map { "The clip could not be saved. \($0)" } ?? "The clip is saved: \(words), in \(dest.lastPathComponent)."
                if why == nil, reveal { NSWorkspace.shared.activateFileViewerSelecting([dest]) }
                #if DEVTOOLS
                let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? 0
                print("dev: clip save \(why ?? "ok") bytes=\(size) note=\(clipNote)"); fflush(stdout)
                #endif
            }
        }
    }

    /// An exact date and time, further back than the strip shows.
    private var exactPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Play the recording from").font(.headline)
            HStack(spacing: 10) {
                DatePicker("Date", selection: $exact, in: ...Date(), displayedComponents: [.date]).labelsHidden().datePickerStyle(.field)
                DatePicker("Time", selection: $exact, in: ...Date(), displayedComponents: [.hourAndMinute]).labelsHidden().datePickerStyle(.field)
            }
            DatePicker("Date", selection: $exact, in: ...Date(), displayedComponents: [.date]).labelsHidden().datePickerStyle(.graphical)
            HStack(spacing: 6) {
                ForEach([("1 min ago", -60.0), ("15 min ago", -900.0), ("1 hour ago", -3600.0), ("1 day ago", -86_400.0)], id: \.0) { label, dt in
                    Button(label) { picking = false; play(Date().addingTimeInterval(dt)) }.buttonStyle(.bordered).font(.callout)
                }
            }
            HStack {
                Text("If the recorder kept nothing from then, the picture stays empty.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { picking = false }.keyboardShortcut(.cancelAction)
                Button("Play") { picking = false; go(to: exact) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 420)
    }

    /// The strip was clicked or let go at this moment. The last half minute is the present.
    private func go(to: Date) {
        if to > Date().addingTimeInterval(-30) { live() } else { play(to) }
    }

    /// Jumps within the recording, from where the picture is now. Going past the present returns to the live picture.
    private func skip(_ seconds: Double) {
        let now = Date()
        let at = position(now).addingTimeInterval(seconds)
        if at > now.addingTimeInterval(-15) { live() } else { play(at) }
    }

    /// One of the range buttons: the strip shows that many hours, and the picture goes back that far and plays.
    /// It starts a little inside the range (a recorder set to keep a day has often just let the far end go).
    private func jumpBack(hours h: Int) {
        hours = h
        let span = TimeInterval(h) * 3600
        play(Date().addingTimeInterval(-span + min(600, span / 50)))
    }

    /// Asks the server that keeps this camera's recording where it has footage, for the strip to show. A camera that
    /// looks back another way (straight through its recorder) shows none, and nor does an older server that does not say.
    private func askFootage() {
        let from = footageFrom()
        let key = "\(cam.id) \(hours) \(from)"
        // a new camera or span starts blank; the same one moved along keeps its band until the answer comes
        if !footageFor.hasPrefix("\(cam.id) \(hours) ") { footage = [] }
        footageFor = key
        guard let s = lib.lookBackServer(cam) else { return }
        DispatchQueue.global(qos: .utility).async {
            let r = ServerLink.shared.call(s.base, "/api/footage?from=\(from)")
            guard r.status == 200 else { return }
            let spans = FootageBand.spans(r.json, camera: s.id)
            DispatchQueue.main.async { if footageFor == key { footage = spans } }
        }
    }

    /// From when to ask the server where it has footage: the start of the stretch shown, a little before, in whole
    /// quarter hours so that it is not asked again every second while the recording plays.
    private func footageFrom() -> Int {
        let b = Int(window(at: Date()).begin.timeIntervalSince1970) - 600
        return b - (b % 900 + 900) % 900
    }

    /// "14:32:05", with the day when it is not today.
    static func clock(_ d: Date, now: Date) -> String {
        Calendar.current.isDate(d, inSameDayAs: now) ? d.formatted(date: .omitted, time: .standard)
            : d.formatted(.dateTime.day().month(.abbreviated).hour().minute().second())
    }

    /// "14:32", with the day when it is not today.
    static func short(_ d: Date, now: Date) -> String {
        Calendar.current.isDate(d, inSameDayAs: now) ? d.formatted(date: .omitted, time: .shortened)
            : d.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    /// The whole hours (or every few hours) between two moments.
    static func marks(from a: Date, to b: Date, every h: Int) -> [Date] {
        let cal = Calendar.current
        var c = cal.dateComponents([.year, .month, .day, .hour], from: a)
        c.hour = (c.hour ?? 0) / h * h
        guard var d = cal.date(from: c) else { return [] }
        var out = [Date]()
        while d <= b { if d >= a { out.append(d) }; d = d.addingTimeInterval(Double(h) * 3600) }
        return out
    }
}
