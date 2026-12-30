import UIKit
import RealityKit
import CoreLocation
import simd

// MARK: - High-Throughput RealityKit Mesh Batcher (Merges Thousands of Primitives into 1 GPU Draw Call)

struct LV3DMeshBatch {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var indices: [UInt32] = []

    private let maxVertices = 600_000

    mutating func reserve(vertices: Int, triangles: Int) {
        positions.reserveCapacity(min(maxVertices, vertices))
        normals.reserveCapacity(min(maxVertices, vertices))
        indices.reserveCapacity(min(maxVertices * 3, triangles * 3))
    }

    var isEmpty: Bool {
        positions.count < 3 || indices.count < 3
    }

    mutating func addQuad(
        _ p0: SIMD3<Float>,
        _ p1: SIMD3<Float>,
        _ p2: SIMD3<Float>,
        _ p3: SIMD3<Float>,
        normal: SIMD3<Float> = SIMD3<Float>(0, 1, 0)
    ) {
        guard positions.count + 4 < maxVertices else { return }
        let base = UInt32(positions.count)
        positions.append(p0)
        positions.append(p1)
        positions.append(p2)
        positions.append(p3)
        normals.append(normal)
        normals.append(normal)
        normals.append(normal)
        normals.append(normal)
        indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
    }

    mutating func addFlatDisc(center: SIMD3<Float>, radius: Float, sides: Int = 12) {
        guard radius > 0.05, sides >= 6, positions.count + sides + 1 < maxVertices else { return }
        let cIdx = UInt32(positions.count)
        let up = SIMD3<Float>(0, 1, 0)
        positions.append(center)
        normals.append(up)

        let ringStart = UInt32(positions.count)
        let step = (Float.pi * 2.0) / Float(sides)
        for i in 0..<sides {
            let a = Float(i) * step
            positions.append(SIMD3<Float>(center.x + cos(a) * radius, center.y, center.z + sin(a) * radius))
            normals.append(up)
        }
        for i in 0..<sides {
            let cur = ringStart + UInt32(i)
            let nxt = ringStart + UInt32((i + 1) % sides)
            indices.append(contentsOf: [cIdx, nxt, cur])
        }
    }

    mutating func addRaisedDisc(centerXZ: SIMD2<Float>, radius: Float, bottomY: Float, topY: Float, sides: Int = 10) {
        guard radius > 0.08, sides >= 6, positions.count + sides * 5 + 1 < maxVertices else { return }
        addFlatDisc(center: SIMD3<Float>(centerXZ.x, topY, centerXZ.y), radius: radius, sides: sides)
        let step = (Float.pi * 2.0) / Float(sides)
        for i in 0..<sides {
            let a0 = Float(i) * step
            let a1 = Float((i + 1) % sides) * step
            let c0 = cos(a0), s0 = sin(a0)
            let c1 = cos(a1), s1 = sin(a1)
            let p0B = SIMD3<Float>(centerXZ.x + c0 * radius, bottomY, centerXZ.y + s0 * radius)
            let p1B = SIMD3<Float>(centerXZ.x + c1 * radius, bottomY, centerXZ.y + s1 * radius)
            let p1T = SIMD3<Float>(centerXZ.x + c1 * radius, topY, centerXZ.y + s1 * radius)
            let p0T = SIMD3<Float>(centerXZ.x + c0 * radius, topY, centerXZ.y + s0 * radius)
            let n = simd_normalize(SIMD3<Float>((c0 + c1) * 0.5, 0, (s0 + s1) * 0.5))
            addQuad(p0B, p1B, p1T, p0T, normal: n)
        }
    }

    /// Adds a smooth mitered flat ribbon at `y` (or following each point's `.y` if `usePointY` is true).
    mutating func addFlatRibbon(
        points: [SIMD3<Float>],
        halfWidth: Float,
        y: Float,
        usePointY: Bool = false,
        addJoinDiscs: Bool = false,
        startCapRadius: Float = 0.0,
        endCapRadius: Float = 0.0
    ) {
        guard points.count >= 2, halfWidth > 0.01 else { return }
        var leftPts: [SIMD3<Float>] = []
        var rightPts: [SIMD3<Float>] = []
        leftPts.reserveCapacity(points.count)
        rightPts.reserveCapacity(points.count)

        for i in 0..<points.count {
            let p = points[i]
            let py = usePointY ? p.y : y
            var rx: Float = 0
            var rz: Float = 0
            if i > 0 {
                let dx = p.x - points[i - 1].x
                let dz = p.z - points[i - 1].z
                let l = hypot(dx, dz)
                if l > 1e-4 {
                    rx += -dz / l
                    rz += dx / l
                }
            }
            if i < points.count - 1 {
                let dx = points[i + 1].x - p.x
                let dz = points[i + 1].z - p.z
                let l = hypot(dx, dz)
                if l > 1e-4 {
                    rx += -dz / l
                    rz += dx / l
                }
            }
            let rl = hypot(rx, rz)
            let nx = rl > 1e-4 ? (rx / rl) : 1.0
            let nz = rl > 1e-4 ? (rz / rl) : 0.0
            leftPts.append(SIMD3<Float>(p.x - nx * halfWidth, py, p.z - nz * halfWidth))
            rightPts.append(SIMD3<Float>(p.x + nx * halfWidth, py, p.z + nz * halfWidth))
        }

        for i in 0..<(points.count - 1) {
            addQuad(leftPts[i], rightPts[i], rightPts[i + 1], leftPts[i + 1])
        }

        if addJoinDiscs && points.count >= 3 {
            for i in 1..<(points.count - 1) {
                let py = usePointY ? points[i].y : y
                addFlatDisc(center: SIMD3<Float>(points[i].x, py, points[i].z), radius: halfWidth, sides: 10)
            }
        }
        if startCapRadius > 0.05, let first = points.first {
            let py = usePointY ? first.y : y
            addFlatDisc(center: SIMD3<Float>(first.x, py, first.z), radius: startCapRadius, sides: 12)
        }
        if endCapRadius > 0.05, let last = points.last {
            let py = usePointY ? last.y : y
            addFlatDisc(center: SIMD3<Float>(last.x, py, last.z), radius: endCapRadius, sides: 12)
        }
    }

    /// Extrudes a true 3D raised concrete sidewalk curb block (`viền giả lập lề đường` with 3D side walls & top!).
    mutating func addRaisedCurbRibbon(
        points: [SIMD3<Float>],
        outerHalfWidth: Float,
        innerHalfWidth: Float,
        bottomY: Float,
        topY: Float,
        startCapRadius: Float,
        endCapRadius: Float
    ) {
        guard points.count >= 2, outerHalfWidth > innerHalfWidth + 0.04 else { return }

        var outL: [SIMD2<Float>] = []
        var inL: [SIMD2<Float>] = []
        var inR: [SIMD2<Float>] = []
        var outR: [SIMD2<Float>] = []
        var rightNormals: [SIMD2<Float>] = []
        outL.reserveCapacity(points.count)
        inL.reserveCapacity(points.count)
        inR.reserveCapacity(points.count)
        outR.reserveCapacity(points.count)
        rightNormals.reserveCapacity(points.count)

        for i in 0..<points.count {
            let p = points[i]
            var rx: Float = 0
            var rz: Float = 0
            if i > 0 {
                let dx = p.x - points[i - 1].x
                let dz = p.z - points[i - 1].z
                let l = hypot(dx, dz)
                if l > 1e-4 { rx += -dz / l; rz += dx / l }
            }
            if i < points.count - 1 {
                let dx = points[i + 1].x - p.x
                let dz = points[i + 1].z - p.z
                let l = hypot(dx, dz)
                if l > 1e-4 { rx += -dz / l; rz += dx / l }
            }
            let rl = hypot(rx, rz)
            let nx = rl > 1e-4 ? (rx / rl) : 1.0
            let nz = rl > 1e-4 ? (rz / rl) : 0.0
            rightNormals.append(SIMD2<Float>(nx, nz))
            outL.append(SIMD2<Float>(p.x - nx * outerHalfWidth, p.z - nz * outerHalfWidth))
            inL.append(SIMD2<Float>(p.x - nx * innerHalfWidth, p.z - nz * innerHalfWidth))
            inR.append(SIMD2<Float>(p.x + nx * innerHalfWidth, p.z + nz * innerHalfWidth))
            outR.append(SIMD2<Float>(p.x + nx * outerHalfWidth, p.z + nz * outerHalfWidth))
        }

        let up = SIMD3<Float>(0, 1, 0)
        for i in 0..<(points.count - 1) {
            let nR = SIMD3<Float>(rightNormals[i].x, 0, rightNormals[i].y)
            let nL = SIMD3<Float>(-rightNormals[i].x, 0, -rightNormals[i].y)

            // Left raised curb top + outer wall + inner road-facing curb wall
            addQuad(
                SIMD3<Float>(outL[i].x, topY, outL[i].y),
                SIMD3<Float>(inL[i].x, topY, inL[i].y),
                SIMD3<Float>(inL[i + 1].x, topY, inL[i + 1].y),
                SIMD3<Float>(outL[i + 1].x, topY, outL[i + 1].y),
                normal: up
            )
            addQuad(
                SIMD3<Float>(outL[i + 1].x, bottomY, outL[i + 1].y),
                SIMD3<Float>(outL[i].x, bottomY, outL[i].y),
                SIMD3<Float>(outL[i].x, topY, outL[i].y),
                SIMD3<Float>(outL[i + 1].x, topY, outL[i + 1].y),
                normal: nL
            )
            addQuad(
                SIMD3<Float>(inL[i].x, bottomY, inL[i].y),
                SIMD3<Float>(inL[i + 1].x, bottomY, inL[i + 1].y),
                SIMD3<Float>(inL[i + 1].x, topY, inL[i + 1].y),
                SIMD3<Float>(inL[i].x, topY, inL[i].y),
                normal: nR
            )

            // Right raised curb top + outer wall + inner road-facing curb wall
            addQuad(
                SIMD3<Float>(inR[i].x, topY, inR[i].y),
                SIMD3<Float>(outR[i].x, topY, outR[i].y),
                SIMD3<Float>(outR[i + 1].x, topY, outR[i + 1].y),
                SIMD3<Float>(inR[i + 1].x, topY, inR[i + 1].y),
                normal: up
            )
            addQuad(
                SIMD3<Float>(outR[i].x, bottomY, outR[i].y),
                SIMD3<Float>(outR[i + 1].x, bottomY, outR[i + 1].y),
                SIMD3<Float>(outR[i + 1].x, topY, outR[i + 1].y),
                SIMD3<Float>(outR[i].x, topY, outR[i].y),
                normal: nR
            )
            addQuad(
                SIMD3<Float>(inR[i + 1].x, bottomY, inR[i + 1].y),
                SIMD3<Float>(inR[i].x, bottomY, inR[i].y),
                SIMD3<Float>(inR[i].x, topY, inR[i].y),
                SIMD3<Float>(inR[i + 1].x, topY, inR[i + 1].y),
                normal: nL
            )
        }

        // Note: Interior/endpoint raised curb discs are ONLY placed slightly below road asphalt (`topY = asphaltY - 0.008`)
        // so curb edges frame intersections cleanly without blocking road asphalt!
        if startCapRadius > 0.05, let first = points.first {
            addRaisedDisc(centerXZ: SIMD2<Float>(first.x, first.z), radius: startCapRadius + (outerHalfWidth - innerHalfWidth), bottomY: bottomY, topY: bottomY + 0.055)
        }
        if endCapRadius > 0.05, let last = points.last {
            addRaisedDisc(centerXZ: SIMD2<Float>(last.x, last.z), radius: endCapRadius + (outerHalfWidth - innerHalfWidth), bottomY: bottomY, topY: bottomY + 0.055)
        }
    }

    /// Emits discrete, laser-crisp 3D rectangular road dashes (`vẽ các gạch dứt khoát, đừng lổm chổm`).
    mutating func addCrispDashedRibbon(
        points: [SIMD3<Float>],
        halfWidth: Float,
        y: Float,
        usePointY: Bool = false,
        dashLen: Float = 2.8,
        gapLen: Float = 3.4
    ) {
        guard points.count >= 2 else { return }
        let cycle = dashLen + gapLen
        var walked: Float = 0.0

        for i in 0..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            let dx = b.x - a.x
            let dz = b.z - a.z
            let segLen = hypot(dx, dz)
            guard segLen > 0.05 else { continue }

            let ux = dx / segLen
            let uz = dz / segLen
            let rx = -uz * halfWidth
            let rz = ux * halfWidth

            var localPos: Float = 0.0
            while localPos < segLen - 0.02 {
                let globalPos = walked + localPos
                let phase = globalPos.truncatingRemainder(dividingBy: cycle)
                if phase < dashLen {
                    let remInDash = dashLen - phase
                    let step = min(remInDash, segLen - localPos)
                    if step >= 0.45 {
                        let t0 = localPos / segLen
                        let t1 = (localPos + step) / segLen
                        let x0 = a.x + dx * t0
                        let z0 = a.z + dz * t0
                        let x1 = a.x + dx * t1
                        let z1 = a.z + dz * t1
                        let y0 = usePointY ? (a.y + (b.y - a.y) * t0) : y
                        let y1 = usePointY ? (a.y + (b.y - a.y) * t1) : y
                        addQuad(
                            SIMD3<Float>(x0 - rx, y0, z0 - rz),
                            SIMD3<Float>(x0 + rx, y0, z0 + rz),
                            SIMD3<Float>(x1 + rx, y1, z1 + rz),
                            SIMD3<Float>(x1 - rx, y1, z1 - rz)
                        )
                    }
                    localPos += step + 0.01
                } else {
                    let remInGap = cycle - phase
                    localPos += min(remInGap, segLen - localPos) + 0.01
                }
            }
            walked += segLen
        }
    }

    /// Adds a flat polygon (water lake / park) at `y`.
    mutating func addFlatPolygon(points: [SIMD3<Float>], y: Float) {
        var pts = points
        if pts.count > 3, let f = pts.first, let l = pts.last, hypot(f.x - l.x, f.z - l.z) < 0.08 {
            pts.removeLast()
        }
        let n = pts.count
        guard n >= 3, positions.count + n + 1 < maxVertices else { return }

        var cx: Float = 0, cz: Float = 0
        for p in pts { cx += p.x; cz += p.z }
        cx /= Float(n); cz /= Float(n)

        let up = SIMD3<Float>(0, 1, 0)
        let cIdx = UInt32(positions.count)
        positions.append(SIMD3<Float>(cx, y, cz))
        normals.append(up)

        let start = UInt32(positions.count)
        for p in pts {
            positions.append(SIMD3<Float>(p.x, y, p.z))
            normals.append(up)
        }
        for i in 0..<n {
            let cur = start + UInt32(i)
            let nxt = start + UInt32((i + 1) % n)
            indices.append(contentsOf: [cIdx, cur, nxt])
        }
    }

    /// Extrudes a 3D building polygon directly into a shared PBR building batch (`y = baseY .. topY`).
    mutating func addExtrudedBuilding(points: [SIMD3<Float>], baseY: Float = 0.0, topY: Float) {
        var pts = points
        if pts.count > 3, let f = pts.first, let l = pts.last, hypot(f.x - l.x, f.z - l.z) < 0.06 {
            pts.removeLast()
        }
        let n = pts.count
        guard n >= 3, topY > baseY + 0.5, positions.count + n * 5 + 2 < maxVertices else { return }

        for i in 0..<n {
            let a = pts[i]
            let b = pts[(i + 1) % n]
            let dx = b.x - a.x
            let dz = b.z - a.z
            let len = hypot(dx, dz)
            guard len > 0.05 else { continue }
            let normal = SIMD3<Float>(-dz / len, 0, dx / len)
            addQuad(
                SIMD3<Float>(a.x, baseY, a.z),
                SIMD3<Float>(b.x, baseY, b.z),
                SIMD3<Float>(b.x, topY, b.z),
                SIMD3<Float>(a.x, topY, a.z),
                normal: normal
            )
        }
        addFlatPolygon(points: pts, y: topY)
    }

    /// Adds a compact, single-contour muted 3D in-lane turn arrow (`span <= 0.94m` inside `3.20m` lane — never touches lane dividers!).
    mutating func addCompactTurnArrow(center: SIMD3<Float>, headingDeg: Double, token: String, y: Float) {
        let rad = Float(headingDeg * .pi / 180.0)
        // Forward unit vector (+X East, -Z North): heading 0 -> (0, -1), heading 90 -> (+1, 0)
        let fx = sin(rad)
        let fz = -cos(rad)
        // Right unit vector: heading 0 -> (+1, 0), heading 90 -> (0, +1)
        let rx = cos(rad)
        let rz = sin(rad)

        @inline(__always)
        func toWorld(_ lx: Float, _ lf: Float) -> SIMD3<Float> {
            SIMD3<Float>(center.x + rx * lx + fx * lf, y, center.z + rz * lx + fz * lf)
        }

        let low = token.lowercased()
        let hasLeft = low.contains("left")
        let hasRight = low.contains("right")
        let hasRev = low.contains("reverse")
        let hasThrough = low.contains("through") || (!hasLeft && !hasRight && !hasRev)

        // Main compact stem (-1.25m .. +0.35m, width 0.20m)
        let stemHalfW: Float = 0.10
        let stemTop: Float = hasThrough ? 0.45 : 0.22
        addQuad(toWorld(-stemHalfW, -1.25), toWorld(stemHalfW, -1.25), toWorld(stemHalfW, stemTop), toWorld(-stemHalfW, stemTop))

        if hasThrough {
            // Crisp triangular arrowhead (max width 0.56m)
            let baseIdx = UInt32(positions.count)
            guard positions.count + 3 < maxVertices else { return }
            let up = SIMD3<Float>(0, 1, 0)
            positions.append(toWorld(-0.28, 0.42))
            positions.append(toWorld(0.28, 0.42))
            positions.append(toWorld(0.0, 1.32))
            normals.append(contentsOf: [up, up, up])
            indices.append(contentsOf: [baseIdx, baseIdx + 1, baseIdx + 2])
        }

        if hasLeft {
            // Compact left branch (reaches x = -0.46m -> well inside +/-1.60m lane half-width!)
            addQuad(toWorld(-0.10, 0.05), toWorld(0.08, 0.22), toWorld(-0.26, 0.52), toWorld(-0.36, 0.34))
            if positions.count + 3 < maxVertices {
                let bIdx = UInt32(positions.count)
                let up = SIMD3<Float>(0, 1, 0)
                positions.append(toWorld(-0.22, 0.66))
                positions.append(toWorld(-0.40, 0.18))
                positions.append(toWorld(-0.48, 0.54))
                normals.append(contentsOf: [up, up, up])
                indices.append(contentsOf: [bIdx, bIdx + 1, bIdx + 2])
            }
        }

        if hasRight {
            // Compact right branch (reaches x = +0.46m -> well inside +/-1.60m lane half-width!)
            addQuad(toWorld(-0.08, 0.22), toWorld(0.10, 0.05), toWorld(0.36, 0.34), toWorld(0.26, 0.52))
            if positions.count + 3 < maxVertices {
                let bIdx = UInt32(positions.count)
                let up = SIMD3<Float>(0, 1, 0)
                positions.append(toWorld(0.40, 0.18))
                positions.append(toWorld(0.22, 0.66))
                positions.append(toWorld(0.48, 0.54))
                normals.append(contentsOf: [up, up, up])
                indices.append(contentsOf: [bIdx, bIdx + 1, bIdx + 2])
            }
        }

        if hasRev && !hasLeft {
            // Compact U-turn hook to the left (-0.46m max span)
            addQuad(toWorld(-0.36, 0.22), toWorld(0.10, 0.22), toWorld(0.10, 0.40), toWorld(-0.36, 0.40))
            addQuad(toWorld(-0.38, -0.22), toWorld(-0.20, -0.22), toWorld(-0.20, 0.38), toWorld(-0.38, 0.38))
            if positions.count + 3 < maxVertices {
                let bIdx = UInt32(positions.count)
                let up = SIMD3<Float>(0, 1, 0)
                positions.append(toWorld(-0.46, -0.20))
                positions.append(toWorld(-0.12, -0.20))
                positions.append(toWorld(-0.29, -0.62))
                normals.append(contentsOf: [up, up, up])
                indices.append(contentsOf: [bIdx, bIdx + 1, bIdx + 2])
            }
        }
    }

    func buildMesh(name: String) -> MeshResource? {
        guard !isEmpty else { return nil }
        var desc = MeshDescriptor(name: name)
        desc.positions = MeshBuffer(positions)
        desc.normals = MeshBuffer(normals)
        desc.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [desc])
    }
}

// MARK: - Procedural PBR RealityKit Asset Factory (Full-Map 3D World + QCVN 41:2019 + Bridges/Tunnels/Signals/Gantries)

enum LV3DAssetFactory {

    // MARK: - TextureResource Cache
    private static var textureCache: [String: TextureResource] = [:]

    private static func cachedTexture(key: String, size: CGSize, draw: (CGContext, CGRect) -> Void) -> TextureResource? {
        if let existing = textureCache[key] { return existing }
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            draw(ctx.cgContext, CGRect(origin: .zero, size: size))
        }
        guard let cgImg = image.cgImage else { return nil }
        guard let tex = try? TextureResource.generate(
            from: cgImg,
            withName: key,
            options: .init(semantic: .color)
        ) else {
            return nil
        }
        if textureCache.count > 96 {
            textureCache.removeAll(keepingCapacity: true)
        }
        textureCache[key] = tex
        return tex
    }

    // MARK: - Studio Backdrop Color Helper (100% Covers Apple Maps)
    static func studioTerrainUIColor(isDark: Bool) -> UIColor {
        isDark
            ? UIColor(red: 26/255, green: 32/255, blue: 44/255, alpha: 1.0)
            : UIColor(red: 221/255, green: 228/255, blue: 238/255, alpha: 1.0)
    }

    // MARK: - Full-Map Batched 3D RealityKit World Builder (Terrain + Water + Parks + 3D Curbs + Soft-Gray Roads + Markings + 3D Buildings)

    static func makeFullMapWorldBatchEntity(
        tiles: [PrecomputedHdTile],
        centerLocal: SIMD3<Float>,
        routeFallbackCoords: [CLLocationCoordinate2D],
        projection: LV3DENUProjection,
        isDark: Bool,
        maxRadiusM: Float = 1150.0
    ) -> Entity {
        let worldRoot = Entity()
        worldRoot.name = "LV3D_FullMapWorldBatch"

        // 1. Massive 4200m x 4200m Matte 3D Terrain Ground Plane (`y = -0.045m`) covering 100% of old Apple Maps!
        let groundMesh = MeshResource.generatePlane(width: 4200.0, depth: 4200.0)
        var groundMat = PhysicallyBasedMaterial()
        groundMat.baseColor = .init(tint: studioTerrainUIColor(isDark: isDark))
        groundMat.roughness = .init(floatLiteral: 0.92)
        groundMat.metallic = .init(floatLiteral: 0.02)
        let groundEntity = ModelEntity(mesh: groundMesh, materials: [groundMat])
        groundEntity.position = SIMD3<Float>(centerLocal.x, -0.045, centerLocal.z)
        worldRoot.addChild(groundEntity)

        var waterBatch = LV3DMeshBatch()
        var parkBatch = LV3DMeshBatch()
        var curbBatch = LV3DMeshBatch()
        var asphaltBatch = LV3DMeshBatch()
        var tunnelDeckBatch = LV3DMeshBatch()
        var tunnelWallBatch = LV3DMeshBatch()
        var tunnelDashBatch = LV3DMeshBatch()
        var whiteMarkBatch = LV3DMeshBatch()
        var yellowMarkBatch = LV3DMeshBatch()
        var buildingBatch = LV3DMeshBatch()

        curbBatch.reserve(vertices: 48_000, triangles: 24_000)
        asphaltBatch.reserve(vertices: 36_000, triangles: 20_000)
        whiteMarkBatch.reserve(vertices: 40_000, triangles: 20_000)
        buildingBatch.reserve(vertices: 45_000, triangles: 28_000)

        let asphaltY: Float = 0.068
        let curbBottomY: Float = 0.000
        let curbTopY: Float = 0.155
        let curbRimM: Float = Float(LaneTileCacheManager.outerCurbMarginM)
        let whiteY: Float = 0.088
        let yellowY: Float = 0.090
        let arrowY: Float = 0.092

        var seenSurfaceIds = Set<String>()
        var seenBuildingIds = Set<Int64>()
        var seenAreaIds = Set<Int64>()

        // Precompute nearby Vietnamese 3D landmark exclusion zones so generic urban blocks never overlap iconic 3D monuments!
        let landmarkExclusions: [(pos: SIMD3<Float>, rad: Float)] = Vietnam3DLandmarks.all.compactMap { lm in
            let p = projection.project(CLLocationCoordinate2D(latitude: lm.latitude, longitude: lm.longitude), altitude: 0)
            guard hypot(p.x - centerLocal.x, p.z - centerLocal.z) <= maxRadiusM + 200 else { return nil }
            return (p, Float(max(lm.baseWidthM, lm.baseDepthM)) * 0.72 + 10.0)
        }

        for tile in tiles {
            // A. 3D Rivers / Canals / Lakes & Emerald Parks
            for area in tile.landAreas where seenAreaIds.insert(area.id).inserted && area.coordinates.count >= 2 {
                let firstP = projection.project(area.coordinates[0], altitude: 0)
                guard hypot(firstP.x - centerLocal.x, firstP.z - centerLocal.z) <= maxRadiusM + 350 else { continue }
                let pts = area.coordinates.map { projection.project($0, altitude: 0) }
                if area.isWater {
                    if area.isRibbon {
                        waterBatch.addFlatRibbon(points: pts, halfWidth: Float(max(4.0, area.ribbonWidthM * 0.5)), y: 0.010, addJoinDiscs: true)
                    } else if pts.count >= 3 {
                        waterBatch.addFlatPolygon(points: pts, y: 0.010)
                    }
                } else if pts.count >= 3 {
                    parkBatch.addFlatPolygon(points: pts, y: 0.016)
                }
            }

            // B. Ground Roads (Smooth Soft Light-Gray Asphalt + True Raised 3D Concrete Sidewalk Curbs) & Sunken 3D Tunnels
            for surf in tile.roadSurfaces where surf.coordinates.count >= 2 {
                // Skip elevated bridges here — they are built as true ramped 3D bridge entities with piers & X-Ray fade!
                if surf.isBridge || surf.layer > 0 { continue }

                let dedupKey = "\(surf.roadId)_\(surf.coordinates.count)_\(Int(surf.coordinates[0].latitude * 100000))"
                guard seenSurfaceIds.insert(dedupKey).inserted else { continue }

                let midCoord = surf.coordinates[surf.coordinates.count / 2]
                let midLocal = projection.project(midCoord, altitude: 0)
                guard hypot(midLocal.x - centerLocal.x, midLocal.z - centerLocal.z) <= maxRadiusM + 180 else { continue }

                let halfW = Float(max(1.8, surf.widthM * 0.5))
                let pts = surf.coordinates.map { projection.project($0, altitude: 0) }

                if surf.isTunnel || surf.layer < 0 {
                    // Sunken 3D Tunnel Carriageway + 3D Concrete Portal Headwalls & Wing Retaining Walls!
                    tunnelDeckBatch.addFlatRibbon(points: pts, halfWidth: halfW + 0.25, y: 0.018, addJoinDiscs: true)
                    addTunnelPortals(points: pts, halfWidth: halfW + 0.35, into: &tunnelWallBatch)
                    continue
                }

                // 1. Raised 3D Concrete Sidewalk Curb Rim (`viền giả lập lề đường` extruded to `y = 0.155m`)
                curbBatch.addRaisedCurbRibbon(
                    points: pts,
                    outerHalfWidth: halfW + curbRimM,
                    innerHalfWidth: max(0.2, halfW - 0.04),
                    bottomY: curbBottomY,
                    topY: curbTopY,
                    startCapRadius: Float(surf.startRoundCapRadiusM),
                    endCapRadius: Float(surf.endRoundCapRadiusM)
                )

                // 2. Smooth Soft Light-Gray Road Asphalt (`y = 0.068m`) + Welded Circular Intersection Plazas
                if surf.taperPolygonCoords.count >= 4 && surf.taperPolygonCoords.count % 4 == 0 {
                    let qCount = surf.taperPolygonCoords.count / 4
                    for q in 0..<qCount {
                        let base = q * 4
                        let p0 = projection.project(surf.taperPolygonCoords[base], altitude: Double(asphaltY))
                        let p1 = projection.project(surf.taperPolygonCoords[base + 1], altitude: Double(asphaltY))
                        let p2 = projection.project(surf.taperPolygonCoords[base + 2], altitude: Double(asphaltY))
                        let p3 = projection.project(surf.taperPolygonCoords[base + 3], altitude: Double(asphaltY))
                        asphaltBatch.addQuad(p0, p3, p2, p1)
                    }
                    if surf.startRoundCapRadiusM > 0.05, let first = pts.first {
                        asphaltBatch.addFlatDisc(center: SIMD3<Float>(first.x, asphaltY, first.z), radius: Float(surf.startRoundCapRadiusM), sides: 14)
                    }
                    if surf.endRoundCapRadiusM > 0.05, let last = pts.last {
                        asphaltBatch.addFlatDisc(center: SIMD3<Float>(last.x, asphaltY, last.z), radius: Float(surf.endRoundCapRadiusM), sides: 14)
                    }
                } else {
                    asphaltBatch.addFlatRibbon(
                        points: pts,
                        halfWidth: halfW,
                        y: asphaltY,
                        addJoinDiscs: true,
                        startCapRadius: Float(surf.startRoundCapRadiusM),
                        endCapRadius: Float(surf.endRoundCapRadiusM)
                    )
                }
            }

            // C. Laser-Crisp Decisive Non-Overlapping Lane Markings (`vẽ các gạch dứt khoát, không đè lên nhau`)
            for div in tile.laneDividers where !div.isBridge && div.layer <= 0 && div.coordinates.count >= 2 {
                let midP = projection.project(div.coordinates[div.coordinates.count / 2], altitude: 0)
                guard hypot(midP.x - centerLocal.x, midP.z - centerLocal.z) <= maxRadiusM else { continue }
                let pts = div.coordinates.map { projection.project($0, altitude: 0) }

                switch div.kind {
                case .dashedWhite:
                    whiteMarkBatch.addCrispDashedRibbon(points: pts, halfWidth: 0.075, y: whiteY, dashLen: 2.8, gapLen: 3.4)
                case .intersectionGuideArc:
                    whiteMarkBatch.addCrispDashedRibbon(points: pts, halfWidth: 0.068, y: whiteY, dashLen: 1.4, gapLen: 1.8)
                case .solidWhite, .edgeSolidWhite:
                    whiteMarkBatch.addFlatRibbon(points: pts, halfWidth: 0.085, y: whiteY)
                case .dashedYellow:
                    yellowMarkBatch.addCrispDashedRibbon(points: pts, halfWidth: 0.080, y: yellowY, dashLen: 2.8, gapLen: 3.2)
                case .centerDoubleYellow:
                    yellowMarkBatch.addFlatRibbon(points: pts, halfWidth: 0.085, y: yellowY)
                case .tunnelCenterDashed:
                    tunnelDashBatch.addCrispDashedRibbon(points: pts, halfWidth: 0.11, y: 0.036, dashLen: 2.6, gapLen: 2.8)
                }
            }

            // D. Perpendicular QCVN 7.1 Stop Bars & QCVN 4.1 Y-Split Gore Chevrons
            for sb in tile.stopBars where !sb.isBridge && sb.layer == 0 {
                let a = projection.project(sb.startCoord, altitude: Double(whiteY))
                guard hypot(a.x - centerLocal.x, a.z - centerLocal.z) <= maxRadiusM else { continue }
                let b = projection.project(sb.endCoord, altitude: Double(whiteY))
                whiteMarkBatch.addFlatRibbon(points: [a, b], halfWidth: 0.21, y: whiteY)
            }

            for gore in tile.goreChevrons where !gore.isBridge && gore.layer == 0 && gore.boundaryCoords.count >= 3 {
                let nose = projection.project(gore.boundaryCoords[1], altitude: 0)
                guard hypot(nose.x - centerLocal.x, nose.z - centerLocal.z) <= maxRadiusM else { continue }
                let bPts = gore.boundaryCoords.map { projection.project($0, altitude: 0) }
                whiteMarkBatch.addFlatRibbon(points: bPts, halfWidth: 0.09, y: whiteY)
                for stroke in gore.chevronStrokes where stroke.count >= 2 {
                    let sPts = stroke.map { projection.project($0, altitude: 0) }
                    whiteMarkBatch.addFlatRibbon(points: sPts, halfWidth: 0.10, y: whiteY)
                }
            }

            // E. Setback 3D Zebra Crosswalks (0.00° Parallel to Road Direction `endDirCoord`)
            for cw in tile.crosswalks where !cw.isTrafficSignal && !cw.isBridge && cw.layer == 0 {
                let cPos = projection.project(cw.coordinate, altitude: 0)
                guard hypot(cPos.x - centerLocal.x, cPos.z - centerLocal.z) <= maxRadiusM else { continue }

                let fx: Float
                let fz: Float
                if let dirC = cw.endDirCoord {
                    let dPos = projection.project(dirC, altitude: 0)
                    let dx = dPos.x - cPos.x
                    let dz = dPos.z - cPos.z
                    let l = hypot(dx, dz)
                    if l > 1e-3 {
                        fx = dx / l; fz = dz / l
                    } else {
                        let r = Float(cw.tangentDeg * .pi / 180.0)
                        fx = sin(r); fz = -cos(r)
                    }
                } else {
                    let r = Float(cw.tangentDeg * .pi / 180.0)
                    fx = sin(r); fz = -cos(r)
                }
                let rx = -fz
                let rz = fx

                let usableW = max(2.4, Float(cw.roadWidthM) - 1.2)
                let barHalfLen: Float = 1.25
                let barHalfW: Float = 0.21
                let spacing: Float = 0.90
                let count = max(2, Int(floor(usableW / spacing)))
                let startOff = -Float(count - 1) * spacing * 0.5
                for k in 0..<count {
                    let lat = startOff + Float(k) * spacing
                    let bx = cPos.x + rx * lat
                    let bz = cPos.z + rz * lat
                    whiteMarkBatch.addQuad(
                        SIMD3<Float>(bx - rx * barHalfW - fx * barHalfLen, whiteY, bz - rz * barHalfW - fz * barHalfLen),
                        SIMD3<Float>(bx + rx * barHalfW - fx * barHalfLen, whiteY, bz + rz * barHalfW - fz * barHalfLen),
                        SIMD3<Float>(bx + rx * barHalfW + fx * barHalfLen, whiteY, bz + rz * barHalfW + fz * barHalfLen),
                        SIMD3<Float>(bx - rx * barHalfW + fx * barHalfLen, whiteY, bz - rz * barHalfW + fz * barHalfLen)
                    )
                }
            }

            // F. Compact Single-Contour Muted 3D Road Turn Arrows (`<= 0.94m` inside `3.20m` lane)
            for arrow in tile.laneArrows where !arrow.isBridge && arrow.layer == 0 {
                let aPos = projection.project(arrow.coordinate, altitude: 0)
                guard hypot(aPos.x - centerLocal.x, aPos.z - centerLocal.z) <= min(maxRadiusM, 760.0) else { continue }
                whiteMarkBatch.addCompactTurnArrow(center: aPos, headingDeg: arrow.headingDeg, token: arrow.token, y: arrowY)
            }

            // G. Batched Full-City 3D Extruded Urban Buildings (`y = 0 .. heightMeters`)
            for bldg in tile.buildings3D where seenBuildingIds.insert(bldg.id).inserted && bldg.coordinates.count >= 3 {
                let b0 = projection.project(bldg.coordinates[0], altitude: 0)
                let dist = hypot(b0.x - centerLocal.x, b0.z - centerLocal.z)
                guard dist <= min(maxRadiusM, 680.0) else { continue }
                if landmarkExclusions.contains(where: { hypot(b0.x - $0.pos.x, b0.z - $0.pos.z) < $0.rad }) {
                    continue
                }
                let bPts = bldg.coordinates.map { projection.project($0, altitude: 0) }
                let clampedH = Float(max(5.5, min(68.0, bldg.heightMeters)))
                buildingBatch.addExtrudedBuilding(points: bPts, baseY: 0.0, topY: clampedH)
            }
        }

        // Fallback Route Corridor Road + Raised Curb if Overpass tiles ahead are still streaming
        if tiles.isEmpty && routeFallbackCoords.count >= 2 {
            let fPts = routeFallbackCoords.prefix(350).map { projection.project($0, altitude: 0) }
            curbBatch.addRaisedCurbRibbon(points: fPts, outerHalfWidth: 5.3, innerHalfWidth: 4.8, bottomY: curbBottomY, topY: curbTopY, startCapRadius: 4.8, endCapRadius: 4.8)
            asphaltBatch.addFlatRibbon(points: fPts, halfWidth: 4.8, y: asphaltY, addJoinDiscs: true, startCapRadius: 4.8, endCapRadius: 4.8)
            yellowMarkBatch.addCrispDashedRibbon(points: fPts, halfWidth: 0.08, y: yellowY, dashLen: 2.8, gapLen: 3.2)
        }

        // Attach Merged Material Batches (8 ultra-fast GPU draw calls!)
        if let m = waterBatch.buildMesh(name: "LV3D_WaterBatch") {
            var mat = PhysicallyBasedMaterial()
            mat.baseColor = .init(tint: isDark
                ? UIColor(red: 14/255, green: 68/255, blue: 115/255, alpha: 1.0)
                : UIColor(red: 125/255, green: 211/255, blue: 252/255, alpha: 1.0))
            mat.roughness = .init(floatLiteral: 0.16)
            mat.metallic = .init(floatLiteral: 0.24)
            mat.faceCulling = .none
            worldRoot.addChild(ModelEntity(mesh: m, materials: [mat]))
        }

        if let m = parkBatch.buildMesh(name: "LV3D_ParkBatch") {
            var mat = PhysicallyBasedMaterial()
            mat.baseColor = .init(tint: isDark
                ? UIColor(red: 21/255, green: 62/255, blue: 53/255, alpha: 1.0)
                : UIColor(red: 187/255, green: 247/255, blue: 208/255, alpha: 1.0))
            mat.roughness = .init(floatLiteral: 0.88)
            mat.faceCulling = .none
            worldRoot.addChild(ModelEntity(mesh: m, materials: [mat]))
        }

        if let m = tunnelDeckBatch.buildMesh(name: "LV3D_TunnelDeckBatch") {
            var mat = PhysicallyBasedMaterial()
            mat.baseColor = .init(tint: UIColor(red: 22/255, green: 27/255, blue: 38/255, alpha: 1.0))
            mat.roughness = .init(floatLiteral: 0.90)
            mat.faceCulling = .none
            worldRoot.addChild(ModelEntity(mesh: m, materials: [mat]))
        }

        if let m = tunnelWallBatch.buildMesh(name: "LV3D_TunnelPortalBatch") {
            var mat = PhysicallyBasedMaterial()
            mat.baseColor = .init(tint: isDark
                ? UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: 1.0)
                : UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1.0))
            mat.roughness = .init(floatLiteral: 0.72)
            mat.faceCulling = .none
            worldRoot.addChild(ModelEntity(mesh: m, materials: [mat]))
        }

        if let m = tunnelDashBatch.buildMesh(name: "LV3D_TunnelDashBatch") {
            var mat = UnlitMaterial()
            mat.color = .init(tint: UIColor(red: 167/255, green: 139/255, blue: 250/255, alpha: 1.0))
            mat.blending = .transparent(opacity: 0.85)
            mat.faceCulling = .none
            worldRoot.addChild(ModelEntity(mesh: m, materials: [mat]))
        }

        if let m = curbBatch.buildMesh(name: "LV3D_Curb3DBatch") {
            var mat = PhysicallyBasedMaterial()
            mat.baseColor = .init(tint: isDark
                ? UIColor(red: 58/255, green: 70/255, blue: 88/255, alpha: 1.0)
                : UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1.0))
            mat.roughness = .init(floatLiteral: 0.74)
            mat.metallic = .init(floatLiteral: 0.06)
            mat.faceCulling = .none
            worldRoot.addChild(ModelEntity(mesh: m, materials: [mat]))
        }

        if let m = asphaltBatch.buildMesh(name: "LV3D_SoftGrayAsphaltBatch") {
            // Soft light-gray independent map road aesthetic (`nền làn đường màu xám sáng sáng nhẹ`)
            var mat = PhysicallyBasedMaterial()
            mat.baseColor = .init(tint: isDark
                ? UIColor(red: 124/255, green: 135/255, blue: 150/255, alpha: 1.0)
                : UIColor(red: 218/255, green: 223/255, blue: 231/255, alpha: 1.0))
            mat.roughness = .init(floatLiteral: 0.85)
            mat.metallic = .init(floatLiteral: 0.03)
            mat.faceCulling = .none
            worldRoot.addChild(ModelEntity(mesh: m, materials: [mat]))
        }

        if let m = whiteMarkBatch.buildMesh(name: "LV3D_MutedWhiteMarkingsBatch") {
            // Subtle muted lane markings & turn arrows (`vạch kẻ đường & mũi tên làm mờ mờ gọn gàng`)
            var mat = UnlitMaterial()
            mat.color = .init(tint: isDark
                ? UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 1.0)
                : UIColor.white)
            mat.blending = .transparent(opacity: .init(floatLiteral: isDark ? 0.54 : 0.64))
            mat.faceCulling = .none
            worldRoot.addChild(ModelEntity(mesh: m, materials: [mat]))
        }

        if let m = yellowMarkBatch.buildMesh(name: "LV3D_MutedYellowMarkingsBatch") {
            var mat = UnlitMaterial()
            mat.color = .init(tint: UIColor(red: 245/255, green: 196/255, blue: 66/255, alpha: 1.0))
            mat.blending = .transparent(opacity: .init(floatLiteral: isDark ? 0.62 : 0.68))
            mat.faceCulling = .none
            worldRoot.addChild(ModelEntity(mesh: m, materials: [mat]))
        }

        if let m = buildingBatch.buildMesh(name: "LV3D_CityBuildingsBatch") {
            var mat = PhysicallyBasedMaterial()
            mat.baseColor = .init(tint: isDark
                ? UIColor(red: 47/255, green: 59/255, blue: 78/255, alpha: 1.0)
                : UIColor(red: 232/255, green: 237/255, blue: 244/255, alpha: 1.0))
            mat.roughness = .init(floatLiteral: 0.72)
            mat.metallic = .init(floatLiteral: 0.10)
            mat.faceCulling = .none
            worldRoot.addChild(ModelEntity(mesh: m, materials: [mat]))
        }

        return worldRoot
    }

    private static func addTunnelPortals(points: [SIMD3<Float>], halfWidth: Float, into batch: inout LV3DMeshBatch) {
        guard points.count >= 2 else { return }
        let portalH: Float = 3.4
        let wallThick: Float = 0.48
        let lintelH: Float = 0.85

        let ends: [(p: SIMD3<Float>, inward: SIMD3<Float>)] = [
            (points[0], points[1]),
            (points[points.count - 1], points[points.count - 2])
        ]
        for end in ends {
            let dx = end.inward.x - end.p.x
            let dz = end.inward.z - end.p.z
            let len = hypot(dx, dz)
            guard len > 0.4 else { continue }
            let fx = dx / len
            let fz = dz / len
            let rx = -fz
            let rz = fx

            // Left & Right 3D wing retaining walls (5.5m into tunnel)
            let wingLen: Float = min(5.5, len * 0.45)
            for side: Float in [-1.0, 1.0] {
                let wx0 = end.p.x + rx * side * halfWidth
                let wz0 = end.p.z + rz * side * halfWidth
                let wx1 = wx0 + fx * wingLen
                let wz1 = wz0 + fz * wingLen
                let n = SIMD3<Float>(rx * side, 0, rz * side)
                batch.addQuad(
                    SIMD3<Float>(wx0, 0, wz0),
                    SIMD3<Float>(wx1, 0, wz1),
                    SIMD3<Float>(wx1, portalH, wz1),
                    SIMD3<Float>(wx0, portalH, wz0),
                    normal: n
                )
            }

            // Overhead 3D Concrete Tunnel Portal Headwall Beam (`Cổng hầm 3D`)
            let lx = end.p.x - rx * (halfWidth + wallThick)
            let lz = end.p.z - rz * (halfWidth + wallThick)
            let rxPt = end.p.x + rx * (halfWidth + wallThick)
            let rzPt = end.p.z + rz * (halfWidth + wallThick)
            let frontNormal = SIMD3<Float>(-fx, 0, -fz)
            batch.addQuad(
                SIMD3<Float>(lx, portalH - lintelH, lz),
                SIMD3<Float>(rxPt, portalH - lintelH, rzPt),
                SIMD3<Float>(rxPt, portalH + 0.35, rzPt),
                SIMD3<Float>(lx, portalH + 0.35, lz),
                normal: frontNormal
            )
            // Portal top roof cap
            let lxBack = lx + fx * 1.8, lzBack = lz + fz * 1.8
            let rxBack = rxPt + fx * 1.8, rzBack = rzPt + fz * 1.8
            batch.addQuad(
                SIMD3<Float>(lx, portalH + 0.35, lz),
                SIMD3<Float>(rxPt, portalH + 0.35, rzPt),
                SIMD3<Float>(rxBack, portalH + 0.35, rzBack),
                SIMD3<Float>(lxBack, portalH + 0.35, lzBack)
            )
        }
    }

    // MARK: - Realistic Smoothly Ramped 3D Bridge / Overpass (`Cầu thật` with Parapets, Deck Markings, Piers & X-Ray Tag)

    static func makeElevatedBridgeRoadEntity(
        surface: PrecomputedRoadSurface,
        dividers: [PrecomputedLaneDivider],
        groundTouchPoints: [SIMD3<Float>],
        projection: LV3DENUProjection,
        isDark: Bool
    ) -> Entity? {
        guard surface.coordinates.count >= 2 else { return nil }
        let rawPts = surface.coordinates.map { projection.project($0, altitude: 0) }

        // Densify segments <= 5.0m so cosine elevation ramps curve smoothly in 3D
        var pts: [SIMD3<Float>] = [rawPts[0]]
        for i in 0..<(rawPts.count - 1) {
            let a = rawPts[i], b = rawPts[i + 1]
            let segLen = hypot(b.x - a.x, b.z - a.z)
            let steps = max(1, Int(ceil(segLen / 5.0)))
            for s in 1...steps {
                let f = Float(s) / Float(steps)
                pts.append(SIMD3<Float>(a.x + (b.x - a.x) * f, 0, a.z + (b.z - a.z) * f))
            }
        }
        guard pts.count >= 2 else { return nil }

        let startTouchesGround = groundTouchPoints.contains { hypot($0.x - pts[0].x, $0.z - pts[0].z) < 3.5 }
        let endTouchesGround = groundTouchPoints.contains { hypot($0.x - pts[pts.count - 1].x, $0.z - pts[pts.count - 1].z) < 3.5 }

        var cumDist: [Float] = Array(repeating: 0, count: pts.count)
        for i in 1..<pts.count {
            cumDist[i] = cumDist[i - 1] + hypot(pts[i].x - pts[i - 1].x, pts[i].z - pts[i - 1].z)
        }
        let totalLen = max(0.1, cumDist.last ?? 0.1)
        let cruiseY: Float = 5.2 + Float(max(0, surface.layer - 1)) * 4.2
        let rampLen = min(28.0, totalLen * 0.40)

        @inline(__always)
        func deckElevation(at s: Float) -> Float {
            var factor: Float = 1.0
            if startTouchesGround && rampLen > 1.0 && s < rampLen {
                let u = max(0, min(1, s / rampLen))
                factor = min(factor, 0.5 - 0.5 * cos(.pi * u))
            }
            if endTouchesGround && rampLen > 1.0 && (totalLen - s) < rampLen {
                let u = max(0, min(1, (totalLen - s) / rampLen))
                factor = min(factor, 0.5 - 0.5 * cos(.pi * u))
            }
            return 0.075 + (cruiseY - 0.075) * factor
        }

        var centroid = SIMD3<Float>(0, 0, 0)
        for p in pts { centroid += p }
        centroid /= Float(pts.count)

        let root = Entity()
        root.name = "LV3D_Overhead_Bridge_\(surface.roadId)"
        root.position = SIMD3<Float>(centroid.x, 0, centroid.z)

        var elevatedSpine: [SIMD3<Float>] = []
        elevatedSpine.reserveCapacity(pts.count)
        for i in 0..<pts.count {
            let y = deckElevation(at: cumDist[i])
            elevatedSpine.append(SIMD3<Float>(pts[i].x - centroid.x, y, pts[i].z - centroid.z))
        }

        let halfW = Float(max(2.4, surface.widthM * 0.5))
        let parapetW: Float = 0.36
        let slabThick: Float = 0.58
        let parapetH: Float = 0.78

        var concreteBatch = LV3DMeshBatch()
        var deckAsphaltBatch = LV3DMeshBatch()
        var deckMarkBatch = LV3DMeshBatch()

        // 1. Soft light-gray elevated bridge asphalt deck
        deckAsphaltBatch.addFlatRibbon(points: elevatedSpine, halfWidth: halfW, y: 0, usePointY: true)

        // 2. 3D Concrete Box-Girder Slab + Raised Left/Right Bridge Parapet Walls
        var outL: [SIMD3<Float>] = []
        var inL: [SIMD3<Float>] = []
        var inR: [SIMD3<Float>] = []
        var outR: [SIMD3<Float>] = []
        for i in 0..<elevatedSpine.count {
            let p = elevatedSpine[i]
            var rx: Float = 0, rz: Float = 0
            if i > 0 {
                let dx = p.x - elevatedSpine[i - 1].x, dz = p.z - elevatedSpine[i - 1].z
                let l = hypot(dx, dz)
                if l > 1e-4 { rx += -dz / l; rz += dx / l }
            }
            if i < elevatedSpine.count - 1 {
                let dx = elevatedSpine[i + 1].x - p.x, dz = elevatedSpine[i + 1].z - p.z
                let l = hypot(dx, dz)
                if l > 1e-4 { rx += -dz / l; rz += dx / l }
            }
            let rl = hypot(rx, rz)
            let nx = rl > 1e-4 ? (rx / rl) : 1.0
            let nz = rl > 1e-4 ? (rz / rl) : 0.0
            outL.append(SIMD3<Float>(p.x - nx * (halfW + parapetW), p.y, p.z - nz * (halfW + parapetW)))
            inL.append(SIMD3<Float>(p.x - nx * halfW, p.y, p.z - nz * halfW))
            inR.append(SIMD3<Float>(p.x + nx * halfW, p.y, p.z + nz * halfW))
            outR.append(SIMD3<Float>(p.x + nx * (halfW + parapetW), p.y, p.z + nz * (halfW + parapetW)))
        }

        for i in 0..<(elevatedSpine.count - 1) {
            // Underside slab soffit
            concreteBatch.addQuad(
                SIMD3<Float>(outL[i].x, outL[i].y - slabThick, outL[i].z),
                SIMD3<Float>(outL[i + 1].x, outL[i + 1].y - slabThick, outL[i + 1].z),
                SIMD3<Float>(outR[i + 1].x, outR[i + 1].y - slabThick, outR[i + 1].z),
                SIMD3<Float>(outR[i].x, outR[i].y - slabThick, outR[i].z),
                normal: SIMD3<Float>(0, -1, 0)
            )
            // Left parapet outer wall + top + inner wall
            concreteBatch.addQuad(
                SIMD3<Float>(outL[i + 1].x, outL[i + 1].y - slabThick, outL[i + 1].z),
                SIMD3<Float>(outL[i].x, outL[i].y - slabThick, outL[i].z),
                SIMD3<Float>(outL[i].x, outL[i].y + parapetH, outL[i].z),
                SIMD3<Float>(outL[i + 1].x, outL[i + 1].y + parapetH, outL[i + 1].z)
            )
            concreteBatch.addQuad(
                SIMD3<Float>(outL[i].x, outL[i].y + parapetH, outL[i].z),
                SIMD3<Float>(inL[i].x, inL[i].y + parapetH, inL[i].z),
                SIMD3<Float>(inL[i + 1].x, inL[i + 1].y + parapetH, inL[i + 1].z),
                SIMD3<Float>(outL[i + 1].x, outL[i + 1].y + parapetH, outL[i + 1].z)
            )
            concreteBatch.addQuad(
                SIMD3<Float>(inL[i].x, inL[i].y, inL[i].z),
                SIMD3<Float>(inL[i + 1].x, inL[i + 1].y, inL[i + 1].z),
                SIMD3<Float>(inL[i + 1].x, inL[i + 1].y + parapetH, inL[i + 1].z),
                SIMD3<Float>(inL[i].x, inL[i].y + parapetH, inL[i].z)
            )
            // Right parapet outer wall + top + inner wall
            concreteBatch.addQuad(
                SIMD3<Float>(outR[i].x, outR[i].y - slabThick, outR[i].z),
                SIMD3<Float>(outR[i + 1].x, outR[i + 1].y - slabThick, outR[i + 1].z),
                SIMD3<Float>(outR[i + 1].x, outR[i + 1].y + parapetH, outR[i + 1].z),
                SIMD3<Float>(outR[i].x, outR[i].y + parapetH, outR[i].z)
            )
            concreteBatch.addQuad(
                SIMD3<Float>(inR[i].x, inR[i].y + parapetH, inR[i].z),
                SIMD3<Float>(outR[i].x, outR[i].y + parapetH, outR[i].z),
                SIMD3<Float>(outR[i + 1].x, outR[i + 1].y + parapetH, outR[i + 1].z),
                SIMD3<Float>(inR[i + 1].x, inR[i + 1].y + parapetH, inR[i + 1].z)
            )
            concreteBatch.addQuad(
                SIMD3<Float>(inR[i + 1].x, inR[i + 1].y, inR[i + 1].z),
                SIMD3<Float>(inR[i].x, inR[i].y, inR[i].z),
                SIMD3<Float>(inR[i].x, inR[i].y + parapetH, inR[i].z),
                SIMD3<Float>(inR[i + 1].x, inR[i + 1].y + parapetH, inR[i + 1].z)
            )
        }

        // 3. Elevated Lane Markings on Bridge Deck
        for div in dividers where div.kind != .edgeSolidWhite && div.coordinates.count >= 2 {
            var dPts: [SIMD3<Float>] = []
            dPts.reserveCapacity(div.coordinates.count)
            for c in div.coordinates {
                let lp = projection.project(c, altitude: 0)
                let relX = lp.x - centroid.x
                let relZ = lp.z - centroid.z
                // Match nearest spine elevation
                var bestY: Float = cruiseY
                var bestDSq: Float = .greatestFiniteMagnitude
                for sp in elevatedSpine {
                    let dSq = (sp.x - relX) * (sp.x - relX) + (sp.z - relZ) * (sp.z - relZ)
                    if dSq < bestDSq { bestDSq = dSq; bestY = sp.y }
                }
                dPts.append(SIMD3<Float>(relX, bestY + 0.025, relZ))
            }
            if div.kind == .dashedWhite || div.kind == .dashedYellow {
                deckMarkBatch.addCrispDashedRibbon(points: dPts, halfWidth: 0.075, y: 0, usePointY: true, dashLen: 2.8, gapLen: 3.4)
            } else {
                deckMarkBatch.addFlatRibbon(points: dPts, halfWidth: 0.085, y: 0, usePointY: true)
            }
        }

        var concreteMat = PhysicallyBasedMaterial()
        concreteMat.baseColor = .init(tint: isDark
            ? UIColor(red: 75/255, green: 89/255, blue: 110/255, alpha: 1.0)
            : UIColor(red: 186/255, green: 198/255, blue: 214/255, alpha: 1.0))
        concreteMat.roughness = .init(floatLiteral: 0.76)
        concreteMat.faceCulling = .none

        if let cm = concreteBatch.buildMesh(name: "LV3D_BridgeConcrete_\(surface.roadId)") {
            root.addChild(ModelEntity(mesh: cm, materials: [concreteMat]))
        }
        if let am = deckAsphaltBatch.buildMesh(name: "LV3D_BridgeAsphalt_\(surface.roadId)") {
            var aMat = PhysicallyBasedMaterial()
            aMat.baseColor = .init(tint: isDark
                ? UIColor(red: 132/255, green: 143/255, blue: 158/255, alpha: 1.0)
                : UIColor(red: 222/255, green: 227/255, blue: 235/255, alpha: 1.0))
            aMat.roughness = .init(floatLiteral: 0.84)
            aMat.faceCulling = .none
            root.addChild(ModelEntity(mesh: am, materials: [aMat]))
        }
        if let mm = deckMarkBatch.buildMesh(name: "LV3D_BridgeMark_\(surface.roadId)") {
            var mMat = UnlitMaterial()
            mMat.color = .init(tint: .white)
            mMat.blending = .transparent(opacity: 0.62)
            mMat.faceCulling = .none
            root.addChild(ModelEntity(mesh: mm, materials: [mMat]))
        }

        // 4. Cylindrical Concrete Support Piers down to Ground (`y = 0`) every ~28m
        var nextPierDist: Float = 18.0
        for i in 0..<elevatedSpine.count where cumDist[i] >= nextPierDist && cumDist[i] <= totalLen - 14.0 {
            let sp = elevatedSpine[i]
            let pierH = sp.y - slabThick
            if pierH >= 2.2 {
                let pier = ModelEntity(mesh: .generateCylinder(height: pierH, radius: min(0.75, halfW * 0.20)), materials: [concreteMat])
                pier.position = SIMD3<Float>(sp.x, pierH * 0.5, sp.z)
                root.addChild(pier)
                nextPierDist = cumDist[i] + 28.0
            }
        }

        return root
    }

    // MARK: - True Upright 3D Cantilever Traffic Light Masts (`Trụ đèn giao thông 3D ở 2 bên đường`)

    static func makeTrafficLightIntersectionEntity(
        position: SIMD3<Float>,
        trafficHeadingDeg: Double,
        roadWidthM: Double,
        isOneWay: Bool,
        activeLightState: String?
    ) -> Entity {
        let root = Entity()
        root.name = "LV3D_TrafficSignalCluster"
        root.position = position
        let headingRad = Float(trafficHeadingDeg * .pi / 180.0)
        root.orientation = simd_quatf(angle: -headingRad, axis: SIMD3<Float>(0, 1, 0))

        let halfCurbX = Float(max(3.4, roadWidthM * 0.5 + LaneTileCacheManager.outerCurbMarginM + 0.65))

        // Right-curb tall 3D cantilever mast overhanging the approach lanes
        root.addChild(makeSingleTrafficSignalMast(
            offsetX: halfCurbX,
            cantileverDir: -1.0,
            armLength: min(4.2, Float(roadWidthM) * 0.42),
            activeLightState: activeLightState
        ))

        // Left-curb paired 3D standing traffic light mast (`ở 2 bên làn đường xe chạy`)
        let leftMast = makeSingleTrafficSignalMast(
            offsetX: -halfCurbX,
            cantileverDir: 1.0,
            armLength: isOneWay ? min(3.4, Float(roadWidthM) * 0.34) : 1.35,
            activeLightState: activeLightState
        )
        if !isOneWay {
            // On two-way roads, orient left-curb mast to serve opposing traffic cleanly
            leftMast.orientation = simd_quatf(angle: .pi, axis: SIMD3<Float>(0, 1, 0))
        }
        root.addChild(leftMast)

        return root
    }

    private static func makeSingleTrafficSignalMast(
        offsetX: Float,
        cantileverDir: Float,
        armLength: Float,
        activeLightState: String?
    ) -> Entity {
        let mast = Entity()
        mast.position = SIMD3<Float>(offsetX, 0, 0)

        var steelMat = PhysicallyBasedMaterial()
        steelMat.baseColor = .init(tint: UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1.0))
        steelMat.metallic = .init(floatLiteral: 0.68)
        steelMat.roughness = .init(floatLiteral: 0.32)

        var boxMat = PhysicallyBasedMaterial()
        boxMat.baseColor = .init(tint: UIColor(red: 17/255, green: 24/255, blue: 39/255, alpha: 1.0))
        boxMat.roughness = .init(floatLiteral: 0.55)

        // Concrete footing + 5.4m vertical galvanized pole
        let footing = ModelEntity(mesh: .generateCylinder(height: 0.20, radius: 0.26), materials: [steelMat])
        footing.position = SIMD3<Float>(0, 0.10, 0)
        mast.addChild(footing)

        let poleH: Float = 5.4
        let pole = ModelEntity(mesh: .generateCylinder(height: poleH, radius: 0.11), materials: [steelMat])
        pole.position = SIMD3<Float>(0, poleH * 0.5, 0)
        mast.addChild(pole)

        // Horizontal cantilever arm reaching over the driving lanes
        let arm = ModelEntity(mesh: .generateBox(width: armLength, height: 0.14, depth: 0.14, cornerRadius: 0.03), materials: [steelMat])
        arm.position = SIMD3<Float>(cantileverDir * armLength * 0.5, poleH - 0.18, 0)
        mast.addChild(arm)

        // Overhead 3-aspect signal housing facing approaching driver (+Z in local frame)
        let headX = cantileverDir * max(0.8, armLength * 0.78)
        let headY: Float = poleH - 0.22
        let housing = ModelEntity(mesh: .generateBox(width: 0.48, height: 1.24, depth: 0.24, cornerRadius: 0.08), materials: [boxMat])
        housing.position = SIMD3<Float>(headX, headY, 0.06)
        mast.addChild(housing)

        // Lower eye-level repeater signal box on vertical post
        let repHousing = ModelEntity(mesh: .generateBox(width: 0.34, height: 0.88, depth: 0.18, cornerRadius: 0.06), materials: [boxMat])
        repHousing.position = SIMD3<Float>(0, 2.75, 0.12)
        mast.addChild(repHousing)

        let stateLow = (activeLightState ?? "").lowercased()
        let isRed = stateLow.contains("đỏ") || stateLow.contains("red")
        let isAmber = stateLow.contains("vàng") || stateLow.contains("yellow")
        let isGreen = !isRed && !isAmber

        let lensSpecs: [(dy: Float, color: UIColor, active: Bool)] = [
            (0.36, UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1.0), isRed),
            (0.00, UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 1.0), isAmber),
            (-0.36, UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1.0), isGreen)
        ]

        for spec in lensSpecs {
            var lMat = PhysicallyBasedMaterial()
            lMat.baseColor = .init(tint: spec.active ? spec.color : spec.color.withAlphaComponent(0.35))
            lMat.roughness = .init(floatLiteral: 0.15)
            if spec.active {
                lMat.emissiveColor = .init(color: spec.color)
                lMat.emissiveIntensity = 1.45
            }
            let lens = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.14), materials: [lMat])
            lens.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            lens.position = SIMD3<Float>(headX, headY + spec.dy, 0.17)
            mast.addChild(lens)

            let repLens = ModelEntity(mesh: .generateCylinder(height: 0.05, radius: 0.10), materials: [lMat])
            repLens.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            repLens.position = SIMD3<Float>(0, 2.75 + spec.dy * 0.70, 0.20)
            mast.addChild(repLens)
        }

        return mast
    }

    // MARK: - Anchored Twin-Curb 3D Space-Truss Overhead Gantry (`Giá Long Môn 3D cắm 2 bên lề đường`)

    static func makeAnchoredGantryEntity(
        gantry: PrecomputedMapGantry,
        projection: LV3DENUProjection
    ) -> Entity {
        let leftLocal = projection.project(gantry.leftFootCoord, altitude: 0)
        let rightLocal = projection.project(gantry.rightFootCoord, altitude: 0)
        let mid = SIMD3<Float>((leftLocal.x + rightLocal.x) * 0.5, 0, (leftLocal.z + rightLocal.z) * 0.5)
        let actualSpan = max(7.5, hypot(rightLocal.x - leftLocal.x, rightLocal.z - leftLocal.z))

        let entity = makeOverheadGantryEntity(
            spanMeters: actualSpan,
            title: gantry.title,
            laneTokens: gantry.laneTokens,
            isExpressway: gantry.isExpressway
        )
        entity.position = mid
        let headingRad = Float(gantry.headingDeg * .pi / 180.0)
        entity.orientation = simd_quatf(angle: -headingRad, axis: SIMD3<Float>(0, 1, 0))
        return entity
    }

    // MARK: - Rich Emerald-Green Lane-Hugging Guidance Ribbon (RealityKit MeshResource)

    static func makeGuidanceRibbonEntity(points: [SIMD3<Float>], width: Float = 1.75, isDark: Bool) -> ModelEntity? {
        guard points.count >= 2 else { return nil }

        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var indices: [UInt32] = []

        positions.reserveCapacity(points.count * 2)
        normals.reserveCapacity(points.count * 2)
        uvs.reserveCapacity(points.count * 2)

        let halfW = width * 0.5
        var accumV: Float = 0.0

        for i in 0..<points.count {
            let p = points[i]
            if i > 0 {
                let prev = points[i - 1]
                accumV += hypot(p.x - prev.x, p.z - prev.z) / 4.2
            }
            let prev = i > 0 ? points[i - 1] : p
            let next = i < points.count - 1 ? points[i + 1] : p
            let tx = next.x - prev.x
            let tz = next.z - prev.z
            let len = max(0.001, hypot(tx, tz))
            let rx = -tz / len
            let rz = tx / len

            positions.append(SIMD3<Float>(p.x - rx * halfW, p.y, p.z - rz * halfW))
            positions.append(SIMD3<Float>(p.x + rx * halfW, p.y, p.z + rz * halfW))
            normals.append(SIMD3<Float>(0, 1, 0))
            normals.append(SIMD3<Float>(0, 1, 0))
            uvs.append(SIMD2<Float>(0.0, accumV))
            uvs.append(SIMD2<Float>(1.0, accumV))

            if i < points.count - 1 {
                let base = UInt32(i * 2)
                indices.append(contentsOf: [base, base + 1, base + 2, base + 1, base + 3, base + 2])
            }
        }

        var descriptor = MeshDescriptor(name: "LV3D_GuidanceRibbonMesh")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.textureCoordinates = MeshBuffer(uvs)
        descriptor.primitives = .triangles(indices)

        guard let mesh = try? MeshResource.generate(from: [descriptor]) else { return nil }

        var mat = UnlitMaterial()
        if let tex = makeGuidanceChevronTexture(isDark: isDark) {
            mat.color = .init(tint: .white, texture: .init(tex))
        } else {
            mat.color = .init(tint: UIColor(red: 5/255, green: 150/255, blue: 105/255, alpha: 0.92))
        }
        mat.blending = .transparent(opacity: .init(floatLiteral: isDark ? 0.94 : 0.90))
        mat.faceCulling = .none

        let entity = ModelEntity(mesh: mesh, materials: [mat])
        entity.name = "LV3D_GuidanceRibbon"
        return entity
    }

    private static func makeGuidanceChevronTexture(isDark: Bool) -> TextureResource? {
        let key = "rk_guidance_ribbon_\(isDark ? "dark" : "light")"
        return cachedTexture(key: key, size: CGSize(width: 128, height: 128)) { ctx, rect in
            let baseColor = isDark
                ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.92)
                : UIColor(red: 5/255, green: 150/255, blue: 105/255, alpha: 0.92)
            let edgeColor = UIColor(red: 110/255, green: 231/255, blue: 183/255, alpha: 0.98)

            ctx.setFillColor(baseColor.cgColor)
            ctx.fill(rect)

            ctx.setFillColor(edgeColor.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: rect.height))
            ctx.fill(CGRect(x: rect.width - 8, y: 0, width: 8, height: rect.height))

            let chevron = UIBezierPath()
            chevron.move(to: CGPoint(x: 34, y: 86))
            chevron.addLine(to: CGPoint(x: 64, y: 42))
            chevron.addLine(to: CGPoint(x: 94, y: 86))
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.95).cgColor)
            ctx.setLineWidth(11)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(chevron.cgPath)
            ctx.strokePath()
        }
    }

    // MARK: - Sculpted 3D White-Pearl Ego Vehicle & Navigation Halo Puck

    static func makeVehicleChevronEntity() -> Entity {
        let root = Entity()
        root.name = "LV3D_EgoChevron"

        // Glowing circular base ring
        let haloMesh = MeshResource.generateCylinder(height: 0.05, radius: 2.05)
        var haloMat = UnlitMaterial()
        haloMat.color = .init(tint: UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 0.38))
        haloMat.blending = .transparent(opacity: 0.42)
        let haloEntity = ModelEntity(mesh: haloMesh, materials: [haloMat])
        haloEntity.position = SIMD3<Float>(0, 0.12, 0)
        root.addChild(haloEntity)

        // Sculpted 3D White-Pearl Ego Car Body pointing toward -Z (North / forward)
        var bodyMat = PhysicallyBasedMaterial()
        bodyMat.baseColor = .init(tint: UIColor(red: 248/255, green: 250/255, blue: 252/255, alpha: 1.0))
        bodyMat.metallic = .init(floatLiteral: 0.35)
        bodyMat.roughness = .init(floatLiteral: 0.20)

        let chassis = ModelEntity(
            mesh: .generateBox(width: 1.88, height: 0.62, depth: 4.35, cornerRadius: 0.24),
            materials: [bodyMat]
        )
        chassis.position = SIMD3<Float>(0, 0.48, 0)
        root.addChild(chassis)

        var glassMat = PhysicallyBasedMaterial()
        glassMat.baseColor = .init(tint: UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 1.0))
        glassMat.metallic = .init(floatLiteral: 0.65)
        glassMat.roughness = .init(floatLiteral: 0.14)

        let cabin = ModelEntity(
            mesh: .generateBox(width: 1.56, height: 0.48, depth: 2.15, cornerRadius: 0.20),
            materials: [glassMat]
        )
        cabin.position = SIMD3<Float>(0, 0.94, 0.18)
        root.addChild(cabin)

        // Cyan forward hood accent + red LED tail bar
        var tailMat = PhysicallyBasedMaterial()
        tailMat.baseColor = .init(tint: UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1.0))
        tailMat.emissiveColor = .init(color: UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1.0))
        tailMat.emissiveIntensity = 1.15
        let tailBar = ModelEntity(mesh: .generateBox(width: 1.54, height: 0.11, depth: 0.08, cornerRadius: 0.03), materials: [tailMat])
        tailBar.position = SIMD3<Float>(0, 0.58, 2.16)
        root.addChild(tailBar)

        return root
    }

    // MARK: - 3D Destination & Tapped Location Beacon Pin

    static func makePinBeaconEntity(isDestination: Bool) -> Entity {
        let root = Entity()
        root.name = isDestination ? "LV3D_DestinationPin" : "LV3D_TappedPin"

        let accent = isDestination
            ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1.0)
            : UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1.0)

        var ringMat = UnlitMaterial()
        ringMat.color = .init(tint: accent.withAlphaComponent(0.45))
        ringMat.blending = .transparent(opacity: 0.45)
        let ring = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 2.4), materials: [ringMat])
        ring.position = SIMD3<Float>(0, 0.12, 0)
        root.addChild(ring)

        var stemMat = PhysicallyBasedMaterial()
        stemMat.baseColor = .init(tint: .white)
        stemMat.metallic = .init(floatLiteral: 0.5)
        stemMat.roughness = .init(floatLiteral: 0.25)
        let stemH: Float = isDestination ? 5.2 : 3.8
        let stem = ModelEntity(mesh: .generateCylinder(height: stemH, radius: 0.14), materials: [stemMat])
        stem.position = SIMD3<Float>(0, stemH * 0.5, 0)
        root.addChild(stem)

        var headMat = PhysicallyBasedMaterial()
        headMat.baseColor = .init(tint: accent)
        headMat.roughness = .init(floatLiteral: 0.20)
        headMat.emissiveColor = .init(color: accent)
        headMat.emissiveIntensity = 0.85
        let head = ModelEntity(mesh: .generateSphere(radius: isDestination ? 1.15 : 0.90), materials: [headMat])
        head.position = SIMD3<Float>(0, stemH + 0.6, 0)
        root.addChild(head)

        return root
    }

    // MARK: - Upright QCVN 41:2019 3D Roadside Traffic Signpost (`Cột biển báo 3D ở 2 bên đường`)

    static func makeRoadsideSignEntity(placement: LV3DRoadSideSignPlacement) -> Entity {
        let root = Entity()
        root.name = "LV3D_Sign_\(placement.id)"
        root.position = placement.position
        // Traffic moves along `trafficHeadingRad` (0 = -Z). Face sign toward approaching driver (+Z when heading = 0).
        root.orientation = simd_quatf(angle: -placement.trafficHeadingRad, axis: SIMD3<Float>(0, 1, 0))

        // Grounded 3D concrete footing
        let baseMesh = MeshResource.generateCylinder(height: 0.18, radius: 0.22)
        var baseMat = PhysicallyBasedMaterial()
        baseMat.baseColor = .init(tint: UIColor(white: 0.74, alpha: 1.0))
        baseMat.roughness = .init(floatLiteral: 0.85)
        let baseEntity = ModelEntity(mesh: baseMesh, materials: [baseMat])
        baseEntity.position = SIMD3<Float>(0, 0.09, 0)
        root.addChild(baseEntity)

        // Galvanized red-white striped steel pole
        let poleMesh = MeshResource.generateCylinder(height: 3.15, radius: 0.075)
        var poleMat = PhysicallyBasedMaterial()
        if let stripedTex = makeStripedPoleTexture() {
            poleMat.baseColor = .init(tint: .white, texture: .init(stripedTex))
        } else {
            poleMat.baseColor = .init(tint: UIColor(white: 0.85, alpha: 1.0))
        }
        poleMat.metallic = .init(floatLiteral: 0.48)
        poleMat.roughness = .init(floatLiteral: 0.34)
        let poleEntity = ModelEntity(mesh: poleMesh, materials: [poleMat])
        poleEntity.position = SIMD3<Float>(0, 1.64, 0)
        root.addChild(poleEntity)

        var backMat = PhysicallyBasedMaterial()
        backMat.baseColor = .init(tint: UIColor(white: 0.50, alpha: 1.0))
        backMat.metallic = .init(floatLiteral: 0.38)
        backMat.roughness = .init(floatLiteral: 0.52)

        switch placement.kind {
        case .speedLimit(let kmh):
            let plate = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.56), materials: [backMat])
            plate.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            plate.position = SIMD3<Float>(0, 3.28, 0.08)
            root.addChild(plate)
            if let faceTex = makeSpeedLimitTexture(kmh: kmh) {
                let face = makeTexturedSignPlane(width: 1.12, height: 1.12, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.28, 0.12)
                root.addChild(face)
            }

        case .roundabout:
            let plate = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.54), materials: [backMat])
            plate.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            plate.position = SIMD3<Float>(0, 3.28, 0.08)
            root.addChild(plate)
            if let faceTex = makeRoundaboutSignTexture() {
                let face = makeTexturedSignPlane(width: 1.08, height: 1.08, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.28, 0.12)
                root.addChild(face)
            }

        case .laneAllocation(let text), .gantry(let text):
            let board = ModelEntity(mesh: .generateBox(width: 1.26, height: 1.06, depth: 0.06, cornerRadius: 0.04), materials: [backMat])
            board.position = SIMD3<Float>(0, 3.32, 0.08)
            root.addChild(board)
            if let faceTex = makeBlueLaneSignTexture(label: text) {
                let face = makeTexturedSignPlane(width: 1.24, height: 1.04, texture: faceTex, transparent: false)
                face.position = SIMD3<Float>(0, 3.32, 0.115)
                root.addChild(face)
            }

        case .speedCamera:
            let board = ModelEntity(mesh: .generateBox(width: 1.08, height: 1.08, depth: 0.06, cornerRadius: 0.10), materials: [backMat])
            board.position = SIMD3<Float>(0, 3.28, 0.08)
            root.addChild(board)
            if let faceTex = makeQcvnSpecialSignTexture(code: "CAM") {
                let face = makeTexturedSignPlane(width: 1.06, height: 1.06, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.28, 0.118)
                root.addChild(face)
            }

        case .noEntry:
            let plate = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.54), materials: [backMat])
            plate.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            plate.position = SIMD3<Float>(0, 3.28, 0.08)
            root.addChild(plate)
            if let faceTex = makeQcvnSpecialSignTexture(code: "P102") {
                let face = makeTexturedSignPlane(width: 1.08, height: 1.08, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.28, 0.12)
                root.addChild(face)
            }

        case .noTurn(let isLeft):
            let plate = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.54), materials: [backMat])
            plate.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            plate.position = SIMD3<Float>(0, 3.28, 0.08)
            root.addChild(plate)
            if let faceTex = makeQcvnSpecialSignTexture(code: isLeft ? "P123A" : "P123B") {
                let face = makeTexturedSignPlane(width: 1.08, height: 1.08, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.28, 0.12)
                root.addChild(face)
            }

        case .noUTurn:
            let plate = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.54), materials: [backMat])
            plate.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            plate.position = SIMD3<Float>(0, 3.28, 0.08)
            root.addChild(plate)
            if let faceTex = makeQcvnSpecialSignTexture(code: "P124") {
                let face = makeTexturedSignPlane(width: 1.08, height: 1.08, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.28, 0.12)
                root.addChild(face)
            }

        case .noMoto:
            let plate = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.54), materials: [backMat])
            plate.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            plate.position = SIMD3<Float>(0, 3.28, 0.08)
            root.addChild(plate)
            if let faceTex = makeQcvnSpecialSignTexture(code: "P104") {
                let face = makeTexturedSignPlane(width: 1.08, height: 1.08, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.28, 0.12)
                root.addChild(face)
            }

        case .noStopping:
            let plate = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.52), materials: [backMat])
            plate.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            plate.position = SIMD3<Float>(0, 3.28, 0.08)
            root.addChild(plate)
            if let faceTex = makeQcvnSpecialSignTexture(code: "P130") {
                let face = makeTexturedSignPlane(width: 1.04, height: 1.04, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.28, 0.12)
                root.addChild(face)
            }

        case .stop:
            let plate = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.54), materials: [backMat])
            plate.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            plate.position = SIMD3<Float>(0, 3.28, 0.08)
            root.addChild(plate)
            if let faceTex = makeQcvnSpecialSignTexture(code: "STOP") {
                let face = makeTexturedSignPlane(width: 1.08, height: 1.08, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.28, 0.12)
                root.addChild(face)
            }

        case .giveWay, .sharpCurve:
            let code: String
            if case .sharpCurve(let isL) = placement.kind {
                code = isL ? "W201A" : "W201B"
            } else {
                code = "W208"
            }
            if let faceTex = makeQcvnSpecialSignTexture(code: code) {
                let face = makeTexturedSignPlane(width: 1.14, height: 1.14, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.28, 0.10)
                root.addChild(face)
            }
        }

        return root
    }

    private static func makeTexturedSignPlane(width: Float, height: Float, texture: TextureResource, transparent: Bool) -> ModelEntity {
        let mesh = MeshResource.generatePlane(width: width, height: height)
        var mat = PhysicallyBasedMaterial()
        mat.baseColor = .init(tint: .white, texture: .init(texture))
        mat.roughness = .init(floatLiteral: 0.30)
        mat.faceCulling = .none
        if transparent {
            mat.blending = .transparent(opacity: 0.999)
            mat.opacityThreshold = 0.05
        }
        return ModelEntity(mesh: mesh, materials: [mat])
    }

    // MARK: - 3D Space-Truss Overhead Gantry (`Giá Long Môn 3D`) with X-Ray Tag

    static func makeOverheadGantryEntity(
        spanMeters: Float,
        title: String,
        laneTokens: [String] = [],
        isExpressway: Bool
    ) -> Entity {
        let root = Entity()
        root.name = "LV3D_Overhead_Gantry"

        let halfSpan = max(4.2, spanMeters * 0.5)
        let clearance: Float = 5.8

        var steelMat = PhysicallyBasedMaterial()
        steelMat.baseColor = .init(tint: UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1.0))
        steelMat.metallic = .init(floatLiteral: 0.68)
        steelMat.roughness = .init(floatLiteral: 0.32)

        // Left & Right grounded concrete bases + twin galvanized steel columns
        for side: Float in [-1.0, 1.0] {
            let pad = ModelEntity(mesh: .generateBox(width: 0.72, height: 0.26, depth: 0.72, cornerRadius: 0.06), materials: [steelMat])
            pad.position = SIMD3<Float>(side * halfSpan, 0.13, 0)
            root.addChild(pad)

            let leg = ModelEntity(mesh: .generateCylinder(height: clearance + 0.85, radius: 0.21), materials: [steelMat])
            leg.position = SIMD3<Float>(side * halfSpan, (clearance + 0.85) * 0.5, 0)
            root.addChild(leg)
        }

        // Upper & Lower 3D Space-Truss Horizontal Chords
        let lowerChord = ModelEntity(
            mesh: .generateBox(width: halfSpan * 2.0 + 0.5, height: 0.22, depth: 0.44, cornerRadius: 0.03),
            materials: [steelMat]
        )
        lowerChord.position = SIMD3<Float>(0, clearance - 0.32, 0)
        root.addChild(lowerChord)

        let upperChord = ModelEntity(
            mesh: .generateBox(width: halfSpan * 2.0 + 0.5, height: 0.22, depth: 0.44, cornerRadius: 0.03),
            materials: [steelMat]
        )
        upperChord.position = SIMD3<Float>(0, clearance + 0.46, 0)
        root.addChild(upperChord)

        // Vertical truss struts every 2.2m
        let strutCount = max(3, Int(floor((halfSpan * 2.0) / 2.2)))
        for s in 0...strutCount {
            let x = -halfSpan + (Float(s) / Float(strutCount)) * (halfSpan * 2.0)
            let strut = ModelEntity(mesh: .generateCylinder(height: 0.78, radius: 0.06), materials: [steelMat])
            strut.position = SIMD3<Float>(x, clearance + 0.07, 0)
            root.addChild(strut)
        }

        let boardW = min(max(4.6, spanMeters * 0.68), 10.5)
        let boardH: Float = 1.68
        let boardBack = ModelEntity(
            mesh: .generateBox(width: boardW, height: boardH, depth: 0.12, cornerRadius: 0.06),
            materials: [steelMat]
        )
        boardBack.position = SIMD3<Float>(0, clearance + 0.14, 0.28)
        root.addChild(boardBack)

        if let gantryTex = makeGantryBoardTexture(title: title, laneTokens: laneTokens, isExpressway: isExpressway) {
            let face = makeTexturedSignPlane(width: boardW - 0.06, height: boardH - 0.06, texture: gantryTex, transparent: false)
            face.position = SIMD3<Float>(0, clearance + 0.14, 0.35)
            root.addChild(face)
        }

        return root
    }

    // MARK: - 3D Floating Road Name Label Plate (`y = 0.14m`)

    static func makeRoadLabelEntity(label: PrecomputedRoadLabel, projection: LV3DENUProjection, isDark: Bool) -> ModelEntity? {
        let key = "rk_roadlbl_\(isDark ? "d" : "l")_\(label.text)"
        guard let tex = cachedTexture(key: key, size: CGSize(width: 320, height: 56), draw: { ctx, rect in
            ctx.clear(rect)
            let pill = UIBezierPath(roundedRect: rect.insetBy(dx: 4, dy: 6), cornerRadius: 22)
            let bg = isDark
                ? UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.84)
                : UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.90)
            let border = isDark
                ? UIColor.white.withAlphaComponent(0.24)
                : UIColor(red: 100/255, green: 116/255, blue: 139/255, alpha: 0.35)
            ctx.setFillColor(bg.cgColor)
            ctx.addPath(pill.cgPath)
            ctx.fillPath()
            ctx.setStrokeColor(border.cgColor)
            ctx.setLineWidth(2.2)
            ctx.addPath(pill.cgPath)
            ctx.strokePath()

            let text = label.text as NSString
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 21, weight: .bold),
                .foregroundColor: isDark ? UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 1.0) : UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 1.0),
                .paragraphStyle: para
            ]
            let sz = text.size(withAttributes: attrs)
            text.draw(in: CGRect(x: 14, y: (rect.height - sz.height) * 0.5, width: rect.width - 28, height: sz.height + 2), withAttributes: attrs)
        }) else { return nil }

        let plateW: Float = label.isMajor ? 16.5 : 13.5
        let plateD: Float = plateW * (56.0 / 320.0)
        let mesh = MeshResource.generatePlane(width: plateW, depth: plateD)
        var mat = UnlitMaterial()
        mat.color = .init(tint: .white, texture: .init(tex))
        mat.blending = .transparent(opacity: 0.94)
        mat.faceCulling = .none

        let entity = ModelEntity(mesh: mesh, materials: [mat])
        entity.position = projection.project(label.coordinate, altitude: 0.14)
        // Orient flat road-name plate along road corridor so it stays right-side-up
        var deg = label.tangentDeg
        if deg > 90.0 && deg < 270.0 { deg -= 180.0 }
        let yaw = -Float((deg - 90.0) * .pi / 180.0)
        entity.orientation = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        return entity
    }

    // MARK: - Procedural QCVN 41:2019 Sign Textures

    private static func makeStripedPoleTexture() -> TextureResource? {
        cachedTexture(key: "rk_pole_striped", size: CGSize(width: 32, height: 128)) { ctx, rect in
            ctx.setFillColor(UIColor(white: 0.90, alpha: 1.0).cgColor)
            ctx.fill(rect)
            ctx.setFillColor(UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1.0).cgColor)
            for y in stride(from: 0, to: 128, by: 32) {
                ctx.fill(CGRect(x: 0, y: y, width: 32, height: 14))
            }
        }
    }

    private static func makeSpeedLimitTexture(kmh: Int) -> TextureResource? {
        cachedTexture(key: "rk_sign_p127_\(kmh)", size: CGSize(width: 256, height: 256)) { ctx, rect in
            ctx.clear(rect)
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: 4, dy: 4))
            ctx.setStrokeColor(UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1.0).cgColor)
            ctx.setLineWidth(26)
            ctx.strokeEllipse(in: rect.insetBy(dx: 17, dy: 17))

            let text = "\(kmh)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: kmh >= 100 ? 88 : 108, weight: .heavy),
                .foregroundColor: UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1.0)
            ]
            let sz = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: (rect.width - sz.width) * 0.5, y: (rect.height - sz.height) * 0.5), withAttributes: attrs)
        }
    }

    private static func makeRoundaboutSignTexture() -> TextureResource? {
        cachedTexture(key: "rk_sign_r303", size: CGSize(width: 256, height: 256)) { ctx, rect in
            ctx.clear(rect)
            ctx.setFillColor(UIColor(red: 2/255, green: 132/255, blue: 199/255, alpha: 1.0).cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: 4, dy: 4))
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(12)
            ctx.strokeEllipse(in: rect.insetBy(dx: 12, dy: 12))
            ctx.setLineWidth(18)
            ctx.setLineDash(phase: 0, lengths: [52, 22])
            ctx.strokeEllipse(in: rect.insetBy(dx: 64, dy: 64))
        }
    }

    private static func makeBlueLaneSignTexture(label: String) -> TextureResource? {
        cachedTexture(key: "rk_sign_r412_\(label)", size: CGSize(width: 256, height: 216)) { ctx, rect in
            ctx.setFillColor(UIColor(red: 3/255, green: 105/255, blue: 161/255, alpha: 1.0).cgColor)
            ctx.fill(rect)
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(12)
            ctx.stroke(rect.insetBy(dx: 10, dy: 10))

            let text = label.uppercased() as NSString
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 32, weight: .heavy),
                .foregroundColor: UIColor.white,
                .paragraphStyle: para
            ]
            text.draw(in: CGRect(x: 18, y: 54, width: rect.width - 36, height: 114), withAttributes: attrs)
        }
    }

    private static func makeGantryBoardTexture(title: String, laneTokens: [String], isExpressway: Bool) -> TextureResource? {
        let arrowRow = laneTokens.isEmpty ? "↑   ↑   ↱" : laneTokens.prefix(4).map { tok in
            let l = tok.lowercased()
            if l.contains("left") && l.contains("through") { return "↰↑" }
            if l.contains("right") && l.contains("through") { return "↑↱" }
            if l.contains("left") { return "↰" }
            if l.contains("right") { return "↱" }
            if l.contains("reverse") { return "↶" }
            return "↑"
        }.joined(separator: "    ")
        let key = "rk_gantry_\(isExpressway ? "exp" : "hwy")_\(title)_\(arrowRow)"
        return cachedTexture(key: key, size: CGSize(width: 512, height: 176)) { ctx, rect in
            let bg = isExpressway
                ? UIColor(red: 5/255, green: 122/255, blue: 85/255, alpha: 1.0)
                : UIColor(red: 3/255, green: 105/255, blue: 161/255, alpha: 1.0)
            ctx.setFillColor(bg.cgColor)
            ctx.fill(rect)
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(10)
            ctx.stroke(rect.insetBy(dx: 8, dy: 8))

            let para = NSMutableParagraphStyle()
            para.alignment = .center

            let topText = title.uppercased() as NSString
            topText.draw(in: CGRect(x: 20, y: 24, width: rect.width - 40, height: 52), withAttributes: [
                .font: UIFont.systemFont(ofSize: 30, weight: .heavy),
                .foregroundColor: UIColor.white,
                .paragraphStyle: para
            ])

            let botText = arrowRow as NSString
            botText.draw(in: CGRect(x: 20, y: 88, width: rect.width - 40, height: 64), withAttributes: [
                .font: UIFont.systemFont(ofSize: 44, weight: .black),
                .foregroundColor: UIColor(red: 254/255, green: 240/255, blue: 138/255, alpha: 1.0),
                .paragraphStyle: para
            ])
        }
    }

    private static func makeQcvnSpecialSignTexture(code: String) -> TextureResource? {
        cachedTexture(key: "rk_qcvn_\(code)", size: CGSize(width: 256, height: 256)) { ctx, rect in
            ctx.clear(rect)
            let red = UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1.0)
            let dark = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1.0)
            let para = NSMutableParagraphStyle()
            para.alignment = .center

            switch code {
            case "P102": // Cấm đi ngược chiều
                ctx.setFillColor(red.cgColor)
                ctx.fillEllipse(in: rect.insetBy(dx: 6, dy: 6))
                ctx.setStrokeColor(UIColor.white.cgColor)
                ctx.setLineWidth(10)
                ctx.strokeEllipse(in: rect.insetBy(dx: 11, dy: 11))
                ctx.setFillColor(UIColor.white.cgColor)
                ctx.fill(CGRect(x: 44, y: 106, width: 168, height: 44))

            case "P130": // Cấm dừng đỗ
                ctx.setFillColor(UIColor(red: 29/255, green: 78/255, blue: 216/255, alpha: 1.0).cgColor)
                ctx.fillEllipse(in: rect.insetBy(dx: 6, dy: 6))
                ctx.setStrokeColor(red.cgColor)
                ctx.setLineWidth(24)
                ctx.strokeEllipse(in: rect.insetBy(dx: 18, dy: 18))
                ctx.setLineWidth(22)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: 54, y: 54)); ctx.addLine(to: CGPoint(x: 202, y: 202))
                ctx.move(to: CGPoint(x: 202, y: 54)); ctx.addLine(to: CGPoint(x: 54, y: 202))
                ctx.strokePath()

            case "STOP":
                ctx.setFillColor(red.cgColor)
                ctx.fillEllipse(in: rect.insetBy(dx: 6, dy: 6))
                ctx.setStrokeColor(UIColor.white.cgColor)
                ctx.setLineWidth(12)
                ctx.strokeEllipse(in: rect.insetBy(dx: 14, dy: 14))
                ("STOP" as NSString).draw(in: CGRect(x: 16, y: 90, width: 224, height: 80), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 68, weight: .black),
                    .foregroundColor: UIColor.white,
                    .paragraphStyle: para
                ])

            case "CAM":
                let box = UIBezierPath(roundedRect: rect.insetBy(dx: 10, dy: 10), cornerRadius: 34)
                ctx.setFillColor(UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1.0).cgColor)
                ctx.addPath(box.cgPath); ctx.fillPath()
                ctx.setStrokeColor(UIColor.white.cgColor)
                ctx.setLineWidth(12)
                ctx.addPath(box.cgPath); ctx.strokePath()
                ("CAMERA\nPHẠT NGUỘI" as NSString).draw(in: CGRect(x: 16, y: 74, width: 224, height: 110), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 34, weight: .black),
                    .foregroundColor: dark,
                    .paragraphStyle: para
                ])

            case "W208", "W201A", "W201B":
                let tri = UIBezierPath()
                if code == "W208" {
                    tri.move(to: CGPoint(x: 18, y: 28))
                    tri.addLine(to: CGPoint(x: 238, y: 28))
                    tri.addLine(to: CGPoint(x: 128, y: 232))
                } else {
                    tri.move(to: CGPoint(x: 128, y: 20))
                    tri.addLine(to: CGPoint(x: 240, y: 230))
                    tri.addLine(to: CGPoint(x: 16, y: 230))
                }
                tri.close()
                ctx.setFillColor((code == "W208" ? UIColor.white : UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 1.0)).cgColor)
                ctx.addPath(tri.cgPath); ctx.fillPath()
                ctx.setStrokeColor(red.cgColor)
                ctx.setLineWidth(20)
                ctx.setLineJoin(.round)
                ctx.addPath(tri.cgPath); ctx.strokePath()
                if code != "W208" {
                    let sym = (code == "W201A" ? "↰" : "↱") as NSString
                    sym.draw(in: CGRect(x: 64, y: 98, width: 128, height: 110), withAttributes: [
                        .font: UIFont.systemFont(ofSize: 92, weight: .black),
                        .foregroundColor: dark,
                        .paragraphStyle: para
                    ])
                }

            default: // P123A, P123B, P124, P104
                ctx.setFillColor(UIColor.white.cgColor)
                ctx.fillEllipse(in: rect.insetBy(dx: 6, dy: 6))
                ctx.setStrokeColor(red.cgColor)
                ctx.setLineWidth(24)
                ctx.strokeEllipse(in: rect.insetBy(dx: 18, dy: 18))
                let sym: String
                switch code {
                case "P123A": sym = "↰"
                case "P123B": sym = "↱"
                case "P124":  sym = "↶"
                default:      sym = "2B"
                }
                (sym as NSString).draw(in: CGRect(x: 40, y: 68, width: 176, height: 120), withAttributes: [
                    .font: UIFont.systemFont(ofSize: code == "P104" ? 76 : 104, weight: .black),
                    .foregroundColor: dark,
                    .paragraphStyle: para
                ])
                ctx.setStrokeColor(red.cgColor)
                ctx.setLineWidth(22)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: 52, y: 52))
                ctx.addLine(to: CGPoint(x: 204, y: 204))
                ctx.strokePath()
            }
        }
    }
}
