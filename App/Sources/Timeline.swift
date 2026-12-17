import SwiftUI

/// The shared clock: live, or a moment in the recording that every tile on the wall follows.
final class Playback: ObservableObject {
    @Published var live = true
    @Published var cursor = Date().timeIntervalSince1970
    @Published var playing = true
    @Published var rate = 1.0
    private var timer: Timer?
    private var lastTick = Date().timeIntervalSince1970
    private var lastSeek = 0.0

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
    }

    private var players: [LivePlayer] { Players.all.values.compactMap { $0() } + [Players.enlarged?()].compactMap { $0 } }

    func goLive() {
        live = true; playing = true; rate = 1; cursor = Date().timeIntervalSince1970
        players.forEach { $0.showLive() }
    }

    func scrub(to t: Double, final: Bool) {
        let now = Date().timeIntervalSince1970
        live = false
        cursor = min(max(t, Recorder.shared.start()), now - 1)
        if !final && now - lastSeek < 0.12 { return }
        lastSeek = now
        players.forEach { $0.seek(cursor, exact: final) }
    }

    func step(_ seconds: Double) { scrub(to: (live ? Date().timeIntervalSince1970 : cursor) + seconds, final: true) }

    func playPause() {
        if live { scrub(to: Date().timeIntervalSince1970 - 10, final: true); playing = false } else { playing.toggle() }
    }

    /// A tile that appears while looking back joins in at the current moment.
    func join(_ p: LivePlayer) { if !live { p.seek(cursor, exact: true) } }

    private func tick() {
        let now = Date().timeIntervalSince1970
        let dt = now - lastTick
        lastTick = now
        if live { if Int(now) != Int(cursor) { cursor = now }; return }
        guard playing else { return }
        cursor += dt * rate
        if cursor >= now - 1.5 { goLive(); return }
        if rate > 4 {
            if now - lastSeek > 0.25 { lastSeek = now; players.forEach { $0.seek(cursor, exact: false) } }
        } else {
            players.forEach { $0.advance(cursor) }
        }
    }
}

/// The 1x / 4x / 16x switch, kept apart so the timeline's thirty redraws a second do not rebuild it.
struct RatePicker: View, Equatable {
    let rate: Double
    let set: (Double) -> Void
    static func == (a: RatePicker, b: RatePicker) -> Bool { a.rate == b.rate }
    var body: some View {
        // separate buttons like the others in the bar: a segmented control's unchosen parts cannot be seen on the dark bar
        HStack(spacing: 4) {
            ForEach([1.0, 4.0, 16.0], id: \.self) { r in
                Toggle("\(Int(r))×", isOn: Binding(get: { rate == r }, set: { on in if on { set(r) } })).toggleStyle(.button)
                    .accessibilityLabel("Speed \(Int(r)) times")
            }
        }.fixedSize()
    }
}

/// One clock for every camera: drag to look back, press Live to return.
struct TimelineBar: View {
    @EnvironmentObject var pb: Playback
    /// With a camera open large (and another on the wall to step to) the plain arrow keys move between cameras, so the ten-second steps take Shift.
    var camOpen = false
    @ObservedObject private var wc = WallCommands.shared
    /// The time under the pointer while it is over the bar.
    @State private var hover: Double?

    var body: some View {
        let now = Date().timeIntervalSince1970
        let start = min(Recorder.shared.start(), now - 60)
        let span = max(now - start, 60)
        HStack(spacing: 12) {
            // (while the camera open large shows a recorder's or server's footage, the space key holds that instead)
            Button { pb.playPause() } label: { Image(systemName: (pb.live || pb.playing) ? "pause.fill" : "play.fill").frame(width: 16) }
                .keyboardShortcut(wc.lookingBack ? nil : KeyboardShortcut(.space, modifiers: []))
                .help(wc.lookingBack ? "Pause and look back through this Mac's own recording" : "Pause and look back (space)")
            Button { pb.step(-10) } label: { Image(systemName: "gobackward.10") }.buttonStyle(.plain)
                .keyboardShortcut(.leftArrow, modifiers: camOpen ? [.shift] : []).help(camOpen ? "Back 10 seconds (⇧←)" : "Back 10 seconds (←)")
            Button { pb.step(10) } label: { Image(systemName: "goforward.10") }.buttonStyle(.plain)
                .keyboardShortcut(.rightArrow, modifiers: camOpen ? [.shift] : []).help(camOpen ? "Forward 10 seconds (⇧→)" : "Forward 10 seconds (→)")
            Text(Date(timeIntervalSince1970: start), format: .dateTime.hour().minute()).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14)).frame(height: 6)
                    EventMarks(start: start, span: span).frame(height: 4).offset(y: -9)
                    let x = pb.live ? w : w * CGFloat((pb.cursor - start) / span)
                    Capsule().fill(.tint.opacity(0.5)).frame(width: max(min(x, w), 0), height: 6)
                    Capsule().fill(pb.live ? Color.green : Color.white).frame(width: 4, height: 22).offset(x: min(max(x - 2, 0), w - 4))
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): hover = start + span * Double(min(max(p.x / max(w, 1), 0), 1))
                    case .ended: hover = nil
                    }
                }
                .help(hover.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .standard) } ?? "Drag to look back through the recording")
                .accessibilityElement()
                .accessibilityLabel("Recording timeline")
                .accessibilityValue(pb.live ? "Live" : Date(timeIntervalSince1970: pb.cursor).formatted(date: .abbreviated, time: .standard))
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in pb.scrub(to: start + span * Double(min(max(v.location.x / w, 0), 1)), final: false) }
                    .onEnded { v in pb.scrub(to: start + span * Double(min(max(v.location.x / w, 0), 1)), final: true); pb.playing = true })
            }
            .frame(height: 24)
            Text("Recordings: " + gb(Recorder.shared.bytesOnDisk) + " on disk").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .help("The recording, kept on the disk you chose in Settings and nowhere else")
            if pb.live {
                Label("LIVE", systemImage: "dot.radiowaves.left.and.right").font(.callout.weight(.semibold)).foregroundStyle(.green)
            } else {
                Text(Date(timeIntervalSince1970: pb.cursor), format: .dateTime.hour().minute().second()).font(.system(.body, design: .rounded)).monospacedDigit()
                RatePicker(rate: pb.rate) { pb.rate = $0 }.equatable()
                Button("Live") { pb.goLive() }.keyboardShortcut("l", modifiers: []).help("Back to now (L)")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color(white: 0.11), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.1), lineWidth: 1))
        .foregroundStyle(.white)
    }
}
