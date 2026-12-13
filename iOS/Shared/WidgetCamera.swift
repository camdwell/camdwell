import AppIntents
import WidgetKit
import CamKit

/// The folder the app and its widgets share (see `WidgetShelf`). nil where the system gives none.
enum WidgetStore {
    static let shelf: WidgetShelf? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetShelf.group)
        .map { WidgetShelf(folder: $0.appendingPathComponent("widget", isDirectory: true)) }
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
