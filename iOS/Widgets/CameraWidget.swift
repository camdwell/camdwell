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

    /// A widget is not live. It is drawn when the app keeps a new picture (the app asks for that), and once more
    /// just after midnight, when the time under the picture needs its weekday.
    func timeline(for intent: CameraWidgetIntent, in context: Context) async -> Timeline<CameraEntry> {
        let now = Date()
        let cal = Calendar.current
        let midnight = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)).map { $0.addingTimeInterval(5) } ?? now.addingTimeInterval(86400)
        return Timeline(entries: [entry(intent, at: now, context.family), entry(intent, at: midnight, context.family)], policy: .after(midnight.addingTimeInterval(60)))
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

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack { AccessoryWidgetBackground(); Image(systemName: "video.fill").font(.title3) }
                    .accessibilityLabel("Open \(name) in Camdwell")
            case .accessoryRectangular:
                // the Lock Screen draws in one colour, where a picture looks poor: a plain way in instead
                // the name has the first line to itself: this widget is narrow, and a camera's name is what matters
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                    Label("Open in Camdwell", systemImage: "video.fill").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default:
                card
            }
        }
        .widgetURL(entry.link)
    }

    @ViewBuilder private var card: some View {
        if entry.sample {
            words(name: "Camera", line: "Its last picture, with the time.")
        } else {
            switch entry.shows {
            case .picture(let name, _, let taken):
                if let image = entry.image {
                    Color.black.overlay { picture(image) }.clipped()
                        .overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(name).font(.caption.weight(.semibold)).lineLimit(1)
                                Text(CameraWidgetView.time(taken, now: entry.date)).font(.caption2).lineLimit(1).opacity(0.85)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(name), picture from \(CameraWidgetView.time(taken, now: entry.date))")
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
            Image(systemName: lock ? "lock.fill" : "video.fill").font(.title3).foregroundStyle(Color(red: 0.42, green: 0.62, blue: 1.0))
            Spacer(minLength: 0)
            Text(name).font(.subheadline.weight(.semibold)).lineLimit(1).foregroundStyle(.white)
            Text(line).font(.caption2).foregroundStyle(.white.opacity(0.7)).lineLimit(3).minimumScaleFactor(0.8)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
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
        .configurationDisplayName("Camera")
        .description("A camera's last picture, with its name and the time it was taken. Tap to open the camera.")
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
