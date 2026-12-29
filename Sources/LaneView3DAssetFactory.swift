import UIKit
import RealityKit
import simd

// MARK: - Procedural PBR RealityKit Asset Factory (QCVN 41:2019 + Seamless 3D Urban Structures)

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
        if textureCache.count > 48 {
            textureCache.removeAll(keepingCapacity: true)
        }
        textureCache[key] = tex
        return tex
    }

    // MARK: - Rich Emerald-Green Lane-Hugging Guidance Ribbon (RealityKit MeshResource)

    /// Builds a continuous 3D ribbon `ModelEntity` hugging the legal driving lane with animated white chevrons.
    static func makeGuidanceRibbonEntity(points: [SIMD3<Float>], width: Float = 1.65, isDark: Bool) -> ModelEntity? {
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
                ? UIColor(red: 5/255, green: 150/255, blue: 105/255, alpha: 0.94)
                : UIColor(red: 4/255, green: 120/255, blue: 87/255, alpha: 0.92)
            let edgeColor = UIColor(red: 52/255, green: 211/255, blue: 153/255, alpha: 0.98)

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

    // MARK: - Sculpted 3D Metallic Navigation Chevron Arrow (Ego Vehicle Puck)

    static func makeVehicleChevronEntity() -> Entity {
        let root = Entity()
        root.name = "LV3D_EgoChevron"

        // Glowing circular base disc
        let haloMesh = MeshResource.generateCylinder(height: 0.08, radius: 1.75)
        var haloMat = UnlitMaterial()
        haloMat.color = .init(tint: UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.55))
        haloMat.blending = .transparent(opacity: 0.55)
        let haloEntity = ModelEntity(mesh: haloMesh, materials: [haloMat])
        haloEntity.position = SIMD3<Float>(0, 0.14, 0)
        root.addChild(haloEntity)

        // Sculpted 3D metallic chevron pointing toward -Z (North / forward)
        if let chevronMesh = makeExtrudedPolygonMesh(
            points2D: [
                SIMD2<Float>(0.0, -1.75),
                SIMD2<Float>(1.25, 1.15),
                SIMD2<Float>(0.0, 0.52),
                SIMD2<Float>(-1.25, 1.15)
            ],
            height: 0.36
        ) {
            var bodyMat = PhysicallyBasedMaterial()
            bodyMat.baseColor = .init(tint: UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 1.0))
            bodyMat.metallic = .init(floatLiteral: 0.55)
            bodyMat.roughness = .init(floatLiteral: 0.22)
            bodyMat.emissiveColor = .init(color: UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 1.0))
            bodyMat.emissiveIntensity = 0.45

            let chevronEntity = ModelEntity(mesh: chevronMesh, materials: [bodyMat])
            chevronEntity.position = SIMD3<Float>(0, 0.24, 0)
            root.addChild(chevronEntity)
        }

        return root
    }

    // MARK: - Right-Side QCVN 41:2019 Traffic Sign (Facing Approaching Driver)

    /// Builds a QCVN 41 roadside sign pole strictly on the right sidewalk, rotated to face approaching traffic.
    static func makeRoadsideSignEntity(placement: LV3DRoadSideSignPlacement) -> Entity {
        let root = Entity()
        root.name = "LV3D_Sign_\(placement.id)"
        root.position = placement.position
        // Traffic moves along `trafficHeadingRad` (0 = -Z). Face sign toward approaching driver (+Z when heading = 0).
        root.orientation = simd_quatf(angle: -placement.trafficHeadingRad, axis: SIMD3<Float>(0, 1, 0))

        // Grounded concrete footing
        let baseMesh = MeshResource.generateCylinder(height: 0.16, radius: 0.22)
        var baseMat = PhysicallyBasedMaterial()
        baseMat.baseColor = .init(tint: UIColor(white: 0.72, alpha: 1.0))
        baseMat.roughness = .init(floatLiteral: 0.85)
        let baseEntity = ModelEntity(mesh: baseMesh, materials: [baseMat])
        baseEntity.position = SIMD3<Float>(0, 0.08, 0)
        root.addChild(baseEntity)

        // Galvanized striped steel pole
        let poleMesh = MeshResource.generateCylinder(height: 3.1, radius: 0.075)
        var poleMat = PhysicallyBasedMaterial()
        if let stripedTex = makeStripedPoleTexture() {
            poleMat.baseColor = .init(tint: .white, texture: .init(stripedTex))
        } else {
            poleMat.baseColor = .init(tint: UIColor(white: 0.85, alpha: 1.0))
        }
        poleMat.metallic = .init(floatLiteral: 0.45)
        poleMat.roughness = .init(floatLiteral: 0.35)
        let poleEntity = ModelEntity(mesh: poleMesh, materials: [poleMat])
        poleEntity.position = SIMD3<Float>(0, 1.62, 0)
        root.addChild(poleEntity)

        // Backing plate + textured front face oriented toward +Z (approaching driver)
        var backMat = PhysicallyBasedMaterial()
        backMat.baseColor = .init(tint: UIColor(white: 0.52, alpha: 1.0))
        backMat.metallic = .init(floatLiteral: 0.35)
        backMat.roughness = .init(floatLiteral: 0.55)

        switch placement.kind {
        case .speedLimit(let kmh):
            let plate = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.56), materials: [backMat])
            plate.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            plate.position = SIMD3<Float>(0, 3.25, 0.08)
            root.addChild(plate)

            if let faceTex = makeSpeedLimitTexture(kmh: kmh) {
                let face = makeTexturedSignPlane(width: 1.12, height: 1.12, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.25, 0.12)
                root.addChild(face)
            }

        case .roundabout:
            let plate = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.54), materials: [backMat])
            plate.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            plate.position = SIMD3<Float>(0, 3.25, 0.08)
            root.addChild(plate)

            if let faceTex = makeRoundaboutSignTexture() {
                let face = makeTexturedSignPlane(width: 1.08, height: 1.08, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.25, 0.12)
                root.addChild(face)
            }

        case .laneAllocation(let text), .gantry(let text):
            let board = ModelEntity(mesh: .generateBox(width: 1.25, height: 1.05, depth: 0.06, cornerRadius: 0.03), materials: [backMat])
            board.position = SIMD3<Float>(0, 3.30, 0.08)
            root.addChild(board)

            if let faceTex = makeBlueLaneSignTexture(label: text) {
                let face = makeTexturedSignPlane(width: 1.23, height: 1.03, texture: faceTex, transparent: false)
                face.position = SIMD3<Float>(0, 3.30, 0.115)
                root.addChild(face)
            }

        case .speedCamera, .noEntry:
            let plate = ModelEntity(mesh: .generateCylinder(height: 0.06, radius: 0.52), materials: [backMat])
            plate.orientation = simd_quatf(angle: .pi / 2.0, axis: SIMD3<Float>(1, 0, 0))
            plate.position = SIMD3<Float>(0, 3.25, 0.08)
            root.addChild(plate)

            if let faceTex = makeWarningSignTexture(isCamera: placement.kind == .speedCamera) {
                let face = makeTexturedSignPlane(width: 1.04, height: 1.04, texture: faceTex, transparent: true)
                face.position = SIMD3<Float>(0, 3.25, 0.12)
                root.addChild(face)
            }
        }

        return root
    }

    private static func makeTexturedSignPlane(width: Float, height: Float, texture: TextureResource, transparent: Bool) -> ModelEntity {
        let mesh = MeshResource.generatePlane(width: width, height: height)
        var mat = PhysicallyBasedMaterial()
        mat.baseColor = .init(tint: .white, texture: .init(texture))
        mat.roughness = .init(floatLiteral: 0.32)
        if transparent {
            mat.blending = .transparent(opacity: 0.999)
            mat.opacityThreshold = 0.05
        }
        return ModelEntity(mesh: mesh, materials: [mat])
    }

    // MARK: - Overhead Gantry (Giá Long Môn) with X-Ray Tag

    static func makeOverheadGantryEntity(spanMeters: Float, title: String, isExpressway: Bool) -> Entity {
        let root = Entity()
        root.name = "LV3D_Overhead_Gantry"

        let halfSpan = max(4.5, spanMeters * 0.5)
        let clearance: Float = 5.8

        var steelMat = PhysicallyBasedMaterial()
        steelMat.baseColor = .init(tint: UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1.0))
        steelMat.metallic = .init(floatLiteral: 0.65)
        steelMat.roughness = .init(floatLiteral: 0.35)

        for side: Float in [-1.0, 1.0] {
            let leg = ModelEntity(mesh: .generateCylinder(height: clearance + 0.6, radius: 0.22), materials: [steelMat])
            leg.position = SIMD3<Float>(side * halfSpan, (clearance + 0.6) * 0.5, 0)
            root.addChild(leg)
        }

        let beam = ModelEntity(
            mesh: .generateBox(width: halfSpan * 2.0 + 0.6, height: 0.42, depth: 0.42, cornerRadius: 0.04),
            materials: [steelMat]
        )
        beam.position = SIMD3<Float>(0, clearance, 0)
        root.addChild(beam)

        let boardW = min(max(4.6, spanMeters * 0.62), 9.0)
        let boardBack = ModelEntity(
            mesh: .generateBox(width: boardW, height: 1.55, depth: 0.12, cornerRadius: 0.05),
            materials: [steelMat]
        )
        boardBack.position = SIMD3<Float>(0, clearance + 0.18, 0.28)
        root.addChild(boardBack)

        if let gantryTex = makeGantryBoardTexture(title: title, isExpressway: isExpressway) {
            let face = makeTexturedSignPlane(width: boardW - 0.06, height: 1.49, texture: gantryTex, transparent: false)
            face.position = SIMD3<Float>(0, clearance + 0.18, 0.35)
            root.addChild(face)
        }

        return root
    }

    // MARK: - Seamless 3D Overpass Deck & Extruded Urban Buildings

    /// Builds a grounded 3D overpass deck segment (`Cầu vượt`) tagged for `< 30m` X-Ray fade.
    static func makeOverpassSegmentEntity(from a: SIMD3<Float>, to b: SIMD3<Float>, width: Float, clearanceY: Float = 5.2, isDark: Bool) -> Entity? {
        let dx = b.x - a.x
        let dz = b.z - a.z
        let len = hypot(dx, dz)
        guard len > 1.5 else { return nil }

        let root = Entity()
        root.name = "LV3D_Overhead_Overpass"
        root.position = SIMD3<Float>((a.x + b.x) * 0.5, 0, (a.z + b.z) * 0.5)
        root.orientation = simd_quatf(angle: -atan2(dx, -dz), axis: SIMD3<Float>(0, 1, 0))

        var concreteMat = PhysicallyBasedMaterial()
        concreteMat.baseColor = .init(tint: isDark
            ? UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: 1.0)
            : UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 1.0))
        concreteMat.roughness = .init(floatLiteral: 0.78)

        let deck = ModelEntity(
            mesh: .generateBox(width: width, height: 0.72, depth: len + 0.4, cornerRadius: 0.04),
            materials: [concreteMat]
        )
        deck.position = SIMD3<Float>(0, clearanceY, 0)
        root.addChild(deck)

        for side: Float in [-1.0, 1.0] {
            let wall = ModelEntity(
                mesh: .generateBox(width: 0.32, height: 0.85, depth: len + 0.4, cornerRadius: 0.03),
                materials: [concreteMat]
            )
            wall.position = SIMD3<Float>(side * (width * 0.5 - 0.16), clearanceY + 0.65, 0)
            root.addChild(wall)
        }

        let pier = ModelEntity(
            mesh: .generateBox(width: min(2.2, width * 0.28), height: clearanceY - 0.2, depth: 1.35, cornerRadius: 0.10),
            materials: [concreteMat]
        )
        pier.position = SIMD3<Float>(0, (clearanceY - 0.2) * 0.5, 0)
        root.addChild(pier)

        return root
    }

    /// Builds an extruded 3D urban building from local ENU polygon vertices via procedural `MeshDescriptor`.
    static func makeExtrudedBuildingEntity(vertices: [SIMD3<Float>], heightMeters: Float, isDark: Bool) -> ModelEntity? {
        guard vertices.count >= 3 else { return nil }
        let clampedH = max(6.0, min(65.0, heightMeters))

        var cx: Float = 0
        var cz: Float = 0
        for v in vertices {
            cx += v.x
            cz += v.z
        }
        cx /= Float(vertices.count)
        cz /= Float(vertices.count)

        let local2D = vertices.map { SIMD2<Float>($0.x - cx, $0.z - cz) }
        guard let mesh = makeExtrudedPolygonMesh(points2D: local2D, height: clampedH) else { return nil }

        var wallMat = PhysicallyBasedMaterial()
        wallMat.baseColor = .init(tint: isDark
            ? UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 0.94)
            : UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 0.96))
        wallMat.roughness = .init(floatLiteral: 0.72)
        wallMat.metallic = .init(floatLiteral: 0.10)
        wallMat.faceCulling = .none

        let entity = ModelEntity(mesh: mesh, materials: [wallMat])
        entity.name = "LV3D_Building"
        entity.position = SIMD3<Float>(cx, 0, cz)
        return entity
    }

    /// Procedurally extrudes a 2D XZ footprint polygon upward from `y = 0` to `y = height`.
    private static func makeExtrudedPolygonMesh(points2D: [SIMD2<Float>], height: Float) -> MeshResource? {
        // Strip duplicate closing vertex if present
        var pts = points2D
        if pts.count > 3, let first = pts.first, let last = pts.last, simd_distance(first, last) < 0.05 {
            pts.removeLast()
        }
        let n = pts.count
        guard n >= 3 else { return nil }

        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []

        // 1. Side walls (each edge = 4 vertices, 2 triangles with flat outward normal)
        for i in 0..<n {
            let a = pts[i]
            let b = pts[(i + 1) % n]
            let dx = b.x - a.x
            let dz = b.y - a.y
            let len = max(0.0001, hypot(dx, dz))
            let normal = SIMD3<Float>(-dz / len, 0, dx / len)

            let base = UInt32(positions.count)
            positions.append(SIMD3<Float>(a.x, 0, a.y))
            positions.append(SIMD3<Float>(b.x, 0, b.y))
            positions.append(SIMD3<Float>(b.x, height, b.y))
            positions.append(SIMD3<Float>(a.x, height, a.y))
            normals.append(contentsOf: [normal, normal, normal, normal])
            indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }

        // 2. Roof cap (centroid fan triangulation — fast & robust for urban building footprints)
        var center = SIMD2<Float>(0, 0)
        for p in pts { center += p }
        center /= Float(n)

        let roofCenterIdx = UInt32(positions.count)
        positions.append(SIMD3<Float>(center.x, height, center.y))
        normals.append(SIMD3<Float>(0, 1, 0))

        let roofStartIdx = UInt32(positions.count)
        for p in pts {
            positions.append(SIMD3<Float>(p.x, height, p.y))
            normals.append(SIMD3<Float>(0, 1, 0))
        }
        for i in 0..<n {
            let cur = roofStartIdx + UInt32(i)
            let nxt = roofStartIdx + UInt32((i + 1) % n)
            indices.append(contentsOf: [roofCenterIdx, cur, nxt])
        }

        var descriptor = MeshDescriptor(name: "LV3D_ExtrudedPoly")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [descriptor])
    }

    // MARK: - Procedural QCVN 41:2019 Sign Textures

    private static func makeStripedPoleTexture() -> TextureResource? {
        cachedTexture(key: "rk_pole_striped", size: CGSize(width: 32, height: 128)) { ctx, rect in
            ctx.setFillColor(UIColor(white: 0.88, alpha: 1.0).cgColor)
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
                .font: UIFont.systemFont(ofSize: 108, weight: .heavy),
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
            ctx.setLineWidth(14)
            ctx.strokeEllipse(in: rect.insetBy(dx: 14, dy: 14))
            ctx.setLineWidth(18)
            ctx.strokeEllipse(in: rect.insetBy(dx: 66, dy: 66))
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
                .font: UIFont.systemFont(ofSize: 34, weight: .heavy),
                .foregroundColor: UIColor.white,
                .paragraphStyle: para
            ]
            text.draw(in: CGRect(x: 18, y: 58, width: rect.width - 36, height: 110), withAttributes: attrs)
        }
    }

    private static func makeGantryBoardTexture(title: String, isExpressway: Bool) -> TextureResource? {
        let key = "rk_gantry_\(isExpressway ? "exp" : "hwy")_\(title)"
        return cachedTexture(key: key, size: CGSize(width: 512, height: 160)) { ctx, rect in
            let bg = isExpressway
                ? UIColor(red: 5/255, green: 122/255, blue: 85/255, alpha: 1.0)
                : UIColor(red: 3/255, green: 105/255, blue: 161/255, alpha: 1.0)
            ctx.setFillColor(bg.cgColor)
            ctx.fill(rect)
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(10)
            ctx.stroke(rect.insetBy(dx: 8, dy: 8))

            let text = title.uppercased() as NSString
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 36, weight: .heavy),
                .foregroundColor: UIColor.white,
                .paragraphStyle: para
            ]
            text.draw(in: CGRect(x: 20, y: 48, width: rect.width - 40, height: 74), withAttributes: attrs)
        }
    }

    private static func makeWarningSignTexture(isCamera: Bool) -> TextureResource? {
        cachedTexture(key: isCamera ? "rk_sign_cam" : "rk_sign_noentry", size: CGSize(width: 256, height: 256)) { ctx, rect in
            ctx.clear(rect)
            let bg = isCamera
                ? UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1.0)
                : UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1.0)
            ctx.setFillColor(bg.cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: 6, dy: 6))
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(14)
            ctx.strokeEllipse(in: rect.insetBy(dx: 14, dy: 14))

            let text = (isCamera ? "CAM" : "CẤM") as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 64, weight: .heavy),
                .foregroundColor: UIColor.white
            ]
            let sz = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: (rect.width - sz.width) * 0.5, y: (rect.height - sz.height) * 0.5), withAttributes: attrs)
        }
    }
}
