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

/// The two ends of a clip marked on the strip.
enum ClipEdge { case start, end }

/// Looking back through a camera's recorder or Camdwell server, as on the iPhone: a strip of the last hours to click
/// or drag along (brighter where the server says it has footage), buttons for how much the strip shows, a closer view
/// of ten minutes, five or one, jumps to match, pause, and an exact date and time. A recording a Camdwell server plays
/// itself can also go slower or faster and be stepped through one picture at a time.
struct LookBackStrip: View {
    let cam: SavedCamera
    /// The Camdwell server whose recording is played, and the camera's name there; nil when a recorder plays it.
    let server: (base: String, id: String)?
    /// True while recorded footage (not the live picture) is on screen.
    let recorded: Bool
    /// The player of that footage: it says how stepping through it stands.
    @ObservedObject var player: LivePlayer
    /// Whether the recording can go slower or faster and be stepped through (one a Camdwell server plays itself).
    let canVary: Bool
    /// True while the recording is held at one picture.
    let paused: Bool
    /// How fast the recording plays: 1 as it was recorded.
    let speed: Double
    /// Where in the recording the picture is at a given moment (the present while live).
    let position: (Date) -> Date
    /// Plays the recording from a moment.
    let play: (Date) -> Void
    /// Back to the live picture.
    let live: () -> Void
    /// Holds the recording, or plays it on.
    let pause: () -> Void
    let setSpeed: (Double) -> Void
    /// One picture forward (1) or back (-1).
    let step: (Int) -> Void
    /// True while the white handle or a clip's handle is being dragged.
    @Binding var dragging: Bool

    /// How much of the recording the strip shows, ending now (kept with the iPhone's own setting name).
    @AppStorage("lookRange") private var hours = 6
    /// How closely the strip looks at the recording: all of the hours chosen, or ten minutes, five or one around the picture.
    @State private var scale: PlaybackScale = .overview
    /// A small picture of the moment under the pointer while the handle is dragged, where the server can give one;
    /// the request waiting to be sent for the next; and which request is the newest (an older one's answer is dropped).
    @State private var preview: NSImage?
    @State private var previewWork: DispatchWorkItem?
    @State private var previewAsk = UUID()
    private static let previewQueue = DispatchQueue(label: "camdwell.scrub-preview", qos: .utility)
    /// The moment under the pointer while the handle is being dragged.
    @State private var scrubbing: Date?
    /// The strip's stretch of time, held still while the handle is dragged.
    @State private var dragWindow: (begin: Date, end: Date)?
    /// The moment under the pointer while it is over the strip.
    @State private var hover: Date?
    /// Where the server that keeps this camera's recording has footage of it, and which camera and span that was asked for.
    @State private var footage = [ClosedRange<Double>]()
    @State private var footageFor = ""
    /// The question about footage that is on its way, so that it is not sent twice.
    @State private var footageAsking = ""
    @State private var picking = false
    @State private var exact = Date().addingTimeInterval(-3600)
    /// The stretch marked to be saved as a clip, what is said about it, and whether one is being fetched now.
    @State private var marks = ClipMarks()
    @State private var clipNote = ""
    @State private var clipSaving = false
    /// The stretch of time an enlarged strip stays on while a clip is being marked, so that the two marks stand still
    /// under the pointer while the recording plays (see `holdStrip`).
    @State private var stripHeld: (begin: Date, end: Date)?
    /// The clip mark being dragged, and where it was when it was taken hold of.
    @State private var trimming: ClipEdge?
    @State private var trimFrom = 0.0

    static let ranges = [(1, "1 Hour"), (6, "6 Hours"), (24, "24 Hours")]
    static let zooms: [(PlaybackScale, String, String)] = [(.overview, "Overview", "The strip shows all the hours chosen."), (.tenMinutes, "10 min", "The strip shows ten minutes around the picture."),
                                                           (.fiveMinutes, "5 min", "The strip shows five minutes around the picture."),
                                                           (.minute, "1 min", "The strip shows one minute around the picture.")]

    /// The jumps offered, to suit how closely the strip looks: minutes over hours, seconds over a minute.
    static func skips(_ scale: PlaybackScale) -> [Double] {
        switch scale {
        case .overview: return [-600, -60, 60, 600]
        case .tenMinutes, .fiveMinutes: return [-60, -10, 10, 60]
        case .minute: return [-10, 10]
        }
    }
    /// "−10 min", "+10 s".
    static func skipLabel(_ dt: Double) -> String {
        let n = Int(abs(dt))
        return (dt < 0 ? "−" : "+") + (n >= 60 ? "\(n / 60) min" : "\(n) s")
    }
    /// "Back 10 minutes", "Forward 1 minute", "Back 10 seconds".
    static func skipWords(_ dt: Double) -> String {
        let n = Int(abs(dt)), count = n >= 60 ? n / 60 : n, unit = n >= 60 ? "minute" : "second"
        return "\(dt < 0 ? "Back" : "Forward") \(count) \(unit)\(count == 1 ? "" : "s")"
    }

    var body: some View {
        VStack(spacing: 6) {
            timeline
            // one row while the window is wide enough for it, two when it is not
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    if recorded { playing; jumps }
                    Spacer(minLength: 8)
                    if recorded { zoom }
                    reach
                }
                VStack(spacing: 6) {
                    if recorded { HStack(spacing: 8) { playing; jumps; Spacer(minLength: 0) } }
                    HStack(spacing: 8) { if recorded { zoom }; reach; Spacer(minLength: 0) }
                }
            }
            if recorded, canVary, !player.stepNote.isEmpty {
                Label(player.stepNote, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            // a Camdwell server hands a stretch of its full-quality recording over as a file
            if recorded || !marks.isEmpty, canClip { clipRow }
        }
        .onChange(of: cam.id) { _, _ in endScrub(); marks.clear(); clipNote = ""; scale = .overview; holdStrip() }
        // back at the live picture, the strip shows the hours again
        .onChange(of: recorded) { _, on in if !on { scale = .overview } }
        .onChange(of: scale) { _, _ in endScrub(); holdStrip() }
        .onChange(of: scrubbing != nil) { _, on in dragging = on }
        // a step that could not be made is said aloud too: the line under the buttons is easily missed by ear
        .onChange(of: player.stepNote) { _, note in
            if !note.isEmpty { NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: note, .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
        }
        .onDisappear { endScrub(); dragging = false }
        #if DEVTOOLS
        // `--dev-play` (see DevTest): "zoom 10", "zoom 5", "zoom 1", "zoom 0"; "scrub 0.4" holds the handle at that share of the strip; "unscrub"
        .onReceive(NotificationCenter.default.publisher(for: DevTest.playNote)) { n in
            guard let p = (n.object as? String)?.split(separator: " ").map(String.init), let what = p.first else { return }
            if what == "zoom" { scale = p.last == "10" ? .tenMinutes : p.last == "5" ? .fiveMinutes : p.last == "1" ? .minute : .overview }
            if what == "scrub", let f = Double(p.last ?? "") {
                let w = window(at: Date()); dragWindow = w
                let to = (recorded ? scale : .overview).target(fraction: f, begin: w.begin, end: w.end)
                scrubbing = to; askPreview(to)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { print("dev: scrub to \(Int(to.timeIntervalSince1970)) preview=\(preview != nil)"); fflush(stdout) }
            }
            if what == "unscrub" { endScrub() }
            // "length 120" presses that clip length; "trim start -30" / "trim end 20" moves that mark by so many seconds and lets go of it
            if what == "length", let n = Double(p.last ?? "") { setLength(n); print("dev: \(clipWords) note=\(clipNote)"); fflush(stdout) }
            if what == "trim", p.count == 3, let by = Double(p[2]), let t = p[1] == "start" ? marks.from : marks.to {
                let edge: ClipEdge = p[1] == "start" ? .start : .end
                trimming = edge; trimFrom = t; dragWindow = window(at: Date()); move(edge, to: t + by); endTrim()
                print("dev: \(clipWords)"); fflush(stdout)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DevTest.clipNote)) { n in
            guard let path = n.object as? String, recorded else { print("dev: clip not looking back"); fflush(stdout); return }
            guard canClip else { print("dev: clip not offered here"); fflush(stdout); return }
            let t = position(Date()).timeIntervalSince1970
            marks.markStart(t - 20); marks.markEnd(t)
            print("dev: clip marks \(clipWords)"); fflush(stdout)
            fetch(to: URL(fileURLWithPath: path), reveal: false)
        }
        #endif
        // asked when the camera or the span shown changes, and again every minute while this is on screen
        .task(id: "\(cam.id) \(server?.base ?? "") \(server?.id ?? "") \(hours) \(scale) \(footageFrom())") {
            while !Task.isCancelled { askFootage(); try? await Task.sleep(nanoseconds: 60_000_000_000) }
        }
    }

    /// Live, pause, and for a server's own recording the speed and the one-picture steps.
    @ViewBuilder private var playing: some View {
        Button { live() } label: { Label("Live", systemImage: "dot.radiowaves.left.and.right") }.buttonStyle(.borderedProminent)
            .help("Back to the live picture")
        // (the keys are left alone while a date and time are being typed)
        Button { pause() } label: { Image(systemName: paused ? "play.fill" : "pause.fill").frame(width: 14) }.buttonStyle(.bordered)
            .keyboardShortcut(picking ? nil : KeyboardShortcut(.space, modifiers: []))
            .help(paused ? "Play on from this picture (space)" : canVary ? "Pause at this picture (space)" : "Pause at this picture (space). A recorder plays on from about the same moment.")
            .accessibilityLabel(paused ? "Play the recording on" : "Pause the recording")
        if canVary {
            Menu {
                // sound has one speed: said where the speed is chosen, not found out afterwards
                Section("Sound plays at 1× only") {
                    Picker("Speed", selection: Binding(get: { speed }, set: { setSpeed($0) })) {
                        ForEach(PlaybackSpeed.choices, id: \.self) { s in Text(s == 1 ? "1× · Normal" : PlaybackSpeed.label(s)).tag(s) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
            } label: { Label(PlaybackSpeed.label(speed), systemImage: "speedometer").monospacedDigit() }
            .fixedSize()
            .help(paused ? "Play the recording slower or faster than it was recorded. The speed is taken up when it plays on." : "Play the recording slower or faster than it was recorded")
            .accessibilityLabel("Playback speed").accessibilityValue(PlaybackSpeed.spoken(speed)).accessibilityHint("Slower or faster than it was recorded.")
            HStack(spacing: 4) {
                Button { step(-1) } label: { Image(systemName: "backward.frame.fill") }
                    .keyboardShortcut(picking ? nil : KeyboardShortcut(",", modifiers: [])).help("Back one picture (,). Hold to repeat.")
                    .accessibilityLabel("Back one picture").accessibilityHint(paused ? "" : "Holds the recording, then moves one picture.")
                Button { step(1) } label: { Image(systemName: "forward.frame.fill") }
                    .keyboardShortcut(picking ? nil : KeyboardShortcut(".", modifiers: [])).help("Forward one picture (.). Hold to repeat.")
                    .accessibilityLabel("Forward one picture").accessibilityHint(paused ? "" : "Holds the recording, then moves one picture.")
                // its room is kept, so the row does not shift each time a picture is fetched
                ProgressView().controlSize(.small).opacity(player.stepBusy ? 1 : 0).accessibilityHidden(!player.stepBusy).accessibilityLabel("Fetching the picture")
            }
            .buttonStyle(.bordered).buttonRepeatBehavior(.enabled)
        }
    }

    /// Jumps within the recording, to suit how closely the strip looks.
    private var jumps: some View {
        ForEach(LookBackStrip.skips(scale), id: \.self) { dt in
            Button(LookBackStrip.skipLabel(dt)) { skip(dt) }.buttonStyle(.bordered).monospacedDigit()
                .help(LookBackStrip.skipWords(dt) + " in the recording").accessibilityLabel(LookBackStrip.skipWords(dt))
        }
    }

    /// How closely the strip looks. (Buttons, not a segmented control: its unchosen parts cannot be seen on the dark bar.)
    private var zoom: some View {
        HStack(spacing: 4) {
            ForEach(LookBackStrip.zooms, id: \.1) { z, label, words in
                Toggle(label, isOn: Binding(get: { scale == z }, set: { on in if on { scale = z } })).toggleStyle(.button)
                    .help(words + " The picture stays where it is.")
                    .accessibilityLabel("Timeline zoom: \(label)")
            }
        }.fixedSize()
    }

    /// How far back the strip reaches, and an exact date and time.
    @ViewBuilder private var reach: some View {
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

    /// The stretch of time the strip shows, with the moment being played in the middle so the handle can be dragged
    /// either way, except that it never runs past now (so for a recent moment the right-hand end is now), and that it
    /// stands still while a clip is being marked (see `holdStrip`).
    private func window(at now: Date) -> (begin: Date, end: Date) {
        let at = recorded ? position(now) : now
        if recorded, scale != .overview, !marks.isEmpty, let h = stripHeld, at >= h.begin.addingTimeInterval(-1), at <= h.end.addingTimeInterval(1) { return h }
        return (recorded ? scale : .overview).window(hours: hours, position: at, now: now)
    }

    private var timeline: some View {
        // a closer view moves faster across the strip: it is drawn more often
        TimelineView(.periodic(from: .now, by: recorded && scale != .overview ? 0.25 : 1)) { t in
            // while the handle is held the strip stays where it was when the drag began, so the moment under the
            // pointer is the moment it will go to
            let (begin, end) = dragWindow ?? window(at: t.date)
            let span = max(end.timeIntervalSince(begin), 1)
            let zoomed = recorded && scale != .overview
            let atEnd = end.timeIntervalSince(t.date) > (zoomed ? -0.5 : -60)
            let at = scrubbing ?? position(t.date)
            let isLive = scrubbing == nil && !recorded
            let fraction = min(max(at.timeIntervalSince(begin) / span, 0), 1)
            // enlarged to minutes, the strip is drawn larger too, with the time written under its marks
            let bar: CGFloat = zoomed ? 12 : 6
            VStack(spacing: 3) {
                HStack {
                    Text(isLive ? "Live" : LookBackStrip.clock(at, now: t.date)).font(.headline).monospacedDigit()
                        .foregroundStyle(isLive ? Color.green : .white)
                    Spacer()
                    if let trimming { Text((trimming == .start ? "Clip start" : "Clip end") + (marks.length.map { " · " + ClipMarks.words($0) } ?? "")).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.yellow) }
                    else if scrubbing != nil { Text("Let go to see it").font(.caption).foregroundStyle(.secondary) }
                    else if let h = hover { Text(LookBackStrip.clock(h, now: t.date)).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                }
                GeometryReader { g in
                    let w = max(g.size.width, 1)
                    let moment = { (x: CGFloat) in (zoomed ? scale : .overview).target(fraction: Double(x / w), begin: begin, end: end) }
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.14)).frame(height: bar)
                        // where the server has recordings of this camera: brighter stretches, and the breaks left dim
                        let parts = FootageBand.parts(footage, from: begin.timeIntervalSince1970, to: end.timeIntervalSince1970)
                        ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                            Rectangle().fill(.white.opacity(0.3)).frame(width: max(w * CGFloat(p.length), 1), height: bar).offset(x: w * CGFloat(p.start))
                        }
                        // an hour mark for a short span, three-hourly for a long one; closer in, minutes or seconds
                        ForEach(tickMarks(begin, end, zoomed), id: \.self) { m in
                            Rectangle().fill(.white.opacity(0.3)).frame(width: 1, height: zoomed ? bar + (written(m) ? 12 : 5) : 12).offset(x: w * CGFloat(m.timeIntervalSince(begin) / span))
                        }
                        // the colour up to the handle: over the recorded stretches only when the server says where they are
                        if footage.isEmpty {
                            Capsule().fill(.tint.opacity(0.5)).frame(width: max(w * CGFloat(fraction), 0), height: bar)
                        } else {
                            ForEach(Array(FootageBand.before(parts, upTo: fraction).enumerated()), id: \.offset) { _, p in
                                Rectangle().fill(.tint.opacity(0.5)).frame(width: max(w * CGFloat(p.length), 1), height: bar).offset(x: w * CGFloat(p.start))
                            }
                        }
                        // the stretch marked for a clip, or its one mark so far
                        if let b = marks.band(from: begin.timeIntervalSince1970, to: end.timeIntervalSince1970) {
                            Rectangle().fill(Color.yellow.opacity(0.75)).frame(width: max(w * CGFloat(b.length), 2), height: zoomed ? bar : 10).offset(x: w * CGFloat(b.start))
                        } else if let m = marks.lone(from: begin.timeIntervalSince1970, to: end.timeIntervalSince1970) {
                            Rectangle().fill(Color.yellow).frame(width: 2, height: 16).offset(x: min(max(w * CGFloat(m) - 1, 0), w - 2))
                        }
                        // each mark's line runs down to its handle in the lane below
                        if zoomed, canClip {
                            ForEach(edges(begin, end), id: \.0) { _, m in
                                Rectangle().fill(.yellow).frame(width: 2, height: g.size.height / 2)
                                    .offset(x: min(max(w * CGFloat((m - begin.timeIntervalSince1970) / span) - 1, 0), w - 2), y: g.size.height / 4)
                            }
                        }
                        Circle().fill(isLive ? Color.green : Color.white).frame(width: 16, height: 16)
                            .shadow(radius: 2).offset(x: min(max(w * CGFloat(fraction) - 8, 0), w - 16))
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    // the moment under the pointer as a small picture above the handle, where the server gives one
                    .overlay(alignment: .topLeading) {
                        if scrubbing != nil, let preview {
                            Image(nsImage: preview).resizable().scaledToFit().frame(width: 224, height: 126).background(.black)
                                .clipShape(.rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.35), lineWidth: 1))
                                .shadow(radius: 6)
                                .offset(x: min(max(w * CGFloat(fraction) - 112, 0), max(w - 224, 0)), y: -196)       // clear of the camera's name in the corner of its picture
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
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
                            let to = moment(v.location.x)
                            scrubbing = to
                            askPreview(to)
                        }
                        .onEnded { v in
                            let to = moment(v.location.x)
                            endScrub()
                            go(to: to)
                        })
                }
                .frame(height: zoomed ? 30 : 24)
                if zoomed, canClip, !edges(begin, end).isEmpty {
                    GeometryReader { g in
                        ZStack(alignment: .topLeading) {
                            ForEach(edges(begin, end), id: \.0) { edge, m in clipHandle(edge, m, max(g.size.width, 1), begin, end) }
                        }
                    }
                    .frame(height: 22).padding(.top, -3).disabled(clipSaving)
                }
                if zoomed {
                    GeometryReader { g in
                        ForEach(tickMarks(begin, end, true).filter(written), id: \.self) { m in
                            let x = g.size.width * CGFloat(m.timeIntervalSince(begin) / span)
                            if x > 20, x < g.size.width - 20 { Text(tickWords(m)).font(.caption2).monospacedDigit().foregroundStyle(.secondary).fixedSize().position(x: x, y: 7) }
                        }
                    }
                    .frame(height: 14)
                }
                // (an enlarged strip has the times written under its marks instead)
                HStack {
                    if !zoomed { Text(LookBackStrip.short(begin, now: t.date)).font(.caption2).monospacedDigit().foregroundStyle(.secondary) }
                    Spacer()
                    if !footage.isEmpty { Text("Brighter where there is a recording").font(.caption2).foregroundStyle(.secondary).lineLimit(1); Spacer() }
                    Text(atEnd ? "Now" : zoomed ? "" : LookBackStrip.short(end, now: t.date)).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                }
                .frame(minHeight: 13)       // (its room is kept when it says nothing, so nothing moves under a drag)
            }
            .help("Click or drag to look back through \(cam.name)'s recording")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(marks.length != nil ? "Recording timeline. " + clipWords : "Recording timeline")
            .accessibilityValue(isLive ? "Live" : (paused && scrubbing == nil ? "Paused at " : "") + LookBackStrip.clock(at, now: t.date))
            .accessibilityHint(zoomed ? "Increment or decrement to go forward or back ten seconds" : "Increment or decrement to go forward or back a minute")
            .accessibilityAdjustableAction { dir in skip(Double(scale.step) * (dir == .increment ? 1 : -1)) }
        }
    }

    /// Whether a stretch of this camera's recording can be saved as a clip: only where a Camdwell server plays its own
    /// recording of it. One that the server passes on from a recorder is not kept there, so there is nothing to hand over.
    private var canClip: Bool { server != nil && canVary }

    /// The lengths a clip is most often wanted at. One click makes the clip that long, from its start mark or from the
    /// moment now playing.
    private static let lengths: [(Double, String)] = [(30, "30 s"), (60, "1 min"), (120, "2 min"), (300, "5 min"), (600, "10 min")]

    /// The clip's lengths, Start Here, End Here and Save Clip, with a line that says what is marked.
    private var clipRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { lengthButtons; clipButtons; Spacer(minLength: 0) }
                VStack(alignment: .leading, spacing: 6) { HStack(spacing: 8) { lengthButtons }; HStack(spacing: 8) { clipButtons } }
            }
            HStack(spacing: 8) {
                if let f = marks.from, let t = marks.to {
                    edgeButton(.start, f); Text("to").foregroundStyle(.secondary).accessibilityHidden(true); edgeButton(.end, t)
                    Text(ClipMarks.words(t - f)).monospacedDigit().foregroundStyle(.secondary).fixedSize().accessibilityLabel("The clip is \(ClipMarks.words(t - f)) long")
                }
                let say = !clipNote.isEmpty ? clipNote : marks.isEmpty ? "Mark a start and an end, or click a length to make a clip that starts here." : marks.length == nil ? clipWords : ""
                if !say.isEmpty { Text(say).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                Spacer(minLength: 0)
            }
            .font(.callout)
        }
    }

    private var lengthButtons: some View {
        HStack(spacing: 4) {
            Text("Clip length").font(.callout).foregroundStyle(.secondary).fixedSize().accessibilityHidden(true)
            ForEach(LookBackStrip.lengths, id: \.0) { n, label in
                // (the chosen one can be clicked again: it does no harm, and the button must not go out)
                Toggle(label, isOn: Binding(get: { marks.length.map { abs($0 - n) < 0.5 } ?? false }, set: { _ in setLength(n) })).toggleStyle(.button)
                    .help("Make the clip \(ClipMarks.words(n)) long, from its start mark or from the moment now on screen")
                    .accessibilityLabel("Make the clip \(ClipMarks.words(n)) long")
            }
        }
        .fixedSize().disabled(!recorded || clipSaving)
    }

    @ViewBuilder private var clipButtons: some View {
        Button { mark(start: true) } label: { Label("Start Here", systemImage: "arrow.left.to.line") }.buttonStyle(.bordered).disabled(!recorded || clipSaving)
            .help("The clip starts at the moment now on screen")
        Button { mark(start: false) } label: { Label("End Here", systemImage: "arrow.right.to.line") }.buttonStyle(.bordered).disabled(!recorded || clipSaving)
            .help("The clip ends at the moment now on screen")
        Button { saveClip() } label: { Label("Save Clip…", systemImage: "square.and.arrow.down") }.buttonStyle(.bordered).disabled(marks.length == nil || clipSaving)
            .help("Save the marked stretch as a video file, in full quality with its sound, up to an hour")
        if !marks.isEmpty, !clipSaving { Button("Clear") { marks.clear(); clipNote = ""; holdStrip() }.buttonStyle(.bordered).help("Take the marks away") }
        if clipSaving { ProgressView().controlSize(.small) }
    }

    /// Where the clip starts or ends, as a button that goes there. With VoiceOver it can be moved by a second, which is
    /// what dragging its handle does.
    private func edgeButton(_ edge: ClipEdge, _ at: Double) -> some View {
        let words = LookBackStrip.clock(Date(timeIntervalSince1970: at), now: Date())
        return Button { goToMark(edge) } label: { Text(words).monospacedDigit().foregroundStyle(.yellow).fixedSize() }.buttonStyle(.bordered).disabled(clipSaving)
            .help(edge == .start ? "Show the picture where the clip starts" : "Show the picture where the clip ends")
            .accessibilityLabel(edge == .start ? "Start of the clip" : "End of the clip").accessibilityValue(words)
            .accessibilityHint("Goes to that moment. Increment or decrement to move the mark by one second")
            .accessibilityAdjustableAction { way in move(edge, to: at + (way == .increment ? 1 : -1)); clipNote = "" }
    }

    /// The yellow handle of a clip mark, in the lane under the strip. It hangs outside the clip, so that the two of a
    /// short clip do not cover each other, and is taken hold of without touching the white handle above it.
    private func clipHandle(_ edge: ClipEdge, _ t: Double, _ w: CGFloat, _ begin: Date, _ end: Date) -> some View {
        let span = end.timeIntervalSince(begin), x = w * CGFloat((t - begin.timeIntervalSince1970) / span), wide: CGFloat = 34
        return Image(systemName: edge == .start ? "arrow.left.to.line" : "arrow.right.to.line").font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
            .frame(width: wide, height: 20)
            .background(.yellow, in: UnevenRoundedRectangle(topLeadingRadius: edge == .start ? 6 : 0, bottomLeadingRadius: 6, bottomTrailingRadius: 6, topTrailingRadius: edge == .start ? 0 : 6))
            .contentShape(.rect)
            .onContinuousHover { phase in if case .active = phase { NSCursor.resizeLeftRight.set() } else if trimming == nil { NSCursor.arrow.set() } }
            .onDisappear { NSCursor.arrow.set() }
            .offset(x: handleAt(edge, x, w, wide, begin, span))
            .help(edge == .start ? "Drag to move the start of the clip" : "Drag to move the end of the clip")
            // measured in the window, not on the handle, which moves along under the pointer
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { v in
                    if trimming == nil { trimming = edge; trimFrom = t; dragWindow = (begin, end) }
                    guard trimming == edge else { return }
                    let to = trimFrom + Double(v.translation.width / w) * span
                    move(edge, to: min(max(to.rounded(), begin.timeIntervalSince1970), end.timeIntervalSince1970))
                    clipNote = ""
                    if let m = edge == .start ? marks.from : marks.to {
                        let at = Date(timeIntervalSince1970: m)
                        if scrubbing != at { scrubbing = at; askPreview(at) }
                    }
                }
                .onEnded { _ in endTrim() })
    }

    /// Where a handle is drawn: outside the clip and never off the strip; and beside the other one, not on it, when a
    /// short clip lies at an end of the strip.
    private func handleAt(_ edge: ClipEdge, _ x: CGFloat, _ w: CGFloat, _ wide: CGFloat, _ begin: Date, _ span: Double) -> CGFloat {
        guard let f = marks.from, let t = marks.to, edges(begin, begin.addingTimeInterval(span)).count == 2 else { return edge == .start ? max(x - wide, 0) : min(x, w - wide) }
        func at(_ m: Double) -> CGFloat { w * CGFloat((m - begin.timeIntervalSince1970) / span) }
        var s = max(at(f) - wide, 0), e = min(at(t), w - wide)
        if e < s + wide { if s == 0 { e = wide } else { s = e - wide } }
        return edge == .start ? s : e
    }

    /// The clip marks that lie on the stretch of time shown.
    private func edges(_ begin: Date, _ end: Date) -> [(ClipEdge, Double)] {
        [(ClipEdge.start, marks.from), (.end, marks.to)].compactMap { e, t in
            guard let t, t >= begin.timeIntervalSince1970 - 1, t <= end.timeIntervalSince1970 + 1 else { return nil }
            return (e, t)
        }
    }

    private func tickMarks(_ begin: Date, _ end: Date, _ zoomed: Bool) -> [Date] {
        guard zoomed, let every = scale.marks?.every else { return LookBackStrip.marks(from: begin, to: end, every: hours > 6 ? 3 : 1) }
        return LookBackStrip.ticks(from: begin, to: end, every: every)
    }

    /// Whether an enlarged strip has the time written under this mark.
    private func written(_ m: Date) -> Bool {
        guard let every = scale.marks?.written else { return false }
        return m.timeIntervalSince1970.truncatingRemainder(dividingBy: every) == 0
    }

    /// "14:32" (or "14:32:15" on the one-minute strip) under an enlarged strip's marks, without the AM or PM.
    private func tickWords(_ d: Date) -> String {
        let hm = Date.FormatStyle.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()
        return d.formatted(scale == .minute ? hm.second() : hm)
    }

    private func setLength(_ n: Double) {
        let playing = position(Date()).timeIntervalSince1970
        // marks left more than an hour away belong to something looked at before: the length is meant for what is seen now
        if let t = marks.from ?? marks.to, abs(t - playing) > 3600 { marks.clear() }
        marks.setLength(n, playing: playing, latest: Date().timeIntervalSince1970)
        clipNote = (marks.length ?? n) < n - 0.5 ? "The clip ends at the present moment, so it is shorter than the length you chose." : ""
        if scale == .overview { scale = .tenMinutes }
        holdStrip()
        announce(clipNote.isEmpty ? clipWords : clipWords + ". " + clipNote)
    }

    private func move(_ edge: ClipEdge, to t: Double) {
        if edge == .start { marks.moveStart(t) } else { marks.moveEnd(t, latest: Date().timeIntervalSince1970) }
    }

    /// Shows the picture at a mark. (Never the last moment before now, which would be the live picture.)
    private func goToMark(_ edge: ClipEdge) {
        guard let t = edge == .start ? marks.from : marks.to else { return }
        let at = Date(timeIntervalSince1970: min(t, Date().timeIntervalSince1970 - 2))
        play(at)
        holdStrip(playing: at)        // (the player still answers with the picture before, for a moment)
    }

    /// Settles which stretch of time an enlarged strip stays on while a clip is being marked.
    private func holdStrip(playing: Date? = nil) {
        guard scale != .overview, !marks.isEmpty else { stripHeld = nil; return }
        let now = Date(), w = marks.window(span: scale.span(hours: hours), playing: (playing ?? position(now)).timeIntervalSince1970, now: now.timeIntervalSince1970)
        stripHeld = (Date(timeIntervalSince1970: w.begin), Date(timeIntervalSince1970: w.end))
    }

    /// A clip mark was let go of: the picture goes to it, and a mark left at the edge of the strip gets room again.
    /// A mark that did not move leaves the picture as it is.
    private func endTrim() {
        guard let edge = trimming else { return }
        let w = dragWindow
        endScrub()
        NSCursor.arrow.set()
        guard let t = edge == .start ? marks.from : marks.to, t != trimFrom else { return }
        goToMark(edge)
        announce(clipWords)
        if let w {
            let room = w.end.timeIntervalSince(w.begin) * 0.04, at = Date(timeIntervalSince1970: t)
            if at.timeIntervalSince(w.begin) > room, w.end.timeIntervalSince(at) > room { stripHeld = w }
        }
    }

    /// Said aloud for someone who cannot see the marks change.
    private func announce(_ words: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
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
        let fresh = marks.isEmpty
        if start { marks.markStart(t) } else { marks.markEnd(t) }
        clipNote = ""
        // the first mark enlarges the timeline: over hours, the handles of a clip of minutes would lie on one another
        if fresh, scale == .overview { scale = .tenMinutes }
        holdStrip()
        announce(clipWords)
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
        guard let f = marks.from, let t = marks.to, let s = server,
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

    /// The strip was clicked or let go at this moment. Over the hours, the last half minute is the present; in a
    /// closer view only the very end is, so that the last seconds can be gone to.
    private func go(to: Date) {
        if (recorded ? scale : .overview).returnsToLive(to, now: Date(), skipping: false) { live() } else { play(to) }
    }

    /// Jumps within the recording, from where the picture is now. Going past the present returns to the live picture.
    private func skip(_ seconds: Double) {
        let now = Date()
        let at = position(now).addingTimeInterval(seconds)
        if scale.returnsToLive(at, now: now, skipping: true) { live() } else { play(at) }
    }

    /// The handle is let go, or the strip changes under it: nothing is being dragged, and no picture is asked for.
    private func endScrub() {
        previewWork?.cancel(); previewWork = nil; previewAsk = UUID()
        scrubbing = nil; dragWindow = nil; preview = nil; trimming = nil
    }

    /// Asks the server for a small picture of a moment, once the pointer has rested there briefly: a long drag does
    /// not flood the server. A server that gives no such pictures (an older one) answers nothing, and none is shown.
    private func askPreview(_ at: Date) {
        previewWork?.cancel()
        // an answer still on its way is for a moment the pointer has left: it is not shown
        let ask = UUID()
        previewAsk = ask
        guard let server else { preview = nil; return }
        let second = at.timeIntervalSince1970
        if !footage.isEmpty, !footage.contains(where: { $0.contains(second) }) { preview = nil; return }
        // the picture before stays until the next arrives: no blink while the pointer moves
        let base = server.base
        let id = server.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? server.id
        let work = DispatchWorkItem {
            let bytes = ServerLink.shared.image(base, "/preview/\(id).jpg?t=\(Int(second))")
            DispatchQueue.main.async {
                guard previewAsk == ask, scrubbing != nil else { return }
                preview = bytes.flatMap { NSImage(data: $0) }
            }
        }
        previewWork = work
        LookBackStrip.previewQueue.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    /// One of the range buttons: the strip shows that many hours, and the picture goes back that far and plays.
    /// It starts a little inside the range (a recorder set to keep a day has often just let the far end go).
    private func jumpBack(hours h: Int) {
        scale = .overview
        hours = h
        let span = TimeInterval(h) * 3600
        play(Date().addingTimeInterval(-span + min(600, span / 50)))
    }

    /// Asks the server that keeps this camera's recording where it has footage, for the strip to show. A camera that
    /// looks back another way (straight through its recorder) shows none, and nor does an older server that does not say.
    private func askFootage() {
        let from = footageFrom()
        let key = "\(cam.id) \(server?.base ?? "") \(server?.id ?? "") \(hours) \(scale) \(from)"
        // a new camera or span starts blank; the same one moved along keeps its band until the answer comes
        if !footageFor.hasPrefix("\(cam.id) \(server?.base ?? "") \(server?.id ?? "") \(hours) \(scale) ") { footage = [] }
        footageFor = key
        guard let s = server else { return }
        // a server reads through its recording the first time it is asked, which can take minutes: the answer is
        // waited for, and the minute's tick does not send the same question after it
        guard footageAsking != key else { return }
        footageAsking = key
        DispatchQueue.global(qos: .utility).async {
            let r = ServerLink.shared.callPatiently(s.base, "/api/footage?from=\(from)")
            let spans = r.status == 200 ? FootageBand.spans(r.json, camera: s.id) : nil
            DispatchQueue.main.async {
                if footageAsking == key { footageAsking = "" }
                if let spans, footageFor == key { footage = spans }
            }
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

    /// The moments between two others that fall on a whole number of `seconds` (minutes, half minutes, or every few seconds).
    static func ticks(from a: Date, to b: Date, every seconds: Double) -> [Date] {
        guard seconds > 0, b > a, b.timeIntervalSince(a) / seconds <= 400 else { return [] }
        var t = (a.timeIntervalSince1970 / seconds).rounded(.up) * seconds
        var out = [Date]()
        while t <= b.timeIntervalSince1970 { out.append(Date(timeIntervalSince1970: t)); t += seconds }
        return out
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
