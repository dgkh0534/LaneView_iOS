import UIKit
import SceneKit

// MARK: - Procedural PBR Asset Factory (QCVN 41:2019 + Seamless 3D Urban Structures)

enum LV3DAssetFactory {

    // MARK: - Texture Cache
    private static var textureCache: [String: UIImage] = [:]

    private static func cachedTexture(key: String, size: CGSize, draw: (CGContext, CGRect) -> Void) -> UIImage {
        if let existing = textureCache[key] { return existing }
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            draw(ctx.cgContext, CGRect(origin: .zero, size: size))
        }
        if textureCache.count > 48 {
            textureCache.removeAll(keepingCapacity: true)
        }
        textureCache[key] = image
        return image
    }

    // MARK: - Rich Emerald-Green Lane-Hugging Guidance Ribbon

    /// Builds a continuous 3D ribbon mesh hugging the legal driving lane with animated white chevrons.
    static func makeGuidanceRibbonNode(points: [SCNVector3], width: Float = 1.65, isDark: Bool) -> SCNNode? {
        guard points.count >= 2 else { return nil }

        var vertices: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var texCoords: [CGPoint] = []
        var indices: [Int32] = []

        vertices.reserveCapacity(points.count * 2)
        normals.reserveCapacity(points.count * 2)
        texCoords.reserveCapacity(points.count * 2)

        let halfW = width * 0.5
        var accumV: CGFloat = 0.0

        for i in 0..<points.count {
            let p = points[i]
            if i > 0 {
                let prev = points[i - 1]
                accumV += CGFloat(hypot(p.x - prev.x, p.z - prev.z)) / 4.2
            }
            let prev = i > 0 ? points[i - 1] : p
            let next = i < points.count - 1 ? points[i + 1] : p
            let tx = next.x - prev.x
            let tz = next.z - prev.z
            let len = max(0.001, hypot(tx, tz))
            // Right perpendicular in (+X East, -Z North)
            let rx = -tz / len
            let rz = tx / len

            vertices.append(SCNVector3(p.x - rx * halfW, p.y, p.z - rz * halfW))
            vertices.append(SCNVector3(p.x + rx * halfW, p.y, p.z + rz * halfW))
            normals.append(SCNVector3(0, 1, 0))
            normals.append(SCNVector3(0, 1, 0))
            texCoords.append(CGPoint(x: 0.0, y: accumV))
            texCoords.append(CGPoint(x: 1.0, y: accumV))

            if i < points.count - 1 {
                let base = Int32(i * 2)
                indices.append(contentsOf: [base, base + 1, base + 2, base + 1, base + 3, base + 2])
            }
        }

        let vertexSource = SCNGeometrySource(vertices: vertices)
        let normalSource = SCNGeometrySource(normals: normals)
        let uvSource = SCNGeometrySource(textureCoordinates: texCoords)
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)

        let geometry = SCNGeometry(sources: [vertexSource, normalSource, uvSource], elements: [element])
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.isDoubleSided = true
        mat.writesToDepthBuffer = false
        mat.diffuse.contents = makeGuidanceChevronTexture(isDark: isDark)
        mat.diffuse.wrapS = .clamp
        mat.diffuse.wrapT = .repeat
        mat.transparency = isDark ? 0.94 : 0.90
        geometry.materials = [mat]

        let node = SCNNode(geometry: geometry)
        node.name = "LV3D_GuidanceRibbon"
        node.renderingOrder = 10
        return node
    }

    private static func makeGuidanceChevronTexture(isDark: Bool) -> UIImage {
        let key = "guidance_ribbon_\(isDark ? "dark" : "light")"
        return cachedTexture(key: key, size: CGSize(width: 128, height: 128)) { ctx, rect in
            // Rich emerald-green lane ribbon with crisp border and forward chevron
            let baseColor = isDark
                ? UIColor(red: 5/255, green: 150/255, blue: 105/255, alpha: 0.94)
                : UIColor(red: 4/255, green: 120/255, blue: 87/255, alpha: 0.92)
            let edgeColor = UIColor(red: 52/255, green: 211/255, blue: 153/255, alpha: 0.98)

            ctx.setFillColor(baseColor.cgColor)
            ctx.fill(rect)

            // Crisp glowing side edges
            ctx.setFillColor(edgeColor.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: rect.height))
            ctx.fill(CGRect(x: rect.width - 8, y: 0, width: 8, height: rect.height))

            // Forward white chevron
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

    static func makeVehicleChevronNode() -> SCNNode {
        let root = SCNNode()
        root.name = "LV3D_EgoChevron"

        // Glowing base halo ring
        let halo = SCNTorus(ringRadius: 1.85, pipeRadius: 0.14)
        let haloMat = SCNMaterial()
        haloMat.lightingModel = .constant
        haloMat.diffuse.contents = UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.85)
        halo.materials = [haloMat]
        let haloNode = SCNNode(geometry: halo)
        haloNode.position = SCNVector3(0, 0.18, 0)
        root.addChildNode(haloNode)

        // Sculpted 3D chevron body pointing toward -Z (North / forward)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0.0, y: 1.75))
        path.addLine(to: CGPoint(x: 1.25, y: -1.15))
        path.addLine(to: CGPoint(x: 0.0, y: -0.55))
        path.addLine(to: CGPoint(x: -1.25, y: -1.15))
        path.close()

        let shape = SCNShape(path: path, extrusionDepth: 0.36)
        shape.chamferRadius = 0.08
        let bodyMat = SCNMaterial()
        bodyMat.lightingModel = .physicallyBased
        bodyMat.diffuse.contents = UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 1.0)
        bodyMat.metalness.contents = 0.55
        bodyMat.roughness.contents = 0.22
        bodyMat.emission.contents = UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.35)
        shape.materials = [bodyMat]

        let chevronNode = SCNNode(geometry: shape)
        // Rotate shape so +Y in 2D maps to -Z in 3D (forward)
        chevronNode.eulerAngles = SCNVector3(-Float.pi / 2.0, 0, 0)
        chevronNode.position = SCNVector3(0, 0.45, 0)
        root.addChildNode(chevronNode)

        return root
    }

    // MARK: - Right-Side QCVN 41:2019 Traffic Sign (Facing Approaching Driver)

    /// Builds a QCVN 41 roadside sign pole strictly on the right sidewalk, rotated to face approaching traffic.
    static func makeRoadsideSignNode(placement: LV3DRoadSideSignPlacement) -> SCNNode {
        let root = SCNNode()
        root.name = "LV3D_Sign_\(placement.id)"
        root.position = placement.position
        // Traffic moves along `trafficHeadingRad` (0 = -Z). Face sign toward approaching driver (+Z when heading = 0).
        root.eulerAngles = SCNVector3(0, -placement.trafficHeadingRad, 0)

        // Grounded concrete footing
        let base = SCNCylinder(radius: 0.22, height: 0.16)
        let baseMat = SCNMaterial()
        baseMat.lightingModel = .physicallyBased
        baseMat.diffuse.contents = UIColor(white: 0.72, alpha: 1.0)
        baseMat.roughness.contents = 0.85
        base.materials = [baseMat]
        let baseNode = SCNNode(geometry: base)
        baseNode.position = SCNVector3(0, 0.08, 0)
        root.addChildNode(baseNode)

        // Galvanized striped steel pole
        let pole = SCNCylinder(radius: 0.075, height: 3.1)
        let poleMat = SCNMaterial()
        poleMat.lightingModel = .physicallyBased
        poleMat.diffuse.contents = makeStripedPoleTexture()
        poleMat.metalness.contents = 0.45
        poleMat.roughness.contents = 0.35
        pole.materials = [poleMat]
        let poleNode = SCNNode(geometry: pole)
        poleNode.position = SCNVector3(0, 1.62, 0)
        root.addChildNode(poleNode)

        // Sign board facing +Z (toward approaching driver)
        switch placement.kind {
        case .speedLimit(let kmh):
            let plate = SCNCylinder(radius: 0.56, height: 0.07)
            let faceMat = SCNMaterial()
            faceMat.lightingModel = .physicallyBased
            faceMat.diffuse.contents = makeSpeedLimitTexture(kmh: kmh)
            faceMat.roughness.contents = 0.32
            let backMat = SCNMaterial()
            backMat.lightingModel = .physicallyBased
            backMat.diffuse.contents = UIColor(white: 0.52, alpha: 1.0)
            plate.materials = [backMat, faceMat, backMat]
            let plateNode = SCNNode(geometry: plate)
            plateNode.eulerAngles = SCNVector3(Float.pi / 2.0, 0, 0)
            plateNode.position = SCNVector3(0, 3.25, 0.08)
            root.addChildNode(plateNode)

        case .roundabout:
            let plate = SCNCylinder(radius: 0.54, height: 0.07)
            let faceMat = SCNMaterial()
            faceMat.lightingModel = .physicallyBased
            faceMat.diffuse.contents = makeRoundaboutSignTexture()
            let backMat = SCNMaterial()
            backMat.diffuse.contents = UIColor(white: 0.52, alpha: 1.0)
            plate.materials = [backMat, faceMat, backMat]
            let plateNode = SCNNode(geometry: plate)
            plateNode.eulerAngles = SCNVector3(Float.pi / 2.0, 0, 0)
            plateNode.position = SCNVector3(0, 3.25, 0.08)
            root.addChildNode(plateNode)

        case .laneAllocation(let text), .gantry(let text):
            let board = SCNBox(width: 1.25, height: 1.05, length: 0.07, chamferRadius: 0.04)
            let faceMat = SCNMaterial()
            faceMat.lightingModel = .physicallyBased
            faceMat.diffuse.contents = makeBlueLaneSignTexture(label: text)
            let sideMat = SCNMaterial()
            sideMat.diffuse.contents = UIColor(white: 0.55, alpha: 1.0)
            board.materials = [faceMat, sideMat, sideMat, sideMat, sideMat, sideMat]
            let boardNode = SCNNode(geometry: board)
            boardNode.position = SCNVector3(0, 3.30, 0.09)
            root.addChildNode(boardNode)

        case .speedCamera, .noEntry:
            let plate = SCNCylinder(radius: 0.52, height: 0.07)
            let faceMat = SCNMaterial()
            faceMat.lightingModel = .physicallyBased
            faceMat.diffuse.contents = makeWarningSignTexture(isCamera: placement.kind == .speedCamera)
            let backMat = SCNMaterial()
            backMat.diffuse.contents = UIColor(white: 0.52, alpha: 1.0)
            plate.materials = [backMat, faceMat, backMat]
            let plateNode = SCNNode(geometry: plate)
            plateNode.eulerAngles = SCNVector3(Float.pi / 2.0, 0, 0)
            plateNode.position = SCNVector3(0, 3.25, 0.08)
            root.addChildNode(plateNode)
        }

        return root
    }

    // MARK: - Overhead Gantry (Giá Long Môn) with X-Ray Tag

    static func makeOverheadGantryNode(spanMeters: Float, title: String, isExpressway: Bool) -> SCNNode {
        let root = SCNNode()
        root.name = "LV3D_Overhead_Gantry"

        let halfSpan = max(4.5, spanMeters * 0.5)
        let clearance: Float = 5.8

        let steelMat = SCNMaterial()
        steelMat.lightingModel = .physicallyBased
        steelMat.diffuse.contents = UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1.0)
        steelMat.metalness.contents = 0.65
        steelMat.roughness.contents = 0.35

        // Left & Right grounded truss legs
        for side: Float in [-1.0, 1.0] {
            let leg = SCNCylinder(radius: 0.22, height: CGFloat(clearance + 0.6))
            leg.materials = [steelMat]
            let legNode = SCNNode(geometry: leg)
            legNode.position = SCNVector3(side * halfSpan, (clearance + 0.6) * 0.5, 0)
            root.addChildNode(legNode)
        }

        // Overhead horizontal truss beam
        let beam = SCNBox(width: CGFloat(halfSpan * 2.0 + 0.6), height: 0.42, length: 0.42, chamferRadius: 0.04)
        beam.materials = [steelMat]
        let beamNode = SCNNode(geometry: beam)
        beamNode.position = SCNVector3(0, clearance, 0)
        root.addChildNode(beamNode)

        // Readable gantry sign board (QCVN 41 green expressway or blue highway)
        let boardW = min(max(4.6, spanMeters * 0.62), 9.0)
        let board = SCNBox(width: CGFloat(boardW), height: 1.55, length: 0.12, chamferRadius: 0.05)
        let faceMat = SCNMaterial()
        faceMat.lightingModel = .physicallyBased
        faceMat.diffuse.contents = makeGantryBoardTexture(title: title, isExpressway: isExpressway)
        faceMat.roughness.contents = 0.30
        board.materials = [faceMat, steelMat, steelMat, steelMat, steelMat, steelMat]
        let boardNode = SCNNode(geometry: board)
        boardNode.position = SCNVector3(0, clearance + 0.18, 0.28)
        root.addChildNode(boardNode)

        return root
    }

    // MARK: - Seamless 3D Overpass Deck / Underpass Portal / Extruded Buildings

    /// Builds a grounded 3D overpass deck segment (`Cầu vượt`) tagged for `< 30m` X-Ray fade.
    static func makeOverpassSegmentNode(from a: SCNVector3, to b: SCNVector3, width: Float, clearanceY: Float = 5.2, isDark: Bool) -> SCNNode? {
        let dx = b.x - a.x
        let dz = b.z - a.z
        let len = hypot(dx, dz)
        guard len > 1.5 else { return nil }

        let root = SCNNode()
        root.name = "LV3D_Overhead_Overpass"
        root.position = SCNVector3((a.x + b.x) * 0.5, 0, (a.z + b.z) * 0.5)
        root.eulerAngles = SCNVector3(0, -atan2(dx, -dz), 0)

        let concreteMat = SCNMaterial()
        concreteMat.lightingModel = .physicallyBased
        concreteMat.diffuse.contents = isDark
            ? UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: 1.0)
            : UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 1.0)
        concreteMat.roughness.contents = 0.78

        let deck = SCNBox(width: CGFloat(width), height: 0.72, length: CGFloat(len + 0.4), chamferRadius: 0.04)
        deck.materials = [concreteMat]
        let deckNode = SCNNode(geometry: deck)
        deckNode.position = SCNVector3(0, clearanceY, 0)
        root.addChildNode(deckNode)

        // Side jersey barriers
        for side: Float in [-1.0, 1.0] {
            let wall = SCNBox(width: 0.32, height: 0.85, length: CGFloat(len + 0.4), chamferRadius: 0.03)
            wall.materials = [concreteMat]
            let wallNode = SCNNode(geometry: wall)
            wallNode.position = SCNVector3(side * (width * 0.5 - 0.16), clearanceY + 0.65, 0)
            root.addChildNode(wallNode)
        }

        // Grounded central pier every segment
        let pier = SCNBox(width: CGFloat(min(2.2, width * 0.28)), height: CGFloat(clearanceY - 0.2), length: 1.35, chamferRadius: 0.12)
        pier.materials = [concreteMat]
        let pierNode = SCNNode(geometry: pier)
        pierNode.position = SCNVector3(0, (clearanceY - 0.2) * 0.5, 0)
        root.addChildNode(pierNode)

        return root
    }

    /// Builds an extruded 3D urban building from local ENU polygon vertices with subtle roof parapet.
    static func makeExtrudedBuildingNode(vertices: [SCNVector3], heightMeters: Float, isDark: Bool) -> SCNNode? {
        guard vertices.count >= 3 else { return nil }
        let clampedH = max(6.0, min(65.0, heightMeters))

        // Compute centroid so shape is centered locally
        var cx: Float = 0
        var cz: Float = 0
        for v in vertices {
            cx += v.x
            cz += v.z
        }
        cx /= Float(vertices.count)
        cz /= Float(vertices.count)

        let path = UIBezierPath()
        for (idx, v) in vertices.enumerated() {
            // Map local (x - cx, -(z - cz)) so extruding along -Y/+Y aligns with world XZ
            let pt = CGPoint(x: CGFloat(v.x - cx), y: CGFloat(-(v.z - cz)))
            if idx == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        path.close()

        let shape = SCNShape(path: path, extrusionDepth: CGFloat(clampedH))
        shape.chamferRadius = 0.18

        let wallMat = SCNMaterial()
        wallMat.lightingModel = .physicallyBased
        wallMat.diffuse.contents = isDark
            ? UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 0.92)
            : UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 0.94)
        wallMat.roughness.contents = 0.72
        wallMat.metalness.contents = 0.10

        let roofMat = SCNMaterial()
        roofMat.lightingModel = .physicallyBased
        roofMat.diffuse.contents = isDark
            ? UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.96)
            : UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 0.96)
        roofMat.roughness.contents = 0.82

        shape.materials = [roofMat, roofMat, wallMat, wallMat, wallMat]

        let node = SCNNode(geometry: shape)
        node.name = "LV3D_Building"
        node.eulerAngles = SCNVector3(-Float.pi / 2.0, 0, 0)
        node.position = SCNVector3(cx, clampedH * 0.5, cz)
        return node
    }

    // MARK: - Procedural QCVN 41:2019 Sign Textures

    private static func makeStripedPoleTexture() -> UIImage {
        cachedTexture(key: "pole_striped", size: CGSize(width: 32, height: 128)) { ctx, rect in
            ctx.setFillColor(UIColor(white: 0.88, alpha: 1.0).cgColor)
            ctx.fill(rect)
            ctx.setFillColor(UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1.0).cgColor)
            for y in stride(from: 0, to: 128, by: 32) {
                ctx.fill(CGRect(x: 0, y: y, width: 32, height: 14))
            }
        }
    }

    private static func makeSpeedLimitTexture(kmh: Int) -> UIImage {
        cachedTexture(key: "sign_p127_\(kmh)", size: CGSize(width: 256, height: 256)) { ctx, rect in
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

    private static func makeRoundaboutSignTexture() -> UIImage {
        cachedTexture(key: "sign_r303", size: CGSize(width: 256, height: 256)) { ctx, rect in
            ctx.setFillColor(UIColor(red: 2/255, green: 132/255, blue: 199/255, alpha: 1.0).cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: 4, dy: 4))
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(14)
            ctx.strokeEllipse(in: rect.insetBy(dx: 14, dy: 14))
            ctx.setLineWidth(18)
            ctx.strokeEllipse(in: rect.insetBy(dx: 66, dy: 66))
        }
    }

    private static func makeBlueLaneSignTexture(label: String) -> UIImage {
        cachedTexture(key: "sign_r412_\(label)", size: CGSize(width: 256, height: 216)) { ctx, rect in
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

    private static func makeGantryBoardTexture(title: String, isExpressway: Bool) -> UIImage {
        let key = "gantry_\(isExpressway ? "exp" : "hwy")_\(title)"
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

    private static func makeWarningSignTexture(isCamera: Bool) -> UIImage {
        cachedTexture(key: isCamera ? "sign_cam" : "sign_noentry", size: CGSize(width: 256, height: 256)) { ctx, rect in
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
