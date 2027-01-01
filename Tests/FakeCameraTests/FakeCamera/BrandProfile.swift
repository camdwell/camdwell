import Foundation
import Testing

// A "brand profile" says how one maker's cameras behave on the wire, as far as public sources show it.
// The fake camera (FakeOnvifServer + FakeRTSPServer) plays a profile back; the tests then run CamKit against it.
//
// Every profile lists its evidence: each fact is either `.sourced` (with the URL it was read from) or `.assumed`
// (with a note saying why it was guessed). Tests/COMPATIBILITY.md is built from those lists.
//
// Placeholders the servers fill in when they send a template:
//   {host} {port}   the fake's own loopback address and RTSP port (a real camera writes its LAN address and 554)
//   {hport}         the fake's ONVIF/HTTP port
//   {nonce} {realm} login challenge values
//   {sprop} {sps} {pps} {vps}   the parameter sets of the clip actually sent, in base64
//   {session}       the RTSP session identifier

enum Evidence {
    case sourced(String)
    case assumed(String)
}

struct Fact {
    let what: String
    let evidence: Evidence
    static func s(_ what: String, _ url: String) -> Fact { Fact(what: what, evidence: .sourced(url)) }
    static func a(_ what: String, _ why: String) -> Fact { Fact(what: what, evidence: .assumed(why)) }
    var isSourced: Bool { if case .sourced = evidence { return true }; return false }
}

/// What a test may find out about a camera, one column of the compatibility table each.
enum Capability: String, CaseIterable {
    case login, liveMain, subStream, sound, turnAndZoom, wrongPassword
}

// MARK: ONVIF

struct OnvifBehaviour {
    enum Auth { case wsUsernameToken, httpDigest, either }
    enum Failure {
        /// HTTP 401 with a small HTML page (what Hikvision sends when HTTP Digest is in play).
        case http401
        /// A SOAP fault; `status` is the HTTP status it travels with.
        case soapFault(status: Int, subcode: String, reason: String)
    }
    struct Stream {
        var token: String
        var name: String
        var sourceToken: String
        /// What GetProfiles claims; Media1 cannot say "H265", and some cameras say H264 for an H.265 stream.
        var reportedEncoding: String
        var width: Int, height: Int, fps: Int
        /// Which RTSP stream of the profile this is (`RTSPBehaviour.Stream.key`).
        var rtspKey: String
        /// The `Uri` of GetStreamUri, unescaped ("&" not "&amp;"; the server escapes it as a camera does).
        var uri: String
        var ptz = false
        var audioEncoding: String? = nil
    }
    struct Preset { var token: String; var name: String? }

    /// The port a real camera of this make answers ONVIF on. The fake always uses an ephemeral port.
    var nominalPort: Int
    var devicePath = "/onvif/device_service"
    var mediaPath: String
    var ptzPath: String? = nil
    /// SOAP envelope prefix: "env" (Hikvision), "s" (Dahua), "SOAP-ENV" (gSOAP-based firmware).
    var envelopePrefix = "SOAP-ENV"
    var xmlDeclaration = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    var auth = Auth.wsUsernameToken
    var failure = Failure.soapFault(status: 400, subcode: "ter:NotAuthorized", reason: "Sender not Authorized")
    /// GetDeviceInformation answered without a login.
    var deviceInfoOpen = false
    /// The camera's clock minus the real time, in seconds.
    var clockSkew = 0.0
    /// A WS-Security token stamped further than this from the camera's clock is refused. nil = not checked.
    var maxTokenAge: Double? = nil
    var manufacturer: String
    var model: String
    var firmware = "V1.0.0"
    var serial = "FAKE0001"
    /// The address the camera believes it has and writes into XAddr/Uri. Deliberately not the address the client
    /// used: CamKit must keep to the one it dialled. 127.0.0.2 never leaves this machine.
    var reportedHost = "127.0.0.2"
    /// XAddrs written as "http://host:port/path" rather than "http://host/path".
    var xaddrHasPort = false
    var streams: [Stream]
    var presets: [Preset] = []
    /// xsi:type attributes on nearly every element (Foscam).
    var xsiTypes = false
    /// No LocalDateTime in GetSystemDateAndTime (Bosch).
    var omitLocalTime = false
    /// HTTP framing oddities, for the generic matrix.
    var chunked = false
    var keepOpen = false
}

// MARK: RTSP

struct RTSPBehaviour {
    var realTimeFrames = false
    struct Track {
        /// The `a=control` value exactly as it stands in the SDP template.
        var control: String
    }
    struct Stream {
        /// "main", "sub", or a recorder channel such as "ch2-main".
        var key: String
        /// Path and query a client must ask for, e.g. "/Streaming/Channels/101". Extra accepted spellings in `aliases`.
        var path: String
        var aliases: [String] = []
        var codec: FakeCodec
        var quality: FakeQuality
        var videoPayload: UInt8 = 96
        var audio = FakeAudio.none
        var audioPayload: UInt8 = 0
        /// Content-Base header value; nil sends none. "{url}" stands for the request URL.
        var contentBase: String?
        var sdp: String
        var video: Track
        var audioTrack: Track? = nil
    }
    enum Scheme { case basic, md5, sha256 }
    enum ViewerLimit { case hangUpAtPlay, status(Int) }

    var nominalPort = 554
    var streams: [Stream]
    /// `WWW-Authenticate` values in the order the camera sends them. Empty = no login asked.
    var challenges: [String] = []
    var realm = "IP Camera"
    var accepts: Set<Scheme> = [.md5]
    var optionsNeedsLogin = false
    var server: String? = nil
    /// Sent with every reply when set ("{date}" is filled in), e.g. Hikvision's two-space "Date:  ...".
    var dateHeader: String? = nil
    var publicMethods = "OPTIONS, DESCRIBE, SETUP, TEARDOWN, PLAY, PAUSE, GET_PARAMETER, SET_PARAMETER"
    var sessionHeader = "Session: {session};timeout=60"
    /// "{interleaved}" is the channel pair the client asked for.
    var transportReply = "Transport: RTP/AVP/TCP;unicast;interleaved={interleaved}"
    var playHeaders: [String] = ["Range: npt=0.000-"]
    var packing = RTPPacker.Mode.fragmenting
    /// The status for an address the camera has no stream at.
    var unknownPathStatus = 404

    // quirks
    /// Hangs up straight after the 401 (some recorders): the answer has to come over a new connection.
    var closesAfterChallenge = false
    /// The first correct login is answered 401 `stale=true` with a new nonce (nonce expiry, Axis).
    var staleOnce = false
    var maxViewers: Int? = nil
    var viewerLimit = ViewerLimit.hangUpAtPlay
    /// An RTCP sender report on the interleaved control channel before the PLAY reply (Reolink).
    var rtcpBeforePlayReply = false
    /// AAC frames keep their ADTS header inside RTP (reported for Aqara).
    var adtsInRTP = false
    /// A session with no RTSP request for this many seconds is dropped, as its `timeout=` says. nil = never.
    var enforceSessionTimeout: Double? = nil
}

struct BrandProfile: CustomTestStringConvertible {
    var id: String
    var name: String
    /// What CamKit's discovery would call this make (`FoundDevice.brand`), used to order the stream-address guesses.
    var discoveryBrand: String?
    var onvif: OnvifBehaviour?
    var rtsp: RTSPBehaviour
    var user = "admin"
    var password = "fake-" + randomToken(6)
    /// Other ports a real device of this make listens on, for the note on whether CamKit's sweep would see it.
    var vendorPorts: [Int] = []
    var facts: [Fact]
    /// Capabilities this profile is known to fail in CamKit today, with the reason. The test still runs and must fail.
    var knownIssues: [Capability: String] = [:]
    /// The camera only offers an unscrambled ("Basic") login, so CamKit needs `allowPlain` to be set by the user.
    var needsPlainLogin = false
    /// The stream is a link with a secret in it (UniFi Protect): there is nothing to find from the address alone.
    var shareLinkOnly = false
    /// True when the profile is an OEM copy of another one with only names changed.
    var oemOf: String? = nil
    var testDescription: String { id }

    var sourcedCount: Int { facts.filter { $0.isSourced }.count }
    var confidence: String {
        let total = facts.count, s = sourcedCount
        guard total > 0 else { return "none" }
        let share = Double(s) / Double(total)
        return share >= 0.7 ? "good" : share >= 0.4 ? "partial" : "low"
    }
}

/// The Date header cameras send: "Mon, Dec 18 2017 04:37:30 GMT" (not the RFC form).
func cameraDate() -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "EEE, MMM dd yyyy HH:mm:ss 'GMT'"
    return f.string(from: Date())
}
