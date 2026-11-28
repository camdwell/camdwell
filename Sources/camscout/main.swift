import Foundation
import CamDiscovery

// camscout: lists the cameras and video recorders on the local network.
//   camscout            a table for people
//   camscout --json     the same as JSON
//   camscout --no-sweep only ask (ONVIF, UPnP, Bonjour); do not look at every address

let args = Set(CommandLine.arguments.dropFirst())
if args.contains("--help") || args.contains("-h") {
    print("usage: camscout [--json] [--no-sweep] [--quiet]\nFinds cameras and video recorders on the local network. Nothing is logged in to and no password is tried.")
    exit(0)
}
var opt = ScanOptions()
opt.sweep = !args.contains("--no-sweep")
if !args.contains("--quiet") { opt.log = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) } }

let t0 = Date()
let found = CamDiscovery.scan(opt)

if args.contains("--json") {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: (try? enc.encode(found)) ?? Data("[]".utf8), as: UTF8.self))
    exit(0)
}

func pad(_ s: String, _ n: Int) -> String { s.count >= n ? String(s.prefix(n - 1)) + " " : s + String(repeating: " ", count: n - s.count) }
print("")
print(pad("ADDRESS", 17) + pad("WHAT", 10) + pad("MAKER", 16) + pad("MODEL / NAME", 30) + pad("VIDEO", 12) + "FOUND BY")
for d in found {
    let model = [d.model, d.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    let video = d.rtspPorts.isEmpty ? (d.onvif != nil ? "ONVIF" : "-") : "RTSP " + d.rtspPorts.map(String.init).joined(separator: ",")
    print(pad(d.ip, 17) + pad(d.kind.rawValue, 10) + pad(d.brand ?? "?", 16) + pad(model.isEmpty ? "-" : model, 30) + pad(video, 12) + d.foundBy.joined(separator: ", "))
}
let cams = found.filter { $0.kind == .camera }.count, recs = found.filter { $0.kind == .recorder }.count, maybe = found.filter { $0.kind == .possible }.count
print(String(format: "\n%d cameras, %d recorders, %d possible · %.1f s", cams, recs, maybe, Date().timeIntervalSince(t0)))
