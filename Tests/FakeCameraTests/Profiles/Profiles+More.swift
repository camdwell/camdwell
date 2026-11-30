import Foundation

// Brand profiles, second batch: Axis, Eufy, Wyze, UniFi Protect, Foscam, Annke, EZVIZ, Aqara, Hanwha, Bosch, Vivotek.
// Several of these have no public capture of their RTSP answers; their SDP is then a plain, conventional one and
// every such guess is listed as `.a(...)`. Read the confidence column of Tests/COMPATIBILITY.md with that in mind.

private let src = (
    axisRTSP: "https://raw.githubusercontent.com/satadriver/rtsp/1577e40ddb33fdc6ca5b5366c812008f033d0dd2/vlc.txt",
    axisTests: "https://raw.githubusercontent.com/Kane610/axis/2d4a173dfcea709324386d8b66fc122caba9c920/tests/test_rtsp.py",
    axisOnvif: "https://github.com/0x524a/onvif-go/tree/master/testing/captures",
    axisDocs: "https://developer.axis.com/video-streaming-and-recording/video-streaming/how-to-guides/rtsp/",
    eufyGuide: "https://service.eufy.com/article-description/Device-NAS-RTSP-Configuration-Guide",
    eufyForum: "https://community.eufy.com/t/rtsp-stream-from-indoor-cam-2k-p-t-unusable/278928",
    wyze: "https://github.com/Lukejb14/Wyze-RTSP",
    unifiGo2rtc81: "https://github.com/AlexxIT/go2rtc/issues/81",
    unifiTracks: "https://github.com/AlexxIT/go2rtc/issues/2352",
    unifiHA: "https://community.home-assistant.io/t/unifi-protect-shouldnt-use-rtsps-by-default-if-verify-ssl-is-disabled/433205",
    foscamRetina: "https://github.com/scottlamb/retina/tree/main/src/client/testdata",
    foscamOnvif: "https://community.openhab.org/t/solved-connection-foscam-camera-with-ipbinding-leads-to-we-hit-an-issue-parsing-url/109526",
    aqaraReview: "https://smarthomescene.com/reviews/aqara-g5-pro-camera-review-and-frigate-setup",
    aqaraForum: "https://www.bensoftware.com/forum/discussion/4635/aqara-camera-hub-g5-pro-wifi",
    adts: "https://ffmpeg.org/pipermail/ffmpeg-devel/2021-October/286555.html",
    hanwhaSDP: "https://raw.githubusercontent.com/bluenviron/gortsplib/6602341d018d1f427c90962e10051615124f766f/pkg/description/session_test.go",
    hanwhaURLs: "https://support.hanwhavision.com/hc/en-001/articles/47257361792659-What-are-the-RTSP-URLs-of-Hanwha-Devices",
    boschOnvif: "https://github.com/0x524a/onvif-go/tree/master/testing/captures",
    boschRTSP: "https://knowledge.keenfinity-group.com/video-systems/article/how-is-rtsp-usage-supported-with-bosch-vip-devices",
    vivotekSDP: "https://github.com/s7ck-Team/exploit-db/blob/d8beff1b244df756db7e2c1b2dccad9778328ea1/files/Vivotek%20IP%20Cameras%20-%20RTSP%20Authentication%20Bypass.txt",
    vivotekRealm: "https://github.com/tommyjlong/app_rtsp_sip"
)

/// A conventional SDP, for makes whose own was never published: session control "*", relative trackID controls.
func plainSDP(codec: FakeCodec, audio: FakeAudio, name: String = "Media Presentation") -> String {
    var s = "v=0\no=- 0 0 IN IP4 {host}\ns=\(name)\nc=IN IP4 0.0.0.0\nt=0 0\na=control:*\nm=video 0 RTP/AVP 96\n"
    s += codec == .h264 ? "a=rtpmap:96 H264/90000\na=fmtp:96 packetization-mode=1;profile-level-id=4D001F;sprop-parameter-sets={sprop}\n"
                        : "a=rtpmap:96 H265/90000\na=fmtp:96 sprop-vps={vps};sprop-sps={sps};sprop-pps={pps}\n"
    s += "a=control:trackID=0\n"
    switch audio {
    case .aac: s += "m=audio 0 RTP/AVP 97\na=rtpmap:97 MPEG4-GENERIC/16000/1\na=fmtp:97 streamtype=5;profile-level-id=1;mode=AAC-hbr;sizelength=13;indexlength=3;indexdeltalength=3;config=1408\na=control:trackID=1\n"
    case .pcma: s += "m=audio 0 RTP/AVP 8\na=rtpmap:8 PCMA/8000\na=control:trackID=1\n"
    case .pcmu: s += "m=audio 0 RTP/AVP 0\na=rtpmap:0 PCMU/8000\na=control:trackID=1\n"
    case .none: break
    }
    return s
}

func plainStream(_ key: String, _ path: String, codec: FakeCodec, quality: FakeQuality, audio: FakeAudio, aliases: [String] = []) -> RTSPBehaviour.Stream {
    .init(key: key, path: path, aliases: aliases, codec: codec, quality: quality, audio: audio, audioPayload: audio == .aac ? 97 : audio == .pcma ? 8 : 0,
          contentBase: "{url}/", sdp: plainSDP(codec: codec, audio: audio), video: .init(control: "trackID=0"), audioTrack: audio == .none ? nil : .init(control: "trackID=1"))
}

// MARK: Axis

/// Source: satadriver VLC capture, agreeing with the Kane610/axis test fixtures (GStreamer-based server, absolute
/// controls ending "/stream=0", the query string after the stream suffix).
func axisStream(_ key: String, path: String, query: String, quality: FakeQuality) -> RTSPBehaviour.Stream {
    let base = "rtsp://{host}:{port}\(path)"
    let sdp = """
    v=0
    o=- 6263066540300078576 1 IN IP4 {host}
    s=Session streamed with GStreamer
    i=rtsp-server
    t=0 0
    a=tool:GStreamer
    a=type:broadcast
    a=range:npt=now-
    a=control:\(base)\(query)
    m=video 0 RTP/AVP 96
    c=IN IP4 0.0.0.0
    b=AS:51200
    a=rtpmap:96 H264/90000
    a=fmtp:96 packetization-mode=1;profile-level-id=640029;sprop-parameter-sets={sprop}
    a=ts-refclk:local
    a=mediaclk:sender
    a=x-onvif-track:VIDEO000
    a=recvonly
    a=control:\(base)/stream=0\(query)
    a=framerate:25.000000
    a=transform:1.000000,0.000000,0.000000;0.000000,1.000000,0.000000;0.000000,0.000000,1.000000

    """
    return .init(key: key, path: path + query, codec: .h264, quality: quality, contentBase: base + "/", sdp: sdp, video: .init(control: "\(base)/stream=0\(query)"))
}

let axis: BrandProfile = {
    let onvifQuery = "?profile=profile_1_h264&sessiontimeout=60&streamtype=unicast"
    var o = OnvifBehaviour(nominalPort: 80, mediaPath: "/onvif/services", manufacturer: "AXIS", model: "P3818-PVE", streams: [
        .init(token: "profile_1_h264", name: "profile_1 h264", sourceToken: "0", reportedEncoding: "H264", width: 1920, height: 1080, fps: 30, rtspKey: "main",
              uri: "rtsp://{host}:{port}/onvif-media/media.amp" + onvifQuery),
        .init(token: "profile_1_jpeg", name: "profile_1 jpeg", sourceToken: "0", reportedEncoding: "JPEG", width: 1920, height: 1080, fps: 30, rtspKey: "jpeg",
              uri: "rtsp://{host}:{port}/onvif-media/media.amp?profile=profile_1_jpeg&sessiontimeout=60&streamtype=unicast"),
    ])
    o.devicePath = "/onvif/device_service"
    o.maxTokenAge = 5                                   // replay-attack protection: the stamp must be within seconds of the camera's clock
    o.clockSkew = 120
    o.firmware = "11.9.60"; o.serial = "B8A44FA04F26"
    var r = RTSPBehaviour(streams: [
        axisStream("main", path: "/onvif-media/media.amp", query: onvifQuery, quality: .main),
        axisStream("main-plain", path: "/axis-media/media.amp", query: "", quality: .main),
        axisStream("sub-plain", path: "/axis-media/media.amp", query: "?resolution=640x360", quality: .sub),
    ])
    r.challenges = ["Digest realm=\"{realm}\", nonce=\"{nonce}\", stale=FALSE"]
    r.realm = "AXIS_B8A44F50BED8"
    r.server = "GStreamer RTSP server"
    r.dateHeader = "Date: Tue, 26 Nov 2024 13:40:02 GMT"
    r.publicMethods = "OPTIONS, DESCRIBE, ANNOUNCE, GET_PARAMETER, PAUSE, PLAY, RECORD, SETUP, SET_PARAMETER, TEARDOWN"
    r.transportReply = "Transport: RTP/AVP/TCP;unicast;interleaved={interleaved};ssrc=25DBB214;mode=\"PLAY\""
    r.playHeaders = ["RTP-Info: url={url};seq=6519;rtptime=2210179029", "Range: npt=now-"]
    return BrandProfile(id: "axis", name: "Axis (fixed camera)", discoveryBrand: "Axis", onvif: o, rtsp: r, facts: [
        .s("RTSP 401 (realm AXIS_<MAC>, stale=FALSE unquoted), DESCRIBE, SETUP and PLAY replies; Server: GStreamer RTSP server", src.axisRTSP),
        .s("RTSP control URLs: \".../stream=0\" with the query string after it", src.axisTests),
        .s("RTSP paths /axis-media/media.amp with parameters such as resolution=", src.axisDocs),
        .s("ONVIF port 80, every service at /onvif/services, SOAP-ENV prefix, tokens profile_1_h264 / profile_1_jpeg, Manufacturer AXIS", src.axisOnvif),
        .s("ONVIF GetStreamUri /onvif-media/media.amp?profile=...&sessiontimeout=60&streamtype=unicast", src.axisOnvif),
        .a("Token must be stamped within 5 s of the camera's clock", "from a search summary of an Axis knowledge-base page that could not be opened"),
        .a("SDP for the /onvif-media address follows the /axis-media capture", "only /axis-media was captured"),
        .a("Login failure is a SOAP fault ter:NotAuthorized on HTTP 400", "no capture found"),
        .a("No sound track", "the captured camera had none; Axis audio SDP not found"),
        .a("GetStreamUri carries the fake's port", "the real Uri has none (554 implied)"),
    ])
}()

// MARK: makes without ONVIF

let eufy: BrandProfile = {
    var r = RTSPBehaviour(streams: [plainStream("main", "/live0", codec: .h264, quality: .main, audio: .aac)])
    r.challenges = ["Basic realm=\"{realm}\""]              // the vendor guide: Basic is the default, Digest optional
    r.realm = "eufy"
    r.accepts = [.basic]
    var p = BrandProfile(id: "eufy", name: "Eufy (NAS/RTSP feature, Basic login)", discoveryBrand: nil, onvif: nil, rtsp: r, facts: [
        .s("Port 554, path /live0, H.264 1080p only, AAC-LC 16 kHz mono, Basic login by default", src.eufyGuide),
        .s("Path live0 and RTP over RTSP (TCP)", src.eufyForum),
        .a("Whole SDP, realm and Content-Base", "no capture of a Eufy DESCRIBE found"),
        .a("No ONVIF", "nothing found that shows Eufy answering ONVIF"),
    ])
    p.needsPlainLogin = true
    p.knownIssues[.login] = "/live0 is not among the stream addresses CameraLogin tries (Sources/CamKit/Login.swift:6), so a Eufy camera is only usable when its full address is typed in"
    return p
}()

let wyze: BrandProfile = {
    var r = RTSPBehaviour(streams: [plainStream("main", "/live", codec: .h264, quality: .main, audio: .aac)])
    r.challenges = ["Digest realm=\"{realm}\", nonce=\"{nonce}\""]
    r.realm = "LIVE555 Streaming Media"
    return BrandProfile(id: "wyze", name: "Wyze (legacy RTSP firmware)", discoveryBrand: "Wyze", onvif: nil, rtsp: r, facts: [
        .s("RTSP firmware exists for Cam v2, Pan and v3; address rtsp://user:pass@ip/live", src.wyze),
        .a("Digest login", "the newer beta firmware is documented as Digest; nothing found for the legacy one"),
        .a("Whole SDP, codecs, realm", "no capture found; Wyze's own article refused automated reading"),
        .a("No ONVIF", "nothing found that shows Wyze answering ONVIF"),
    ])
}()

/// UniFi Protect hands out a share link: rtsp://nvr:7447/<token>, no login. Track order as an ffprobe of Protect 7.1
/// shows it (AAC, Opus, then video); the rest of the SDP is conventional.
let unifi: BrandProfile = {
    let token = "/E1oZmxXGX4dAzBsz"
    let sdp = """
    v=0
    o=- 0 0 IN IP4 {host}
    s=EvoStream Media Server
    t=0 0
    a=control:*
    m=audio 0 RTP/AVP 96
    a=rtpmap:96 MPEG4-GENERIC/16000/1
    a=fmtp:96 streamtype=5;profile-level-id=15;mode=AAC-hbr;sizelength=13;indexlength=3;indexdeltalength=3;config=1408
    a=control:trackID=0
    m=audio 0 RTP/AVP 98
    a=rtpmap:98 opus/48000/2
    a=control:trackID=2
    m=video 0 RTP/AVP 97
    a=rtpmap:97 H264/90000
    a=fmtp:97 packetization-mode=1;profile-level-id=4D4029;sprop-parameter-sets={sprop}
    a=control:trackID=1

    """
    var r = RTSPBehaviour(streams: [
        .init(key: "main", path: token, codec: .h264, quality: .main, videoPayload: 97, audio: .aac, audioPayload: 96, contentBase: "{url}/", sdp: sdp,
              video: .init(control: "trackID=1"), audioTrack: .init(control: "trackID=0")),
        .init(key: "sub", path: "/CnhLKtvnsIOsgV15", codec: .h264, quality: .sub, videoPayload: 97, audio: .aac, audioPayload: 96, contentBase: "{url}/", sdp: sdp,
              video: .init(control: "trackID=1"), audioTrack: .init(control: "trackID=0")),
    ])
    r.nominalPort = 7447
    r.server = "EvoStream Media Server (www.evostream.com)"
    var p = BrandProfile(id: "unifi", name: "Ubiquiti UniFi Protect (RTSP share link)", discoveryBrand: "Ubiquiti", onvif: nil, rtsp: r, user: "", facts: [
        .s("Share link rtsp://nvr:7447/<16-character token>, no login; Server: EvoStream Media Server; control .../trackID=N", src.unifiGo2rtc81),
        .s("Tracks in the order AAC 16 kHz, Opus, H.264 video", src.unifiTracks),
        .s("Plain RTSP on 7447 from the rtsps://...:7441 link; one token per quality", src.unifiHA),
        .a("Whole SDP text and Content-Base on port 7447", "only fragments of the 7441 (SRTP) answer were found"),
        .a("404 for an unknown token", "search summary only"),
    ])
    p.password = ""
    p.shareLinkOnly = true
    return p
}()

let foscam: BrandProfile = {
    var o = OnvifBehaviour(nominalPort: 888, mediaPath: "/onvif/device_service", manufacturer: "Foscam", model: "R4M", streams: [
        .init(token: "prof0", name: "prof0_name", sourceToken: "videosource_sourcetoken0", reportedEncoding: "H264", width: 1920, height: 1080, fps: 25, rtspKey: "main",
              uri: "rtsp://{host}:{port}/videoMain", audioEncoding: "G711"),
        .init(token: "prof1", name: "prof1_name", sourceToken: "videosource_sourcetoken0", reportedEncoding: "H264", width: 640, height: 360, fps: 15, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/videoSub", audioEncoding: "G711"),
    ])
    o.xsiTypes = true; o.xaddrHasPort = true
    /// Source: retina `foscam_describe.txt`. Content-Base names port 65534 whatever port the client used, and the
    /// audio line is static payload 0 with no rtpmap.
    func st(_ key: String, _ name: String, _ q: FakeQuality) -> RTSPBehaviour.Stream {
        let sdp = """
        v=0
        o=- 1578088972261172 1 IN IP4 {host}
        s=IP Camera Video
        i=\(name)
        t=0 0
        a=tool:LIVE555 Streaming Media v2014.02.10
        a=type:broadcast
        a=control:*
        a=range:npt=0-
        a=x-qt-text-nam:IP Camera Video
        a=x-qt-text-inf:\(name)
        m=video 0 RTP/AVP 96
        c=IN IP4 0.0.0.0
        b=AS:96
        a=rtpmap:96 H264/90000
        a=fmtp:96 packetization-mode=1;profile-level-id=420020;sprop-parameter-sets={sprop}
        a=control:track1
        m=audio 0 RTP/AVP 0
        c=IN IP4 0.0.0.0
        b=AS:64
        a=control:track2

        """
        return .init(key: key, path: "/" + name, codec: .h264, quality: q, audio: .pcmu, audioPayload: 0, contentBase: "rtsp://{host}:65534/\(name)/", sdp: sdp,
                     video: .init(control: "track1"), audioTrack: .init(control: "track2"))
    }
    var r = RTSPBehaviour(streams: [st("main", "videoMain", .main), st("sub", "videoSub", .sub)])
    r.nominalPort = 88
    r.challenges = ["Digest realm=\"{realm}\", nonce=\"{nonce}\""]
    r.realm = "Foscam IPCam Living Video"
    r.dateHeader = "Date: {date}"
    r.sessionHeader = "Session: {session};timeout=65"
    return BrandProfile(id: "foscam", name: "Foscam", discoveryBrand: "Foscam", onvif: o, rtsp: r, facts: [
        .s("RTSP 401 line, DESCRIBE with Content-Base on port 65534, LIVE555 SDP, track1/track2, audio payload 0 without rtpmap, Session timeout=65", src.foscamRetina),
        .s("ONVIF port 888, one address for device and media, xsi:type attributes, tokens prof0/prof1, GetStreamUri rtsp://ip:88/videoMain", src.foscamOnvif),
        .a("ONVIF takes a WS-Security token; failure is a ter:NotAuthorized fault", "not shown in the trace"),
        .a("Manufacturer and model strings", "not shown in the trace"),
    ])
}()

// MARK: Hikvision OEM

func hikOEM(_ id: String, _ name: String, brand: String, manufacturer: String, model: String, onvif: Bool, notes: [Fact]) -> BrandProfile {
    var o = OnvifBehaviour(nominalPort: 80, mediaPath: "/onvif/Media", manufacturer: manufacturer, model: model, streams: [
        .init(token: "Profile_1", name: "mainStream", sourceToken: "VideoSource_1", reportedEncoding: "H264", width: 2560, height: 1440, fps: 20, rtspKey: "main",
              uri: "rtsp://{host}:{port}/Streaming/Channels/101?transportmode=unicast&profile=Profile_1", audioEncoding: "G711"),
        .init(token: "Profile_2", name: "subStream", sourceToken: "VideoSource_1", reportedEncoding: "H264", width: 640, height: 360, fps: 20, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/Streaming/Channels/102?transportmode=unicast&profile=Profile_2", audioEncoding: "G711"),
    ])
    o.envelopePrefix = "env"; o.auth = .either; o.failure = .http401
    let r = hikRTSP([
        hikStream("main", channel: 101, codec: .h264, quality: .main, audio: true, profile: onvif ? "Profile_1" : nil),
        hikStream("sub", channel: 102, codec: .h264, quality: .sub, audio: true, profile: onvif ? "Profile_2" : nil),
    ] + (onvif ? [hikStream("main-plain", channel: 101, codec: .h264, quality: .main, audio: true, profile: nil),
                  hikStream("sub-plain", channel: 102, codec: .h264, quality: .sub, audio: true, profile: nil)] : []))
    var p = BrandProfile(id: id, name: name, discoveryBrand: brand, onvif: onvif ? o : nil, rtsp: r, vendorPorts: [8000],
                         facts: notes + [.a("Otherwise behaves as the Hikvision profile (same firmware family)", "OEM relationship; no capture for this label was found")])
    p.oemOf = "hikvision"
    return p
}

let annke = hikOEM("annke", "Annke (Hikvision OEM)", brand: "Annke", manufacturer: "ANNKE", model: "C800", onvif: true, notes: [])
let ezviz = hikOEM("ezviz", "EZVIZ (Hikvision consumer line, RTSP only)", brand: "EZVIZ", manufacturer: "EZVIZ", model: "CS-C3W", onvif: false, notes: [
    .a("No ONVIF; RTSP on the Hikvision addresses with the device's verification code as the password", "commonly reported, no source captured"),
])

// MARK: Aqara

let aqara: BrandProfile = {
    var r = RTSPBehaviour(streams: [
        plainStream("main", "/1520p", codec: .h264, quality: .main, audio: .aac),
        plainStream("sub", "/360p", codec: .h264, quality: .sub, audio: .aac),
    ])
    r.nominalPort = 8554
    r.challenges = ["Digest realm=\"{realm}\", nonce=\"{nonce}\""]
    r.realm = "Aqara"
    r.adtsInRTP = true
    var p = BrandProfile(id: "aqara", name: "Aqara (Camera Hub G5 Pro, RTSP)", discoveryBrand: "Aqara", onvif: nil, rtsp: r, user: "abc", facts: [
        .s("Port 8554; addresses /1520p, /1080p, /360p; three-character user name and password made by the app", src.aqaraReview),
        .s("Port fixed at 8554; later firmware adds ONVIF", src.aqaraForum),
        .s("Some cameras leave an ADTS header on each AAC frame inside RTP", src.adts),
        .a("That Aqara is one of the cameras sending ADTS in RTP", "CamKit's own comment says so (Sources/CamKit/RTSPClient.swift:302); no public capture found"),
        .a("Digest login, H.264, whole SDP", "no capture of a G5 Pro DESCRIBE found"),
        .a("No ONVIF simulated", "the ONVIF port and behaviour of the later firmware are not documented"),
    ])
    p.knownIssues[.login] = "/1520p and /360p are not among the stream addresses CameraLogin tries (Sources/CamKit/Login.swift:6), so the camera is only usable when its full address is typed in"
    return p
}()

// MARK: Hanwha / Wisenet

let hanwha: BrandProfile = {
    var o = OnvifBehaviour(nominalPort: 80, mediaPath: "/onvif/media_service", manufacturer: "Hanwha Techwin", model: "XNV-8080R", streams: [
        .init(token: "DefaultProfile-01-0", name: "H.264", sourceToken: "VideoSourceToken-0", reportedEncoding: "H264", width: 1920, height: 1080, fps: 30, rtspKey: "main",
              uri: "rtsp://{host}:{port}/onvif/profile1/media.smp", audioEncoding: "G711"),
        .init(token: "DefaultProfile-02-0", name: "MOBILE", sourceToken: "VideoSourceToken-0", reportedEncoding: "H264", width: 640, height: 360, fps: 15, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/onvif/profile2/media.smp", audioEncoding: "G711"),
    ])
    o.auth = .either
    /// Source: gortsplib `session_test.go`, case "one format for each media, absolute" (a Samsung/Hanwha camera):
    /// non-zero ports on the m= lines, absolute controls ending trackID=v / trackID=a, a last m=application with nothing under it.
    func st(_ key: String, _ path: String, _ q: FakeQuality) -> RTSPBehaviour.Stream {
        let sdp = """
        v=0
        o=- 0 0 IN IP4 {host}
        s=Media Presentation
        i=samsung
        c=IN IP4 0.0.0.0
        b=AS:2632
        t=0 0
        a=control:{url}
        a=range:npt=now-
        m=video 42504 RTP/AVP 97
        b=AS:2560
        a=rtpmap:97 H264/90000
        a=control:{url}/trackID=v
        a=cliprect:0,0,1080,1920
        a=framesize:97 1920-1080
        a=framerate:30.0
        a=fmtp:97 packetization-mode=1;profile-level-id=640028;sprop-parameter-sets={sprop}
        m=audio 42506 RTP/AVP 0
        b=AS:64
        a=rtpmap:0 PCMU/8000
        a=control:{url}/trackID=a
        a=recvonly
        m=application 42508 RTP/AVP 107
        b=AS:8

        """
        return .init(key: key, path: path, codec: .h264, quality: q, videoPayload: 97, audio: .pcmu, audioPayload: 0, contentBase: nil, sdp: sdp,
                     video: .init(control: "{url}/trackID=v"), audioTrack: .init(control: "{url}/trackID=a"))
    }
    var r = RTSPBehaviour(streams: [st("main", "/onvif/profile1/media.smp", .main), st("sub", "/onvif/profile2/media.smp", .sub),
                                    st("main-plain", "/profile1/media.smp", .main), st("sub-plain", "/profile2/media.smp", .sub)])
    r.challenges = ["Digest realm=\"{realm}\", nonce=\"{nonce}\", qop=\"auth\""]
    r.realm = "iPOLiS"
    return BrandProfile(id: "hanwha", name: "Hanwha / Wisenet", discoveryBrand: "Hanwha", onvif: o, rtsp: r, facts: [
        .s("RTSP SDP: absolute controls trackID=v / trackID=a, non-zero m= ports, bare trailing m=application, PCMU", src.hanwhaSDP),
        .s("RTSP addresses /profile<N>/media.smp, and /onvif/profile<N>/media.smp through ONVIF", src.hanwhaURLs),
        .a("401 line: Digest realm iPOLiS with qop=\"auth\"", "seen only in a third-party test script and a SUNAPI document extract"),
        .a("No Content-Base header", "the fixture is an SDP only; the headers were not captured"),
        .a("Everything about ONVIF (port 80, paths, tokens, names, login style)", "no Hanwha ONVIF capture found"),
    ])
}()

// MARK: Bosch

let bosch: BrandProfile = {
    var o = OnvifBehaviour(nominalPort: 80, mediaPath: "/onvif/media_service", manufacturer: "Bosch", model: "AUTODOME IP starlight 5000i", streams: [
        .init(token: "0", name: "H26x_L1S1", sourceToken: "1", reportedEncoding: "H264", width: 1920, height: 1080, fps: 30, rtspKey: "main",
              uri: "rtsp://{host}:{port}/rtsp_tunnel?p=0&h26x=4&vcd=2", ptz: true),
        .init(token: "1", name: "H26x_L1S2", sourceToken: "1", reportedEncoding: "H264", width: 768, height: 432, fps: 30, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/rtsp_tunnel?p=1&inst=2&h26x=4", ptz: true),
    ])
    o.ptzPath = "/onvif/ptz_service"; o.omitLocalTime = true
    o.xmlDeclaration = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"       // no line break after it, as captured
    o.firmware = "7.80.0128"
    o.presets = [.init(token: "1", name: "Gate"), .init(token: "2", name: "Dock")]
    func st(_ key: String, _ path: String, _ q: FakeQuality) -> RTSPBehaviour.Stream {
        // Bosch's guide: the H.264 payload type is fixed at 35
        let sdp = plainSDP(codec: .h264, audio: .none, name: "LIVE VIEW").replacingOccurrences(of: "RTP/AVP 96", with: "RTP/AVP 35")
            .replacingOccurrences(of: "rtpmap:96", with: "rtpmap:35").replacingOccurrences(of: "fmtp:96", with: "fmtp:35")
        return .init(key: key, path: path, codec: .h264, quality: q, videoPayload: 35, contentBase: "{url}/", sdp: sdp, video: .init(control: "trackID=0"))
    }
    var r = RTSPBehaviour(streams: [st("main", "/rtsp_tunnel?p=0&h26x=4&vcd=2", .main), st("sub", "/rtsp_tunnel?p=1&inst=2&h26x=4", .sub),
                                    st("main-plain", "/?inst=1", .main), st("sub-plain", "/?inst=2", .sub)])
    r.challenges = ["Digest realm=\"{realm}\", nonce=\"{nonce}\""]
    r.realm = "Please log in with a valid username"
    return BrandProfile(id: "bosch", name: "Bosch (AUTODOME PTZ)", discoveryBrand: "Bosch", onvif: o, rtsp: r, facts: [
        .s("ONVIF port 80, /onvif/media_service, /onvif/ptz_service, SOAP-ENV prefix, no LocalDateTime, tokens 0/1 named H26x_L1S1/H26x_L1S2, Manufacturer Bosch", src.boschOnvif),
        .s("ONVIF GetStreamUri rtsp://ip/rtsp_tunnel?p=0&h26x=4&vcd=2; PTZConfiguration in all profiles; two presets with tokens 1 and 2", src.boschOnvif),
        .s("RTSP addresses rtsp://ip/?inst=N and /rtsp_tunnel?...; H.264 payload type fixed at 35", src.boschRTSP),
        .a("Whole SDP, Content-Base, 401 line", "no capture of a Bosch DESCRIBE found"),
        .a("ONVIF takes a WS-Security token; failure is a ter:NotAuthorized fault", "not captured"),
        .a("GetStreamUri carries the fake's port", "the real Uri has none (554 implied)"),
    ])
}()

// MARK: Vivotek

let vivotek: BrandProfile = {
    var o = OnvifBehaviour(nominalPort: 80, mediaPath: "/onvif/device_service", manufacturer: "VIVOTEK", model: "FD9360-H", streams: [
        .init(token: "Profile200", name: "Profile200", sourceToken: "VideoSource_0", reportedEncoding: "H264", width: 1920, height: 1080, fps: 30, rtspKey: "main",
              uri: "rtsp://{host}:{port}/live.sdp", audioEncoding: "AAC"),
        .init(token: "Profile201", name: "Profile201", sourceToken: "VideoSource_0", reportedEncoding: "H264", width: 640, height: 360, fps: 30, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/live2.sdp", audioEncoding: "AAC"),
    ])
    o.firmware = "0100"
    /// Layout from the only public Vivotek SDP found (an old PT7135, quoted in a 2013 advisory): o= user "RTSP",
    /// a=charset:Shift_JIS, audio on trackID=3, lower-case "mpeg4-generic" with CamelCase fmtp names. The video
    /// lines are H.264 here; the capture itself was MPEG-4.
    func st(_ key: String, _ path: String, _ q: FakeQuality) -> RTSPBehaviour.Stream {
        let sdp = """
        v=0
        o=RTSP 836244 0 IN IP4 0.0.0.0
        s=RTSP server
        c=IN IP4 0.0.0.0
        t=0 0
        a=charset:Shift_JIS
        a=range:npt=0-
        a=control:*
        a=etag:1234567890
        m=video 0 RTP/AVP 96
        b=AS:1200
        a=rtpmap:96 H264/90000
        a=control:trackID=1
        a=fmtp:96 packetization-mode=1; profile-level-id=4d0028; sprop-parameter-sets={sprop}
        m=audio 0 RTP/AVP 97
        a=control:trackID=3
        a=rtpmap:97 mpeg4-generic/16000/2
        a=fmtp:97 streamtype=5; profile-level-id=15; mode=AAC-hbr; config=1410;SizeLength=13; IndexLength=3; IndexDeltaLength=3; CTSDeltaLength=0; DTSDeltaLength=0;

        """
        return .init(key: key, path: path, codec: .h264, quality: q, audio: .aac, audioPayload: 97, contentBase: "{url}/", sdp: sdp,
                     video: .init(control: "trackID=1"), audioTrack: .init(control: "trackID=3"))
    }
    var r = RTSPBehaviour(streams: [st("main", "/live.sdp", .main), st("sub", "/live2.sdp", .sub)])
    r.challenges = ["Digest realm=\"{realm}\", nonce=\"{nonce}\""]
    r.realm = "streaming_server"
    return BrandProfile(id: "vivotek", name: "Vivotek", discoveryBrand: "Vivotek", onvif: o, rtsp: r, facts: [
        .s("SDP layout (charset line, audio on trackID=3, lower-case mpeg4-generic, CamelCase fmtp)", src.vivotekSDP),
        .s("Addresses /live.sdp and /live2.sdp; Digest realm streaming_server", src.vivotekRealm),
        .a("H.264 video lines in that layout", "the only capture found is a 2013 MPEG-4 camera"),
        .a("Everything about ONVIF (port, paths, tokens, login style)", "no Vivotek ONVIF capture found; names from a third-party test fixture"),
    ])
}()

/// Every profile, most popular makes first.
let allProfiles: [BrandProfile] = [
    hikvisionIPC, hikvisionPTZ, hikvisionNVR, dahuaIPC, dahuaPTZ, amcrest, lorex, reolink, reolink4K, tapo, uniview,
    axis, eufy, wyze, unifi, foscam, annke, ezviz, imou, aqara, hanwha, bosch, vivotek,
]
