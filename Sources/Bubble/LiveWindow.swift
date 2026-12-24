import AppKit
import ScreenCaptureKit
import VideoToolbox

/// Live pictures of one window, for the game programs. Kept in memory only, and only the newest one.
final class LiveWindow: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var newest: (buffer: CVPixelBuffer, number: Int)?
    private var given = 0
    private var broken = false
    private var stream: SCStream?
    private let id: CGWindowID, frame: CGRect
    private let line = DispatchQueue(label: "bubble.live", qos: .userInteractive)

    init(_ pid: pid_t, near place: CGRect?) async throws {
        guard let place, let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { throw BrainError("The window can't be seen now.") }
        func distance(_ f: CGRect) -> CGFloat { abs(f.minX - place.minX) + abs(f.minY - place.minY) + abs(f.width - place.width) + abs(f.height - place.height) }
        guard let window = content.windows.filter({ $0.owningApplication?.processID == pid }).min(by: { distance($0.frame) < distance($1.frame) }),
              distance(window.frame) < 20 else { throw BrainError("The window can't be seen now.") }
        id = window.windowID
        frame = window.frame
        super.init()
        let filter = SCContentFilter(desktopIndependentWindow: window), how = SCStreamConfiguration()
        let scale = min(CGFloat(filter.pointPixelScale), 1600 / max(frame.width, 1))
        how.width = max(1, Int(frame.width * scale)); how.height = max(1, Int(frame.height * scale))
        how.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        how.pixelFormat = kCVPixelFormatType_32BGRA
        how.colorSpaceName = CGColorSpace.sRGB
        how.showsCursor = false
        how.ignoreShadowsSingleWindow = true
        how.queueDepth = 4
        let stream = SCStream(filter: filter, configuration: how, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: line)
        try await stream.startCapture()
        self.stream = stream
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        // Frames without a change carry no picture.
        guard type == .screen, let buffer = sample.imageBuffer else { return }
        lock.withLock { newest = (buffer, (newest?.number ?? 0) + 1) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { lock.withLock { broken = true } }

    /// The newest picture. Waits a moment for one that wasn't given yet; when nothing moves, the last one comes again.
    func picture() async throws -> CGImage {
        let start = ContinuousClock.now
        while true {
            let (now, last, dead) = lock.withLock { (newest, given, broken) }
            if dead { throw BrainError("The window can't be seen any more.") }
            if let now, now.number > last || .now - start > .milliseconds(60) {
                lock.withLock { given = now.number }
                var image: CGImage?
                VTCreateCGImageFromCVPixelBuffer(now.buffer, options: nil, imageOut: &image)
                guard let image else { throw BrainError("The window can't be seen now.") }
                return image
            }
            if .now - start > .seconds(3) { throw BrainError("The window can't be seen now.") }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    /// A place of the window (0...1) on the screen. The window must still be where it was when the pictures began.
    func place(_ p: CGPoint) throws -> CGPoint {
        guard (0...1).contains(p.x), (0...1).contains(p.y) else { throw BrainError("That place is outside the game.") }
        let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
        guard let bounds = info?[kCGWindowBounds as String] as? NSDictionary, let now = CGRect(dictionaryRepresentation: bounds),
              abs(now.minX - frame.minX) + abs(now.minY - frame.minY) + abs(now.width - frame.width) + abs(now.height - frame.height) < 3 else {
            throw BrainError("The game window moved, so Bubble stopped.")
        }
        return CGPoint(x: frame.minX + p.x * frame.width, y: frame.minY + p.y * frame.height)
    }

    func stop() async { try? await stream?.stopCapture() }
}
