import AppKit
import CVirtualDisplay
import MacbloxCore

/// Removes the frame rate limit by mirroring the screen onto a 240 Hz virtual display.
/// Adapted from AppleBlox/virtualdisplay. It runs as a child process so that the display
/// disappears whenever that process ends, even if it crashes.
enum VirtualDisplayHelper {
    static let argument = "--virtual-display"

    /// Starts the helper and returns a closure that stops it.
    static func start() -> @Sendable () -> Void {
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = [argument, String(getpid())]
        do {
            try process.run()
        } catch {
            Log.error("Couldn't start the virtual display: \(error.localizedDescription)", "Display")
            return {}
        }
        return {
            if process.isRunning { process.terminate() }
        }
    }

    static func main(parent: pid_t?) -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let controller = Controller()
        var sources: [DispatchSourceSignal] = []
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { controller.stop() }
            source.resume()
            sources.append(source)
        }
        if let parent {
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                if kill(parent, 0) != 0 { controller.stop() }
            }
        }
        controller.begin()
        withExtendedLifetime(sources) { application.run() }
        exit(0)
    }

    private final class Controller {
        private var display: CGVirtualDisplay?
        private var nativeMode: CGDisplayMode?
        private var physical: CGDirectDisplayID = 0
        private var poll: Timer?

        func begin() {
            guard let screen = NSScreen.main else { exit(1) }
            physical = CGMainDisplayID()
            let scale = Int(screen.backingScaleFactor)
            let width = Int(screen.frame.width)
            let height = Int(screen.frame.height)

            let descriptor = CGVirtualDisplayDescriptor()
            descriptor.setDispatchQueue(.main)
            descriptor.name = "Virtual 240Hz"
            descriptor.maxPixelsWide = UInt32(width * scale)
            descriptor.maxPixelsHigh = UInt32(height * scale)
            descriptor.sizeInMillimeters = CGDisplayScreenSize(physical)
            descriptor.productID = 0x1234
            descriptor.vendorID = 0x3456
            descriptor.serialNum = 0x0002
            descriptor.terminationHandler = { [weak self] _, _ in self?.display = nil }

            let created = CGVirtualDisplay(descriptor: descriptor)
            let settings = CGVirtualDisplaySettings()
            settings.hiDPI = scale > 1 ? 1 : 0
            settings.modes = [240, 60].map {
                CGVirtualDisplayMode(width: UInt(width), height: UInt(height), refreshRate: CGFloat($0))
            }
            guard created.apply(settings) else { exit(1) }
            display = created
            poll = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.mirrorWhenReady() }
        }

        private func configure(_ change: (CGDisplayConfigRef?) -> Void) {
            var configuration: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&configuration) == .success else { return }
            change(configuration)
            CGCompleteDisplayConfiguration(configuration, CGConfigureOption(rawValue: 0))
        }

        private func mirrorWhenReady() {
            guard let display else { return }
            var count: CGDisplayCount = 0
            CGGetActiveDisplayList(0, nil, &count)
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            CGGetActiveDisplayList(count, &ids, &count)
            guard ids.contains(display.displayID) else { return }
            poll?.invalidate()
            nativeMode = CGDisplayCopyDisplayMode(physical)
            if CGDisplayIsInMirrorSet(physical) != 0 {
                configure { CGConfigureDisplayMirrorOfDisplay($0, physical, kCGNullDirectDisplay) }
            }
            configure { CGConfigureDisplayMirrorOfDisplay($0, physical, display.displayID) }
        }

        func stop() {
            poll?.invalidate()
            if CGDisplayIsInMirrorSet(physical) != 0 {
                configure {
                    CGConfigureDisplayMirrorOfDisplay($0, physical, kCGNullDirectDisplay)
                    if let nativeMode { CGConfigureDisplayWithDisplayMode($0, physical, nativeMode, nil) }
                }
            }
            display = nil
            exit(0)
        }
    }
}
