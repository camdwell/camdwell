import Foundation

/// A small, deliberately restricted YAML mapping. No tags, aliases, includes or interpolation.
/// Overlay only on reads: an unrelated settings save must never persist overrides.
struct LocalConfig {
    struct Problem: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }
    static let fields = [
        "hardware.decoder": ("", "", "decoderMode"),
        "recording.enabled": ("recording", "on", "recOn"),
        "recording.days": ("recording", "days", "recDays"),
        "recording.full_days": ("full", "days", "fullDays"),
        "motion.enabled": ("detection", "on", "detOn"),
        "motion.sensitivity": ("detection", "sensitivity", "detSens"),
        "snapshots.days": ("snapshots", "days", "snDays"),
        "snapshots.max_gb": ("snapshots", "gb", "snGB")
    ]
    let path: String
    let present: Bool
    private var values = [String:String]()

    init(url: URL, required: Bool) throws {
        path = url.path
        present = FileManager.default.fileExists(atPath:path)
        if !present && !required { return }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath:path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let file = try? FileHandle(forReadingFrom:url) else { throw Problem("Expected a readable regular file.") }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount:65537), data.count <= 65536,
              let text = String(data:data, encoding:.utf8) else {
            if (attributes[.size] as? NSNumber)?.intValue == 0 { return }
            throw Problem("Use UTF-8 text up to 64 KiB.")
        }
        var section = "", seen = Set<String>()
        let lines = text.replacingOccurrences(of:"\r\n",with:"\n").components(separatedBy:"\n")
        for (index, raw) in lines.enumerated() {
            func bad(_ reason: String) -> Problem { Problem("Line \(index+1): \(reason)") }
            var line = raw[...]
            if let hash = line.firstIndex(of:"#") {
                guard hash == line.startIndex || line[line.index(before:hash)] == " " else { throw bad("Put a space before comments.") }
                line = line[..<hash]
            }
            while line.last == " " { line.removeLast() }
            if line.isEmpty { continue }
            guard !line.contains("\t"), let colon = line.firstIndex(of:":") else { throw bad("Use spaces and key: value.") }
            if line.first != " " {
                section = String(line[..<colon])
                guard line.last == ":", ["hardware","recording","motion","snapshots"].contains(section) else { throw bad("Expected hardware, recording, motion or snapshots.") }
                guard seen.insert(section).inserted else { throw bad("Duplicate section.") }
                continue
            }
            guard line.hasPrefix("  "), !line.hasPrefix("   "), line[colon...].hasPrefix(": ") else { throw bad("Indent settings with two spaces and use key: value.") }
            let key = section + "." + line[..<colon].dropFirst(2)
            guard Self.fields[key] != nil else { throw bad("Unknown setting. Check the section and spelling.") }
            guard values[key] == nil else { throw bad("Duplicate setting.") }
            let value = line[line.index(after:colon)...].trimmingCharacters(in:.whitespaces)
            switch key {
            case "hardware.decoder":
                guard ["cpu","nvidia"].contains(value) else { throw bad("Choose cpu or nvidia.") }
            case "motion.enabled","recording.enabled":
                guard ["true","false"].contains(value) else { throw bad("Use true or false.") }
            case "motion.sensitivity":
                guard ["low","medium","high"].contains(value) else { throw bad("Choose low, medium or high.") }
            case "snapshots.max_gb":
                guard value.range(of:"^(0|[1-9][0-9]{0,3})([.][0-9]+)?$",options:.regularExpression) != nil,
                      let n = Double(value), (0.1...1000).contains(n) else { throw bad("Choose 0.1 to 1000 GB.") }
            default:
                guard let n = Int(value), String(n) == value, (1...365).contains(n) else { throw bad("Choose 1 to 365 whole days.") }
            }
            values[key] = value
        }
    }

    func applying(to saved: Settings) -> Settings {
        var s = saved
        if let v = values["recording.enabled"] { s.record = v == "true" }
        if let v = values["recording.days"] { s.recDays = Double(v) }
        if let v = values["recording.full_days"] { s.fullDays = Double(v) }
        if let v = values["motion.enabled"] { s.detect = v == "true" }
        if let v = values["motion.sensitivity"] { s.sensitivity = v }
        if let v = values["snapshots.days"] { s.snapDays = Double(v) }
        if let v = values["snapshots.max_gb"] { s.snapGB = Double(v) }
        return s
    }

    func locked(_ route: String, _ body: [String:Any]) -> Bool {
        values.keys.contains { key in
            guard let field = Self.fields[key] else { return false }
            return route == "/api/" + field.0 && body[field.1] != nil
        }
    }
    var nvidia: Bool {
        (values["hardware.decoder"] ?? ProcessInfo.processInfo.environment["CAMDWELL_DECODER"]) == "nvidia"
    }
    var controls: [String:String] {
        var output = [String:String]()
        for key in values.keys { if let field = Self.fields[key] { output[field.2] = key } }
        return output
    }
    static let example = """
# Camdwell · optional config.yaml
# Uncomment a section and just the settings you want to manage.
# Keep two spaces before each setting. Restart after validating.
# Removing a setting restores its saved web value on restart.
# Shorter retention can permanently remove older recordings or snapshots.
# Do not put passwords, camera URLs, API keys or webhook addresses here.

# hardware:
#   decoder: cpu            # cpu or nvidia. NVIDIA needs GPU access in Docker.

# recording:
#   enabled: true
#   days: 3                 # 1 to 365, standard recording
#   full_days: 5            # full quality default, camera overrides still win

# motion:
#   enabled: true
#   sensitivity: medium     # low, medium or high

# snapshots:
#   days: 30                # 1 to 365
#   max_gb: 2               # 0.1 to 1000

# Leave motion on for event recording unless you have incoming triggers.
# Set the time zone with TZ in Compose. Set storage paths in the web UI.
"""
}
