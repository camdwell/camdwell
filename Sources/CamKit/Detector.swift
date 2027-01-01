import Foundation

/// Asks an object-detection service on the network what is in a picture. The service is whatever the user runs
/// (on a machine with a graphics card, if they want speed) that speaks the widely used "DeepStack" request:
/// a JPEG posted to /v1/vision/detection, answered with a list of labels, confidences and boxes.
/// CodeProject.AI Server and several others answer it. Camdwell itself contains no detection model.
public enum ObjectDetector {
    public struct Found {
        public let label: String
        public let confidence: Double
        /// Corners in pixels of the picture that was sent.
        public let box: (Int, Int, Int, Int)
    }

    public enum Outcome {
        case ok([Found])
        /// A sentence a person can read about why the service gave no answer.
        case failed(String)
    }

    /// `address` is what the user typed, e.g. "http://192.168.1.50:32168".
    public static func detect(address: String, jpeg: Data, minConfidence: Double = 0.45, timeout: Double = 8) -> Outcome {
        var a = address.trimmingCharacters(in: .whitespaces)
        if !a.lowercased().hasPrefix("http://") && !a.lowercased().hasPrefix("https://") { a = "http://" + a }
        guard let u = URL(string: a), let host = u.host else { return .failed("That is not an address.") }
        guard u.scheme?.lowercased() == "http" else { return .failed("Only http:// addresses on your own network are supported.") }
        guard let ip = resolveIPv4(host) else { return .failed("The detector's address could not be found.") }
        guard let port = UInt16(exactly: u.port ?? 80) else { return .failed("That is not an address.") }
        var base = u.path
        while base.hasSuffix("/") { base.removeLast() }
        let path = base.hasSuffix("/v1/vision/detection") ? base : base + "/v1/vision/detection"
        // the address goes into the request as it is: one with a line break or a space in it could carry a second request
        guard !(path + host).unicodeScalars.contains(where: { $0.value < 0x21 || $0.value == 0x7f }) else { return .failed("That is not an address.") }
        let boundary = "camdwell" + randomHex(8)
        var body = Data()
        func field(_ name: String, _ value: String) { body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)) }
        field("min_confidence", String(format: "%.2f", minConfidence))
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"frame.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let head = "POST \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nUser-Agent: Camdwell\r\nAccept: application/json\r\nConnection: close\r\n"
            + "Content-Type: multipart/form-data; boundary=\(boundary)\r\nContent-Length: \(body.count)\r\n\r\n"
        guard let answer = exchange(ip, port, [Data(head.utf8) + body], timeout: timeout, whole: true).first, !answer.isEmpty else {
            return .failed("Nothing answered at the detector's address.")
        }
        guard let split = answer.range(of: Data("\r\n\r\n".utf8)) else { return .failed("The detector's answer could not be understood.") }
        let status = String(decoding: answer[..<split.lowerBound], as: UTF8.self)
        guard status.split(separator: " ").dropFirst().first == "200" else {
            return .failed("The detector answered \(status.split(separator: "\r\n").first.map(String.init) ?? "with an error").")
        }
        var payload = Data(answer[split.upperBound...])
        if status.lowercased().contains("transfer-encoding: chunked") { payload = dechunk(payload) }
        guard let o = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else { return .failed("The detector's answer could not be understood.") }
        if let ok = o["success"] as? Bool, !ok { return .failed("The detector reported: \((o["error"] as? String) ?? "an error").") }
        var out = [Found]()
        for p in (o["predictions"] as? [[String: Any]]) ?? [] {
            guard let label = p["label"] as? String, let c = (p["confidence"] as? NSNumber)?.doubleValue, c >= minConfidence else { continue }
            func n(_ k: String) -> Int { (p[k] as? NSNumber)?.intValue ?? 0 }
            out.append(Found(label: String(label.lowercased().prefix(40)), confidence: min(max(c, 0), 1), box: (n("x_min"), n("y_min"), n("x_max"), n("y_max"))))
        }
        return .ok(out)
    }

    private static func dechunk(_ d: Data) -> Data {
        var out = Data(), i = d.startIndex
        let crlf = Data("\r\n".utf8)
        while i < d.endIndex, let line = d.range(of: crlf, in: i..<d.endIndex) {
            let hex = String(decoding: d[i..<line.lowerBound], as: UTF8.self).split(separator: ";").first.map(String.init) ?? ""
            guard let n = Int(hex.trimmingCharacters(in: .whitespaces), radix: 16), n > 0, line.upperBound + n <= d.endIndex else { break }
            out.append(d[line.upperBound..<(line.upperBound + n)])
            i = min(line.upperBound + n + 2, d.endIndex)
        }
        return out
    }
}
