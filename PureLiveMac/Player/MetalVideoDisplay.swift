import CoreMedia
import CoreVideo
import Foundation
import Metal
import QuartzCore
import VideoToolbox

/// Hardware-decode display path that draws NV12 frames with Metal.
/// Frames are presented only when a new decoded image arrives.
final class MetalVideoDisplay: NSObject {
    let layer = CAMetalLayer()
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private let lock = NSLock()
    private var pending: CVPixelBuffer?
    private var drawing = false
    private(set) var hardwareAccelerated = false
    private(set) var presentedFirstFrame = false
    var onFirstFrame: (() -> Void)?
    var onDecode: (() -> Void)?
    var onDrop: (() -> Void)?
    var onPresent: (() -> Void)?
    var onFailure: ((String) -> Void)?
    private var presentCount = 0

    static func make() -> MetalVideoDisplay? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue()
        else { return nil }
        do {
            let library = try device.makeLibrary(source: shaderSource, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "vs_main")
            descriptor.fragmentFunction = library.makeFunction(name: "fs_main")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            return MetalVideoDisplay(device: device, commandQueue: commandQueue, pipeline: pipeline)
        } catch {
            return nil
        }
    }

    private init(device: MTLDevice, commandQueue: MTLCommandQueue, pipeline: MTLRenderPipelineState) {
        self.device = device
        self.commandQueue = commandQueue
        self.pipeline = pipeline
        super.init()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer.contentsGravity = .resizeAspect
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
    }

    func configure(format: CMVideoFormatDescription) throws {
        flush()
        self.format = format
        var session: VTDecompressionSession?
        let decoderSpec: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true,
        ]
        let imageAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
        ]
        var callback = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: metalDecompressionCallback,
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: imageAttrs as CFDictionary,
            outputCallback: &callback,
            decompressionSessionOut: &session
        )
        guard status == noErr, let session else {
            throw SiteError.message("无法创建 Metal 硬解会话")
        }
        self.session = session
        hardwareAccelerated = Self.sessionUsesHardware(session)
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    }

    func decode(_ sample: CMSampleBuffer) {
        guard let session else { return }
        var flagsOut = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sample,
            flags: [._EnableAsynchronousDecompression],
            frameRefcon: nil,
            infoFlagsOut: &flagsOut
        )
        if status != noErr {
            onFailure?("Metal 硬解失败（\(status)）")
        }
    }

    func flush() {
        if let session {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        lock.lock()
        pending = nil
        lock.unlock()
        presentedFirstFrame = false
        presentCount = 0
    }

    fileprivate func handleDecoded(status: OSStatus, imageBuffer: CVImageBuffer?, pts: CMTime) {
        guard status == noErr, let imageBuffer else { return }
        onDecode?()
        lock.lock()
        if pending != nil {
            lock.unlock()
            onDrop?()
            lock.lock()
        }
        pending = imageBuffer
        let shouldDraw = !drawing
        if shouldDraw { drawing = true }
        lock.unlock()
        if shouldDraw {
            DispatchQueue.main.async { [weak self] in
                self?.drawPending()
            }
        }
        _ = pts
    }

    private func drawPending() {
        lock.lock()
        let image = pending
        pending = nil
        lock.unlock()
        guard let image else {
            lock.lock()
            drawing = false
            lock.unlock()
            return
        }
        render(image)
        presentCount += 1
        if presentCount == 1 || presentCount % 30 == 0 {
            onPresent?()
        }
        if !presentedFirstFrame {
            presentedFirstFrame = true
            onFirstFrame?()
        }
        lock.lock()
        let more = pending != nil
        if !more { drawing = false }
        lock.unlock()
        if more {
            DispatchQueue.main.async { [weak self] in
                self?.drawPending()
            }
        }
    }

    private func render(_ image: CVPixelBuffer) {
        guard let textureCache else { return }
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        if layer.drawableSize.width != CGFloat(width) || layer.drawableSize.height != CGFloat(height) {
            layer.drawableSize = CGSize(width: width, height: height)
        }
        guard let drawable = layer.nextDrawable() else { return }

        var yTextureRef: CVMetalTexture?
        var uvTextureRef: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, image, nil, .r8Unorm, width, height, 0, &yTextureRef
        )
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, image, nil, .rg8Unorm, width / 2, height / 2, 1, &uvTextureRef
        )
        guard let yTextureRef, let uvTextureRef,
              let yTexture = CVMetalTextureGetTexture(yTextureRef),
              let uvTexture = CVMetalTextureGetTexture(uvTextureRef),
              let commandBuffer = commandQueue.makeCommandBuffer()
        else { return }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(yTexture, index: 0)
        encoder.setFragmentTexture(uvTexture, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private static func sessionUsesHardware(_ session: VTDecompressionSession) -> Bool {
        var property: Unmanaged<CFTypeRef>?
        let copied = withUnsafeMutablePointer(to: &property) { pointer in
            VTSessionCopyProperty(
                session,
                key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                allocator: kCFAllocatorDefault,
                valueOut: UnsafeMutableRawPointer(pointer)
            )
        }
        guard copied == noErr, let property else { return true }
        let value = property.takeRetainedValue()
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return true
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };
    vertex VertexOut vs_main(uint vid [[vertex_id]]) {
        float2 positions[4] = { float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0), float2(1.0, 1.0) };
        float2 uvs[4] = { float2(0.0, 1.0), float2(1.0, 1.0), float2(0.0, 0.0), float2(1.0, 0.0) };
        VertexOut out;
        out.position = float4(positions[vid], 0.0, 1.0);
        out.uv = uvs[vid];
        return out;
    }
    fragment float4 fs_main(VertexOut in [[stage_in]],
                            texture2d<float> yTex [[texture(0)]],
                            texture2d<float> uvTex [[texture(1)]]) {
        constexpr sampler s(address::clamp_to_edge, filter::linear);
        float y = yTex.sample(s, in.uv).r;
        float2 uv = uvTex.sample(s, in.uv).rg - float2(0.5, 0.5);
        float r = y + 1.4020 * uv.y;
        float g = y - 0.344136 * uv.x - 0.714136 * uv.y;
        float b = y + 1.7720 * uv.x;
        return float4(r, g, b, 1.0);
    }
    """
}

private func metalDecompressionCallback(
    decompressionOutputRefCon: UnsafeMutableRawPointer?,
    sourceFrameRefCon: UnsafeMutableRawPointer?,
    status: OSStatus,
    infoFlags: VTDecodeInfoFlags,
    imageBuffer: CVImageBuffer?,
    presentationTimeStamp: CMTime,
    presentationDuration: CMTime
) {
    guard let decompressionOutputRefCon else { return }
    let display = Unmanaged<MetalVideoDisplay>.fromOpaque(decompressionOutputRefCon).takeUnretainedValue()
    display.handleDecoded(status: status, imageBuffer: imageBuffer, pts: presentationTimeStamp)
}
