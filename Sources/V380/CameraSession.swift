import Foundation

/// White light / floodlight mode.
public enum CameraLight { case on, off, auto }

/// Pan/tilt direction for cameras with motors.
public enum PTZDirection { case left, right, up, down }

public struct PlaybackInfo {
    public var width: Int
    public var height: Int
}

/// Microphone audio to the camera's speaker. 8 kHz mono, sent in fixed-size blocks.
public protocol TalkChannel: AnyObject {
    /// Samples per `send` call.
    var samplesPerBlock: Int { get }
    /// Sends one block of `samplesPerBlock` samples. Throws once the connection is gone.
    func send(_ samples: [Int16]) throws
    func close()
}

/// How a session reached its camera.
public enum ConnectionRoute: String {
    /// Directly on the local network.
    case local
    /// Over the internet (a cloud relay or P2P).
    case remote
}

/// One connection to a camera, whatever its protocol. Methods block; call them off the main thread
/// unless noted. A session is used for one job (a live stream, a playback, a listing) and then closed.
public protocol CameraSession: AnyObject {
    var config: CameraConfig { get }
    var log: (String) -> Void { get set }
    /// How the camera was reached; nil until connected.
    var route: ConnectionRoute? { get }

    /// Connects and logs in. `shouldStop` bails out between attempts.
    func authenticateAnywhere(shouldStop: () -> Bool) throws
    /// Unblocks any waiting call; the session is unusable afterwards. Safe from any thread.
    func cancel()
    func close()

    // Live
    func startLive() throws -> StreamInfo
    /// Blocks, delivering frames until cancelled or the connection fails.
    func receiveFrames(_ onFrame: (MediaFrame) -> Void) throws
    /// Fire-and-forget; safe from the main thread while streaming.
    func setLight(_ mode: CameraLight)
    /// Fire-and-forget; safe from the main thread while streaming. Moves until `ptzStop()`.
    func ptzMove(_ direction: PTZDirection)
    func ptzStop()
    func openTalk() throws -> TalkChannel

    // SD-card recordings
    func listRecordings(year: Int, month: Int, day: Int) throws -> [RecordingSegment]
    func startPlayback(_ segment: RecordingSegment, from time: UInt32) throws -> PlaybackInfo
    /// Blocks, delivering recorded frames. Returns normally when the recording ends.
    func receivePlayback(_ onFrame: (MediaFrame) -> Void) throws
    func stopPlayback()
}

extension CameraSession {
    public func authenticateAnywhere() throws { try authenticateAnywhere(shouldStop: { false }) }
}

/// Creates the right session for the camera's protocol.
public func makeCameraSession(_ config: CameraConfig) -> CameraSession {
    switch config.kind {
    case .v380: return V380Session(config: config)
    case .icsee: return XMSession(config: config)
    }
}
