import Metal

/// The kinds of snowflakes, and the steps that grow them on the GPU.
enum Crystals {
    enum SetupError: Error { case growing }

    /// Sorted: the first ones are lacy and light, the last ones are solid plates.
    /// Add a line here (and one to `CrystalSizeCrystals`) to invent a new snowflake.
    static let recipes: [CrystalRecipe] = [
        CrystalRecipe(water: 0.50, frost: 0,      laterFrost: 0,      change: 1),
        CrystalRecipe(water: 0.50, frost: 0.001,  laterFrost: 0.001,  change: 1),
        CrystalRecipe(water: 0.40, frost: 0.03,   laterFrost: 0.0005, change: 0.35),
        CrystalRecipe(water: 0.55, frost: 0.02,   laterFrost: 0.001,  change: 0.4),
        CrystalRecipe(water: 0.50, frost: 0.02,   laterFrost: 0.0001, change: 0.5),
        CrystalRecipe(water: 0.50, frost: 0.003,  laterFrost: 0.003,  change: 1),
        CrystalRecipe(water: 0.45, frost: 0.05,   laterFrost: 0.003,  change: 0.4),
        CrystalRecipe(water: 0.50, frost: 0.004,  laterFrost: 0.004,  change: 1),
        CrystalRecipe(water: 0.50, frost: 0.0001, laterFrost: 0.05,   change: 0.7),
        CrystalRecipe(water: 0.40, frost: 0.001,  laterFrost: 0.05,   change: 0.6),
        CrystalRecipe(water: 0.50, frost: 0.003,  laterFrost: 0.03,   change: 0.5),
        CrystalRecipe(water: 0.20, frost: 0.02,   laterFrost: 0.1,    change: 0.5)
    ]
    static let clumps = 4
    static var count: Int { recipes.count + clumps }

    private static let pictureSize = 512
    /// Enough for the slowest recipe. The others stop when their arms are long enough.
    private static let steps = 1700

    /// Grows all crystals at the same time and returns one picture for each.
    static func grow(device: MTLDevice, library: MTLLibrary, commandBuffer: MTLCommandBuffer) throws -> MTLTexture {
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw SetupError.growing }
            return try device.makeComputePipelineState(function: function)
        }
        let findFreeWater = try pipeline("findFreeWater")
        let growCrystal = try pipeline("growCrystal")
        let bakeCrystals = try pipeline("bakeCrystals")

        // Air with the same water everywhere, and one frozen cell in the middle.
        let cells = CrystalSize.columns.rawValue * CrystalSize.rows.rawValue
        var air = recipes.flatMap { Array(repeating: $0.water, count: cells) }
        for crystal in recipes.indices { air[crystal * cells] = 1 }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: pictureSize,
                                                                  height: pictureSize, mipmapped: true)
        descriptor.textureType = .type2DArray
        descriptor.arrayLength = count
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        let length = MemoryLayout<Float>.stride * air.count
        guard let water = device.makeBuffer(bytes: air, length: length, options: .storageModeShared),
              let freeWater = device.makeBuffer(length: length, options: .storageModePrivate),
              let pictures = device.makeTexture(descriptor: descriptor),
              let encoder = commandBuffer.makeComputeCommandEncoder() else { throw SetupError.growing }
        pictures.label = "Crystals"

        encoder.setBuffer(water, offset: 0, index: BufferIndex.water.rawValue)
        encoder.setBuffer(freeWater, offset: 0, index: BufferIndex.freeWater.rawValue)
        encoder.setBytes(recipes, length: MemoryLayout<CrystalRecipe>.stride * recipes.count,
                         index: BufferIndex.recipes.rawValue)
        encoder.setTexture(pictures, index: TextureIndex.crystals.rawValue)
        let group = MTLSize(width: 8, height: 8, depth: 1)
        let honeycomb = MTLSize(width: CrystalSize.columns.rawValue / 8, height: CrystalSize.rows.rawValue / 8,
                                depth: recipes.count)
        for _ in 0..<steps {
            encoder.setComputePipelineState(findFreeWater)
            encoder.dispatchThreadgroups(honeycomb, threadsPerThreadgroup: group)
            encoder.setComputePipelineState(growCrystal)
            encoder.dispatchThreadgroups(honeycomb, threadsPerThreadgroup: group)
        }
        encoder.setComputePipelineState(bakeCrystals)
        encoder.dispatchThreadgroups(MTLSize(width: pictureSize / 8, height: pictureSize / 8, depth: count),
                                     threadsPerThreadgroup: group)
        encoder.endEncoding()

        // Smaller copies, for flakes that are far away or out of focus.
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { throw SetupError.growing }
        blit.generateMipmaps(for: pictures)
        blit.endEncoding()
        return pictures
    }
}
