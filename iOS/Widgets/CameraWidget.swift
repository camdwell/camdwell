import WidgetKit
import SwiftUI
import AppIntents
import CamKit

/// What a camera widget draws at one moment.
struct CameraEntry: TimelineEntry {
    let date: Date
    let shows: WidgetShelf.Shows
    /// Where a tap goes: the app, with this camera shown large.
    var link: URL?
    var image: UIImage?
    /// The made-up card in the list of widgets, before any camera is chosen.
    var sample = false
}

struct CameraProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> CameraEntry {
        CameraEntry(date: Date(), shows: .words(name: "Camera", why: .noPicture), sample: true)
    }

    func snapshot(for intent: CameraWidgetIntent, in context: Context) async -> CameraEntry {
        if context.isPreview, intent.camera == nil { return placeholder(in: context) }
        return entry(intent, at: Date(), context.family)
    }

    /// A widget is not live. It is drawn when the app keeps a new picture (the app asks for that), at each hour of
    /// the picture's age for a day (the line under it says how old it is), and just after midnight, when the time
    /// needs its weekday.
    func timeline(for intent: CameraWidgetIntent, in context: Context) async -> Timeline<CameraEntry> {
        let now = Date()
        let cal = Calendar.current
        let midnight = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)).map { $0.addingTimeInterval(5) } ?? now.addingTimeInterval(86400)
        var moments = [now, midnight]
        if context.family.isHomeScreen, let id = intent.camera?.id, let taken = WidgetStore.shelf?.taken(id) {
            moments += WidgetShelf.ageSteps(taken: taken, now: now)
        }
        let last = moments.max() ?? midnight
        return Timeline(entries: moments.sorted().map { entry(intent, at: $0, context.family) }, policy: .after(last.addingTimeInterval(60)))
    }

    private func entry(_ intent: CameraWidgetIntent, at date: Date, _ family: WidgetFamily) -> CameraEntry {
        guard let shelf = WidgetStore.shelf else { return CameraEntry(date: date, shows: .words(name: "Camdwell", why: .noPicture)) }
        let id = intent.camera?.id
        let shows = shelf.shows(id, fallback: intent.camera?.name ?? "")
        var e = CameraEntry(date: date, shows: shows, link: id.map { WidgetShelf.link($0) })
        // the Lock Screen sizes show no picture, so none is read for them
        if family.isHomeScreen, case .picture(_, let file, _) = shows { e.image = UIImage(contentsOfFile: file.path) }
        return e
    }
}

struct CameraWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CameraEntry

    private var name: String {
        switch entry.shows { case .picture(let n, _, _): return n; case .words(let n, _): return n }
    }

    /// The Lock Screen widget's second line: the way in, or why there is none.
    private var lockLine: String {
        switch entry.shows {
        case .picture: return "Open in Camdwell"
        case .words(_, let why):
            switch why {
            case .unset: return entry.sample ? "Open in Camdwell" : "Choose a camera"
            case .gone: return "Camera removed"
            case .plus: return "Needs Camdwell Plus"
            case .locked, .noPicture: return "Open in Camdwell"
            }
        }
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack { AccessoryWidgetBackground(); Image(systemName: "video.fill").font(.title3) }
                    .accessibilityLabel(name == "Camdwell" ? lockLine : "\(name). \(lockLine)")
            case .accessoryRectangular:
                // the Lock Screen draws in one colour, where a picture looks poor: a plain way in instead
                // the name has the first line to itself: this widget is narrow, and a camera's name is what matters
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                    Label(lockLine, systemImage: "video.fill").font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            default:
                card
            }
        }
        .widgetURL(entry.link)
    }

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
                    words(name: name, line: WidgetShelf.Why.noPicture.words)
                }
            case .words(let name, let why):
                words(name: name, line: why.words, lock: why == .locked)
            }
        }
    }

    /// The picture fills the widget and is hidden by the system while the device is locked.
    @ViewBuilder private func picture(_ image: UIImage) -> some View {
        if #available(iOS 18.0, *) {
            // in the tinted Home Screen styles a photograph stays a photograph
            Image(uiImage: image).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill().privacySensitive()
        } else {
            Image(uiImage: image).resizable().scaledToFill().privacySensitive()
        }
    }

    private func words(name: String, line: String, lock: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // the same colour as the app's Color.camdwellTint, which the widget cannot see
            Image(systemName: lock ? "lock.fill" : "video.fill").font(.title3).foregroundStyle(Color(red: 0.47, green: 0.66, blue: 1.0))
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
    /// picture on the Home Screen looks live; this is what says it is not.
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
        .description("A camera's latest picture, with its name and the time it was taken. Touch it to open the camera.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

/// The Lock Screen's widget: the camera's name and a way in. The Lock Screen draws in one colour, where a picture
/// looks poor, and it is in view while the device is locked, so no picture is shown there or kept for it.
struct CameraButtonWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetShelf.buttonKind, intent: CameraWidgetIntent.self, provider: CameraProvider()) { entry in
            CameraWidgetView(entry: entry).containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Open Camera")
        .description("Opens a camera in Camdwell. No picture is shown on the Lock Screen.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    }
}

private extension WidgetFamily {
    var isHomeScreen: Bool { self == .systemSmall || self == .systemMedium }
}

@main
struct CamdwellWidgets: WidgetBundle {
    @WidgetBundleBuilder var body: some Widget {
        CameraWidget()
        CameraButtonWidget()
    }
}
