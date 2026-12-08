import SwiftUI

/// Connects this Mac to a Camdwell server by its web address, so the server's cameras can be watched here: live, in
/// full quality, with sound, turn and zoom, and looking back through the server's recording. The server's cameras go
/// on walls of their own (Remote, or Remote · the server's wall) and are not recorded on this Mac.
struct ServerSettings: View {
    @ObservedObject var lib: Library
    @State private var address = ""
    @State private var password = ""
    @State private var accessID = ""
    @State private var accessSecret = ""
    @State private var busy = false
    @State private var outcome = ""
    @State private var good = false
    @State private var confirmRemove = false
    @State private var advanced = false
    /// What the server refused (address, password and service token together): the button stays off until one changes.
    @State private var refusedWith: String?
    private var formKey: String { [ServerLink.tidy(address), password, accessID, accessSecret].joined(separator: "\n") }

    var body: some View {
        Form {
            Section {
                TextField("Address", text: $address, prompt: Text("camdwell.example.net or 192.168.1.20:8719"))
                    .autocorrectionDisabled()
                SecureField("Password", text: $password, prompt: Text("The server's password"))
                Text("The address you open the server's page at, and the password you sign in to that page with. The password is kept in this Mac's Keychain. A wrong password is not tried again by itself: the server shuts out sign-ins for five minutes after five wrong ones.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } header: { Text("Camdwell Server") }
            Section {
                DisclosureGroup("Cloudflare Access", isExpanded: $advanced) {
                    TextField("Client ID", text: $accessID).autocorrectionDisabled()
                    SecureField("Client secret", text: $accessSecret)
                    Text("Only if Cloudflare Access stands in front of the address: an app cannot fill in its sign-in page. Make a service token in Cloudflare (Zero Trust, Access controls, Service credentials), give it a Service Auth policy on the application, and paste its two parts here.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                HStack {
                    Button(busy ? "Asking the Server…" : (lib.servers.isEmpty ? "Connect" : "Connect Again and Refresh")) { connect() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy || ServerLink.tidy(address).isEmpty || password.isEmpty || refusedWith == formKey)
                    if busy { ProgressView().controlSize(.small) }
                }
                if !outcome.isEmpty {
                    Label(outcome, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(good ? .green : .orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !lib.servers.isEmpty {
                Section {
                    ForEach(lib.servers, id: \.self) { s in
                        LabeledContent(URL(string: s)?.host ?? s, value: Library.count(lib.cameras.filter { $0.server == s }.count))
                    }
                    Button("Remove the Server's Cameras…", role: .destructive) { confirmRemove = true }
                } header: { Text("Set up") } footer: {
                    Text("The server's cameras are on their own walls and are not recorded on this Mac: looking back plays the server's own recording.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .confirmationDialog("Remove the server's cameras from this Mac?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { for s in lib.servers { lib.removeServer(s) }; outcome = "Removed."; good = true; password = "" }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The server and its cameras are not changed. Its password is removed from this Mac.") }
        .onAppear {
            guard address.isEmpty, let s = lib.servers.first ?? UserDefaults.standard.string(forKey: "serverBase"), let a = ServerLink.shared.account(s) else { return }
            address = s; password = a.password; accessID = a.accessID ?? ""; accessSecret = a.accessSecret ?? ""
            advanced = !accessID.isEmpty
        }
    }

    private func connect() {
        let a = ServerAccount(base: ServerLink.tidy(address), password: password,
                              accessID: accessID.trimmingCharacters(in: .whitespaces), accessSecret: accessSecret.trimmingCharacters(in: .whitespaces))
        let key = formKey
        busy = true; outcome = ""
        DispatchQueue.global(qos: .userInitiated).async { [lib] in
            let said = lib.connect(server: a)
            DispatchQueue.main.async { busy = false; good = said.ok; outcome = said.text; if said.refused { refusedWith = key } }
        }
    }
}
