#if os(visionOS) || os(macOS)
import RealityKit

/// The shape of the curved screen: a piece of an upright cylinder, hollow side towards the viewer.
nonisolated struct CurvedShape: Equatable {
    /// How far the screen bends, in radians from edge to edge.
    var angle: Float
    /// Straight distance between the two edges, and the height, in metres.
    var chord: Float
    var height: Float

    var radius: Float { chord / (2 * sin(angle / 2)) }
    /// How far the edges come forward of the middle.
    var depth: Float { radius * (1 - cos(angle / 2)) }

    /// The largest screen for a picture of `aspect` that fits. The picture runs along the arc, so nothing is stretched.
    init(angle: Float, aspect: Float, fitting size: SIMD2<Float>) {
        self.angle = angle
        let arcPerChord = angle / (2 * sin(angle / 2))
        chord = min(size.x, size.y * aspect / arcPerChord)
        height = chord * arcPerChord / aspect
    }

    /// Thin upright boxes along the arc, so looking at any part of the picture and tapping hits it.
    @MainActor func touchShapes(count: Int = 16) -> [ShapeResource] {
        let step = angle / Float(count)
        return (0 ..< count).map { i in
            let a = (Float(i) + 0.5) * step - angle / 2
            return ShapeResource.generateBox(width: radius * step * 1.05, height: height, depth: 0.01)
                .offsetBy(rotation: simd_quatf(angle: -a, axis: [0, 1, 0]), translation: [radius * sin(a), 0, radius * (1 - cos(a))])
        }
    }

    func mesh(segments: Int = 96) throws -> MeshResource {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = [], indices: [UInt32] = []
        for i in 0 ... segments {
            let t = Float(i) / Float(segments)
            let a = (t - 0.5) * angle
            for (y, v) in [(-height / 2, Float(0)), (height / 2, Float(1))] {
                positions.append([radius * sin(a), y, radius * (1 - cos(a))])
                normals.append([-sin(a), 0, cos(a)])
                uvs.append([t, v])
            }
            if i < segments {
                let b = UInt32(i * 2)
                indices += [b, b + 2, b + 3, b, b + 3, b + 1]
            }
        }
        var d = MeshDescriptor(name: "curved screen")
        d.positions = MeshBuffer(positions)
        d.normals = MeshBuffer(normals)
        d.textureCoordinates = MeshBuffer(uvs)
        d.primitives = .triangles(indices)
        return try MeshResource.generate(from: [d])
    }
}
#endif
