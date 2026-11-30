import Foundation

// Brand profiles, first batch: Hikvision, Dahua, Reolink, TP-Link Tapo, Uniview.
// The source of each SDP or header is written beside it. Where a capture names a real LAN address it is replaced
// by {host}/{port}; parameter sets are replaced by those of the clip the fake actually sends ({sprop} etc.).
// Everything else in a template is as the source shows it.

private let src = (
    hikDescribe: "https://raw.githubusercontent.com/steelbrain/IPCamKit/76de05b64f964ee0a4394d2d3edb03162b90145c/Tests/IPCamKitTests/TestData/hikvision_describe.txt",
    hikVendorDoc: "https://enpinfo.hikvision.com/unzip/20201110210551_77443_doc/GUID-6CFE588F-642B-497E-B146-2C3BFD57D127.html",
    hikEasyDarwin: "https://raw.githubusercontent.com/EasyDarwin/EasyRTSPServer/718363158ac09ddca15a92bd1995cb6233453b4b/src/rtsp%20over%20http.txt",
    hikNote: "https://raw.githubusercontent.com/xueqing/MyNote/15baeafbe54d6ca866e32721a059e04ff81bc671/ffmepg/rtsp.md",
    hikOnvif: "https://raw.githubusercontent.com/hawkeye64/onvif-nvt/master/test/data/xml/hikvision/",
    hikOnvifNew: "https://raw.githubusercontent.com/Honsy/wukong/c7dd010dbc5b4a1e44b3fcb97e94207c77177171/docs/",
    hik401: "https://github.com/home-assistant/core/issues/119107",
    hikNVR: "https://raw.githubusercontent.com/cc20110101/onvif/53da94c09870f452e035b23c539576711f94f418/libonvif/main.cpp",
    hikEnable: "https://supportusa.hikvision.com/support/solutions/articles/17000128730-how-do-i-enable-onvif-on-a-hikvision-camera-",
    dahuaRTSP: "https://github.com/rinetd/rinetd.github.io/blob/0e136f9552f0a58130ed2ed7d09cba5325e5262c/hardware/rtmp/rtsp%E4%BA%A4%E4%BA%92%E5%91%BD%E4%BB%A4%E7%AE%80%E4%BB%8B%E5%8F%8A%E8%BF%87%E7%A8%8B%E5%8F%82%E6%95%B0%E6%8F%8F%E8%BF%B0/index.html",
    dahuaKit: "https://raw.githubusercontent.com/steelbrain/IPCamKit/76de05b64f964ee0a4394d2d3edb03162b90145c/Tests/IPCamKitTests/TestData/",
    dahuaOnvif: "https://raw.githubusercontent.com/lankahsu520/HelperX/648bcb5568619930df1c9e93702adda10dfce638/ONVIF/onvif_client_12-20221122.log",
    dahuaScopes: "https://github.com/cogini/onvif/blob/ec687d70895bf22ad7b802d7964142e3719787b6/test/data/discovery/ProbeMatches.xml",
    amcrest: "https://raw.githubusercontent.com/R0NAM1/zemond/4ff78054310fe09d7f9450aaf6eab76bb7d7b54d/How_To_Implement_RTSP_Universally.txt",
    reolinkRetina: "https://github.com/scottlamb/retina/tree/main/src/client/testdata",
    reolinkOnvif: "https://github.com/0x524a/onvif-go/tree/master/testing/captures",
    reolinkPond: "https://raw.githubusercontent.com/smithki/pond-nvr/b9c064db199ed3a43610c3663b5896305fd4e96b/docs/architecture.md",
    tapoRTSP: "https://raw.githubusercontent.com/AFK-surf/Hardware/b5138ce72b8b02d317a8d081cf05ea5758aa4198/docs/reports/G3-camera-rtsp-transcript.md",
    tapoOnvif: "https://raw.githubusercontent.com/atc-net/atc-network/71e6e79d7cb73ffbc6161edf626a3dcc3c38965a/test/Atc.Network.Test/TestHelpers/OnvifFixtures.cs",
    tapoFAQ: "https://www.tp-link.com/support/faq/4465/",
    unv: "https://github.com/haydenbr/onvif-cloud-server/tree/0d053b9f4ecdfe71eec6bac8a33614de1eef9ac0/examples/acc_unv_192_168_1_104",
    unvURLs: "https://www.uniview.com/res/202310/26/20231026_1890310_How%20to%20Get%20a%20Uniview%20Camera's%20RTSP%20Stream_974039_168459_0.pdf"
)

// MARK: Hikvision

/// Source: IPCamKit `hikvision_describe.txt` (H.264 with the ONVIF query string, absolute controls). The audio
/// section is the one in Hikvision's own RTSP document, re-addressed in the same absolute form.
func hikSDP(path: String, query: String, codec: FakeCodec, audio: Bool) -> String {
    let base = "rtsp://{host}:{port}\(path)"
    var s = """
    v=0
    o=- 1620251477190769 1620251477190769 IN IP4 {host}
    s=Media Presentation
    e=NONE
    b=AS:5050
    t=0 0
    a=control:\(base)/\(query)
    m=video 0 RTP/AVP 96
    c=IN IP4 0.0.0.0
    b=AS:5000
    a=recvonly
    a=x-dimensions:1920,1080
    a=control:\(base)/trackID=1\(query)

    """
    // Source for H.265: EasyDarwin capture, "a=rtpmap:96 H265/90000" with no fmtp line at all
    s += codec == .h264 ? "a=rtpmap:96 H264/90000\na=fmtp:96 profile-level-id=420029; packetization-mode=1; sprop-parameter-sets={sprop}\n" : "a=rtpmap:96 H265/90000\n"
    if audio {
        s += "m=audio 0 RTP/AVP 0\nc=IN IP4 0.0.0.0\nb=AS:50\na=recvonly\na=control:\(base)/trackID=2\(query)\na=rtpmap:0 PCMU/8000\n"
    }
    s += """
    m=application 0 RTP/AVP 107
    c=IN IP4 0.0.0.0
    b=AS:50
    a=recvonly
    a=control:\(base)/trackID=3\(query)
    a=rtpmap:107 vnd.onvif.metadata/90000
    a=Media_header:MEDIAINFO=494D4B48010100000400010000000000000000000000000000000000000000000000000000000000;
    a=appversion:1.0

    """
    return s
}

func hikStream(_ key: String, channel: Int, codec: FakeCodec, quality: FakeQuality, audio: Bool, profile: String?) -> RTSPBehaviour.Stream {
    let path = "/Streaming/Channels/\(channel)"
    let query = profile.map { "?transportmode=unicast&profile=\($0)" } ?? ""
    let base = "rtsp://{host}:{port}\(path)"
    return .init(key: key, path: path + query, codec: codec, quality: quality, audio: audio ? .pcmu : .none, audioPayload: 0,
                 contentBase: base + "/", sdp: hikSDP(path: path, query: query, codec: codec, audio: audio),
                 video: .init(control: "\(base)/trackID=1\(query)"), audioTrack: audio ? .init(control: "\(base)/trackID=2\(query)") : nil)
}

func hikRTSP(_ streams: [RTSPBehaviour.Stream], realm: String = "IP Camera(C2875)") -> RTSPBehaviour {
    var r = RTSPBehaviour(streams: streams)
    // Source: EasyDarwin capture (Digest first, then Basic; no qop, no algorithm, stale quoted upper-case)
    r.challenges = ["Digest realm=\"{realm}\", nonce=\"{nonce}\", stale=\"FALSE\"", "Basic realm=\"{realm}\""]
    r.realm = realm
    r.accepts = [.md5, .basic]
    r.dateHeader = "Date:  {date}"                                     // two spaces, as captured
    r.sessionHeader = "Session:        {session};timeout=60"           // padded, as captured
    r.transportReply = "Transport: RTP/AVP/TCP;unicast;interleaved={interleaved};ssrc=4c5719fe;mode=\"play\""
    r.playHeaders = ["RTP-Info: url={url};seq=24104;rtptime=1270711678"]
    return r
}

private let hikFacts: [Fact] = [
    .s("RTSP 401: Digest then Basic, no qop/algorithm, stale=\"FALSE\", realm form", src.hikEasyDarwin),
    .s("RTSP DESCRIBE: Content-Base with trailing slash, absolute controls, query after trackID, metadata track", src.hikDescribe),
    .s("RTSP audio section (PCMU, static payload 0)", src.hikVendorDoc),
    .s("RTSP H.265 SDP has no fmtp line", src.hikEasyDarwin),
    .s("RTSP SETUP/PLAY reply headers (padded Session, mode=\"play\", Date with two spaces)", src.hikNote),
    .s("RTSP paths /Streaming/Channels/101 and 102", "https://us-legacy.hikvision.com/sites/default/files/tb/tb_rtsp_and_http_urls_120915us.pdf"),
    .s("ONVIF port 80, /onvif/device_service, /onvif/Media, /onvif/PTZ; XAddr without port", src.hikOnvif + "core/GetServices.Response.xml"),
    .s("ONVIF env: prefix; tokens Profile_1/mainStream, Profile_2/subStream, VideoSource_1", src.hikOnvif + "media/GetProfiles.Response.xml"),
    .s("ONVIF GetStreamUri form with transportmode and profile", src.hikOnvif + "media/GetStreamUri.Response.xml"),
    .s("ONVIF Manufacturer HIKVISION", src.hikOnvif + "core/GetDeviceInformation.Response.xml"),
    .s("ONVIF login failure is HTTP 401 with an HTML body", src.hik401),
    .s("ONVIF login setting \"Digest&ws-username token\"", src.hikEnable),
    .a("Either login (web Digest or WS token) is accepted when both are enabled", "the setting's name suggests it; no capture found"),
    .a("GetSystemDateAndTime open, GetDeviceInformation needs login", "ONVIF core spec default; no capture found"),
    .a("Audio control written in the absolute form of the video track", "audio and ONVIF-URL captures are from different units"),
]

let hikvisionIPC: BrandProfile = {
    var o = OnvifBehaviour(nominalPort: 80, mediaPath: "/onvif/Media", manufacturer: "HIKVISION", model: "DS-2CD2T32-I3", streams: [
        .init(token: "Profile_1", name: "mainStream", sourceToken: "VideoSource_1", reportedEncoding: "H264", width: 1920, height: 1080, fps: 25, rtspKey: "main",
              uri: "rtsp://{host}:{port}/Streaming/Channels/101?transportmode=unicast&profile=Profile_1", audioEncoding: "G711"),
        .init(token: "Profile_2", name: "subStream", sourceToken: "VideoSource_1", reportedEncoding: "H264", width: 640, height: 480, fps: 25, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/Streaming/Channels/102?transportmode=unicast&profile=Profile_2", audioEncoding: "G711"),
    ])
    o.envelopePrefix = "env"; o.auth = .either; o.failure = .http401
    let r = hikRTSP([
        hikStream("main", channel: 101, codec: .h264, quality: .main, audio: true, profile: "Profile_1"),
        hikStream("sub", channel: 102, codec: .h264, quality: .sub, audio: true, profile: "Profile_2"),
        hikStream("main-plain", channel: 101, codec: .h264, quality: .main, audio: true, profile: nil),
        hikStream("sub-plain", channel: 102, codec: .h264, quality: .sub, audio: true, profile: nil),
    ])
    return BrandProfile(id: "hikvision", name: "Hikvision (fixed camera, H.264)", discoveryBrand: "Hikvision", onvif: o, rtsp: r, vendorPorts: [8000], facts: hikFacts)
}()

/// The preset list of a DS-2DF7276: 255 slots, user views named, most slots empty elements, special functions named.
/// Source: hawkeye64/onvif-nvt `ptz/GetPresets.Response.xml`. "Gate" at slot 50 is this suite's addition, to see
/// whether a view somebody saved beyond the first few dozen slots survives.
let hikPresets: [OnvifBehaviour.Preset] = (1...255).map { i in
    let named: [Int: String] = [1: "Front door", 2: "Driveway", 33: "Auto-flip", 34: "Back to origin", 35: "Call patrol 1", 39: "Day mode", 50: "Gate", 105: "Call patrol 8"]
    return .init(token: "\(i)", name: named[i])
}

let hikvisionPTZ: BrandProfile = {
    var o = OnvifBehaviour(nominalPort: 80, mediaPath: "/onvif/Media", manufacturer: "HIKVISION", model: "DS-2DF7276-AEL", streams: [
        // the stream is H.265; ONVIF's older media service has no word for it
        .init(token: "Profile_1", name: "mainStream", sourceToken: "VideoSource_1", reportedEncoding: "H264", width: 1920, height: 1080, fps: 25, rtspKey: "main",
              uri: "rtsp://{host}:{port}/Streaming/Channels/101?transportmode=unicast&profile=Profile_1", ptz: true),
        .init(token: "Profile_2", name: "subStream", sourceToken: "VideoSource_1", reportedEncoding: "H264", width: 704, height: 576, fps: 25, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/Streaming/Channels/102?transportmode=unicast&profile=Profile_2", ptz: true),
    ])
    o.envelopePrefix = "env"; o.ptzPath = "/onvif/PTZ"
    o.auth = .wsUsernameToken                       // this firmware advertises UsernameToken="true" HttpDigest="false"
    o.clockSkew = -3600; o.maxTokenAge = 60         // an hour out (daylight saving), a common cause of refused logins
    o.presets = hikPresets
    let r = hikRTSP([
        hikStream("main", channel: 101, codec: .h265, quality: .main, audio: false, profile: "Profile_1"),
        hikStream("sub", channel: 102, codec: .h264, quality: .sub, audio: false, profile: "Profile_2"),
        hikStream("main-plain", channel: 101, codec: .h265, quality: .main, audio: false, profile: nil),
        hikStream("sub-plain", channel: 102, codec: .h264, quality: .sub, audio: false, profile: nil),
    ], realm: "2857bec6e836")
    return BrandProfile(id: "hikvision-ptz", name: "Hikvision (PTZ dome, H.265 main)", discoveryBrand: "Hikvision", onvif: o, rtsp: r, vendorPorts: [8000], facts: hikFacts + [
        .s("PTZ: PTZConfiguration in profiles, /onvif/PTZ, 255 preset slots mostly unnamed", src.hikOnvif + "ptz/GetPresets.Response.xml"),
        .s("Firmware V5.1.6 advertises UsernameToken only", src.hikOnvif + "core/GetServices.Response.xml"),
        .s("Refused logins caused by the camera's clock or daylight-saving setting", src.hik401),
        .a("Token refused when stamped more than 60 s from the camera's clock", "tolerance not published"),
        .a("H.265 main stream reported as H264 by the older media service", "the older service has no H265 value; no capture of what Hikvision writes"),
    ])
}()

let hikvisionNVR: BrandProfile = {
    func ch(_ n: Int) -> [OnvifBehaviour.Stream] { [
        .init(token: "Profile_\(n)01", name: "mainStream", sourceToken: "VideoSource_\(n)", reportedEncoding: "H264", width: 1920, height: 1080, fps: 25, rtspKey: "ch\(n)-main",
              uri: "rtsp://{host}:{port}/Streaming/Channels/\(n)01?transportmode=unicast&profile=Profile_\(n)01"),
        .init(token: "Profile_\(n)02", name: "subStream", sourceToken: "VideoSource_\(n)", reportedEncoding: "H264", width: 704, height: 576, fps: 25, rtspKey: "ch\(n)-sub",
              uri: "rtsp://{host}:{port}/Streaming/Channels/\(n)02?transportmode=unicast&profile=Profile_\(n)02"),
    ] }
    var o = OnvifBehaviour(nominalPort: 80, mediaPath: "/onvif/Media", manufacturer: "HIKVISION", model: "DS-7608NI-K2", streams: ch(1) + ch(2) + ch(3))
    o.envelopePrefix = "env"; o.auth = .either; o.failure = .http401
    var streams = [RTSPBehaviour.Stream]()
    for n in 1...3 {
        streams.append(hikStream(n == 1 ? "main" : "ch\(n)-main", channel: n * 100 + 1, codec: n == 2 ? .h265 : .h264, quality: .main, audio: false, profile: "Profile_\(n)01"))
        streams.append(hikStream(n == 1 ? "sub" : "ch\(n)-sub", channel: n * 100 + 2, codec: .h264, quality: .sub, audio: false, profile: "Profile_\(n)02"))
    }
    o.streams[0].rtspKey = "main"; o.streams[1].rtspKey = "sub"
    return BrandProfile(id: "hikvision-nvr", name: "Hikvision recorder (3 channels)", discoveryBrand: "Hikvision", onvif: o, rtsp: hikRTSP(streams), vendorPorts: [8000], facts: hikFacts + [
        .s("Recorder profile tokens of the form Profile_101", src.hikNVR),
        .a("One VideoSource token per channel (VideoSource_1, _2, ...)", "no capture of a recorder's GetProfiles found"),
    ])
}()

// MARK: Dahua

/// Source: rinetd capture (H.264 + PCMA, plain URL) and IPCamKit `dahua_describe_h264_aac_onvif.txt` /
/// `dahua_describe_h265_pcma.txt`. Relative controls, Content-Base = request URL + "/", metadata only with proto=Onvif.
func dahuaSDP(codec: FakeCodec, audio: FakeAudio, onvif: Bool) -> String {
    var s = """
    v=0
    o=- 2251938252 2251938252 IN IP4 0.0.0.0
    s=Media Server
    c=IN IP4 0.0.0.0
    t=0 0
    a=control:*
    a=packetization-supported:DH
    a=rtppayload-supported:DH
    a=range:npt=now-

    """
    if codec == .h264 {
        s += "m=video 0 RTP/AVP 96\na=control:trackID=0\na=framerate:25.000000\na=rtpmap:96 H264/90000\na=fmtp:96 packetization-mode=1;profile-level-id=64001F;sprop-parameter-sets={sprop}\na=recvonly\n"
    } else {
        s += "m=video 0 RTP/AVP 98\na=control:trackID=0\na=framerate:12.000000\na=rtpmap:98 H265/90000\na=fmtp:98 profile-id=1;sprop-sps={sps};sprop-pps={pps};sprop-vps={vps}\na=recvonly\n"
    }
    switch audio {
    case .pcma: s += "m=audio 0 RTP/AVP 8\na=control:trackID=1\na=rtpmap:8 PCMA/8000\na=recvonly\n"
    case .aac: s += "m=audio 0 RTP/AVP 97\na=control:trackID=1\na=rtpmap:97 MPEG4-GENERIC/48000\na=fmtp:97 streamtype=5;profile-level-id=1;mode=AAC-hbr;sizelength=13;indexlength=3;indexdeltalength=3;config=1188\na=recvonly\n"
    default: break
    }
    if onvif { s += "m=application 0 RTP/AVP 107\na=control:trackID=4\na=rtpmap:107 vnd.onvif.metadata/90000\na=recvonly\n" }
    return s
}

func dahuaStream(_ key: String, subtype: Int, channel: Int = 1, codec: FakeCodec, quality: FakeQuality, audio: FakeAudio, onvif: Bool) -> RTSPBehaviour.Stream {
    .init(key: key, path: "/cam/realmonitor?channel=\(channel)&subtype=\(subtype)" + (onvif ? "&unicast=true&proto=Onvif" : ""), codec: codec, quality: quality,
          videoPayload: codec == .h264 ? 96 : 98, audio: audio, audioPayload: audio == .pcma ? 8 : 97, contentBase: "{url}/",
          sdp: dahuaSDP(codec: codec, audio: audio, onvif: onvif), video: .init(control: "trackID=0"), audioTrack: audio == .none ? nil : .init(control: "trackID=1"))
}

func dahuaRTSP(realm: String) -> RTSPBehaviour {
    var r = RTSPBehaviour(streams: [
        dahuaStream("main", subtype: 0, codec: .h265, quality: .main, audio: .pcma, onvif: true),
        dahuaStream("sub", subtype: 1, codec: .h264, quality: .sub, audio: .aac, onvif: true),
        dahuaStream("main-plain", subtype: 0, codec: .h265, quality: .main, audio: .pcma, onvif: false),
        dahuaStream("sub-plain", subtype: 1, codec: .h264, quality: .sub, audio: .aac, onvif: false),
    ])
    r.challenges = ["Digest realm=\"{realm}\", nonce=\"{nonce}\""]      // Source: rinetd capture; no qop, no Basic
    r.realm = realm
    r.optionsNeedsLogin = true                                          // the captured camera answers 401 to OPTIONS too
    r.server = "Rtsp Server/3.0"
    r.publicMethods = "OPTIONS, DESCRIBE, ANNOUNCE, SETUP, PLAY, RECORD, PAUSE, TEARDOWN, SET_PARAMETER, GET_PARAMETER"
    r.transportReply = "Transport: RTP/AVP/TCP;unicast;interleaved={interleaved};ssrc=30A98EE7\r\nx-Dynamic-Rate: 1"
    r.playHeaders = ["Range: npt=0.000000-", "RTP-Info: url=trackID=0;seq=47121;rtptime=3475222385,url=trackID=1;seq=45186;rtptime=2234446919"]
    return r
}

func dahuaOnvif(manufacturer: String, model: String, ptz: Bool = false) -> OnvifBehaviour {
    var o = OnvifBehaviour(nominalPort: 80, mediaPath: "/onvif/media_service", manufacturer: manufacturer, model: model, streams: [
        .init(token: "MediaProfile000", name: "MediaProfile_Channel1_MainStream", sourceToken: "000", reportedEncoding: "H264", width: 2048, height: 1536, fps: 25, rtspKey: "main",
              uri: "rtsp://{host}:{port}/cam/realmonitor?channel=1&subtype=0&unicast=true&proto=Onvif", ptz: ptz),
        .init(token: "MediaProfile001", name: "MediaProfile_Channel1_SubStream1", sourceToken: "000", reportedEncoding: "H264", width: 704, height: 576, fps: 25, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/cam/realmonitor?channel=1&subtype=1&unicast=true&proto=Onvif", ptz: ptz),
    ])
    o.envelopePrefix = "s"
    o.xmlDeclaration = "<?xml version=\"1.0\" encoding=\"utf-8\" standalone=\"yes\" ?>"
    if ptz { o.ptzPath = "/onvif/ptz_service" }
    return o
}

private let dahuaFacts: [Fact] = [
    .s("RTSP 401: one Digest line, no qop, realm \"Login to <serial>\"; OPTIONS also needs the login", src.dahuaRTSP),
    .s("RTSP DESCRIBE: Content-Base = URL + \"/\" after the query, a=control:*, relative trackID=0/1", src.dahuaRTSP),
    .s("RTSP H.264 + AAC + metadata SDP for the proto=Onvif URL", src.dahuaKit + "dahua_describe_h264_aac_onvif.txt"),
    .s("RTSP H.265 SDP: payload 98, sprop-sps, sprop-pps, sprop-vps in that order", src.dahuaKit + "dahua_describe_h265_pcma.txt"),
    .s("RTSP SETUP/PLAY reply headers; Server: Rtsp Server/3.0", src.dahuaKit + "dahua_setup.txt"),
    .s("ONVIF port 80, /onvif/media_service, s: prefix, XML declaration, Connection: close with Content-Length", src.dahuaOnvif),
    .s("ONVIF tokens MediaProfile000/001, names, SourceToken 000, GetStreamUri form", src.dahuaOnvif),
    .s("ONVIF accepts a WS-Security UsernameToken digest", src.dahuaOnvif),
    .a("Login failure is a SOAP fault ter:NotAuthorized on HTTP 400", "no verbatim capture found"),
    .a("H.265 main stream reported as H264 by the older media service", "no capture found"),
]

let dahuaIPC = BrandProfile(id: "dahua", name: "Dahua (fixed camera, H.265 main + H.264 sub)", discoveryBrand: "Dahua",
                            onvif: dahuaOnvif(manufacturer: "Dahua", model: "IPC-HFW2228M-I1-V2"), rtsp: dahuaRTSP(realm: "Login to 2L066D7PAG00031"),
                            vendorPorts: [37777], facts: dahuaFacts + [.s("Scopes name/Dahua, hardware/IPC-HFW2228M-I1-V2", src.dahuaScopes)])

let dahuaPTZ: BrandProfile = {
    var o = dahuaOnvif(manufacturer: "Dahua", model: "SD49225XA-HNR", ptz: true)
    // 255 slots named Preset001...: the pattern CamKit's own comment describes for "other firmware"
    o.presets = [.init(token: "1", name: "Entrance"), .init(token: "2", name: "Car park")]
    return BrandProfile(id: "dahua-ptz", name: "Dahua (PTZ, assumed layout)", discoveryBrand: "Dahua", onvif: o, rtsp: dahuaRTSP(realm: "Login to 6G0A1B2PAZ00001"), vendorPorts: [37777],
                        facts: dahuaFacts + [.a("PTZ service at /onvif/ptz_service, PTZConfiguration in both profiles", "no Dahua PTZ capture found"),
                                             .a("Two named presets", "no Dahua GetPresets capture found")])
}()

func dahuaOEM(_ id: String, _ name: String, brand: String, manufacturer: String, model: String, realm: String, extra: [Fact]) -> BrandProfile {
    var p = BrandProfile(id: id, name: name, discoveryBrand: brand, onvif: dahuaOnvif(manufacturer: manufacturer, model: model), rtsp: dahuaRTSP(realm: realm),
                         vendorPorts: [37777], facts: extra + [.a("Otherwise behaves as the Dahua profile (same firmware family)", "OEM relationship; not captured for this label")])
    p.oemOf = "dahua"
    return p
}

let amcrest = dahuaOEM("amcrest", "Amcrest (Dahua OEM)", brand: "Amcrest", manufacturer: "Amcrest", model: "IP8M-T2499E", realm: "Login to Amcrest", extra: [
    .s("RTSP realm \"Login to Amcrest\", Digest only", src.amcrest),
    .s("Paths /cam/realmonitor?channel=1&subtype=0|1", src.amcrest),
])
let lorex = dahuaOEM("lorex", "Lorex (Dahua OEM)", brand: "Lorex", manufacturer: "Lorex", model: "E841CA", realm: "Login to ND0123456789", extra: [])
let imou = dahuaOEM("imou", "Imou (Dahua consumer line)", brand: "Imou", manufacturer: "Imou", model: "IPC-F42FEP", realm: "Login to 7A0B1C2PAZ00002", extra: [])

// MARK: Reolink

/// Source: retina `reolink_describe.txt` (LIVE555-based server; H.264 + AAC 16 kHz).
func reolinkSDP(name: String, codec: FakeCodec) -> String {
    let video = codec == .h264
        ? "a=rtpmap:96 H264/90000\na=range:npt=0-\na=fmtp:96 packetization-mode=1;profile-level-id=640033;sprop-parameter-sets={sprop}"
        : "a=rtpmap:96 H265/90000\na=range:npt=0-\na=fmtp:96 sprop-vps={vps};sprop-sps={sps};sprop-pps={pps}"        // assumed: LIVE555's usual H.265 form
    return """
    v=0
    o=- 1619813458434609 1 IN IP4 {host}
    s=Session streamed by "preview"
    i=\(name)
    t=0 0
    a=tool:LIVE555 Streaming Media v2013.04.08
    a=type:broadcast
    a=control:*
    a=range:npt=0-
    a=x-qt-text-nam:Session streamed by "preview"
    a=x-qt-text-inf:\(name)
    m=video 0 RTP/AVP 96
    c=IN IP4 0.0.0.0
    b=AS:500
    \(video)
    a=control:trackID=1
    m=audio 0 RTP/AVP 97
    c=IN IP4 0.0.0.0
    b=AS:256
    a=rtpmap:97 MPEG4-GENERIC/16000
    a=fmtp:97 streamtype=5;profile-level-id=15;mode=AAC-hbr;sizelength=13;indexlength=3;indexdeltalength=3;config=1408; profile=1;
    a=control:trackID=2

    """
}

func reolinkStream(_ key: String, path: String, name: String, codec: FakeCodec, quality: FakeQuality, aliases: [String] = []) -> RTSPBehaviour.Stream {
    .init(key: key, path: path, aliases: aliases, codec: codec, quality: quality, audio: .aac, audioPayload: 97,
          contentBase: path == "/" ? "{url}" : "{url}/", sdp: reolinkSDP(name: name, codec: codec), video: .init(control: "trackID=1"), audioTrack: .init(control: "trackID=2"))
}

func reolinkRTSP(_ streams: [RTSPBehaviour.Stream]) -> RTSPBehaviour {
    var r = RTSPBehaviour(streams: streams)
    r.challenges = ["Digest realm=\"{realm}\", nonce=\"{nonce}\""]
    r.realm = "BC Streaming Media"
    r.dateHeader = "Date: {date}"
    r.sessionHeader = "Session: {session}"                               // no timeout in the capture
    r.transportReply = "Transport: RTP/AVP/TCP;unicast;destination=127.0.0.1;source=127.0.0.1;interleaved={interleaved}"
    r.playHeaders = ["Server: Rtsp Server/2.0", "Range: npt=0.000-", "RTP-Info: url=trackID=1;seq=16852;rtptime=1070938629;ssrc=dcc4a0d8,url=trackID=2;seq=39409;rtptime=3075976528;ssrc=9fc9fff8"]
    r.rtcpBeforePlayReply = true
    return r
}

private let reolinkFacts: [Fact] = [
    .s("RTSP DESCRIBE/SETUP/PLAY replies: LIVE555 SDP, a=control:*, trackID=1/2, AAC 16 kHz, Session without timeout", src.reolinkRetina),
    .s("RTSP realm \"BC Streaming Media\"; an RTCP report can arrive before the PLAY reply", src.reolinkPond),
    .s("ONVIF port 8000, /onvif/media_service, /onvif/ptz_service, SOAP-ENV prefix, tokens 000/001, names, Manufacturer REOLINK", src.reolinkOnvif),
    .s("ONVIF GetStreamUri values (Preview_01_main / h264Preview_01_sub / bare root)", src.reolinkOnvif),
    .s("PTZConfiguration in every profile of the pan-tilt models; GetPresets short or empty", src.reolinkOnvif),
    .a("Exact 401 line (whether Basic is offered too, nonce format)", "only a synthetic line found"),
    .a("Login failure is a SOAP fault ter:NotAuthorized on HTTP 400", "no capture found"),
]

/// Modelled on the E1 Zoom capture: H.264, and GetStreamUri gives the bare root "rtsp://ip:554/" for the main profile.
let reolink: BrandProfile = {
    var o = OnvifBehaviour(nominalPort: 8000, mediaPath: "/onvif/media_service", manufacturer: "REOLINK", model: "E1 Zoom", streams: [
        .init(token: "000", name: "Profile000_MainStream", sourceToken: "000", reportedEncoding: "H264", width: 2560, height: 1920, fps: 20, rtspKey: "main-root",
              uri: "rtsp://{host}:{port}/", ptz: true, audioEncoding: "AAC"),
        .init(token: "001", name: "Profile001_SubStream", sourceToken: "000", reportedEncoding: "H264", width: 640, height: 480, fps: 15, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/h264Preview_01_sub", ptz: true, audioEncoding: "AAC"),
    ])
    o.ptzPath = "/onvif/ptz_service"
    o.presets = []                                                        // the E1 Zoom capture returned none
    let r = reolinkRTSP([
        reolinkStream("main", path: "/h264Preview_01_main", name: "h264Preview_01_main", codec: .h264, quality: .main, aliases: ["/Preview_01_main"]),
        reolinkStream("sub", path: "/h264Preview_01_sub", name: "h264Preview_01_sub", codec: .h264, quality: .sub, aliases: ["/Preview_01_sub"]),
        reolinkStream("main-root", path: "/", name: "h264Preview_01_main", codec: .h264, quality: .main),
    ])
    return BrandProfile(id: "reolink", name: "Reolink (E1 Zoom style, H.264)", discoveryBrand: "Reolink", onvif: o, rtsp: r, vendorPorts: [9000], facts: reolinkFacts + [
        .a("The bare root address plays the main stream", "the camera returns it for the main profile; what it serves there was not captured"),
    ])
}()

/// Modelled on the TrackMix capture: a 4K main stream that ONVIF calls H264 while users report H.265 over RTSP.
let reolink4K: BrandProfile = {
    var o = OnvifBehaviour(nominalPort: 8000, mediaPath: "/onvif/media_service", manufacturer: "REOLINK", model: "Reolink TrackMix WiFi", streams: [
        .init(token: "000", name: "Profile000_MainStream", sourceToken: "000", reportedEncoding: "H264", width: 3840, height: 2160, fps: 20, rtspKey: "main",
              uri: "rtsp://{host}:{port}/Preview_01_main", ptz: true, audioEncoding: "AAC"),
        .init(token: "001", name: "Profile001_SubStream", sourceToken: "000", reportedEncoding: "H264", width: 896, height: 512, fps: 15, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/Preview_01_sub", ptz: true, audioEncoding: "AAC"),
    ])
    o.ptzPath = "/onvif/ptz_service"
    o.presets = [.init(token: "000", name: "Driveway")]
    let r = reolinkRTSP([
        reolinkStream("main", path: "/Preview_01_main", name: "Preview_01_main", codec: .h265, quality: .main, aliases: ["/h265Preview_01_main"]),
        reolinkStream("sub", path: "/Preview_01_sub", name: "Preview_01_sub", codec: .h264, quality: .sub, aliases: ["/h264Preview_01_sub"]),
    ])
    return BrandProfile(id: "reolink-4k", name: "Reolink (TrackMix style, H.265 main)", discoveryBrand: "Reolink", onvif: o, rtsp: r, vendorPorts: [9000], facts: reolinkFacts + [
        .s("4K main profile reported as H264 by ONVIF", src.reolinkOnvif),
        .a("The 4K main stream is H.265 over RTSP, with LIVE555's usual H.265 fmtp", "user reports only; no SDP capture found"),
        .a("/h264Preview_01_main does not exist on an H.265-only main stream", "not documented either way"),
    ])
}()

// MARK: TP-Link Tapo

/// Source: AFK-surf capture of a TL-IPC45AW (the same server family as Tapo): Basic listed before Digest, no
/// session-level control, a third media line that is not valid SDP. The H.265 fmtp is retina's `tplink_sdp.txt`.
func tapoSDP(codec: FakeCodec) -> String {
    let video = codec == .h264
        ? "a=rtpmap:96 H264/90000\na=fmtp:96 packetization-mode=1; profile-level-id=64001E; sprop-parameter-sets={sprop}"
        : "a=rtpmap:96 H265/90000\na=fmtp:96 profile-space=0;profile-id=1;tier-flag=0;level-id=150;interop-constraints=000000000000;sprop-vps={vps};sprop-sps={sps};sprop-pps={pps}"
    return """
    v=0
    o=- 14665860 31787219 1 IN IP4 {host}
    s=Session streamed by "TP-LINK RTSP Server"
    t=0 0
    m=video 0 RTP/AVP 96
    c=IN IP4 0.0.0.0
    b=AS:4096
    a=range:npt=0-
    a=control:track1
    \(video)
    m=audio 0 RTP/AVP 8
    a=rtpmap:8 PCMA/8000
    a=control:track2
    m=application/TP-LINK 0 RTP/AVP smart/1/90000
    a=rtpmap:95 TP-LINK/90000
    a=control:track3

    """
}

let tapo: BrandProfile = {
    var o = OnvifBehaviour(nominalPort: 2020, mediaPath: "/onvif/media_service", manufacturer: "TP-Link", model: "C210", streams: [
        .init(token: "profile_1", name: "mainStream", sourceToken: "raw_vs1", reportedEncoding: "H264", width: 2304, height: 1296, fps: 15, rtspKey: "main",
              uri: "rtsp://{host}:{port}/stream1", ptz: true, audioEncoding: "G711"),
        .init(token: "profile_2", name: "minorStream", sourceToken: "raw_vs1", reportedEncoding: "H264", width: 640, height: 360, fps: 15, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/stream2", ptz: true, audioEncoding: "G711"),
    ])
    o.ptzPath = "/onvif/ptz_service"
    o.xaddrHasPort = true
    o.failure = .soapFault(status: 400, subcode: "ter:NotAuthorized", reason: "Authority failure")
    o.presets = [.init(token: "1", name: "Viewpoint 1")]
    func st(_ key: String, _ path: String, _ q: FakeQuality) -> RTSPBehaviour.Stream {
        .init(key: key, path: path, codec: .h264, quality: q, audio: .pcma, audioPayload: 8, contentBase: "{url}/", sdp: tapoSDP(codec: .h264),
              video: .init(control: "track1"), audioTrack: .init(control: "track2"))
    }
    var r = RTSPBehaviour(streams: [st("main", "/stream1", .main), st("sub", "/stream2", .sub)])
    r.challenges = ["Basic realm=\"{realm}\"", "Digest realm=\"{realm}\", nonce=\"{nonce}\""]
    r.realm = "TP-LINK IP-Camera"
    r.accepts = [.md5, .basic]
    r.dateHeader = "Date: {date}"
    r.sessionHeader = "Session: {session};timeout=15"
    r.playHeaders = ["RTP-Info: url={url}/track1;seq=1;rtptime=0"]
    return BrandProfile(id: "tapo", name: "TP-Link Tapo (C210 style)", discoveryBrand: "TP-Link", onvif: o, rtsp: r, vendorPorts: [8443], facts: [
        .s("RTSP 401: Basic first, then Digest without qop; realm \"TP-LINK IP-Camera\"", src.tapoRTSP),
        .s("RTSP DESCRIBE: Content-Base with slash, track1/track2, PCMA, malformed m=application/TP-LINK line, Session timeout=15", src.tapoRTSP),
        .s("ONVIF port 2020, RTSP 554, /stream1 and /stream2, separate camera account", src.tapoFAQ),
        .s("ONVIF fault text \"Authority failure\" with ter:NotAuthorized; SOAP-ENV prefix; clock question open", src.tapoOnvif),
        .s("ONVIF tokens profile_1/mainStream, profile_2/minorStream", src.tapoOnvif),
        .a("Media at /onvif/media_service and PTZ at /onvif/ptz_service", "from a third-party test fixture said to follow captured Tapo answers, not a capture itself"),
        .a("HTTP status 400 for the login fault", "status not captured"),
        .a("PTZConfiguration in both profiles and one saved preset", "C210 is a pan-tilt model; no GetPresets capture found"),
        .a("The C210 answers like the TL-IPC45AW capture", "same RTSP server family; not captured from a Tapo-branded unit"),
    ])
}()

// MARK: Uniview

/// Source: haydenbr capture of an IPC6424SR-X25-VF (`rtsp_over_http.txt`): Content-Base without a trailing slash,
/// absolute controls ending /video and /metadata, payload 105, no t= line, no session-level control.
func unvSDP(codec: FakeCodec, audio: Bool) -> String {
    let video = codec == .h264
        ? "a=rtpmap:105 H264/90000\na=fmtp:105 profile-level-id=640028; packetization-mode=1; sprop-parameter-sets={sprop}"
        : "a=rtpmap:105 H265/90000"
    return """
    v=0
    o=- 1001 1 IN IP4 {host}
    s=VCP IPC Realtime stream
    m=video 0 RTP/AVP 105
    c=IN IP4 {host}
    a=control:{url}/video
    \(video)
    a=recvonly
    \(audio ? "m=audio 0 RTP/AVP 0\nc=IN IP4 {host}\na=control:{url}/audio\na=rtpmap:0 PCMU/8000\na=recvonly\n" : "")m=application 0 RTP/AVP 107
    c=IN IP4 {host}
    a=control:{url}/metadata
    a=rtpmap:107 vnd.onvif.metadata/90000
    a=fmtp:107 DecoderTag=h3c-v3 RTCP=0
    a=recvonly

    """
}

let uniview: BrandProfile = {
    var o = OnvifBehaviour(nominalPort: 80, mediaPath: "/onvif/media", manufacturer: "NONE", model: "IPC6424SR-X25-VF", streams: [
        .init(token: "media_profile1", name: "media_profile1", sourceToken: "video_source", reportedEncoding: "H264", width: 1920, height: 1080, fps: 30, rtspKey: "main",
              uri: "rtsp://{host}:{port}/media/video1", ptz: true, audioEncoding: "G711"),
        .init(token: "media_profile2", name: "media_profile2", sourceToken: "video_source", reportedEncoding: "H264", width: 720, height: 576, fps: 25, rtspKey: "sub",
              uri: "rtsp://{host}:{port}/media/video2", ptz: true, audioEncoding: "G711"),
    ])
    o.ptzPath = "/onvif/ptz"; o.xaddrHasPort = true
    o.presets = [.init(token: "1", name: "Gate"), .init(token: "2", name: "Yard")]
    func st(_ key: String, _ path: String, _ q: FakeQuality) -> RTSPBehaviour.Stream {
        .init(key: key, path: path, codec: .h264, quality: q, videoPayload: 105, audio: .pcmu, audioPayload: 0, contentBase: "{url}", sdp: unvSDP(codec: .h264, audio: true),
              video: .init(control: "{url}/video"), audioTrack: .init(control: "{url}/audio"))
    }
    var r = RTSPBehaviour(streams: [st("main", "/media/video1", .main), st("sub", "/media/video2", .sub)])
    r.challenges = ["Digest realm=\"{realm}\",nonce=\"{nonce}\", stale=\"FALSE\""]
    r.realm = "e4f14c8b7146"
    r.publicMethods = "OPTIONS,DESCRIBE,SETUP,PLAY,PAUSE,TEARDOWN,ANNOUNCE,SET_PARAMETER,GET_PARAMETER"
    r.transportReply = "Transport: RTP/AVP/TCP;unicast;interleaved={interleaved};ssrc=2689ed;mode=\"PLAY\""
    r.playHeaders = ["Range: clock=now-"]
    return BrandProfile(id: "uniview", name: "Uniview (PTZ dome)", discoveryBrand: "Uniview", onvif: o, rtsp: r, facts: [
        .s("RTSP 401, DESCRIBE, SETUP and PLAY replies as captured (Content-Base without slash, absolute /video control, payload 105)", src.unv),
        .s("ONVIF port 80 written into XAddr, /onvif/media, /onvif/ptz, SOAP-ENV prefix", src.unv),
        .s("ONVIF Manufacturer \"NONE\", token media_profile1, SourceToken video_source, PTZ configuration, GetStreamUri /media/video1 without a port", src.unv),
        .s("Paths /media/video1 (main), /media/video2 (sub)", src.unvURLs),
        .a("Second profile media_profile2 for the sub stream", "only one profile was captured"),
        .a("Audio track at .../audio as PCMU", "the ONVIF profile lists a PCMU encoder; the RTSP capture had no audio section"),
        .a("Two named presets", "no GetPresets capture found"),
        .a("Login failure is a SOAP fault ter:NotAuthorized on HTTP 400", "no capture found"),
        .a("GetStreamUri carries the fake's port", "the real Uri has none (554 implied); a fake cannot listen on 554"),
    ])
}()
