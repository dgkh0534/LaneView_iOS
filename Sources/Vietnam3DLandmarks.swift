import UIKit
import MapKit
import CoreLocation
import CoreText

// MARK: - Camera-Upright 3D Map Extrusion Basis (100% Thread-Safe CoreGraphics + CoreText)
/// Projects vertical 3D world heights (`+Z` meters above ground) directly along the live screen-UP direction
/// inside `MKOverlayRenderer`'s rotated `MKMapPoint` coordinate space, so 3D buildings, Vietnamese landmarks,
/// traffic light masts, overhead space-truss gantries, and roadside QCVN signposts ALWAYS stand 100% upright!
struct Map3DCameraBasis {
    let headingRad: CGFloat
    /// Unit vector in `MKOverlayRenderer` CGContext pointing straight UP toward the top of the iPhone screen
    let upVec: CGPoint
    /// Unit vector in `MKOverlayRenderer` CGContext pointing straight RIGHT on the iPhone screen
    let rightVec: CGPoint
    /// Unit vector pointing toward the viewer (bottom of screen) — used for back-to-front 3D painter's sort!
    let viewerVec: CGPoint
    let ptsPerMeter: CGFloat
    let invZoom: CGFloat
    let verticalScale: CGFloat
    let isDark: Bool

    init(cameraHeadingDeg: Double, cameraPitchDeg: Double, ptsPerMeter: CGFloat, invZoom: CGFloat, isDark: Bool) {
        let rad = CGFloat(cameraHeadingDeg * .pi / 180.0)
        self.headingRad = rad
        // In MKMapPoint space (+X = East, +Y = South): heading 0° (North) -> screen UP is (0, -1), heading 90° (East) -> screen UP is (+1, 0)
        self.upVec = CGPoint(x: sin(rad), y: -cos(rad))
        self.rightVec = CGPoint(x: cos(rad), y: sin(rad))
        self.viewerVec = CGPoint(x: -sin(rad), y: cos(rad))
        self.ptsPerMeter = ptsPerMeter
        self.invZoom = invZoom
        // Keep clean 3D isometric relief even in 2D top-down mode (`>= 0.52`) and tall perspective extrusion in 60° 3D mode!
        let effPitch = max(28.0, min(72.0, cameraPitchDeg > 5.0 ? cameraPitchDeg : 38.0))
        self.verticalScale = CGFloat(sin(effPitch * .pi / 180.0) * 0.88)
        self.isDark = isDark
    }

    @inline(__always)
    func elevate(_ groundPt: CGPoint, meters hM: CGFloat) -> CGPoint {
        let lift = hM * ptsPerMeter * verticalScale
        return CGPoint(x: groundPt.x + upVec.x * lift, y: groundPt.y + upVec.y * lift)
    }

    @inline(__always)
    func elevateScreenPts(_ groundPt: CGPoint, screenPts hPt: CGFloat) -> CGPoint {
        let lift = hPt * invZoom
        return CGPoint(x: groundPt.x + upVec.x * lift, y: groundPt.y + upVec.y * lift)
    }

    @inline(__always)
    func offsetScreen(_ pt: CGPoint, rightPts rx: CGFloat, upPts uy: CGFloat) -> CGPoint {
        let dx = (rightVec.x * rx + upVec.x * uy) * invZoom
        let dy = (rightVec.y * rx + upVec.y * uy) * invZoom
        return CGPoint(x: pt.x + dx, y: pt.y + dy)
    }

    @inline(__always)
    func viewerDepth(_ groundPt: CGPoint) -> CGFloat {
        groundPt.x * viewerVec.x + groundPt.y * viewerVec.y
    }

    /// Extrudes any arbitrary closed 2D ground polygon `[CGPoint]` upward by `heightMeters` with directional 3D wall shading & roof cap.
    func drawExtrudedPolygon(
        in ctx: CGContext,
        footprint: [CGPoint],
        heightMeters: CGFloat,
        wallLitColor: CGColor,
        wallShadeColor: CGColor,
        roofColor: CGColor,
        edgeColor: CGColor,
        drawShadow: Bool = true
    ) {
        guard footprint.count >= 3 else { return }
        let roofPts = footprint.map { elevate($0, meters: heightMeters) }

        ctx.saveGState()
        // 1. Subtle 3D cast ground shadow (down-right relative to screen sun angle)
        if drawShadow {
            let shLen = min(14.0 * invZoom, heightMeters * ptsPerMeter * 0.28)
            let shX = (rightVec.x * 0.72 - upVec.x * 0.42) * shLen
            let shY = (rightVec.y * 0.72 - upVec.y * 0.42) * shLen
            ctx.setFillColor(UIColor.black.withAlphaComponent(isDark ? 0.26 : 0.13).cgColor)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: footprint[0].x + shX, y: footprint[0].y + shY))
            for i in 1..<footprint.count {
                ctx.addLine(to: CGPoint(x: footprint[i].x + shX, y: footprint[i].y + shY))
            }
            ctx.closePath()
            ctx.fillPath()
        }

        // 2. Vertical 3D Wall Facets (sorted back-to-front by edge midpoint viewer depth!)
        let count = footprint.count
        var wallFaces: [(midDepth: CGFloat, i0: Int, i1: Int, isLit: Bool)] = []
        wallFaces.reserveCapacity(count)
        for i in 0..<count {
            let j = (i + 1) % count
            let a = footprint[i], b = footprint[j]
            let dx = b.x - a.x, dy = b.y - a.y
            if abs(dx) + abs(dy) < 1e-4 { continue }
            let mid = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
            // Directional light coming from upper-left screen space
            let edgeScreenRight = dx * rightVec.x + dy * rightVec.y
            let edgeScreenUp = dx * upVec.x + dy * upVec.y
            let isLit = (edgeScreenRight - edgeScreenUp * 0.45) >= 0
            wallFaces.append((viewerDepth(mid), i, j, isLit))
        }
        wallFaces.sort { $0.midDepth < $1.midDepth }

        let lineW = max(0.55 * invZoom, min(1.2 * invZoom, 0.12 * ptsPerMeter))
        ctx.setLineWidth(lineW)
        ctx.setLineJoin(.round)

        for wf in wallFaces {
            let g0 = footprint[wf.i0]
            let g1 = footprint[wf.i1]
            let r1 = roofPts[wf.i1]
            let r0 = roofPts[wf.i0]
            ctx.setFillColor(wf.isLit ? wallLitColor : wallShadeColor)
            ctx.setStrokeColor(edgeColor)
            ctx.beginPath()
            ctx.move(to: g0)
            ctx.addLine(to: g1)
            ctx.addLine(to: r1)
            ctx.addLine(to: r0)
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
        }

        // 3. Crisp 3D Roof Slab
        ctx.setFillColor(roofColor)
        ctx.setStrokeColor(edgeColor)
        ctx.beginPath()
        ctx.move(to: roofPts[0])
        for i in 1..<roofPts.count {
            ctx.addLine(to: roofPts[i])
        }
        ctx.closePath()
        ctx.drawPath(using: .fillStroke)

        ctx.restoreGState()
    }

    /// Thread-safe screen-aligned CoreText label rotated to stay 100% upright & readable at any 3D map heading!
    func drawScreenUprightText(
        _ text: String,
        fontName: String = "HelveticaNeue-Bold",
        screenFontSize: CGFloat,
        color: CGColor,
        at center: CGPoint,
        in ctx: CGContext
    ) {
        let ctFont = CTFontCreateWithName(fontName as CFString, screenFontSize * invZoom, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let capOffset = (ascent - descent) * 0.36

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: headingRad)
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.textMatrix = .identity
        ctx.setTextDrawingMode(.fill)
        ctx.textPosition = CGPoint(x: -width * 0.5, y: -capOffset)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

// MARK: - Iconic Vietnamese 3D Landmarks & Heritage Architecture Engine (`Danh lam thắng cảnh Việt Nam 3D`)
enum VietnamLandmark3DStyle {
    case steppedSupertallSpire   // Landmark 81, Keangnam 72, Lotte Center
    case lotusHelipadTower       // Bitexco Financial Tower
    case clockTowerMarket        // Chợ Bến Thành, Chợ Đông Ba, Chợ Hàn, Chợ Đầm
    case twinSpireCathedral      // Nhà thờ Đức Bà Sài Gòn, Nhà thờ Lớn Hà Nội, Nhà thờ Con Gà
    case heritagePalaceGate      // Dinh Độc Lập, Lăng Bác, Ngọ Môn Huế, Khuê Văn Các, Nhà hát Lớn
    case tieredPagodaTower       // Chùa Một Cột, Tháp Rùa Hồ Gươm, Chùa Thiên Mụ, Chùa Cầu Hội An, Tháp Bà Ponagar
    case iconicBridgeMonument    // Cầu Ba Son, Cầu Rồng Đà Nẵng, Cầu Vàng, Cầu Nhật Tân, Cầu Cần Thơ
    case domeCoastalMonument     // Quảng trường Lâm Viên Đà Lạt, Tượng Chúa Kitô Vũng Tàu, Bến Ninh Kiều
}

struct Vietnam3DLandmark {
    let id: String
    let name: String
    let latitude: Double
    let longitude: Double
    let baseWidthM: CGFloat
    let baseDepthM: CGFloat
    let heightM: CGFloat
    let orientationDeg: Double
    let style: VietnamLandmark3DStyle
}

enum Vietnam3DLandmarks {
    static let all: [Vietnam3DLandmark] = [
        // TP. Hồ Chí Minh
        Vietnam3DLandmark(id: "vn_lm81", name: "Landmark 81", latitude: 10.7950, longitude: 106.7218, baseWidthM: 54, baseDepthM: 54, heightM: 165, orientationDeg: 28, style: .steppedSupertallSpire),
        Vietnam3DLandmark(id: "vn_bitexco", name: "Bitexco Financial Tower", latitude: 10.7717, longitude: 106.7044, baseWidthM: 38, baseDepthM: 32, heightM: 118, orientationDeg: 15, style: .lotusHelipadTower),
        Vietnam3DLandmark(id: "vn_benthanh", name: "Chợ Bến Thành", latitude: 10.7725, longitude: 106.6980, baseWidthM: 68, baseDepthM: 58, heightM: 30, orientationDeg: 125, style: .clockTowerMarket),
        Vietnam3DLandmark(id: "vn_ducba", name: "Nhà thờ Đức Bà", latitude: 10.7798, longitude: 106.6990, baseWidthM: 36, baseDepthM: 62, heightM: 54, orientationDeg: 132, style: .twinSpireCathedral),
        Vietnam3DLandmark(id: "vn_dinhdoclap", name: "Dinh Độc Lập", latitude: 10.7770, longitude: 106.6953, baseWidthM: 76, baseDepthM: 44, heightM: 28, orientationDeg: 42, style: .heritagePalaceGate),
        Vietnam3DLandmark(id: "vn_nhahathcm", name: "Nhà hát Thành phố", latitude: 10.7766, longitude: 106.7032, baseWidthM: 40, baseDepthM: 52, heightM: 26, orientationDeg: 132, style: .heritagePalaceGate),
        Vietnam3DLandmark(id: "vn_buudienhcm", name: "Bưu điện Trung tâm", latitude: 10.7800, longitude: 106.6999, baseWidthM: 54, baseDepthM: 38, heightM: 22, orientationDeg: 42, style: .heritagePalaceGate),
        Vietnam3DLandmark(id: "vn_bennharong", name: "Bến Nhà Rồng", latitude: 10.7683, longitude: 106.7068, baseWidthM: 42, baseDepthM: 28, heightM: 22, orientationDeg: 65, style: .heritagePalaceGate),
        Vietnam3DLandmark(id: "vn_caubason", name: "Cầu Ba Son", latitude: 10.7788, longitude: 106.7095, baseWidthM: 34, baseDepthM: 52, heightM: 92, orientationDeg: 58, style: .iconicBridgeMonument),

        // Thủ đô Hà Nội
        Vietnam3DLandmark(id: "vn_langbac", name: "Lăng Chủ tịch Hồ Chí Minh", latitude: 21.0368, longitude: 105.8347, baseWidthM: 46, baseDepthM: 46, heightM: 28, orientationDeg: 90, style: .heritagePalaceGate),
        Vietnam3DLandmark(id: "vn_chuamotcot", name: "Chùa Một Cột", latitude: 21.0359, longitude: 105.8336, baseWidthM: 24, baseDepthM: 24, heightM: 18, orientationDeg: 0, style: .tieredPagodaTower),
        Vietnam3DLandmark(id: "vn_thaprua", name: "Tháp Rùa Hồ Gươm", latitude: 21.0279, longitude: 105.8523, baseWidthM: 22, baseDepthM: 18, heightM: 18, orientationDeg: 0, style: .tieredPagodaTower),
        Vietnam3DLandmark(id: "vn_vanmieu", name: "Văn Miếu - Khuê Văn Các", latitude: 21.0281, longitude: 105.8355, baseWidthM: 32, baseDepthM: 32, heightM: 22, orientationDeg: 180, style: .heritagePalaceGate),
        Vietnam3DLandmark(id: "vn_cotcohn", name: "Hoàng thành Thăng Long", latitude: 21.0327, longitude: 105.8399, baseWidthM: 38, baseDepthM: 38, heightM: 40, orientationDeg: 180, style: .tieredPagodaTower),
        Vietnam3DLandmark(id: "vn_nhatholonhn", name: "Nhà thờ Lớn Hà Nội", latitude: 21.0288, longitude: 105.8489, baseWidthM: 32, baseDepthM: 54, heightM: 38, orientationDeg: 90, style: .twinSpireCathedral),
        Vietnam3DLandmark(id: "vn_nhahatlonhn", name: "Nhà hát Lớn Hà Nội", latitude: 21.0242, longitude: 105.8577, baseWidthM: 44, baseDepthM: 58, heightM: 32, orientationDeg: 15, style: .heritagePalaceGate),
        Vietnam3DLandmark(id: "vn_keangnam72", name: "Keangnam Landmark 72", latitude: 21.0168, longitude: 105.7841, baseWidthM: 52, baseDepthM: 52, heightM: 148, orientationDeg: 40, style: .steppedSupertallSpire),
        Vietnam3DLandmark(id: "vn_lottehn", name: "Lotte Center Hà Nội", latitude: 21.0319, longitude: 105.8124, baseWidthM: 44, baseDepthM: 38, heightM: 122, orientationDeg: 12, style: .steppedSupertallSpire),
        Vietnam3DLandmark(id: "vn_caunhattan", name: "Cầu Nhật Tân", latitude: 21.0928, longitude: 105.8214, baseWidthM: 36, baseDepthM: 64, heightM: 86, orientationDeg: 15, style: .iconicBridgeMonument),

        // Đà Nẵng - Huế - Hội An - Miền Trung - Tây Nguyên - Miền Nam
        Vietnam3DLandmark(id: "vn_caurong", name: "Cầu Rồng Đà Nẵng", latitude: 16.0611, longitude: 108.2275, baseWidthM: 36, baseDepthM: 72, heightM: 42, orientationDeg: 88, style: .iconicBridgeMonument),
        Vietnam3DLandmark(id: "vn_cauvang", name: "Cầu Vàng Bà Nà", latitude: 15.9950, longitude: 107.9964, baseWidthM: 30, baseDepthM: 58, heightM: 34, orientationDeg: 45, style: .iconicBridgeMonument),
        Vietnam3DLandmark(id: "vn_chohan", name: "Chợ Hàn Đà Nẵng", latitude: 16.0681, longitude: 108.2244, baseWidthM: 48, baseDepthM: 42, heightM: 22, orientationDeg: 0, style: .clockTowerMarket),
        Vietnam3DLandmark(id: "vn_ngomonhue", name: "Ngọ Môn Đại Nội Huế", latitude: 16.4670, longitude: 107.5786, baseWidthM: 58, baseDepthM: 36, heightM: 26, orientationDeg: 138, style: .heritagePalaceGate),
        Vietnam3DLandmark(id: "vn_chuathienmu", name: "Chùa Thiên Mụ", latitude: 16.4533, longitude: 107.5450, baseWidthM: 26, baseDepthM: 26, heightM: 32, orientationDeg: 170, style: .tieredPagodaTower),
        Vietnam3DLandmark(id: "vn_chuacauhoian", name: "Chùa Cầu Hội An", latitude: 15.8771, longitude: 108.3260, baseWidthM: 28, baseDepthM: 18, heightM: 16, orientationDeg: 85, style: .tieredPagodaTower),
        Vietnam3DLandmark(id: "vn_thaptramhuong", name: "Tháp Trầm Hương Nha Trang", latitude: 12.2389, longitude: 109.1967, baseWidthM: 28, baseDepthM: 28, heightM: 38, orientationDeg: 0, style: .lotusHelipadTower),
        Vietnam3DLandmark(id: "vn_ponagar", name: "Tháp Bà Ponagar", latitude: 12.2654, longitude: 109.1954, baseWidthM: 30, baseDepthM: 30, heightM: 28, orientationDeg: 90, style: .tieredPagodaTower),
        Vietnam3DLandmark(id: "vn_lamviendalat", name: "Quảng trường Lâm Viên", latitude: 11.9404, longitude: 108.4375, baseWidthM: 42, baseDepthM: 42, heightM: 28, orientationDeg: 35, style: .domeCoastalMonument),
        Vietnam3DLandmark(id: "vn_chuakitovt", name: "Tượng Chúa Kitô Vũng Tàu", latitude: 10.3264, longitude: 107.0839, baseWidthM: 26, baseDepthM: 26, heightM: 38, orientationDeg: 160, style: .domeCoastalMonument),
        Vietnam3DLandmark(id: "vn_benninhkieu", name: "Bến Ninh Kiều Cần Thơ", latitude: 10.0333, longitude: 105.7885, baseWidthM: 36, baseDepthM: 26, heightM: 24, orientationDeg: 120, style: .domeCoastalMonument),
        Vietnam3DLandmark(id: "vn_caucanttho", name: "Cầu Cần Thơ", latitude: 10.0369, longitude: 105.8108, baseWidthM: 38, baseDepthM: 68, heightM: 88, orientationDeg: 40, style: .iconicBridgeMonument)
    ]

    /// Renders all visible 3D Vietnamese Landmarks intersecting `visibleRect` with bespoke multi-tier 3D massing & gold name plaques!
    static func renderVisibleLandmarks(
        in ctx: CGContext,
        visibleRect: MKMapRect,
        zoomLevel: Double,
        basis: Map3DCameraBasis,
        pointForMapPoint: (MKMapPoint) -> CGPoint
    ) {
        guard zoomLevel >= 12.5 else { return }

        var visibleItems: [(lm: Vietnam3DLandmark, centerPt: CGPoint, depth: CGFloat)] = []
        for lm in all {
            let mp = MKMapPoint(CLLocationCoordinate2D(latitude: lm.latitude, longitude: lm.longitude))
            guard visibleRect.contains(mp) else { continue }
            let pt = pointForMapPoint(mp)
            visibleItems.append((lm, pt, basis.viewerDepth(pt)))
        }
        guard !visibleItems.isEmpty else { return }
        visibleItems.sort { $0.depth < $1.depth }

        for item in visibleItems {
            drawLandmark3D(item.lm, centerPt: item.centerPt, zoomLevel: zoomLevel, basis: basis, in: ctx)
        }
    }

    private static func makeFootprint(
        center: CGPoint,
        widthM: CGFloat,
        depthM: CGFloat,
        orientationDeg: Double,
        ppm: CGFloat,
        sides: Int = 4
    ) -> [CGPoint] {
        let ang0 = CGFloat(orientationDeg * .pi / 180.0)
        let hw = widthM * 0.5 * ppm
        let hd = depthM * 0.5 * ppm
        let cosA = cos(ang0), sinA = sin(ang0)

        if sides == 4 {
            let local: [(CGFloat, CGFloat)] = [(-hw, -hd), (hw, -hd), (hw, hd), (-hw, hd)]
            return local.map { (lx, ly) in
                CGPoint(x: center.x + lx * cosA - ly * sinA, y: center.y + lx * sinA + ly * cosA)
            }
        } else {
            var pts: [CGPoint] = []
            pts.reserveCapacity(sides)
            for i in 0..<sides {
                let th = (CGFloat(i) / CGFloat(sides)) * (.pi * 2.0)
                let lx = cos(th) * hw
                let ly = sin(th) * hd
                pts.append(CGPoint(x: center.x + lx * cosA - ly * sinA, y: center.y + lx * sinA + ly * cosA))
            }
            return pts
        }
    }

    private static func drawLandmark3D(
        _ lm: Vietnam3DLandmark,
        centerPt: CGPoint,
        zoomLevel: Double,
        basis: Map3DCameraBasis,
        in ctx: CGContext
    ) {
        // Ensure landmark maintains legible sculptural presence at city overview zoom (`Z12.5..Z14.5`) and true metric scale at street zoom!
        let minPpm = (0.36 * basis.invZoom)
        let effPpm = max(basis.ptsPerMeter, minPpm)
        let scaledBasis = Map3DCameraBasis(
            cameraHeadingDeg: Double(basis.headingRad * 180.0 / .pi),
            cameraPitchDeg: 54.0,
            ptsPerMeter: effPpm,
            invZoom: basis.invZoom,
            isDark: basis.isDark
        )
        let isDark = basis.isDark

        switch lm.style {
        case .steppedSupertallSpire:
            // 3-tier bundled glass skyscraper + glowing pinnacle spire (Landmark 81 / Keangnam 72)
            let glassLit = isDark
                ? UIColor(red: 72/255, green: 149/255, blue: 239/255, alpha: 0.94).cgColor
                : UIColor(red: 96/255, green: 165/255, blue: 250/255, alpha: 0.95).cgColor
            let glassShade = isDark
                ? UIColor(red: 30/255, green: 64/255, blue: 138/255, alpha: 0.95).cgColor
                : UIColor(red: 37/255, green: 99/255, blue: 235/255, alpha: 0.94).cgColor
            let glassRoof = UIColor(red: 186/255, green: 230/255, blue: 253/255, alpha: 0.98).cgColor
            let glassEdge = UIColor.white.withAlphaComponent(0.55).cgColor

            let tier1 = makeFootprint(center: centerPt, widthM: lm.baseWidthM, depthM: lm.baseDepthM, orientationDeg: lm.orientationDeg, ppm: effPpm)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: tier1, heightMeters: lm.heightM * 0.44, wallLitColor: glassLit, wallShadeColor: glassShade, roofColor: glassRoof, edgeColor: glassEdge, drawShadow: true)

            let c2 = scaledBasis.elevate(centerPt, meters: lm.heightM * 0.44)
            let tier2 = makeFootprint(center: c2, widthM: lm.baseWidthM * 0.66, depthM: lm.baseDepthM * 0.66, orientationDeg: lm.orientationDeg + 8, ppm: effPpm)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: tier2, heightMeters: lm.heightM * 0.34, wallLitColor: glassLit, wallShadeColor: glassShade, roofColor: glassRoof, edgeColor: glassEdge, drawShadow: false)

            let c3 = scaledBasis.elevate(centerPt, meters: lm.heightM * 0.78)
            let tier3 = makeFootprint(center: c3, widthM: lm.baseWidthM * 0.38, depthM: lm.baseDepthM * 0.38, orientationDeg: lm.orientationDeg + 8, ppm: effPpm)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: tier3, heightMeters: lm.heightM * 0.22, wallLitColor: glassLit, wallShadeColor: glassShade, roofColor: glassRoof, edgeColor: glassEdge, drawShadow: false)

            let spireBase = scaledBasis.elevate(centerPt, meters: lm.heightM)
            let spireTip = scaledBasis.elevate(centerPt, meters: lm.heightM * 1.18)
            ctx.saveGState()
            ctx.setStrokeColor(UIColor(red: 125/255, green: 211/255, blue: 252/255, alpha: 0.98).cgColor)
            ctx.setLineWidth(max(1.4 * basis.invZoom, 0.9 * effPpm))
            ctx.setLineCap(.round)
            ctx.beginPath(); ctx.move(to: spireBase); ctx.addLine(to: spireTip); ctx.strokePath()
            ctx.restoreGState()

        case .lotusHelipadTower:
            // Sculpted 10-sided elliptical lotus tower + iconic cantilevered helipad disc (Bitexco / Tháp Trầm Hương)
            let lit = isDark
                ? UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.92).cgColor
                : UIColor(red: 59/255, green: 130/255, blue: 246/255, alpha: 0.94).cgColor
            let shade = isDark
                ? UIColor(red: 23/255, green: 78/255, blue: 140/255, alpha: 0.95).cgColor
                : UIColor(red: 29/255, green: 78/255, blue: 216/255, alpha: 0.94).cgColor
            let roof = UIColor(red: 224/255, green: 242/255, blue: 254/255, alpha: 0.98).cgColor
            let edge = UIColor.white.withAlphaComponent(0.55).cgColor

            let lower = makeFootprint(center: centerPt, widthM: lm.baseWidthM, depthM: lm.baseDepthM * 0.78, orientationDeg: lm.orientationDeg, ppm: effPpm, sides: 10)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: lower, heightMeters: lm.heightM * 0.68, wallLitColor: lit, wallShadeColor: shade, roofColor: roof, edgeColor: edge, drawShadow: true)

            // Cantilevered helipad disc sticking out at 68% height
            let heliBase = scaledBasis.elevate(centerPt, meters: lm.heightM * 0.68)
            let heliShift = CGPoint(x: heliBase.x + basis.rightVec.x * lm.baseWidthM * 0.36 * effPpm, y: heliBase.y + basis.rightVec.y * lm.baseWidthM * 0.36 * effPpm)
            let heliDisc = makeFootprint(center: heliShift, widthM: lm.baseWidthM * 0.54, depthM: lm.baseWidthM * 0.54, orientationDeg: 0, ppm: effPpm, sides: 10)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: heliDisc, heightMeters: 3.2, wallLitColor: roof, wallShadeColor: lit, roofColor: UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 0.95).cgColor, edgeColor: edge, drawShadow: false)

            let upper = makeFootprint(center: heliBase, widthM: lm.baseWidthM * 0.76, depthM: lm.baseDepthM * 0.62, orientationDeg: lm.orientationDeg, ppm: effPpm, sides: 10)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: upper, heightMeters: lm.heightM * 0.32, wallLitColor: lit, wallShadeColor: shade, roofColor: roof, edgeColor: edge, drawShadow: false)

        case .clockTowerMarket:
            // Heritage Cream Hall + Terracotta Roof + Central 3D Clock Tower (Chợ Bến Thành)
            let creamLit = UIColor(red: 254/255, green: 243/255, blue: 199/255, alpha: 0.96).cgColor
            let creamShade = UIColor(red: 217/255, green: 185/255, blue: 128/255, alpha: 0.96).cgColor
            let tileRed = UIColor(red: 194/255, green: 65/255, blue: 45/255, alpha: 0.96).cgColor
            let edge = UIColor.white.withAlphaComponent(0.55).cgColor

            let hall = makeFootprint(center: centerPt, widthM: lm.baseWidthM, depthM: lm.baseDepthM, orientationDeg: lm.orientationDeg, ppm: effPpm)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: hall, heightMeters: lm.heightM * 0.42, wallLitColor: creamLit, wallShadeColor: creamShade, roofColor: tileRed, edgeColor: edge, drawShadow: true)

            let tBase = scaledBasis.elevate(centerPt, meters: lm.heightM * 0.42)
            let tower = makeFootprint(center: tBase, widthM: lm.baseWidthM * 0.26, depthM: lm.baseWidthM * 0.26, orientationDeg: lm.orientationDeg, ppm: effPpm)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: tower, heightMeters: lm.heightM * 0.58, wallLitColor: creamLit, wallShadeColor: creamShade, roofColor: tileRed, edgeColor: edge, drawShadow: false)

        case .twinSpireCathedral:
            // Rose-Brick Nave + Twin 3D Bell Towers with Gothic Spires (Nhà thờ Đức Bà / Nhà thờ Lớn)
            let brickLit = UIColor(red: 214/255, green: 122/255, blue: 98/255, alpha: 0.96).cgColor
            let brickShade = UIColor(red: 158/255, green: 76/255, blue: 58/255, alpha: 0.96).cgColor
            let slateRoof = UIColor(red: 100/255, green: 116/255, blue: 139/255, alpha: 0.96).cgColor
            let edge = UIColor.white.withAlphaComponent(0.50).cgColor

            let nave = makeFootprint(center: centerPt, widthM: lm.baseWidthM * 0.72, depthM: lm.baseDepthM, orientationDeg: lm.orientationDeg, ppm: effPpm)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: nave, heightMeters: lm.heightM * 0.44, wallLitColor: brickLit, wallShadeColor: brickShade, roofColor: slateRoof, edgeColor: edge, drawShadow: true)

            let ang = CGFloat(lm.orientationDeg * .pi / 180.0)
            let sep = lm.baseWidthM * 0.30 * effPpm
            for s in [-1.0, 1.0] {
                let bCenter = CGPoint(x: centerPt.x + cos(ang) * CGFloat(s) * sep, y: centerPt.y + sin(ang) * CGFloat(s) * sep)
                let bell = makeFootprint(center: bCenter, widthM: lm.baseWidthM * 0.28, depthM: lm.baseWidthM * 0.28, orientationDeg: lm.orientationDeg, ppm: effPpm)
                scaledBasis.drawExtrudedPolygon(in: ctx, footprint: bell, heightMeters: lm.heightM * 0.74, wallLitColor: brickLit, wallShadeColor: brickShade, roofColor: slateRoof, edgeColor: edge, drawShadow: false)

                let spBase = scaledBasis.elevate(bCenter, meters: lm.heightM * 0.74)
                let spTip = scaledBasis.elevate(bCenter, meters: lm.heightM * 1.08)
                ctx.saveGState()
                ctx.setStrokeColor(UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 0.96).cgColor)
                ctx.setLineWidth(max(1.6 * basis.invZoom, 1.2 * effPpm))
                ctx.setLineCap(.round)
                ctx.beginPath(); ctx.move(to: spBase); ctx.addLine(to: spTip); ctx.strokePath()
                ctx.restoreGState()
            }

        case .heritagePalaceGate:
            // Stepped Civic Podium + Upper Pavilion Tier (Dinh Độc Lập / Lăng Bác / Ngọ Môn Huế / Văn Miếu)
            let stoneLit = UIColor(red: 241/255, green: 236/255, blue: 222/255, alpha: 0.96).cgColor
            let stoneShade = UIColor(red: 178/255, green: 168/255, blue: 150/255, alpha: 0.96).cgColor
            let goldRoof = UIColor(red: 217/255, green: 155/255, blue: 56/255, alpha: 0.96).cgColor
            let edge = UIColor.white.withAlphaComponent(0.55).cgColor

            let podium = makeFootprint(center: centerPt, widthM: lm.baseWidthM, depthM: lm.baseDepthM, orientationDeg: lm.orientationDeg, ppm: effPpm)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: podium, heightMeters: lm.heightM * 0.56, wallLitColor: stoneLit, wallShadeColor: stoneShade, roofColor: stoneLit, edgeColor: edge, drawShadow: true)

            let p2Center = scaledBasis.elevate(centerPt, meters: lm.heightM * 0.56)
            let upper = makeFootprint(center: p2Center, widthM: lm.baseWidthM * 0.56, depthM: lm.baseDepthM * 0.58, orientationDeg: lm.orientationDeg, ppm: effPpm)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: upper, heightMeters: lm.heightM * 0.44, wallLitColor: stoneLit, wallShadeColor: stoneShade, roofColor: goldRoof, edgeColor: edge, drawShadow: false)

        case .tieredPagodaTower:
            // 3-Tier Octagonal Vietnamese Heritage Pagoda / Tower (Chùa Thiên Mụ / Tháp Rùa / Chùa Một Cột)
            let wallLit = UIColor(red: 234/255, green: 196/255, blue: 138/255, alpha: 0.96).cgColor
            let wallShade = UIColor(red: 168/255, green: 118/255, blue: 72/255, alpha: 0.96).cgColor
            let roofTerra = UIColor(red: 185/255, green: 56/255, blue: 42/255, alpha: 0.97).cgColor
            let edge = UIColor(red: 253/255, green: 224/255, blue: 71/255, alpha: 0.55).cgColor

            for tier in 0..<3 {
                let scale = 1.0 - CGFloat(tier) * 0.24
                let h0 = lm.heightM * (CGFloat(tier) * 0.33)
                let baseC = scaledBasis.elevate(centerPt, meters: h0)
                let oct = makeFootprint(center: baseC, widthM: lm.baseWidthM * scale, depthM: lm.baseDepthM * scale, orientationDeg: lm.orientationDeg, ppm: effPpm, sides: 8)
                scaledBasis.drawExtrudedPolygon(in: ctx, footprint: oct, heightMeters: lm.heightM * 0.33, wallLitColor: wallLit, wallShadeColor: wallShade, roofColor: roofTerra, edgeColor: edge, drawShadow: tier == 0)
            }

        case .iconicBridgeMonument:
            // Soaring 3D Pylon / Golden Dragon Arch Monument (Cầu Ba Son / Cầu Rồng Đà Nẵng / Cầu Nhật Tân)
            let isDragon = lm.id == "vn_caurong" || lm.id == "vn_cauvang"
            let lit = isDragon
                ? UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 0.97).cgColor
                : UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 0.97).cgColor
            let shade = isDragon
                ? UIColor(red: 202/255, green: 138/255, blue: 4/255, alpha: 0.97).cgColor
                : UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.96).cgColor
            let edge = UIColor.white.withAlphaComponent(0.65).cgColor

            let pylonBase = makeFootprint(center: centerPt, widthM: lm.baseWidthM * 0.36, depthM: lm.baseWidthM * 0.36, orientationDeg: lm.orientationDeg, ppm: effPpm, sides: 6)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: pylonBase, heightMeters: lm.heightM, wallLitColor: lit, wallShadeColor: shade, roofColor: lit, edgeColor: edge, drawShadow: true)

            // Cable-stayed fan strings / Dragon arch ribs
            let pylonTip = scaledBasis.elevate(centerPt, meters: lm.heightM)
            let ang = CGFloat(lm.orientationDeg * .pi / 180.0)
            let span = lm.baseDepthM * 0.65 * effPpm
            ctx.saveGState()
            ctx.setStrokeColor(lit)
            ctx.setLineWidth(max(1.0 * basis.invZoom, 0.35 * effPpm))
            for frac in [-0.9, -0.55, 0.55, 0.9] {
                let deckPt = CGPoint(x: centerPt.x + cos(ang) * span * CGFloat(frac), y: centerPt.y + sin(ang) * span * CGFloat(frac))
                ctx.beginPath(); ctx.move(to: pylonTip); ctx.addLine(to: deckPt); ctx.strokePath()
            }
            ctx.restoreGState()

        case .domeCoastalMonument:
            // Sculpted Emerald / Pearl 3D Dome Monument (Quảng trường Lâm Viên Đà Lạt / Tượng Chúa Kitô / Bến Ninh Kiều)
            let isEmerald = lm.id == "vn_lamviendalat"
            let lit = isEmerald
                ? UIColor(red: 52/255, green: 211/255, blue: 153/255, alpha: 0.94).cgColor
                : UIColor(red: 248/255, green: 250/255, blue: 252/255, alpha: 0.96).cgColor
            let shade = isEmerald
                ? UIColor(red: 5/255, green: 150/255, blue: 105/255, alpha: 0.95).cgColor
                : UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.95).cgColor
            let edge = UIColor.white.withAlphaComponent(0.55).cgColor

            let d1 = makeFootprint(center: centerPt, widthM: lm.baseWidthM * 0.72, depthM: lm.baseDepthM * 0.72, orientationDeg: 0, ppm: effPpm, sides: 10)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: d1, heightMeters: lm.heightM * 0.58, wallLitColor: lit, wallShadeColor: shade, roofColor: lit, edgeColor: edge, drawShadow: true)

            let c2 = scaledBasis.elevate(centerPt, meters: lm.heightM * 0.58)
            let d2 = makeFootprint(center: c2, widthM: lm.baseWidthM * 0.42, depthM: lm.baseDepthM * 0.42, orientationDeg: 18, ppm: effPpm, sides: 10)
            scaledBasis.drawExtrudedPolygon(in: ctx, footprint: d2, heightMeters: lm.heightM * 0.42, wallLitColor: lit, wallShadeColor: shade, roofColor: lit, edgeColor: edge, drawShadow: false)
        }

        // Floating Gold-Accented 3D Landmark Name Plaque above the monument peak (`Z13.2+`)
        if zoomLevel >= 13.2 {
            let labelAnchor = scaledBasis.elevate(centerPt, meters: lm.heightM * 1.16)
            let displayText = "★ \(lm.name)"
            let fSize: CGFloat = 10.0
            let ctFont = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fSize * basis.invZoom, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: displayText, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): ctFont
            ]))
            var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
            let textW = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, &lead))
            let padX = 6.5 * basis.invZoom
            let pillW = textW + padX * 2.0
            let pillH = 16.5 * basis.invZoom

            ctx.saveGState()
            ctx.translateBy(x: labelAnchor.x, y: labelAnchor.y)
            ctx.rotate(by: basis.headingRad)

            let rect = CGRect(x: -pillW * 0.5, y: -pillH * 0.5, width: pillW, height: pillH)
            ctx.setFillColor(UIColor(red: 17/255, green: 24/255, blue: 39/255, alpha: 0.90).cgColor)
            ctx.setStrokeColor(UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 0.88).cgColor)
            ctx.setLineWidth(1.1 * basis.invZoom)
            ctx.addPath(UIBezierPath(roundedRect: rect, cornerRadius: pillH * 0.5).cgPath)
            ctx.drawPath(using: .fillStroke)
            ctx.restoreGState()

            basis.drawScreenUprightText(
                displayText,
                screenFontSize: fSize,
                color: UIColor(red: 254/255, green: 240/255, blue: 138/255, alpha: 1.0).cgColor,
                at: labelAnchor,
                in: ctx
            )
        }
    }
}
