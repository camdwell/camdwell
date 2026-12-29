import AppIntents
import WidgetKit
import CamKit

/// The folder the app and its widgets share (see `WidgetShelf`). nil where the system gives none.
enum WidgetStore {
    static let shelf: WidgetShelf? = {
        #if os(macOS)
        // A Mac app that was not signed for the shared folder (a build made without signing) would have macOS ask the
        // person whether it may read another app's data: such a build leaves the folder alone and has no widgets.
        guard signedForGroup else { return nil }
        #endif
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetShelf.group)
            .map { WidgetShelf(folder: $0.appendingPathComponent(folderName, isDirectory: true)) }
    }()

    /// The folder's name. On a Mac, a test copy of Camdwell (built under another name) is signed for the same shared
    /// place as the real one, so it and its widget keep to a folder of their own and leave the real one's alone.
    static let folderName: String = {
        #if os(macOS)
        var own = Bundle.main.bundleIdentifier ?? ""
        if own.hasSuffix(".widgets") { own.removeLast(".widgets".count) }
        #if STORE
        return own == "com.stephentemkin.camdwell" ? "widget-store" : "widget-test"     // (the website's copy may be on the same Mac)
        #else
        return own == "com.stephentemkin.camdwell" ? "widget" : "widget-test"
        #endif
        #else
        return "widget"
        #endif
    }()

    #if os(macOS)
    /// Whether this program's signature names the shared folder.
    static let signedForGroup: Bool = {
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String] else { return false }
        return groups.contains(WidgetShelf.group)
    }()
    #endif
}

/// A camera as a widget's settings offer it: its name and wall, read from the shared folder. No login, no address.
struct WidgetCameraEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Camera"
    static var defaultQuery = WidgetCameraQuery()
    var id: String
    var name: String
    var wall: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(wall)") }
    init(_ c: WidgetShelf.Camera) { id = c.id; name = c.name; wall = c.wall }
}

struct WidgetCameraQuery: EntityQuery {
    /// A camera that is past the free limit is still answered for, so its widget can say why it shows no picture.
    func entities(for identifiers: [String]) async throws -> [WidgetCameraEntity] {
        let all = WidgetStore.shelf?.read().cameras ?? []
        return identifiers.compactMap { id in all.first { $0.id == id } }.map { WidgetCameraEntity($0) }
    }
    /// Offered when the widget is set up: the cameras that can be opened.
    func suggestedEntities() async throws -> [WidgetCameraEntity] { (WidgetStore.shelf?.choices() ?? []).map { WidgetCameraEntity($0) } }
}

/// A camera widget's one setting: which camera. Compiled into the app as well, which reads it to learn which cameras
/// have a widget (only those have a picture kept).
struct CameraWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Camera"
    static var description = IntentDescription("Chooses the camera this widget shows.")
    static var isDiscoverable = false
    @Parameter(title: "Camera") var camera: WidgetCameraEntity?
}
