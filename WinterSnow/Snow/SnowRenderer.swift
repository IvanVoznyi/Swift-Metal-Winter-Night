import MetalKit

@MainActor
final class SnowRenderer: NSObject, MTKViewDelegate {
    enum SetupError: Error {
        case commandQueue
        case shaderLibrary
        case buffer
        case noise
    }

    static let outputPixelFormat = MTLPixelFormat.bgra8Unorm_srgb
    /// For HDR screens: linear numbers that may be larger than 1.
    static let outputPixelFormatHDR = MTLPixelFormat.rgba16Float
    private static let hdrPixelFormat = MTLPixelFormat.rgba16Float

    /// Seconds until the movement repeats without a seam.
    private static let loopDuration: Double = 20
    /// The smoke is drawn this many times smaller in each direction.
    private static let smokeScale = 4
    /// The short side of the pictures for the shine, the same on every screen.
    private static let shineSize = 270
    private static let noiseSize = 128
    private static let flowSize = 64
    /// The space is cut into slices, from far to near. In each one, the smoke is drawn first and
    /// then the particles inside of it. So smoke lies behind, between and in front of the snow.
    private static let slices = [SmokeUniforms(nearest: 4.2, farthest: 7.5, night: 1, steps: 6),
                                 SmokeUniforms(nearest: 2.3, farthest: 4.2, night: 0, steps: 6),
                                 SmokeUniforms(nearest: 1.25, farthest: 2.3, night: 0, steps: 6),
                                 SmokeUniforms(nearest: 0.35, farthest: 1.25, night: 0, steps: 6)]

    /// The lines of a star: the angle in degrees, and the length as a part of the short side.
    private static let starLines: [(angle: Float, length: Float)] = [(90, 0.13), (30, 0.09), (150, 0.09)]

    var configuration = SnowConfiguration()
    /// How much brighter than normal white the screen can be right now. 1 is a normal screen.
    var headroom: Float = 1
    /// Called when the window comes to a screen that can, or cannot, show HDR.
    var onHDRScreenChange: ((Bool) -> Void)?
    private var isOnHDRScreen = false

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let smokePipeline: MTLRenderPipelineState
    private let backdropPipeline: MTLRenderPipelineState
    private let veilPipeline: MTLRenderPipelineState
    private let particlePipeline: MTLRenderPipelineState
    private let wakePipeline: MTLRenderPipelineState
    private let downsamplePipeline: MTLRenderPipelineState
    private let upsamplePipeline: MTLRenderPipelineState
    private let starPipeline: MTLRenderPipelineState
    private let streakPipeline: MTLRenderPipelineState
    private let streakAddPipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState
    private let compositePipelineHDR: MTLRenderPipelineState

    private let particleBuffer: MTLBuffer
    /// For each slice, the part of the buffer with its particles.
    private let ranges: [Range<Int>]
    private let noiseTexture: MTLTexture
    private let flowTexture: MTLTexture
    private let crystalTexture: MTLTexture

    private var smokeTextures: [MTLTexture] = []
    /// What the snow of the current slice does to the smoke: the movement, and the light of the lamps.
    private var wakeTextures: [MTLTexture] = []
    private var sceneTexture: MTLTexture?
    private var bloomTextures: [MTLTexture] = []
    /// The flashes of the snowflakes, one line of the stars, and all finished stars.
    private var shineTextures: [MTLTexture] = []

    private var clock: Double = 0
    private var lastFrameTime: CFTimeInterval?

    init(device: MTLDevice, library: MTLLibrary? = nil) throws {
        guard let commandQueue = device.makeCommandQueue() else { throw SetupError.commandQueue }
        guard let library = library ?? device.makeDefaultLibrary() else { throw SetupError.shaderLibrary }
        self.device = device
        self.commandQueue = commandQueue

        func pipeline(_ vertex: String, _ fragment: String,
                      format: MTLPixelFormat = SnowRenderer.hdrPixelFormat,
                      blending: MTLBlendFactor? = nil, targets: Int = 1) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "\(vertex) + \(fragment)"
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            for index in 0..<targets {
                let attachment = descriptor.colorAttachments[index]!
                attachment.pixelFormat = format
                guard let blending else { continue }
                // new light + what is left of the old picture
                attachment.isBlendingEnabled = true
                attachment.sourceRGBBlendFactor = .one
                attachment.destinationRGBBlendFactor = blending
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationAlphaBlendFactor = blending
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        smokePipeline = try pipeline("fullscreenVertex", "smokeFragment")
        backdropPipeline = try pipeline("fullscreenVertex", "backdropFragment")
        veilPipeline = try pipeline("fullscreenVertex", "backdropFragment", blending: .oneMinusSourceAlpha)
        particlePipeline = try pipeline("particleVertex", "particleFragment", blending: .oneMinusSourceAlpha)
        wakePipeline = try pipeline("wakeVertex", "wakeFragment", blending: .one, targets: 2)
        downsamplePipeline = try pipeline("fullscreenVertex", "bloomDownsample")
        upsamplePipeline = try pipeline("fullscreenVertex", "bloomUpsample", blending: .one)
        starPipeline = try pipeline("starVertex", "starFragment", blending: .one)
        streakPipeline = try pipeline("fullscreenVertex", "shineStreak")
        streakAddPipeline = try pipeline("fullscreenVertex", "shineStreak", blending: .one)
        compositePipeline = try pipeline("fullscreenVertex", "compositeFragment", format: Self.outputPixelFormat)
        compositePipelineHDR = try pipeline("fullscreenVertex", "compositeFragment",
                                            format: Self.outputPixelFormatHDR)

        let field = SnowField()
        ranges = Self.slices.map { field.range(nearest: $0.nearest, farthest: $0.farthest) }
        guard let buffer = device.makeBuffer(bytes: field.particles,
                                             length: MemoryLayout<Particle>.stride * field.particles.count,
                                             options: .storageModeShared) else { throw SetupError.buffer }
        buffer.label = "Particles"
        particleBuffer = buffer
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { throw SetupError.noise }
        func bake(_ name: String, _ index: TextureIndex, size: Int, format: MTLPixelFormat,
                  from source: MTLTexture? = nil) throws -> MTLTexture {
            guard let function = library.makeFunction(name: name) else { throw SetupError.noise }
            return try Self.bake(try device.makeComputePipelineState(function: function), into: index, size: size,
                                 format: format, from: source, commandBuffer: commandBuffer)
        }
        noiseTexture = try bake("bakeNoise", .noise, size: Self.noiseSize, format: .r16Float)
        flowTexture = try bake("bakeFlow", .flow, size: Self.flowSize, format: .rgba16Float, from: noiseTexture)
        crystalTexture = try Crystals.grow(device: device, library: library, commandBuffer: commandBuffer)
        commandBuffer.commit()
        super.init()
    }

    /// Lets the GPU fill a block of numbers. This happens once.
    private static func bake(_ pipeline: MTLComputePipelineState, into index: TextureIndex, size: Int,
                             format: MTLPixelFormat, from source: MTLTexture?,
                             commandBuffer: MTLCommandBuffer) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = format
        descriptor.width = size
        descriptor.height = size
        descriptor.depth = size
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = pipeline.device.makeTexture(descriptor: descriptor),
              let encoder = commandBuffer.makeComputeCommandEncoder() else { throw SetupError.noise }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: TextureIndex.noise.rawValue)
        encoder.setTexture(texture, index: index.rawValue)
        encoder.dispatchThreadgroups(MTLSize(width: size / 4, height: size / 4, depth: size / 4),
                                     threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        encoder.endEncoding()
        return texture
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        // The limit avoids a jump after the app was paused or in the background.
        let elapsed = min(now - (lastFrameTime ?? now), 0.1)
        lastFrameTime = now
        advance(by: elapsed)

        let isHDRScreen = view.possibleHeadroom > 1.01
        if isHDRScreen != isOnHDRScreen {
            isOnHDRScreen = isHDRScreen
            onHDRScreenChange?(isHDRScreen)
        }
        headroom = view.headroom   // the system changes it with the brightness of the screen

        guard let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        encode(into: drawable.texture, commandBuffer: commandBuffer)
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Frame

    func advance(by seconds: Double) {
        clock += seconds * Double(configuration.speed)
        clock -= (clock / Self.loopDuration).rounded(.down) * Self.loopDuration
    }

    /// Draws the current moment into any texture that uses one of the two output formats.
    func encode(into target: MTLTexture, commandBuffer: MTLCommandBuffer) {
        updateTextures(width: target.width, height: target.height)
        guard let sceneTexture, !smokeTextures.isEmpty, !bloomTextures.isEmpty, shineTextures.count == 3 else { return }
        let uniforms = makeUniforms(width: Float(target.width), height: Float(target.height))

        for (index, slice) in Self.slices.enumerated() {
            encodePass("Wakes", into: wakeTextures, load: .clear, commandBuffer: commandBuffer) { encoder in
                setParticles(encoder, uniforms: uniforms)
                encoder.setRenderPipelineState(wakePipeline)
                drawParticles(encoder, slice: index)
            }
            encodeSmoke(slice, into: smokeTextures[index], uniforms: uniforms, commandBuffer: commandBuffer)
        }
        encodeScene(into: sceneTexture, uniforms: uniforms, commandBuffer: commandBuffer)
        encodeBloom(from: sceneTexture, commandBuffer: commandBuffer)
        encodeShine(uniforms: uniforms, commandBuffer: commandBuffer)

        encodePass("Composite", into: [target], load: .dontCare, commandBuffer: commandBuffer) { encoder in
            var bloom = BloomUniforms()
            bloom.strength = configuration.isGlowOn ? 0.035 * configuration.bloom : 0
            bloom.exposure = configuration.brightness
            let isHDR = target.pixelFormat == Self.outputPixelFormatHDR
            bloom.headroom = isHDR ? max(headroom, 1) : 1
            encoder.setRenderPipelineState(isHDR ? compositePipelineHDR : compositePipeline)
            encoder.setFragmentTexture(sceneTexture, index: TextureIndex.source.rawValue)
            encoder.setFragmentTexture(bloomTextures[0], index: TextureIndex.bloom.rawValue)
            encoder.setFragmentTexture(shineTextures[2], index: TextureIndex.shine.rawValue)
            encoder.setFragmentBytes(&bloom, length: MemoryLayout<BloomUniforms>.stride,
                                     index: BufferIndex.bloom.rawValue)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }

    private func encodeSmoke(_ slice: SmokeUniforms, into texture: MTLTexture,
                             uniforms: SnowUniforms, commandBuffer: MTLCommandBuffer) {
        encodePass("Smoke", into: [texture], load: .dontCare, commandBuffer: commandBuffer) { encoder in
            var uniforms = uniforms, slice = slice
            var colors = configuration.colors.smoke.shaderValue
            encoder.setRenderPipelineState(smokePipeline)
            encoder.setFragmentTexture(noiseTexture, index: TextureIndex.noise.rawValue)
            encoder.setFragmentTexture(flowTexture, index: TextureIndex.flow.rawValue)
            encoder.setFragmentTexture(wakeTextures[0], index: TextureIndex.wake.rawValue)
            encoder.setFragmentTexture(wakeTextures[1], index: TextureIndex.lamps.rawValue)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride,
                                     index: BufferIndex.uniforms.rawValue)
            encoder.setFragmentBytes(&colors, length: MemoryLayout<Palette>.stride,
                                     index: BufferIndex.palette.rawValue)
            encoder.setFragmentBytes(&slice, length: MemoryLayout<SmokeUniforms>.stride,
                                     index: BufferIndex.smoke.rawValue)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }

    /// What the four kinds look like right now, in the order of `ParticleKind`.
    private func makeStyles() -> [KindStyle] {
        let colors = configuration.colors, amounts = configuration.amounts
        func style(_ palette: SnowPalette, _ amount: Float, drift: Float) -> KindStyle {
            KindStyle(colors: palette.shaderValue, amount: amount / SnowField.reserve, drift: drift)
        }
        return [style(colors.dust, amounts.dust, drift: 1),
                style(colors.bokeh, amounts.bokeh, drift: 0.35),   // lights are calmer than snow
                style(colors.glints, amounts.glints, drift: 1),
                style(colors.snowflakes, amounts.snowflakes, drift: 1)]
    }

    /// What the vertex functions of the particles need, for the wakes and for the picture.
    private func setParticles(_ encoder: MTLRenderCommandEncoder, uniforms: SnowUniforms) {
        var uniforms = uniforms
        let styles = makeStyles()
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride,
                               index: BufferIndex.uniforms.rawValue)
        encoder.setVertexBytes(styles, length: MemoryLayout<KindStyle>.stride * styles.count,
                               index: BufferIndex.palette.rawValue)
        encoder.setVertexTexture(flowTexture, index: TextureIndex.flow.rawValue)
    }

    private func drawParticles(_ encoder: MTLRenderCommandEncoder, slice: Int) {
        // The offset makes instance 0 the first particle of this slice.
        encoder.setVertexBuffer(particleBuffer, offset: MemoryLayout<Particle>.stride * ranges[slice].lowerBound,
                                index: BufferIndex.particles.rawValue)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                               instanceCount: ranges[slice].count)
    }

    private func encodeScene(into texture: MTLTexture, uniforms: SnowUniforms, commandBuffer: MTLCommandBuffer) {
        encodePass("Snow", into: [texture], load: .dontCare, commandBuffer: commandBuffer) { encoder in
            setParticles(encoder, uniforms: uniforms)
            encoder.setFragmentTexture(crystalTexture, index: TextureIndex.crystals.rawValue)
            for (index, smoke) in smokeTextures.enumerated() {
                // The farthest smoke replaces the old picture. The others lie over the snow so far.
                encoder.setRenderPipelineState(index == 0 ? backdropPipeline : veilPipeline)
                encoder.setFragmentTexture(smoke, index: TextureIndex.source.rawValue)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

                encoder.setRenderPipelineState(particlePipeline)
                encoder.setVertexTexture(smoke, index: TextureIndex.source.rawValue)
                drawParticles(encoder, slice: index)
            }
        }
    }

    private func encodeBloom(from scene: MTLTexture, commandBuffer: MTLCommandBuffer) {
        func filter(_ label: String, _ pipeline: MTLRenderPipelineState, from source: MTLTexture,
                    to target: MTLTexture, load: MTLLoadAction, strength: Float) {
            encodePass(label, into: [target], load: load, commandBuffer: commandBuffer) { encoder in
                var bloom = BloomUniforms(texelSize: [1 / Float(source.width), 1 / Float(source.height)],
                                          strength: strength, exposure: 1, headroom: 1)
                encoder.setRenderPipelineState(pipeline)
                encoder.setFragmentTexture(source, index: TextureIndex.source.rawValue)
                encoder.setFragmentBytes(&bloom, length: MemoryLayout<BloomUniforms>.stride,
                                         index: BufferIndex.bloom.rawValue)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        }

        var source = scene
        for (level, target) in bloomTextures.enumerated() {
            filter("Bloom down \(level)", downsamplePipeline, from: source, to: target,
                   load: .dontCare, strength: 1)
            source = target
        }
        for level in stride(from: bloomTextures.count - 1, to: 0, by: -1) {
            filter("Bloom up \(level)", upsamplePipeline, from: bloomTextures[level], to: bloomTextures[level - 1],
                   load: .load, strength: 0.9)
        }
    }

    /// Each line of a star needs two passes. The second one adds its line to the finished stars.
    private func encodeShine(uniforms: SnowUniforms, commandBuffer: MTLCommandBuffer) {
        let flashes = shineTextures[0], line = shineTextures[1], stars = shineTextures[2]
        guard configuration.isShineOn else {   // an empty picture, so the last pass needs no special case
            return encodePass("No shine", into: [stars], load: .clear, commandBuffer: commandBuffer) { _ in }
        }
        encodePass("Flashes", into: [flashes], load: .clear, commandBuffer: commandBuffer) { encoder in
            setParticles(encoder, uniforms: uniforms)
            encoder.setRenderPipelineState(starPipeline)
            for slice in Self.slices.indices { drawParticles(encoder, slice: slice) }
        }

        func streak(from source: MTLTexture, to target: MTLTexture, pipeline: MTLRenderPipelineState,
                    load: MTLLoadAction, uniforms: ShineUniforms) {
            encodePass("Shine line", into: [target], load: load, commandBuffer: commandBuffer) { encoder in
                var uniforms = uniforms
                encoder.setRenderPipelineState(pipeline)
                encoder.setFragmentTexture(source, index: TextureIndex.source.rawValue)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShineUniforms>.stride,
                                         index: BufferIndex.shine.rawValue)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        }

        let size = SIMD2(Float(stars.width), Float(stars.height))
        for (index, starLine) in Self.starLines.enumerated() {
            let angle = starLine.angle * .pi / 180
            // 40 short steps are the whole way from the centre to the end of the line.
            let step = SIMD2(cos(angle), sin(angle)) * starLine.length * size.min() / 40 / size
            streak(from: flashes, to: line, pipeline: streakPipeline, load: .dontCare,
                   uniforms: ShineUniforms(stepLength: step, falloff: 0.1, strength: 1))
            streak(from: line, to: stars, pipeline: streakAddPipeline, load: index == 0 ? .clear : .load,
                   uniforms: ShineUniforms(stepLength: 9 * step, falloff: 0.9, strength: configuration.shine))
        }
    }

    private func encodePass(_ label: String, into textures: [MTLTexture], load: MTLLoadAction,
                            commandBuffer: MTLCommandBuffer, body: (MTLRenderCommandEncoder) -> Void) {
        let descriptor = MTLRenderPassDescriptor()
        for (index, texture) in textures.enumerated() {
            descriptor.colorAttachments[index].texture = texture
            descriptor.colorAttachments[index].loadAction = load
            descriptor.colorAttachments[index].storeAction = .store
            descriptor.colorAttachments[index].clearColor = MTLClearColor()
        }
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = label
        body(encoder)
        encoder.endEncoding()
    }

    // MARK: - Per-frame data

    private func makeUniforms(width: Float, height: Float) -> SnowUniforms {
        var uniforms = SnowUniforms()
        uniforms.viewportSize = [width, height]
        // Compares areas, not heights: a tall phone and a wide window look equally full.
        uniforms.unit = (width * height / (960 * 540)).squareRoot()
        uniforms.loopPosition = Float(clock / Self.loopDuration)
        uniforms.loopDuration = Float(Self.loopDuration)
        uniforms.wind = configuration.wind
        uniforms.chaos = configuration.chaos
        uniforms.aperture = 15 * configuration.blur
        uniforms.smoke = configuration.smoke
        uniforms.breeze = configuration.breeze
        uniforms.pulse = configuration.pulse
        uniforms.collisions = configuration.collisions
        uniforms.swing = configuration.swing
        // A slow figure of eight. Near things move against it, far things with it.
        let turn = 2 * Float.pi * uniforms.loopPosition
        uniforms.camera = SIMD2(sin(turn), 0.5 * sin(2 * turn)) * 45 * configuration.cameraSway
        return uniforms
    }

    private func updateTextures(width: Int, height: Int) {
        guard width > 0, height > 0,
              sceneTexture?.width != width || sceneTexture?.height != height else { return }

        func texture(_ width: Int, _ height: Int, _ label: String) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.hdrPixelFormat,
                                                                      width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            let texture = device.makeTexture(descriptor: descriptor)
            texture?.label = label
            return texture
        }

        func smallTexture(_ label: String) -> MTLTexture? {
            texture(max(width / Self.smokeScale, 1), max(height / Self.smokeScale, 1), label)
        }
        smokeTextures = Self.slices.compactMap { _ in smallTexture("Smoke") }
        wakeTextures = ["Wakes", "Lamps"].compactMap(smallTexture)
        sceneTexture = texture(width, height, "Scene HDR")
        let shineScale = Float(Self.shineSize) / Float(min(width, height))
        shineTextures = ["Flashes", "Shine line", "Shine"].compactMap { label in
            texture(Int(shineScale * Float(width)), Int(shineScale * Float(height)), label)
        }
        // More levels on larger screens keep the glow the same size relative to the picture.
        let shortSide = Float(min(width, height))
        let levels = min(max(Int(log2(shortSide / 16).rounded()), 1), 8)
        bloomTextures = (1...levels).compactMap { level in
            texture(max(width >> level, 1), max(height >> level, 1), "Bloom \(level)")
        }
    }
}
