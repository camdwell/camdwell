import WidgetKit
import SwiftUI
import AppIntents
import CamKit

/// What a camera widget draws at one moment.
struct CameraEntry: TimelineEntry {
    let date: Date
    let shows: WidgetShelf.Shows
    /// Where a click goes: the app, with this camera shown large.
    var link: URL?
    var image: NSImage?
    /// The made-up card in the list of widgets, before any camera is chosen.
    var sample = false
}

struct CameraProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> CameraEntry {
        CameraEntry(date: Date(), shows: .words(name: "Camera", why: .noPicture), sample: true)
    }

    func snapshot(for intent: CameraWidgetIntent, in context: Context) async -> CameraEntry {
        if context.isPreview, intent.camera == nil { return placeholder(in: context) }
        return entry(intent, at: Date())
    }

    /// A widget is not live. It is drawn when the app keeps a new picture (the app asks for that), at each hour of
    /// the picture's age for a day (the line under it says how old it is), and just after midnight, when the time
    /// needs its weekday.
    func timeline(for intent: CameraWidgetIntent, in context: Context) async -> Timeline<CameraEntry> {
        let now = Date()
        let cal = Calendar.current
        let midnight = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)).map { $0.addingTimeInterval(5) } ?? now.addingTimeInterval(86400)
        var moments = [now, midnight]
        if let id = intent.camera?.id, let taken = WidgetStore.shelf?.taken(id) { moments += WidgetShelf.ageSteps(taken: taken, now: now) }
        let last = moments.max() ?? midnight
        return Timeline(entries: moments.sorted().map { entry(intent, at: $0) }, policy: .after(last.addingTimeInterval(60)))
    }

    private func entry(_ intent: CameraWidgetIntent, at date: Date) -> CameraEntry {
        guard let shelf = WidgetStore.shelf else { return CameraEntry(date: date, shows: .words(name: "Camdwell", why: .noPicture)) }
        let id = intent.camera?.id
        let shows = shelf.shows(id, fallback: intent.camera?.name ?? "")
        var e = CameraEntry(date: date, shows: shows, link: id.map { WidgetShelf.link($0) })
        if case .picture(_, let file, _) = shows { e.image = NSImage(contentsOf: file) }
        return e
    }
}

struct CameraWidgetView: View {
    let entry: CameraEntry

    var body: some View { card.widgetURL(entry.link) }

    @ViewBuilder private var card: some View {
        if entry.sample {
            words(name: "Camera", line: "Its latest picture, with the time.")
        } else {
            switch entry.shows {
            case .picture(let name, _, let taken):
                if let image = entry.image {
                    Color.black.overlay { picture(image) }.clipped()
                        .overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(name).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                Text(CameraWidgetView.caption(taken, now: entry.date)).font(.caption2).lineLimit(1).minimumScaleFactor(0.8).opacity(0.85)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(name), picture from \(CameraWidgetView.spoken(taken, now: entry.date))")
                } else {
                    words(name: name, line: CameraWidgetView.line(.noPicture))
                }
            case .words(let name, let why):
                words(name: name, line: CameraWidgetView.line(why))
            }
        }
    }

    /// The words under the name: the ones every Camdwell widget uses, except where a Mac is worked differently.
    static func line(_ why: WidgetShelf.Why) -> String {
        why == .unset ? "Right-click to choose a camera." : why.words
    }

    /// The picture fills the widget. Where the desktop tints its widgets, a photograph stays a photograph.
    @ViewBuilder private func picture(_ image: NSImage) -> some View {
        if #available(macOS 15.0, *) {
            Image(nsImage: image).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill().privacySensitive()
        } else {
            Image(nsImage: image).resizable().scaledToFill().privacySensitive()
        }
    }

    private func words(name: String, line: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "video.fill").font(.title3).foregroundStyle(Color(red: 0.42, green: 0.62, blue: 1.0))
                .widgetAccentable().accessibilityHidden(true)
            Spacer(minLength: 0)
            Text(name).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.white).widgetAccentable()
            Text(line).font(.caption2).foregroundStyle(.white.opacity(0.8)).lineLimit(3).minimumScaleFactor(0.8)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Under the picture: when it was taken, and for one of today's that is an hour old or more, how old it is. A
    /// picture on the desktop looks live; this is what says it is not.
    static func caption(_ taken: Date, now: Date) -> String {
        let t = time(taken, now: now)
        guard let h = WidgetShelf.hoursOld(taken: taken, now: now) else { return t }
        return "\(t) · \(h) h ago"
    }

    /// The time as VoiceOver reads it: in full once it is not today's.
    static func spoken(_ taken: Date, now: Date) -> String {
        switch WidgetShelf.age(taken: taken, now: now) {
        case .today: return caption(taken, now: now)
        case .thisWeek, .older: return taken.formatted(date: .complete, time: .shortened)
        }
    }

    /// When the picture was taken: the clock time for today, with the weekday this week, with the date before that.
    static func time(_ taken: Date, now: Date) -> String {
        switch WidgetShelf.age(taken: taken, now: now) {
        case .today: return taken.formatted(date: .omitted, time: .shortened)
        case .thisWeek: return taken.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        case .older: return taken.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        }
    }
}

struct CameraWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetShelf.kind, intent: CameraWidgetIntent.self, provider: CameraProvider()) { entry in
            CameraWidgetView(entry: entry).containerBackground(for: .widget) { Color(white: 0.07) }
        }
        .configurationDisplayName("Camera Picture")
        .description("A camera's latest picture, with its name and the time it was taken. Click it to open the camera.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

@main
struct CamdwellWidgets: WidgetBundle {
    var body: some Widget { CameraWidget() }
}
