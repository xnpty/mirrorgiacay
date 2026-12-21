import CoreVideo
import Foundation

/// Application-facing interface to the receiver. One authenticated source per window.
public final class AirPlayInput {
    public enum State {
        case listening
        case localAnnouncement
        case localQuery
        case audio
        case playing
        case pairing(String)
        case connected(model: String, peer: Data)
        case disconnected
        case failed(String)
        case playbackError(String)
    }

    public var onState: ((State) -> Void)?
    public var onAudioHealth: ((String) -> Void)?
    public var onFrame: ((CVPixelBuffer) -> Void)?
    public let advertisedName: String
    private let service = AirPlayReceiverService()
    private let routes = VideoSessionRouter()
    private let audio = AudioPlaybackEngine()
    private let configuration: ReceiverConfiguration
    #if arch(x86_64)
    private var pipeline: IntelVideo?
    #else
    private var pipeline: VideoPipeline?
    #endif
    private var source: UInt64?
    private var active = false
    private var discovery: LANDiscovery?

    public init(tag: String) throws {
        configuration = try ReceiverConfiguration(baseName: "MirrorGiaCay", installationTag: tag)
        advertisedName = configuration.advertisedName
        service.setVideoSink { [weak routes] session, bytes in
            routes?.route(sessionID: session, accessUnit: bytes)
        }
        service.setAudioSink(audio)
        audio.onPlaying = { [weak self] in self?.onState?(.playing) }
        audio.onHealth = { [weak self] in self?.onAudioHealth?($0) }
        audio.onError = { [weak self] reason in
            DispatchQueue.main.async { self?.onState?(.playbackError(reason)) }
        }
        service.onEvent = { [weak self] event in
            guard let self, self.active else { return }
            switch event {
            case .started(let port, let video, let audio):
                if let video, let audio {
                    do {
                        guard let records = ReceiverRecords(name: self.advertisedName, port: port, video: video, audio: audio)
                            else { throw LANDiscovery.Failure.invalidRecord }
                        self.discovery = try LANDiscovery(records: records)
                        self.discovery?.onQuery = { [weak self] in self?.onState?(.localQuery) }
                        self.onState?(.localAnnouncement)
                    } catch {
                        self.stop(synchronous: true)
                        self.onState?(.failed(error.localizedDescription))
                        return
                    }
                }
                self.onState?(.listening)
            case .audio: self.onState?(.audio)
            case .pairing(let pin):
                if self.source == nil { self.onState?(.pairing(pin)) }
            case .connected(let id, let device, let peer):
                if let source = self.source {
                    if source != id {
                        self.audio.endSession(sessionID: id)
                        self.routes.detach(sessionID: id)
                        self.service.disconnect(sessionID: id)
                    }
                    return
                }
                self.source = id
                #if arch(x86_64)
                let pipeline = IntelVideo()
                #else
                let pipeline = VideoPipeline(requireHardwareAcceleration: false)
                #endif
                pipeline.onFrame = { [weak self] frame in
                    if self?.source == id { self?.onFrame?(frame.pixelBuffer) }
                }
                pipeline.onError = { [weak self] message in
                    if self?.source == id { self?.onState?(.playbackError(message)) }
                }
                self.pipeline = pipeline
                self.routes.attach(sessionID: id, sink: pipeline)
                self.onState?(.connected(model: device.model, peer: peer))
            case .disconnected(let id):
                self.audio.endSession(sessionID: id)
                self.routes.detach(sessionID: id)
                guard id == self.source else { return }
                self.source = nil
                self.pipeline?.reset()
                self.pipeline = nil
                self.onState?(.disconnected)
            case .stopped: self.onState?(.disconnected)
            case .failed(let reason):
                // The bridge has already torn down both registrations. Let the
                // user start it again once the Local Network prompt is resolved.
                if self.source == nil { self.active = false }
                self.onState?(.failed(reason))
            }
        }
    }

    public func setMuted(_ value: Bool) { audio.setMuted(value) }
    public func refresh() { discovery?.announce() }
    public func start() {
        guard !active else { return }
        active = true
        service.start(configuration: configuration)
    }
    public func stop(synchronous: Bool = false) {
        guard active else { return }
        active = false
        discovery?.stop()
        discovery = nil
        source = nil
        routes.detachAll()
        pipeline?.reset()
        pipeline = nil
        audio.endAllSessions()
        let receiver = service
        if synchronous { receiver.stopSynchronously() }
        else { DispatchQueue.global(qos: .userInitiated).async { receiver.stopSynchronously() } }
    }
}
