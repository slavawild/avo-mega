@preconcurrency import AVFoundation
import AvoIO
import AvoKit
import CoreImage
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AvoDaemonCore

@Suite struct CameraSettingsTests {
    /// Each video's framing is kept by its path, applies at once, and a
    /// framing this Avo does not know leaves videos filling, centered.
    @Test func videoFramingIsKeptPerVideo() throws {
        var config = VMConfig()
        let old = config
        config.cameraVideoFraming["/Videos/1/clip.mov"] = VideoFraming(mode: .fit)
        config.cameraVideoFraming["/Videos/2/wide.mp4"] = VideoFraming(mode: .fill, offsetX: -0.5, offsetY: 0.25)
        #expect(config.effect(of: old) == .immediate)
        let decoded = try JSONDecoder().decode(VMConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.cameraVideoFraming == config.cameraVideoFraming)
        // Framing from before rotation and zoom: unturned, unzoomed.
        let older = Data(#"{"cameraVideoFraming": {"/a.mov": {"mode": "fit", "position": 0.5}}}"#.utf8)
        #expect(try JSONDecoder().decode(VMConfig.self, from: older).cameraVideoFraming["/a.mov"] == VideoFraming(mode: .fit))
        // Aimed before the offsets existed: its right part shows, moved left.
        let aimed = Data(#"{"cameraVideoFraming": {"/a.mov": {"mode": "fill", "position": 0.5, "rotation": 1, "zoom": 2}}}"#.utf8)
        #expect(try JSONDecoder().decode(VMConfig.self, from: aimed).cameraVideoFraming["/a.mov"]
            == VideoFraming(mode: .fill, offsetX: -0.5, rotation: 1, zoom: 2))
        let unknown = Data(#"{"cameraVideoFraming": {"/a.mov": {"mode": "zoom", "position": 0}}}"#.utf8)
        #expect(try JSONDecoder().decode(VMConfig.self, from: unknown).cameraVideoFraming == [:])
        #expect(VideoFraming(offsetX: 7).clampedOffsetX == 1 && VideoFraming(offsetY: -.infinity).clampedOffsetY == 0)
        #expect(VideoFraming(zoom: 10).clampedZoom == 3 && VideoFraming(zoom: 0.1).clampedZoom == 0.5 && VideoFraming(zoom: .nan).clampedZoom == 1)
    }

    /// Whose sound Android's microphone hears: the front camera's video,
    /// else the back one's, only with the microphone on and set to it.
    @Test func theMicrophoneHearsTheFrontVideoFirst() {
        let front = "/Videos/1/Front clip.mov", back = "/Videos/2/back.mp4"
        var config = VMConfig(backCamera: .video(back), frontCamera: .video(front), microphoneVideoAudio: true)
        #expect(config.soundtrackCamera == 1)
        #expect(config.videoMicrophonePCMPath == "/Videos/1/Front clip.pcm")
        #expect(VMMEngine.videoMicrophoneCommand(config) == "microphone file /Videos/1/Front clip.pcm")
        config.frontCamera = .emulated
        #expect(config.soundtrackCamera == 0)
        #expect(config.videoMicrophonePCMPath == "/Videos/2/back.pcm")
        // The Mac's microphone: set to it, with no video, with cameras off,
        // and (as silence follows anyway) with the microphone off.
        let changes: [(inout VMConfig) -> Void] = [{ $0.microphoneVideoAudio = false }, { $0.backCamera = .mac("0x1") },
                                                   { $0.camerasEnabled = false }, { $0.microphoneEnabled = false }]
        for change in changes {
            var other = config
            change(&other)
            #expect(other.soundtrackCamera == nil)
            #expect(other.videoMicrophonePCMPath == nil)
            #expect(VMMEngine.videoMicrophoneCommand(other) == "microphone mac")
        }
    }

    /// Pictures are told from movies by their kind; a picture has no sound
    /// for the microphone, so the other camera's movie is heard.
    @Test func picturesAreToldFromMovies() {
        #expect(CameraSource.isPicture("/V/1/photo.JPG") && CameraSource.isPicture("/V/2/shot.heic") && CameraSource.isPicture("/V/3/a b.png"))
        #expect(!CameraSource.isPicture("/V/4/clip.mov") && !CameraSource.isPicture("/V/5/clip.mp4"))
        #expect(CameraSource.video("/V/1/photo.jpg").movieFilePath == nil)
        #expect(CameraSource.video("/V/5/clip.mp4").movieFilePath == "/V/5/clip.mp4")
        let config = VMConfig(backCamera: .video("/V/5/clip.mp4"), frontCamera: .video("/V/1/photo.jpg"), microphoneVideoAudio: true)
        #expect(config.soundtrackCamera == 0)
        #expect(config.videoMicrophonePCMPath == "/V/5/clip.pcm")
        #expect(VMMEngine.soundtrackSyncCommand(12.5) == "microphone sync 12.500")
        #expect(VMMEngine.soundtrackSyncCommand(-3) == "microphone sync 0.000")
    }

    @Test func sourcesAreSavedAsWords() throws {
        for source in [CameraSource.emulated, .none, .mac("0x1424000005ac8600"), .video("/tmp/test-camera.mp4")] {
            #expect(CameraSource(rawValue: source.rawValue) == source)
            #expect(try JSONDecoder().decode(CameraSource.self, from: JSONEncoder().encode(source)) == source)
        }
        #expect(CameraSource(rawValue: "mac:") == nil && CameraSource(rawValue: "webcam") == nil)
        #expect(CameraSource(rawValue: "video:") == nil)
        #expect(CameraSource.video("/tmp/test-camera.mp4").videoFilePath == "/tmp/test-camera.mp4")
        // A file from before cameras, or with a source this Avo does not know: emulated.
        let old = try JSONDecoder().decode(VMConfig.self, from: Data(#"{"memoryMiB": 4096, "frontCamera": "hologram"}"#.utf8))
        #expect(old.backCamera == .emulated && old.frontCamera == .emulated)
    }

    @Test func androidKeepsItsEmulatedCamerasUntilTheMacFeedsOne() {
        var config = VMConfig()
        #expect(config.cameraFlags.isEmpty, "the image's own emulated cameras")
        config.backCamera = .mac("FaceTime")
        #expect(config.cameraFlags == ["--cameras", "back,front"], "the front one shows a scene drawn on the Mac")
        config.frontCamera = .none
        #expect(config.cameraFlags == ["--cameras", "back"])
        config.backCamera = .none
        #expect(config.cameraFlags == ["--cameras", "none"])
    }

    @Test func whichCamerasAndroidHasNeedsARestartWhatTheyShowDoesNot() {
        let emulated = VMConfig()
        var mac = emulated
        mac.backCamera = .mac("FaceTime")
        #expect(mac.effect(of: emulated) == .restartRequired)
        var other = mac
        other.backCamera = .mac("Continuity")
        #expect(other.effect(of: mac) == .immediate)
        other.frontCamera = .mac("Continuity")
        #expect(other.effect(of: mac) == .immediate, "the front camera was drawn on the Mac already")
        other.frontCamera = .none
        #expect(other.effect(of: mac) == .restartRequired)
        #expect(emulated.effect(of: mac) == .restartRequired, "back to the image's cameras")
    }

    /// Settings › Devices: each of the Mac's devices can be kept from
    /// Android, which then has no such hardware.
    @Test func devicesCanBeKeptFromAndroid() throws {
        let old = try JSONDecoder().decode(VMConfig.self, from: Data(#"{"memoryMiB": 4096}"#.utf8))
        #expect(old.camerasEnabled && old.microphoneEnabled && old.bluetoothEnabled && old.shareClipboard)
        var off = VMConfig()
        off.backCamera = .mac("FaceTime")
        off.camerasEnabled = false
        #expect(off.cameraSources == [.none, .none] && off.cameraFlags == ["--cameras", "none"])
        #expect(off.effect(of: VMConfig()) == .restartRequired)
        var devices = VMConfig()
        devices.microphoneEnabled = false
        devices.shareClipboard = false
        #expect(devices.effect(of: VMConfig()) == .immediate, "the microphone and the clipboard follow at once")
        devices.bluetoothEnabled = false
        #expect(devices.effect(of: VMConfig()) == .restartRequired, "Bluetooth's controller is plugged in at the start")
        let saved = try JSONDecoder().decode(VMConfig.self, from: JSONEncoder().encode(devices))
        #expect(!saved.microphoneEnabled && !saved.shareClipboard && !saved.bluetoothEnabled)
    }

    @Test func avoVMMGetsTheCameras() {
        let paths = AvoPaths(home: URL(filePath: "/Users/u"), temporaryDirectory: URL(filePath: "/tmp/T"))
        var config = VMConfig()
        let image = CuttlefishImage.androidImage(at: URL(filePath: "/img"))
        let plain = VMMEngine.arguments(images: URL(filePath: "/img"),
                                        launch: EngineLaunch(config: config, paths: paths, image: image, bootConfigDisk: URL(filePath: "/c")))
        config.frontCamera = .mac("FaceTime")
        let fed = VMMEngine.arguments(images: URL(filePath: "/img"),
                                      launch: EngineLaunch(config: config, paths: paths, image: image, bootConfigDisk: URL(filePath: "/c")))
        #expect(fed == plain + ["--cameras", "back,front"])
        config.microphoneEnabled = false
        let quiet = VMMEngine.arguments(images: URL(filePath: "/img"),
                                        launch: EngineLaunch(config: config, paths: paths, image: image, bootConfigDisk: URL(filePath: "/c")))
        #expect(quiet == fed + ["--no-microphone"])
    }
}

/// macOS holds Avo.app responsible for the daemon's TCC prompts: a usage
/// string the daemon has and Avo.app lacks gets the daemon killed when it
/// asks (TCC, "must contain an NSCameraUsageDescription key"). Location is
/// not TCC's: CoreLocation asks in the daemon's own name.
@Suite struct PrivacyStringsTests {
    private func plist(_ path: String) throws -> [String: Any] {
        let host = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardizedFileURL
        let data = try Data(contentsOf: host.appending(path: path))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func avoHasEveryUsageStringTheDaemonAsksWith() throws {
        let daemon = try plist("AvoDaemon/Info.plist")
        let avo = try plist("Avo/Info.plist")
        let asked = daemon.keys.filter { $0.hasPrefix("NS") && $0.hasSuffix("UsageDescription") && !$0.hasPrefix("NSLocation") }
        #expect(asked.contains("NSCameraUsageDescription"))
        for key in asked {
            #expect(avo[key] is String, "Avo.app lacks \(key)")
        }
    }
}

@Suite struct GuestCameraTests {
    let build = GuestCamera.builds[0]

    private func patch(at offset: Int) throws -> GuestCamera.Patch {
        try #require(build.patches.first { $0.offset == offset })
    }

    @Test func theFacingComesFromTheCodeInThePadding() throws {
        // `bl 0x64080` in place of `mov w8, #2`.
        let call = try patch(at: 0x2dfa4)
        let word = UInt32(0x9400_0000) | UInt32((0x64080 - 0x2dfa4) >> 2)
        #expect(call.bytes == (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) })
        // The code (clang's bytes for it) ends inside the segment as extended, with `ret`.
        let code = try patch(at: 0x64080)
        #expect(code.bytes.count == 48 && 0x64080 + code.bytes.count <= 0x65000)
        #expect(Array(code.bytes[0..<4]) == [0x88, 0x62, 0x42, 0x39], "ldrb w8, [x20, #0x98]")
        #expect(Array(code.bytes[44..<48]) == [0xc0, 0x03, 0x5f, 0xd6], "ret")
        for offset in [0xd0, 0xd8] {
            #expect(try patch(at: offset).bytes == [0x00, 0xd0, 0x03, 0, 0, 0, 0, 0])
        }
    }

    @Test func theConfigurationIsAvosFile() throws {
        let path = try patch(at: 0x1a0bb)
        // In place of "/vendor/etc/external_camera_config.xml" and its NUL.
        #expect(path.bytes.count == 39)
        #expect(String(decoding: path.bytes.prefix { $0 != 0 }, as: UTF8.self) == GuestCamera.configFile)
        #expect(GuestCamera.config.contains("<CameraIdOffset>-1</CameraIdOffset>"))
        // The HAL stops reading at a Provider without `ignore`.
        #expect(GuestCamera.config.contains("<ignore>"))
        #expect(!GuestCamera.config.contains("'") && !GuestCamera.features.contains("'"), "both go through printf '%s' '…'")
    }

    @Test func theGpsExifComesFromAvoLocationProperties() throws {
        // 0x640b0 holds the helper that reads the one location property,
        // validates it, calls ExifUtilsImpl::setGpsLatitude/setGpsLongitude
        // and adds GPSVersionID.
        let helper = try patch(at: 0x640b0)
        #expect(helper.bytes.count == 427 && 0x640b0 + helper.bytes.count <= 0x65000)
        let text = String(decoding: helper.bytes, as: UTF8.self)
        #expect(text.contains("vendor.avo.camera.location"))
        #expect(!text.contains("vendor.avo.camera.latitude"))
        // createJpegLocked's `ldr x8, [x25]` becomes `bl 0x640b0`.
        let hook = try patch(at: 0x48ea0)
        let word = UInt32(0x9400_0000) | UInt32((0x640b0 - 0x48ea0) >> 2)
        #expect(hook.bytes == (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) })
        // Signed microdegrees, latitude first; cleared without both values, so
        // the HAL leaves GPS out when Avo has no fix.
        #expect(GuestCamera.locationCommand(latitude: 25.75477, longitude: -80.27882)
                == "setprop vendor.avo.camera.location \"25754770,-80278820\"")
        #expect(GuestCamera.locationCommand(latitude: nil, longitude: -80.27882)
                == "setprop vendor.avo.camera.location \"\"")
        #expect(GuestCamera.locationCommand(latitude: 25.75477, longitude: nil)
                == "setprop vendor.avo.camera.location \"\"")
        #expect(GuestCamera.locationCommand(latitude: 95, longitude: -200)
                == "setprop vendor.avo.camera.location \"90000000,-180000000\"")
        #expect(GuestCamera.locationCommand(latitude: .infinity, longitude: .nan)
                == "setprop vendor.avo.camera.location \"\"")
    }

    @Test func onlyTheKnownBuildIsPatched() {
        let path = GuestCamera.library
        #expect(GuestCamera.state(sumOutput: "\(build.sha256)  \(path)\n") == .stock(build))
        #expect(GuestCamera.state(sumOutput: "\(build.patchedSHA256)  \(path)\n") == .patched)
        #expect(GuestCamera.previousPatchedSHA256s.count == 3)
        for previous in GuestCamera.previousPatchedSHA256s {
            #expect(GuestCamera.state(sumOutput: "\(previous)  \(path)\n") == .outdated(build))
        }
        #expect(GuestCamera.state(sumOutput: "") == .unknown)
    }

    @Test func theScriptChecksTheNodesAndTheCopyBeforeAnythingChanges() throws {
        let lines = GuestCamera.installScript(build).split(separator: "\n").map(String.init)
        #expect(lines.first == "set -e")
        let nodes = lines.indices.filter { lines[$0].contains("/sys/class/video4linux/") }
        let patches = lines.indices.filter { lines[$0].contains("dd of=\(GuestCamera.staged) bs=1 seek=") }
        let check = try #require(lines.firstIndex { $0.contains(build.patchedSHA256) })
        let mount = try #require(lines.firstIndex { $0 == "mount -o bind \(GuestCamera.staged) \(GuestCamera.library)" })
        let restart = try #require(lines.firstIndex { $0 == "setprop ctl.restart \(GuestCamera.provider)" })
        #expect(nodes.count == 2 && nodes.allSatisfy { $0 < patches[0] })
        #expect(patches.count == build.patches.count && patches.allSatisfy { $0 < check })
        #expect(check < mount && mount < restart)
        #expect(lines.last == "setprop ctl.restart cameraserver")
        #expect(GuestCamera.featuresScript.contains("grep -q '^overlay /vendor overlay' /proc/mounts\nremount"))
    }

    /// The patches turn the image's library into the copy the script checks
    /// for (`AVO_CAMERA_LIB`: camera.device-external-impl.so of build 16644040).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AVO_CAMERA_LIB"] != nil))
    func thePatchesMakeTheKnownCopy() throws {
        var bytes = [UInt8](try Data(contentsOf: URL(filePath: ProcessInfo.processInfo.environment["AVO_CAMERA_LIB"]!)))
        let hex = { (data: [UInt8]) in SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        #expect(hex(bytes) == build.sha256)
        for patch in build.patches {
            bytes.replaceSubrange(patch.offset..<patch.offset + patch.bytes.count, with: patch.bytes)
        }
        #expect(hex(bytes) == build.patchedSHA256)
    }
}

@Suite(.timeLimit(.minutes(1))) struct CameraFeedTests {
    @Test func eventsSayWhatAndroidStreams() {
        #expect(CameraFeed.parse("camera 0 on 1280 720 30") == .on(camera: 0, .init(width: 1280, height: 720, fps: 30)))
        #expect(CameraFeed.parse("camera 1 off") == .off(camera: 1))
        for line in ["camera 2 off", "camera 0 on 1280 720", "camera 0 on 0 720 30", "cameras 0 off", "sound playback on"] {
            #expect(CameraFeed.parse(line) == nil, "\(line)")
        }
    }

    @Test func framesCarryTheirCameraAndSize() {
        let frame = CameraFeed.frame(camera: 1, request: .init(width: 640, height: 480, fps: 30), jpeg: Data([0xff, 0xd8]))
        #expect(frame == Data([1, 0, 0, 0, 0x80, 2, 0, 0, 0xe0, 1, 0, 0, 2, 0, 0, 0, 0xff, 0xd8]))
    }

    private func size(_ jpeg: Data) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (width, height)
    }

    @Test func picturesAreExactlyTheSizeAndroidStreams() throws {
        for picture in [DrawnCamera.Picture.scene(camera: 0), .scene(camera: 1), .notice(.denied), .notice(.asking), .notice(.missing)] {
            let image = try #require(DrawnCamera.draw(picture, width: 1280, height: 720, time: 3))
            let jpeg = try #require(DrawnCamera.jpeg(image))
            #expect(size(jpeg)! == (1280, 720))
        }
        // A camera's 4:3 picture fills 16:9, cropped, and the other way round.
        let camera = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1440))
        for (width, height) in [(1280, 720), (640, 480), (1920, 1080)] {
            let filled = JPEGEncoder.filling(camera, width: width, height: height)
            #expect(filled.extent == CGRect(x: 0, y: 0, width: width, height: height))
            #expect(size(try #require(JPEGEncoder().jpeg(filled)))! == (width, height))
        }
    }

    /// As a phone's sensor: an upright picture comes a quarter turned
    /// counterclockwise (its top on the left), at the size Android asked
    /// for, and the HAL says the sensor is turned that way.
    @Test func framesComeTurnedAsAPhonesSensor() throws {
        #expect(CameraFeed.sensorOrientation == 90)
        #expect(GuestCamera.config.contains("<Orientation degree=\"\(CameraFeed.sensorOrientation)\"/>"))
        // A portrait picture, red above and blue below.
        let red = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 360, width: 360, height: 360))
        let blue = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 360, height: 360))
        let frame = JPEGEncoder.sensorFrame(red.composited(over: blue), width: 640, height: 480)
        #expect(frame.extent == CGRect(x: 0, y: 0, width: 640, height: 480))
        let jpeg = try #require(JPEGEncoder().jpeg(frame))
        let left = try #require(color(jpeg, x: 0.15, y: 0.5)), right = try #require(color(jpeg, x: 0.85, y: 0.5))
        #expect(left.red > 150 && left.blue < 100, "the picture's top is on the left: \(left)")
        #expect(right.blue > 150 && right.red < 100, "its bottom on the right: \(right)")
        // The drawn scene and notices turn the same way, at the same size.
        let turned = try #require(DrawnCamera.draw(.notice(.missing), width: 640, height: 480, time: 0, turned: true))
        #expect((turned.width, turned.height) == (640, 480))
    }

    /// A wide picture, red on the left and blue on the right, in a square:
    /// filling shows the part its offset says, whole it sits on black.
    @Test func videosFillOrFitAsTheirFramingSays() throws {
        let red = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        let blue = CIImage(color: .blue).cropped(to: CGRect(x: 100, y: 0, width: 100, height: 100))
        let wide = red.composited(over: blue)
        func colors(_ framing: VideoFraming) throws -> [(red: Int, green: Int, blue: Int)] {
            let placed = JPEGEncoder.placing(wide, width: 100, height: 100, framing: framing)
            #expect(placed.extent == CGRect(x: 0, y: 0, width: 100, height: 100))
            let jpeg = try #require(JPEGEncoder().jpeg(placed))
            return try [(0.1, 0.5), (0.9, 0.5), (0.5, 0.05)].map { try #require(color(jpeg, x: $0.0, y: $0.1)) }
        }
        let isRed = { (c: (red: Int, green: Int, blue: Int)) in c.red > 150 && c.blue < 100 }
        let isBlue = { (c: (red: Int, green: Int, blue: Int)) in c.blue > 150 && c.red < 100 }
        let isBlack = { (c: (red: Int, green: Int, blue: Int)) in c.red < 40 && c.green < 40 && c.blue < 40 }
        let left = try colors(VideoFraming(mode: .fill, offsetX: 1))
        #expect(isRed(left[0]) && isRed(left[1]), "its left edge: \(left)")
        let right = try colors(VideoFraming(mode: .fill, offsetX: -1))
        #expect(isBlue(right[0]) && isBlue(right[1]), "its right edge: \(right)")
        let middle = try colors(VideoFraming())
        #expect(isRed(middle[0]) && isBlue(middle[1]), "its middle: \(middle)")
        let whole = try colors(VideoFraming(mode: .fit))
        #expect(isRed(whole[0]) && isBlue(whole[1]) && isBlack(whole[2]), "all of it, black above: \(whole)")
        // Stretched: all of it, top to bottom, no black.
        let stretched = try colors(VideoFraming(mode: .stretch))
        #expect(isRed(stretched[0]) && isBlue(stretched[1]) && !isBlack(stretched[2]), "stretched: \(stretched)")
        // Zoomed in twice, the offset picks within the left or right half.
        let closeLeft = try colors(VideoFraming(mode: .fill, offsetX: 1, zoom: 2))
        #expect(isRed(closeLeft[0]) && isRed(closeLeft[1]), "zoomed on its left: \(closeLeft)")
        let closeRight = try colors(VideoFraming(mode: .fill, offsetX: -1, zoom: 2))
        #expect(isBlue(closeRight[0]) && isBlue(closeRight[1]), "zoomed on its right: \(closeRight)")
        // Zoomed out, black around it, the video in the middle.
        let away = try colors(VideoFraming(mode: .stretch, zoom: 0.5))
        #expect(isBlack(away[0]) && isBlack(away[1]) && isBlack(away[2]), "black around it: \(away)")
        let awayJPEG = try #require(JPEGEncoder().jpeg(JPEGEncoder.placing(wide, width: 100, height: 100, framing: VideoFraming(mode: .stretch, zoom: 0.5))))
        let inside = try #require(color(awayJPEG, x: 0.4, y: 0.5))
        #expect(inside.red > 150, "the video in the middle: \(inside)")
    }

    /// A video moves along both axes in every mode: right and down are
    /// positive, black shows where it has left, and one that does not reach
    /// the picture's edges moves within it.
    @Test func videosMoveAlongBothAxes() throws {
        // Red above, blue below, exactly the picture's shape.
        let red = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 50, width: 100, height: 50))
        let blue = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 50))
        let picture = red.composited(over: blue)
        /// The colors at these points (x, y from the top left).
        func colors(_ framing: VideoFraming, _ points: [(Double, Double)]) throws -> [String] {
            let placed = JPEGEncoder.placing(picture, width: 100, height: 100, framing: framing)
            #expect(placed.extent == CGRect(x: 0, y: 0, width: 100, height: 100))
            let jpeg = try #require(JPEGEncoder().jpeg(placed))
            var names: [String] = []
            for (x, y) in points {
                let c = try #require(color(jpeg, x: x, y: y))
                if c.red > 150, c.blue < 100 {
                    names.append("red")
                } else if c.blue > 150, c.red < 100 {
                    names.append("blue")
                } else if c.red < 40, c.green < 40, c.blue < 40 {
                    names.append("black")
                } else {
                    names.append("\(c)")
                }
            }
            return names
        }
        for mode in [VideoFraming.Mode.fill, .fit, .stretch] {
            // Right half the picture: black on the left.
            let right = try colors(VideoFraming(mode: mode, offsetX: 1), [(0.25, 0.25), (0.75, 0.25), (0.75, 0.75)])
            #expect(right == ["black", "red", "blue"])
            // Down half the picture: black above, its top half below.
            let down = try colors(VideoFraming(mode: mode, offsetY: 1), [(0.5, 0.25), (0.5, 0.75)])
            #expect(down == ["black", "red"])
            // Left and up at once: its bottom right quarter in the top left.
            let both = try colors(VideoFraming(mode: mode, offsetX: -1, offsetY: -1), [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75)])
            #expect(both == ["blue", "black", "black"])
        }
        // Zoomed in, the ends are the video's edges: no black.
        let ends = [(0.5, 0.05), (0.5, 0.95)]
        let top = try colors(VideoFraming(mode: .fill, offsetY: 1, zoom: 3), ends)
        #expect(top == ["red", "red"])
        let bottom = try colors(VideoFraming(mode: .fill, offsetY: -1, zoom: 3), ends)
        #expect(bottom == ["blue", "blue"])
        // Half the size, moved right by a quarter of the picture: against its right edge.
        let small = try colors(VideoFraming(mode: .fit, offsetX: 0.5, zoom: 0.5), [(0.4, 0.4), (0.9, 0.4)])
        #expect(small == ["black", "red"])
    }

    /// A movie is decoded no bigger than the turned portrait the camera
    /// needs (Android's frame turned) whichever way its framing turns it,
    /// in its own orientation, and as it is when it is smaller.
    @Test func moviesAreDecodedAtTheSizeTheCameraNeeds() {
        let hd = CameraFeed.Request(width: 1280, height: 720, fps: 30)
        // 4K landscape: covering a 720×1280 portrait takes 1280 rows.
        #expect(FileVideoCamera.decodeSize(natural: CGSize(width: 3840, height: 2160), orientation: .up, request: hd)
                == CGSize(width: 2276, height: 1280))
        // A 1920×1080 movie turned either way needs all its 1080 rows for 1280: as it is.
        #expect(FileVideoCamera.decodeSize(natural: CGSize(width: 1920, height: 1080), orientation: .right, request: hd) == nil)
        // 4K portrait: 3840 rows cover 1280 at a third, but turned its 2160 need 0.59.
        #expect(FileVideoCamera.decodeSize(natural: CGSize(width: 2160, height: 3840), orientation: .up, request: hd)
                == CGSize(width: 1280, height: 2276))
        #expect(FileVideoCamera.decodeSize(natural: CGSize(width: 640, height: 360), orientation: .up, request: hd) == nil)
        // Zoomed in one and a half times, 4K decodes that much bigger; twice, as it is.
        #expect(FileVideoCamera.decodeSize(natural: CGSize(width: 3840, height: 2160), orientation: .up, request: hd, zoom: 1.5)
                == CGSize(width: 3414, height: 1920))
        #expect(FileVideoCamera.decodeSize(natural: CGSize(width: 3840, height: 2160), orientation: .up, request: hd, zoom: 2) == nil)
        // Zoomed out, no smaller than unzoomed.
        #expect(FileVideoCamera.decodeSize(natural: CGSize(width: 3840, height: 2160), orientation: .up, request: hd, zoom: 0.5)
                == CGSize(width: 2276, height: 1280))
    }

    /// Turned a quarter clockwise, a picture's left edge is on top.
    @Test func videosTurnAsTheirFramingSays() throws {
        let red = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        let blue = CIImage(color: .blue).cropped(to: CGRect(x: 100, y: 0, width: 100, height: 100))
        let turned = JPEGEncoder.turned(red.composited(over: blue), quarterTurns: 1)
        #expect(turned.extent.size == CGSize(width: 100, height: 200))
        let placed = JPEGEncoder.placing(turned, width: 100, height: 200, framing: VideoFraming(mode: .fit))
        let jpeg = try #require(JPEGEncoder().jpeg(placed))
        let top = try #require(color(jpeg, x: 0.5, y: 0.1)), bottom = try #require(color(jpeg, x: 0.5, y: 0.9))
        #expect(top.red > 150 && top.blue < 100, "the left edge on top: \(top)")
        #expect(bottom.blue > 150 && bottom.red < 100, "the right edge below: \(bottom)")
        #expect(JPEGEncoder.turned(turned, quarterTurns: 3).extent.size == CGSize(width: 200, height: 100))
        #expect(VideoFraming(rotation: 5).quarterTurns == 1 && VideoFraming(rotation: -1).quarterTurns == 3)
    }

    /// Phones record portrait movies sideways and say how to turn them.
    @Test func phoneMoviesAreTurnedUpright() {
        #expect(FileVideoCamera.orientation(.identity) == .up)
        #expect(FileVideoCamera.orientation(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)) == .right)
        #expect(FileVideoCamera.orientation(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1920)) == .left)
        #expect(FileVideoCamera.orientation(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1920, ty: 1080)) == .down)
    }

    /// A movie half red, half blue plays at the size Android asks for, and
    /// starts over at its end. One pass shows at most red then blue; a
    /// third run of one color means it started over, wherever the first
    /// frame fell (a busy CI machine encodes its first frame late).
    @Test func aVideoCameraPlaysItsMovieOverAndOver() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "avo-cam-\(UUID().uuidString.prefix(8)).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await Self.writeMovie(url, colors: Array(repeating: (255, 0, 0), count: 5) + Array(repeating: (0, 0, 255), count: 5), fps: 10)
        final class Frames: @unchecked Sendable {
            let lock = NSLock()
            var all: [Data] = []
        }
        let frames = Frames()
        let camera = FileVideoCamera(path: url.path, request: .init(width: 32, height: 24, fps: 20)) { jpeg in
            frames.lock.withLock { frames.all.append(jpeg) }
        }
        camera.start()
        try await Task.sleep(for: .milliseconds(3500))
        camera.stop()
        let jpegs = frames.lock.withLock { frames.all }
        #expect(jpegs.count >= 10, "frames keep coming: \(jpegs.count)")
        #expect(jpegs.allSatisfy { size($0).map { $0 == (32, 24) } ?? false })
        // Runs of one color: red, blue, red… or blue, red, blue….
        var runs: [String] = []
        for jpeg in jpegs {
            guard let rgb = centerColor(jpeg) else { continue }
            let color = rgb.red > 150 && rgb.blue < 100 ? "red" : rgb.blue > 150 && rgb.red < 100 ? "blue" : "other"
            if color != "other", runs.last != color { runs.append(color) }
        }
        #expect(runs.count >= 3, "the movie started over: \(runs)")
    }

    /// A video camera starts where it is told, and moves when asked: the
    /// movie is red for its first half second, blue for the second half.
    @Test func aVideoCameraStartsAndMovesWhereAsked() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "avo-cam-\(UUID().uuidString.prefix(8)).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await Self.writeMovie(url, colors: Array(repeating: (255, 0, 0), count: 5) + Array(repeating: (0, 0, 255), count: 5), fps: 10)
        final class Frames: @unchecked Sendable {
            let lock = NSLock()
            var all: [Data] = []
        }
        let frames = Frames()
        let camera = FileVideoCamera(path: url.path, request: .init(width: 32, height: 24, fps: 20), deliver: { jpeg in
            frames.lock.withLock { frames.all.append(jpeg) }
        }, startAt: 0.7)
        #expect(camera.playback().position == 0.7, "where it will start, before it loads")
        camera.start()
        func colors() -> [String] {
            frames.lock.withLock { frames.all }.compactMap { jpeg in
                centerColor(jpeg).map { $0.red > 150 && $0.blue < 100 ? "red" : $0.blue > 150 && $0.red < 100 ? "blue" : "other" }
            }
        }
        for _ in 0..<100 where colors().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(colors().first == "blue", "it starts in the movie's second half: \(colors())")
        let moved = camera.seek(to: 0.1)
        #expect(moved.position == 0.1 && moved.playing)
        #expect(abs((moved.duration ?? 0) - 1) < 0.01, "\(String(describing: moved.duration))")
        frames.lock.withLock { frames.all = [] }
        try await Task.sleep(for: .milliseconds(250))
        #expect(colors().contains("red"), "moved into the first half: \(colors())")
        #expect(camera.seek(to: 50).position < 1, "no further than its end")
        // Paused, it stays where it is, its frame sent again and again.
        _ = camera.seek(to: 0.1)
        try await Task.sleep(for: .milliseconds(100))
        camera.setPaused(true)
        let held = camera.playback()
        #expect(held.paused)
        frames.lock.withLock { frames.all = [] }
        try await Task.sleep(for: .milliseconds(700))
        #expect(camera.playback().position == held.position, "a paused movie does not move")
        #expect(!colors().isEmpty && !colors().contains("blue"), "still in its red half: \(colors())")
        // Moved while paused, it stays paused there; played, it goes on.
        #expect(camera.seek(to: 0.7).paused)
        camera.setPaused(false)
        #expect(!camera.playback().paused)
        camera.stop()
    }

    /// A picture camera sends its picture at Android's size, framed, and
    /// the same JPEG every frame until the framing changes.
    @Test func aPictureCameraShowsItsPictureStill() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "avo-pic-\(UUID().uuidString.prefix(8)).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        final class Frames: @unchecked Sendable {
            let lock = NSLock()
            var all: [Data] = []
            var framing = VideoFraming()
        }
        let frames = Frames()
        let camera = PictureCamera(path: url.path, request: .init(width: 32, height: 24, fps: 20), deliver: { jpeg in
            frames.lock.withLock { frames.all.append(jpeg) }
        }, framing: { frames.lock.withLock { frames.framing } })
        camera.start()
        // Reading the picture can take a while on a busy machine: wait for its frames.
        for _ in 0..<150 where frames.lock.withLock({ frames.all.count }) < 4 { try await Task.sleep(for: .milliseconds(20)) }
        let still = frames.lock.withLock { frames.all }
        #expect(still.count >= 4, "frames keep coming: \(still.count)")
        #expect(Set(still).count == 1, "the same JPEG every frame")
        #expect(still.first.flatMap(size).map { $0 == (32, 24) } ?? false)
        #expect(still.first.flatMap(centerColor).map { $0.red > 150 && $0.blue < 100 } ?? false)
        // Zoomed out on black: a new JPEG.
        frames.lock.withLock { frames.framing = VideoFraming(mode: .fit, zoom: 0.5) }
        for _ in 0..<150 where Set(frames.lock.withLock { frames.all }).count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        camera.stop()
        #expect(Set(frames.lock.withLock { frames.all }).count == 2)
    }

    /// One frame of each color, at `fps`, as Motion JPEG (no hardware encoder needed).
    private static func writeMovie(_ url: URL, colors: [(UInt8, UInt8, UInt8)], fps: Int32, width: Int = 64, height: Int = 48) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for (index, color) in colors.enumerated() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var created: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &created)
            let pixels = try #require(created)
            CVPixelBufferLockBaseAddress(pixels, [])
            let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(pixels)
            for y in 0..<height {
                for x in 0..<width {
                    let pixel = base + y * row + x * 4
                    pixel[0] = color.2
                    pixel[1] = color.1
                    pixel[2] = color.0
                    pixel[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            #expect(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: fps)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(colors.count), timescale: fps))
        await writer.finishWriting()
        #expect(writer.status == .completed, "\(String(describing: writer.error))")
    }

    /// The color at a picture's middle.
    private func centerColor(_ jpeg: Data) -> (red: Int, green: Int, blue: Int)? {
        color(jpeg, x: 0.5, y: 0.5)
    }

    /// The color at (`x`, `y`) of a picture, as fractions from its top left.
    private func color(_ jpeg: Data, x: Double, y: Double) -> (red: Int, green: Int, blue: Int)? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            // That pixel alone, not the whole picture squeezed into one
            // (the context's y grows upward, the picture's rows downward).
            let (w, h) = (CGFloat(image.width), CGFloat(image.height))
            context.draw(image, in: CGRect(x: -(w * x).rounded(.down), y: -(h * (1 - y)).rounded(.down), width: w, height: h))
            return true
        }
        return drawn ? (Int(pixel[0]), Int(pixel[1]), Int(pixel[2])) : nil
    }

    /// A video camera says when its movie starts over (its soundtrack then
    /// starts over too), and only then: the same request again leaves the
    /// movie playing where it is.
    @Test func aVideoCameraSaysWhenItsMovieStartsOver() {
        final class Starts: @unchecked Sendable {
            let lock = NSLock()
            var cameras: [Int] = []
        }
        let starts = Starts()
        let path = FileManager.default.temporaryDirectory.appending(path: "avo-cam-\(UUID().uuidString.prefix(8)).sock").path
        let feed = CameraFeed(socketPath: path, sources: [.none, .video("/nonexistent/a.mp4")]) { camera, _, _ in
            starts.lock.withLock { starts.cameras.append(camera) }
        }
        feed.handle("camera 1 on 320 240 15")
        feed.handle("camera 1 on 320 240 15")
        feed.handle("camera 1 on 640 480 30")
        feed.handle("camera 0 on 320 240 15")
        feed.use([.none, .video("/nonexistent/b.mp4")])
        feed.use([.none, .video("/nonexistent/b.mp4")])
        feed.handle("camera 1 off")
        // Runs after everything above on the feed's queue.
        feed.stop()
        #expect(starts.lock.withLock { starts.cameras } == [1, 1, 1])
    }

    /// An emulated camera reaches a fake avo-vmm: the feed's handshake, then
    /// frames of the size asked for, until the stream stops.
    @Test func anEmulatedCameraFeedsItsScene() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "avo-cam-\(UUID().uuidString.prefix(8)).sock").path
        defer { unlink(path) }
        let listener = try UnixSocket.listen(path: path)
        defer { Darwin.close(listener) }
        let feed = CameraFeed(socketPath: path, sources: [.none, .emulated])
        defer { feed.stop() }
        feed.handle("camera 1 on 320 240 15")
        let fd = try UnixSocket.accept(listener)
        // Answered at once on this thread, as avo-vmm does: the feed waits
        // 2 s for the answer, less than a busy test run can take to come
        // back to an async read.
        var hello = [UInt8](repeating: 0, count: 12)
        var got = 0
        while got < hello.count {
            let n = hello.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, $0.count - got) }
            guard n > 0 else { break }
            got += n
        }
        #expect(Data(hello) == Data("camera feed\n".utf8))
        #expect(CameraFeed.writeAll(fd, Data("ok\n".utf8)))
        let stream = FileDescriptorStream(fileDescriptor: fd, label: "fake-avo-vmm")
        defer { stream.close() }
        var reader = StreamReader(stream)
        for _ in 0..<2 {
            let header = try await reader.read(exactly: 16)
            let word = { (i: Int) in Int(header[i * 4]) | Int(header[i * 4 + 1]) << 8 | Int(header[i * 4 + 2]) << 16 | Int(header[i * 4 + 3]) << 24 }
            #expect(word(0) == 1 && word(1) == 320 && word(2) == 240)
            let jpeg = try await reader.read(exactly: word(3))
            #expect(size(jpeg)! == (320, 240))
        }
        // A camera Android does not stream shows nothing.
        feed.handle("camera 0 on 320 240 15")
        feed.handle("camera 1 off")
    }
}
