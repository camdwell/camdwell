import Foundation
@testable import CamKit
#if canImport(Darwin)
import Darwin
#endif
#if canImport(VideoToolbox)
import VideoToolbox
import CoreMedia
#endif

/// A loopback port that refuses connections. Stands in for "this camera has no ONVIF": CamKit's attempt is refused at once.
/// (The port is released again at once, so in principle something else could take it; with a few hundred short-lived ports
/// out of sixteen thousand this has not happened.)
final class RefusingPort {
    let port: UInt16
    init() {
        let s = socket(AF_INET, kSockStream, 0)
        var a = sockaddr_in()
        #if canImport(Darwin)
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var bound = sockaddr_in()
        var bl = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &bl) } }
        // Bound but not listening is NOT refused on macOS: the connect then hangs until the caller's timeout (3 s in CamKit), so every
        // "nothing there" probe cost 3 s. Listening once and closing leaves a port that answers a connect with an immediate refusal.
        // On Linux it is the other way about: bound and not listening is refused at once, and a port that was let go is
        // soon handed to someone else (another test's camera, which then answers the probe). So there the port is kept,
        // bound and silent, for as long as this object lives.
        port = UInt16(bigEndian: bound.sin_port)
        #if canImport(Darwin)
        listen(s, 1)
        close(s)
        #else
        held = s
        #endif
    }
    #if !canImport(Darwin)
    private let held: Int32
    deinit { close(held) }
    #endif
}

/// One fake camera: the RTSP server, the ONVIF server when the make has ONVIF, and the addresses to hand CamKit.
final class FakeCamera {
    let profile: BrandProfile
    let rtsp: FakeRTSPServer
    let onvif: FakeOnvifServer?
    private let noOnvif = RefusingPort()

    init(_ p: BrandProfile) {
        profile = p
        let r = FakeRTSPServer(p.rtsp, user: p.user, password: p.password)
        rtsp = r
        onvif = p.onvif.map { FakeOnvifServer($0, user: p.user, password: p.password, rtspPort: r.port) }
    }

    func stop() { rtsp.stop(); onvif?.stop() }
    deinit { stop() }

    var onvifURL: String { onvif?.deviceURL ?? "http://127.0.0.1:\(noOnvif.port)/onvif/device_service" }
    /// The device as a scan would hand it to the login code.
    var device: FoundDevice { FoundDevice(ip: "127.0.0.1", brand: profile.discoveryBrand, onvif: onvifURL, rtspPort: Int(rtsp.port)) }
    /// The same device when the scan did not learn its ONVIF address (only the stream-address guesses are left).
    var deviceWithoutOnvif: FoundDevice {
        FoundDevice(ip: "127.0.0.1", brand: profile.discoveryBrand, onvif: "http://127.0.0.1:\(noOnvif.port)/onvif/device_service", rtspPort: Int(rtsp.port))
    }
    func url(_ key: String) -> String {
        let s = profile.rtsp.streams.first { $0.key == key } ?? profile.rtsp.streams[0]
        return "rtsp://127.0.0.1:\(rtsp.port)\(s.path)"
    }
    func creds(wrong: Bool = false, plain: Bool? = nil) -> Credentials {
        Credentials(user: profile.user, password: wrong ? "wrong-" + randomToken(4) : profile.password, allowPlain: plain ?? profile.needsPlainLogin)
    }
}

/// What came out of one RTSPClient run.
struct Watched {
    var codec: RTSPClient.Codec?
    var sets = [Data]()
    var firstKey: [Data]?
    var frames = 0
    var audioFormat: AudioFormat?
    var audioPackets = 0
    var firstAudio: Data?
    var closed: String?
    var refused = false
    var seconds = 0.0

    var track: VideoTrack? { codec.flatMap { FMP4.track($0, sets) } }
    var gotPicture: Bool { firstKey != nil && !sets.isEmpty }
}

/// Runs CamKit's real RTSP client against `url` until `done` says so, the stream closes, or `timeout` passes.
/// Blocks the calling thread; the client is always stopped before returning.
func watch(_ url: String, _ creds: Credentials?, wantAudio: Bool = true, timeout: Double = 12, until done: @escaping (Watched) -> Bool = { $0.gotPicture }) -> Watched {
    let q = DispatchQueue(label: "fake.watch")
    var w = Watched()
    let c = RTSPClient(url: URL(string: url)!, credentials: creds, queue: q)
    c.wantAudio = wantAudio
    c.onParams = { codec, sets in w.codec = codec; w.sets = sets }
    c.onAU = { nals, key in w.frames += 1; if key, w.firstKey == nil { w.firstKey = nals } }
    c.onAudioFormat = { w.audioFormat = $0 }
    c.onAudio = { d, _ in w.audioPackets += 1; if w.firstAudio == nil { w.firstAudio = d } }
    c.onClose = { w.closed = $0 }
    let started = Date()
    q.sync { c.start() }
    var out = Watched()
    while true {
        q.sync { out = w }
        if out.closed != nil || done(out) || Date().timeIntervalSince(started) > timeout { break }
        usleep(20_000)
    }
    q.sync { out = w; out.refused = c.loginRefused; c.stop() }
    out.seconds = Date().timeIntervalSince(started)
    return out
}

/// Runs blocking work off the test runner's own threads.
func offThread<T>(_ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { k in Thread.detachNewThread { k.resume(returning: work()) } }
}

private let decoderSlots = DispatchSemaphore(value: 12)

/// Hands the first keyframe to the system's video decoder. true = a picture came out, false = refused,
/// nil = no decoder to ask on this machine. This is the strongest "decodable" check available without a screen.
func systemDecodes(_ w: Watched) -> Bool? {
    #if canImport(VideoToolbox)
    // The decoder service stalls for good when about 150 sessions are open at once (the matrix has 130 cases and the brand
    // tests 23, all running together), so only a few are let in at a time.
    decoderSlots.wait()
    defer { decoderSlots.signal() }
    guard let codec = w.codec, let key = w.firstKey, !w.sets.isEmpty else { return false }
    var fmt: CMFormatDescription?
    let sets = w.sets.map { [UInt8]($0) }
    let st: OSStatus = sets.withUnsafeBufferPointers { ptrs, sizes in
        codec == .h264
            ? CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: ptrs.count, parameterSetPointers: ptrs, parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
            : CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: ptrs.count, parameterSetPointers: ptrs, parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fmt)
    }
    guard st == noErr, let fmt else { return false }
    var session: VTDecompressionSession?
    let made = VTDecompressionSessionCreate(allocator: nil, formatDescription: fmt, decoderSpecification: nil, imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session)
    guard made == noErr, let session else { return nil }
    defer { VTDecompressionSessionInvalidate(session) }
    var bytes = [UInt8]()
    for n in key { let l = UInt32(n.count); bytes += [UInt8(l >> 24), UInt8((l >> 16) & 255), UInt8((l >> 8) & 255), UInt8(l & 255)]; bytes += n }
    var block: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                             dataLength: bytes.count, flags: 0, blockBufferOut: &block) == noErr, let block,
          CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) == noErr else { return false }
    var sample: CMSampleBuffer?
    var size = bytes.count
    guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: fmt, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                    sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return false }
    var got = false
    let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { s, _, image, _, _ in
        if s == noErr, image != nil { got = true }
    }
    VTDecompressionSessionWaitForAsynchronousFrames(session)
    return status == noErr && got
    #else
    return nil
    #endif
}

private extension Array where Element == [UInt8] {
    /// Pointers to each inner array, valid for the length of the call.
    func withUnsafeBufferPointers<R>(_ body: ([UnsafePointer<UInt8>], [Int]) -> R) -> R {
        let copies = map { a -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: Swift.max(a.count, 1))
            p.initialize(from: a, count: a.count)
            return p
        }
        defer { copies.forEach { $0.deallocate() } }
        return body(copies.map { UnsafePointer($0) }, map { $0.count })
    }
}
