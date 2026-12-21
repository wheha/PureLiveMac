import AppKit
import Foundation
import Libmpv
import Metal

/// Embeds libmpv for live FLV/HLS. The highest-quality URL and request headers
/// come from the existing site resolvers; this class only plays that stream.
final class MPVLivePlayer {
    let metalLayer = MetalLayer()
    let softwareLayer = CALayer()
    let usesSoftwareRenderer: Bool

    var videoLayer: CALayer {
        usesSoftwareRenderer && !forceHeadless ? softwareLayer : metalLayer
    }

    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?

    private(set) var decoderText = "等待画面"
    private(set) var hwdecCurrent = ""
    private(set) var videoCodec = ""
    private(set) var isReady = false
    var forceHeadless = false

    private var mpv: OpaquePointer?
    private var renderContext: OpaquePointer?
    private let queue = DispatchQueue(label: "app.purelive.mpv", qos: .userInitiated)
    private let renderQueue = DispatchQueue(label: "app.purelive.mpv.render", qos: .userInteractive)
    private var wakeupRetained = false
    private var renderRetained = false
    private var stopping = false
    private var currentURL: String?
    private var softwarePointer: UnsafeMutableRawPointer?
    private var softwareStride = 0
    private var softwareWidth = 0
    private var softwareHeight = 0

    init() {
        let deviceName = MTLCreateSystemDefaultDevice()?.name ?? ""
        usesSoftwareRenderer = deviceName.localizedCaseInsensitiveContains("Paravirtual")
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = NSColor.black.cgColor
        metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        softwareLayer.backgroundColor = NSColor.black.cgColor
        softwareLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        softwareLayer.contentsGravity = .resizeAspect
        softwareLayer.isOpaque = true
    }

    deinit {
        shutdown()
    }

    func play(url: URL, headers: [String: String]) {
        stopping = false
        isReady = false
        hwdecCurrent = ""
        videoCodec = ""
        decoderText = "正在打开"
        publishStatus()
        do {
            try ensureStarted()
            applyHeaders(headers)
            currentURL = url.absoluteString
            command("loadfile", args: [url.absoluteString, "replace"])
        } catch {
            fail(error.localizedDescription)
        }
    }

    func stop() {
        stopping = true
        currentURL = nil
        isReady = false
        guard mpv != nil else { return }
        command("stop", checkForErrors: false)
    }

    func setPaused(_ paused: Bool) {
        setProperty("pause", paused ? "yes" : "no")
    }

    func setVolume(_ volume: Float) {
        let value = Int((max(0, min(1, volume)) * 100).rounded())
        setProperty("volume", "\(value)")
    }

    func setMuted(_ muted: Bool) {
        setProperty("mute", muted ? "yes" : "no")
    }

    func shutdown() {
        stopping = true
        currentURL = nil
        guard let handle = mpv else { return }
        command("quit", checkForErrors: false)
        mpv_set_wakeup_callback(handle, nil, nil)
        if let renderContext {
            mpv_render_context_set_update_callback(renderContext, nil, nil)
            renderQueue.sync {
                mpv_render_context_free(renderContext)
            }
            self.renderContext = nil
        }
        queue.sync {
            if let handle = self.mpv {
                mpv_terminate_destroy(handle)
                self.mpv = nil
            }
        }
        if wakeupRetained {
            Unmanaged.passUnretained(self).release()
            wakeupRetained = false
        }
        if renderRetained {
            Unmanaged.passUnretained(self).release()
            renderRetained = false
        }
        if let softwarePointer {
            free(softwarePointer)
            self.softwarePointer = nil
        }
    }

    static func headerFields(from headers: [String: String]) -> String {
        headers
            .filter { key, _ in
                let lowered = key.lowercased()
                return lowered != "user-agent" && lowered != "referer" && lowered != "referrer"
            }
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: ",")
    }

    static func decoderDescription(hwdec: String, codec: String) -> String {
        let codecName = codec.isEmpty ? "" : " · \(codec.uppercased())"
        let lowered = hwdec.lowercased()
        if lowered.contains("videotoolbox") {
            return "libmpv · VideoToolbox\(codecName)"
        }
        if lowered.isEmpty || lowered == "no" || lowered == "none" {
            if codec.isEmpty {
                return "libmpv · 正在确认解码"
            }
            return "libmpv · 软件解码\(codecName)"
        }
        return "libmpv · \(hwdec)\(codecName)"
    }

    private func ensureStarted() throws {
        if mpv != nil { return }
        guard let handle = mpv_create() else {
            throw SiteError.message("无法创建 libmpv")
        }
        mpv = handle

        setOption("config", "no")
        setOption("osc", "no")
        setOption("osd-level", "0")
        setOption("input-default-bindings", "no")
        setOption("input-vo-keyboard", "no")
        setOption("ytdl", "no")
        setOption("idle", "yes")
        setOption("keep-open", "no")
        setOption("force-window", "no")
        setOption("terminal", "no")
        setOption("msg-level", "all=no")
        setOption("load-scripts", "no")
        applyVideoOutput()
        setOption("hwdec", "videotoolbox,videotoolbox-copy")
        setOption("hwdec-codecs", "all")
        setOption("profile", "low-latency")
        setOption("cache", "yes")
        setOption("cache-secs", "1")
        setOption("demuxer-readahead-secs", "1")
        setOption("demuxer-max-bytes", "8MiB")
        setOption("demuxer-max-back-bytes", "2MiB")
        setOption("cache-pause", "no")
        setOption("cache-pause-initial", "no")
        setOption("network-timeout", "15")
        setOption("video-latency-hacks", "yes")
        setOption("interpolation", "no")
        setOption("audio-pitch-correction", "yes")

        if !forceHeadless && !usesSoftwareRenderer {
            var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(metalLayer).toOpaque()))
            checkError(mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &wid))
        }

        let initialized = mpv_initialize(handle)
        if initialized < 0 {
            mpv_terminate_destroy(handle)
            mpv = nil
            throw SiteError.message("libmpv 初始化失败：\(String(cString: mpv_error_string(initialized)))")
        }

        if usesSoftwareRenderer && !forceHeadless {
            try startSoftwareRenderer(handle: handle)
        }

        mpv_observe_property(handle, 0, "hwdec-current", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 0, "video-codec", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 0, "paused-for-cache", MPV_FORMAT_FLAG)

        let retained = Unmanaged.passRetained(self)
        wakeupRetained = true
        mpv_set_wakeup_callback(handle, { context in
            guard let context else { return }
            let player = Unmanaged<MPVLivePlayer>.fromOpaque(context).takeUnretainedValue()
            player.readEvents()
        }, retained.toOpaque())
    }

    private func applyVideoOutput() {
        if forceHeadless {
            setOption("vo", "null")
            setOption("ao", "null")
            return
        }
        // MoltenVK crashes on this VM's paravirtual GPU while creating LUT
        // textures. Real Macs keep gpu-next; the virtual GPU uses the software
        // render API so frames can still appear.
        if usesSoftwareRenderer {
            setOption("vo", "libmpv")
        } else {
            setOption("vo", "gpu-next")
            setOption("gpu-api", "vulkan")
            setOption("gpu-context", "moltenvk")
        }
    }

    private func startSoftwareRenderer(handle: OpaquePointer) throws {
        let apiType = strdup(MPV_RENDER_API_TYPE_SW)
        defer { free(apiType) }
        var params = [
            mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: apiType),
            mpv_render_param(),
        ]
        let created = mpv_render_context_create(&renderContext, handle, &params)
        guard created >= 0, renderContext != nil else {
            throw SiteError.message("libmpv 软件渲染初始化失败")
        }
        let retained = Unmanaged.passRetained(self)
        renderRetained = true
        mpv_render_context_set_update_callback(renderContext, { context in
            guard let context else { return }
            let player = Unmanaged<MPVLivePlayer>.fromOpaque(context).takeUnretainedValue()
            player.renderSoftwareFrame()
        }, retained.toOpaque())
    }

    private func renderSoftwareFrame() {
        renderQueue.async { [weak self] in
            guard let self, let renderContext = self.renderContext, !self.stopping else { return }
            _ = mpv_render_context_update(renderContext)
            let scale = self.softwareLayer.contentsScale
            let width = max(Int(self.softwareLayer.bounds.width * scale), 2)
            let height = max(Int(self.softwareLayer.bounds.height * scale), 2)
            self.ensureSoftwareBuffer(width: width, height: height)
            guard let pointer = self.softwarePointer else { return }

            var size: [Int32] = [Int32(width), Int32(height)]
            var strideValue = self.softwareStride
            let format = strdup("rgb0")
            defer { free(format) }
            let rendered: Int32 = size.withUnsafeMutableBufferPointer { sizePtr in
                var params = [
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: sizePtr.baseAddress),
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: format),
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: &strideValue),
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: pointer),
                    mpv_render_param(),
                ]
                return mpv_render_context_render(renderContext, &params)
            }
            guard rendered >= 0 else { return }

            let byteCount = self.softwareStride * height
            let data = Data(bytes: pointer, count: byteCount)
            guard let provider = CGDataProvider(data: data as CFData) else { return }
            let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: self.softwareStride,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
            DispatchQueue.main.async {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.softwareLayer.contents = image
                CATransaction.commit()
            }
        }
    }

    private func ensureSoftwareBuffer(width: Int, height: Int) {
        let stride = ((width * 4 + 63) / 64) * 64
        if softwarePointer != nil, softwareWidth == width, softwareHeight == height, softwareStride == stride {
            return
        }
        if let softwarePointer {
            free(softwarePointer)
            self.softwarePointer = nil
        }
        var pointer: UnsafeMutableRawPointer?
        let status = posix_memalign(&pointer, 64, stride * height)
        guard status == 0 else { return }
        softwarePointer = pointer
        softwareStride = stride
        softwareWidth = width
        softwareHeight = height
    }

    private func applyHeaders(_ headers: [String: String]) {
        let userAgent = headers.first { $0.key.lowercased() == "user-agent" }?.value
        let referer = headers.first { key, _ in
            let lowered = key.lowercased()
            return lowered == "referer" || lowered == "referrer"
        }?.value
        setProperty("user-agent", userAgent ?? "")
        setProperty("referrer", referer ?? "")
        setProperty("http-header-fields", Self.headerFields(from: headers))
    }

    private func readEvents() {
        queue.async { [weak self] in
            guard let self else { return }
            while let handle = self.mpv {
                guard let event = mpv_wait_event(handle, 0) else { break }
                let eventID = event.pointee.event_id
                if eventID == MPV_EVENT_NONE { break }
                self.handle(event: event.pointee, handle: handle)
            }
        }
    }

    private func handle(event: mpv_event, handle: OpaquePointer) {
        switch event.event_id {
        case MPV_EVENT_FILE_LOADED, MPV_EVENT_VIDEO_RECONFIG:
            refreshDecoder(handle: handle)
        case MPV_EVENT_PROPERTY_CHANGE:
            refreshDecoder(handle: handle)
        case MPV_EVENT_END_FILE:
            guard !stopping, currentURL != nil else { return }
            let end = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee
            if end?.reason == MPV_END_FILE_REASON_ERROR {
                let code = end?.error ?? 0
                fail("libmpv 播放失败：\(String(cString: mpv_error_string(code)))")
            } else if end?.reason == MPV_END_FILE_REASON_EOF {
                fail("直播流已结束")
            }
        case MPV_EVENT_SHUTDOWN:
            mpv = nil
        default:
            break
        }
    }

    private func refreshDecoder(handle: OpaquePointer) {
        let hwdec = stringProperty("hwdec-current", handle: handle) ?? ""
        let codec = stringProperty("video-codec", handle: handle) ?? ""
        hwdecCurrent = hwdec
        videoCodec = codec
        if !hwdec.isEmpty {
            isReady = true
        }
        decoderText = Self.decoderDescription(hwdec: hwdec, codec: codec)
        publishStatus()
    }

    private func publishStatus() {
        let text = decoderText
        DispatchQueue.main.async { [weak self] in
            self?.onStatus?(text)
        }
    }

    private func fail(_ message: String) {
        decoderText = "播放失败"
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopping else { return }
            self.onFailure?(message)
        }
    }

    private func setOption(_ name: String, _ value: String) {
        guard let mpv else { return }
        let status = mpv_set_option_string(mpv, name, value)
        if status < 0 {
            NSLog("libmpv: failed to set %@=%@: %@", name, value, String(cString: mpv_error_string(status)))
        }
    }

    private func setProperty(_ name: String, _ value: String) {
        guard let mpv else { return }
        checkError(mpv_set_property_string(mpv, name, value))
    }

    private func stringProperty(_ name: String, handle: OpaquePointer) -> String? {
        guard let cString = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(cString) }
        return String(cString: cString)
    }

    private func command(_ command: String, args: [String] = [], checkForErrors: Bool = true) {
        guard let mpv else { return }
        var cArgs: [UnsafePointer<CChar>?] = ([command] + args).map { UnsafePointer(strdup($0)) }
        cArgs.append(nil)
        defer {
            for pointer in cArgs where pointer != nil {
                free(UnsafeMutablePointer(mutating: pointer!))
            }
        }
        let status = mpv_command(mpv, &cArgs)
        if checkForErrors {
            checkError(status)
        }
    }

    private func checkError(_ status: CInt) {
        if status < 0 {
            NSLog("libmpv: \(String(cString: mpv_error_string(status)))")
        }
    }
}
