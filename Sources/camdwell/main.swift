import Foundation
import CamKit

// camdwell [--port N] [--data DIR]
// Serves the Camdwell web page on the given port (8719 unless told otherwise) and keeps its files in DIR
// (/var/lib/camdwell when run as a service, otherwise a folder in the user's home).

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)                      // a browser that hangs up must never stop the service
let args = Array(CommandLine.arguments.dropFirst())
func value(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
if args.contains("--help") || args.contains("-h") {
    print("usage: camdwell [--port N] [--data DIR] [--config FILE] [--check-config | --example-config]\nOpen http://<this machine>:8719 in a browser to set it up.")
    exit(0)
}
let port = UInt16(value("--port") ?? "") ?? 8719
let dataDir: URL = {
    if let d = value("--data") { return URL(fileURLWithPath: d, isDirectory: true) }
    if FileManager.default.isWritableFile(atPath: "/var/lib/camdwell") { return URL(fileURLWithPath: "/var/lib/camdwell", isDirectory: true) }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".camdwell", isDirectory: true)
}()
if args.contains("--example-config") { print(LocalConfig.example); exit(0) }
if args.contains("--config"), value("--config") == nil { log("Expected a path after --config."); exit(2) }
let overridePath = value("--config") ?? ProcessInfo.processInfo.environment["CAMDWELL_CONFIG"]
let configURL = overridePath.map { URL(fileURLWithPath:$0) } ?? dataDir.appendingPathComponent("config.yaml")
let config: LocalConfig
do {
    config = try LocalConfig(url:configURL, required:overridePath != nil || args.contains("--check-config"))
} catch {
    log("Cannot load \(configURL.path). \(error)")
    exit(2)
}
if config.present { log("Validated \(configURL.path) · \(config.controls.count) YAML overrides") }
if args.contains("--check-config") { exit(0) }
log("Camdwell server 0.5.12 · data in \(dataDir.path)")
let store = Store(dir: dataDir, config: config)
log("\(store.all().count) camera pictures saved\(store.current().passwordHash.isEmpty ? " · waiting for a password to be chosen in the browser" : "")")
let server = Server(store: store)
// Asked to stop (by the service manager, or Ctrl-C): the recording in hand is written and its files closed first.
signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN)
let stopping = [SIGTERM, SIGINT].map { sig -> DispatchSourceSignal in
    let src = DispatchSource.makeSignalSource(signal: sig, queue: DispatchQueue.global())
    src.setEventHandler { log("Stopping"); server.finish(); exit(0) }
    src.resume()
    return src
}
server.run(port: port)
_ = stopping
