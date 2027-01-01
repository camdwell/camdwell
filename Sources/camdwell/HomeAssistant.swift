import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Opt-in, outbound only. Only the owner can replace the destination. The webhook ID is a secret.
final class HomeAssistant {
    private let lock = NSLock()
    private var pending = 0, generation = 0
    private var status = "No deliveries yet"

    func reset() {
        lock.lock(); defer { lock.unlock() }
        generation += 1; status = "No deliveries yet"
    }

    func info(_ destination: String?) -> [String:Any] {
        lock.lock(); defer { lock.unlock() }
        return ["configured": destination != nil, "status": status]
    }

    static func valid(_ address: String) -> Bool {
        guard address.count <= 512, let u = URLComponents(string: address),
              ["http","https"].contains(u.scheme), u.host?.isEmpty == false,
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil,
              u.percentEncodedPath.range(of: "^/api/webhook/[a-zA-Z0-9_-]+$", options: .regularExpression) != nil,
              u.url != nil else { return false }
        if let port = u.port, !(1...65535).contains(port) { return false }
        return true
    }

    func send(_ address: String?, kind: String, camera: String = "", label: String = "", time: Double) {
        guard let address, let url = URL(string: address), Self.valid(address) else { return }
        lock.lock()
        guard pending < 12 else { status = "Busy. One message skipped."; lock.unlock(); return }
        let version = generation
        pending += 1; status = "Sending…"; lock.unlock()
        var q = URLRequest(url: url, timeoutInterval: 5)
        q.httpShouldHandleCookies = false
        q.httpMethod = "POST"
        q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        q.httpBody = try? JSONSerialization.data(withJSONObject: ["source":"camdwell", "kind":kind, "camera":camera, "label":label, "time":time])
        let task = HookTell.session.dataTask(with: q) { [weak self] _, response, _ in
            guard let self else { return }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            self.lock.lock(); defer { self.lock.unlock() }
            self.pending -= 1
            guard version == self.generation else { return }
            self.status = (200..<300).contains(code) ? "HTTP \(code). Check the automation trace in Home Assistant." :
                code == 0 ? "No response. Check the address and network." : "HTTP \(code). Check the webhook settings."
        }
        task.resume()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline:.now()+5) { [weak task] in task?.cancel() }
    }
}

extension Server {
    func homeAssistantUpdate(_ r: Request, _ b: [String:Any]) {
        switch b["action"] as? String {
        case "save":
            guard let address = b["address"] as? String, HomeAssistant.valid(address) else {
                fail(r, "400 Bad Request", "Paste the full Home Assistant webhook URL with its generated ID."); return
            }
            store.updateSettings { $0.homeWebhook = address }
            homeAssistant.reset()
        case "disconnect":
            store.updateSettings { $0.homeWebhook = nil }
            homeAssistant.reset()
        case "test":
            guard let address = store.current().homeWebhook else {
                fail(r, "400 Bad Request", "Save the webhook first."); return
            }
            homeAssistant.send(address, kind:"test", time:Date().timeIntervalSince1970)
        default:
            fail(r, "400 Bad Request", "Unknown action."); return
        }
        json(r, homeAssistant.info(store.current().homeWebhook))
    }
}
