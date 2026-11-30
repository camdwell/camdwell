import SwiftUI
import AppIntents

/// Where Siri and Shortcuts leave what they were asked for; the wall picks it up.
final class Router: ObservableObject {
    static let shared = Router()
    @Published var wall: String?
    @Published var camera: UUID?
}

/// The camera list as it is saved, read without starting anything: Shortcuts asks for it while the app may not be running.
enum SavedList {
    static func cameras() -> [SavedCamera] {
        let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Camdwell/cameras.json")
        guard let d = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([SavedCamera].self, from: d)) ?? []
    }
    static func wall(of c: SavedCamera) -> String {
        let g = (c.group ?? "").trimmingCharacters(in: .whitespaces)
        return g.isEmpty ? "Home" : g
    }
    static func walls() -> [String] {
        var out = [String]()
        for c in cameras() { let w = wall(of: c); if !out.contains(w) { out.append(w) } }
        return out
    }
}

struct WallEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Wall"
    static var defaultQuery = WallQuery()
    var id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }
}

struct WallQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [WallEntity] {
        let all = SavedList.walls()
        return identifiers.filter { all.contains($0) }.map { WallEntity(id: $0) }
    }
    func entities(matching string: String) async throws -> [WallEntity] {
        SavedList.walls().filter { $0.localizedCaseInsensitiveContains(string) }.map { WallEntity(id: $0) }
    }
    func suggestedEntities() async throws -> [WallEntity] { SavedList.walls().map { WallEntity(id: $0) } }
}

struct CameraEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Camera"
    static var defaultQuery = CameraQuery()
    var id: String
    var name: String
    var wall: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(wall)") }
    init(_ c: SavedCamera) { id = c.id.uuidString; name = c.name; wall = SavedList.wall(of: c) }
}

struct CameraQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [CameraEntity] {
        SavedList.cameras().filter { identifiers.contains($0.id.uuidString) }.map { CameraEntity($0) }
    }
    func entities(matching string: String) async throws -> [CameraEntity] {
        SavedList.cameras().filter { $0.name.localizedCaseInsensitiveContains(string) }.map { CameraEntity($0) }
    }
    func suggestedEntities() async throws -> [CameraEntity] { SavedList.cameras().map { CameraEntity($0) } }
}

struct OpenWallIntent: AppIntent {
    static var title: LocalizedStringResource = "Open a Wall"
    static var description = IntentDescription("Opens Camdwell on one of your walls of cameras.")
    static var openAppWhenRun = true
    @Parameter(title: "Wall") var wall: WallEntity

    @MainActor func perform() async throws -> some IntentResult {
        Router.shared.wall = wall.id
        return .result()
    }
}

struct ShowCameraIntent: AppIntent {
    static var title: LocalizedStringResource = "Show a Camera"
    static var description = IntentDescription("Opens Camdwell with one camera shown large.")
    static var openAppWhenRun = true
    @Parameter(title: "Camera") var camera: CameraEntity

    @MainActor func perform() async throws -> some IntentResult {
        Router.shared.camera = UUID(uuidString: camera.id)
        return .result()
    }
}

struct CamdwellShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenWallIntent(), phrases: ["Open \(\.$wall) in \(.applicationName)", "Show the \(\.$wall) wall in \(.applicationName)"],
                    shortTitle: "Open a Wall", systemImageName: "rectangle.grid.2x2")
        AppShortcut(intent: ShowCameraIntent(), phrases: ["Show \(\.$camera) in \(.applicationName)", "Show the \(\.$camera) camera in \(.applicationName)"],
                    shortTitle: "Show a Camera", systemImageName: "video")
    }
}
