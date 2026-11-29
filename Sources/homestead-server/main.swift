import Foundation
import CamKit

// homestead-server [--port N] [--data DIR]
// Serves the Homestead web page on the given port (8719 unless told otherwise) and keeps its files in DIR
// (/var/lib/homestead when run as a service, otherwise a folder in the user's home).

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)                      // a browser that hangs up must never stop the service
let args = Array(CommandLine.arguments.dropFirst())
func value(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
if args.contains("--help") || args.contains("-h") {
    print("usage: homestead-server [--port N] [--data DIR]\nOpen http://<this machine>:8719 in a browser to set it up.")
    exit(0)
}
let port = UInt16(value("--port") ?? "") ?? 8719
let dataDir: URL = {
    if let d = value("--data") { return URL(fileURLWithPath: d, isDirectory: true) }
    if FileManager.default.isWritableFile(atPath: "/var/lib/homestead") { return URL(fileURLWithPath: "/var/lib/homestead", isDirectory: true) }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".homestead", isDirectory: true)
}()
log("Homestead server 0.1.0 · data in \(dataDir.path)")
let store = Store(dir: dataDir)
log("\(store.all().count) camera pictures saved\(store.current().passwordHash.isEmpty ? " · waiting for a password to be chosen in the browser" : "")")
Server(store: store).run(port: port)
