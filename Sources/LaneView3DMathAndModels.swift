import Foundation
import CoreLocation
import MapKit
import simd

// MARK: - Floating-Origin Local ENU Projection (Zero Float32 Jitter, Pure SIMD3<Float>)

/// Projects WGS-84 coordinates into a RealityKit right-handed local metric frame:
/// +X = East (meters), +Y = Up (meters), -Z = North (meters, +Z = South).
final class LV3DENUProjection {
    private(set) var origin: CLLocationCoordinate2D
    private var metersPerLatDeg: Double
    private var metersPerLonDeg: Double

    /// Re-anchor threshold in meters to keep Float32 vertex precision sub-millimeter.
    static let reanchorThresholdMeters: Double = 250.0

    init(origin: CLLocationCoordinate2D) {
        self.origin = origin
        let latRad = origin.latitude * .pi / 180.0
        self.metersPerLatDeg = 111_132.92 - 559.82 * cos(2.0 * latRad) + 1.175 * cos(4.0 * latRad)
        self.metersPerLonDeg = 111_412.84 * cos(latRad) - 93.5 * cos(3.0 * latRad)
    }

    /// Re-anchors the floating origin when the anchor drifts beyond `reanchorThresholdMeters`.
    @discardableResult
    func reanchorIfNeeded(to candidate: CLLocationCoordinate2D) -> Bool {
        let local = project(candidate)
        let dist = hypot(Double(local.x), Double(local.z))
        guard dist >= Self.reanchorThresholdMeters else { return false }
        origin = candidate
        let latRad = candidate.latitude * .pi / 180.0
        metersPerLatDeg = 111_132.92 - 559.82 * cos(2.0 * latRad) + 1.175 * cos(4.0 * latRad)
        metersPerLonDeg = 111_412.84 * cos(latRad) - 93.5 * cos(3.0 * latRad)
        return true
    }

    /// Converts WGS-84 coordinate to RealityKit local meters (`+X` East, `+Y` Up, `-Z` North).
    func project(_ coord: CLLocationCoordinate2D, altitude: Double = 0.0) -> SIMD3<Float> {
        let dLat = coord.latitude - origin.latitude
        let dLon = coord.longitude - origin.longitude
        let eastX = dLon * metersPerLonDeg
        let north = dLat * metersPerLatDeg
        return SIMD3<Float>(Float(eastX), Float(altitude), Float(-north))
    }

    /// Converts an `OsmCoord` directly into RealityKit local meters.
    func project(_ coord: OsmCoord, altitude: Double = 0.0) -> SIMD3<Float> {
        project(CLLocationCoordinate2D(latitude: coord.latitude, longitude: coord.longitude), altitude: altitude)
    }
}

// MARK: - QCVN 41:2019 Models & Real-Time Sign Descriptors

enum LV3DManeuverDirection: Equatable {
    case straight
    case left
    case right
    case uTurn
    case roundabout
}

enum LV3DSignKind: Equatable {
    case speedLimit(Int)
    case laneAllocation(String)
    case roundabout
    case gantry(String)
    case speedCamera
    case noEntry
    case noTurn(Bool)       // true = no left turn, false = no right turn
    case noUTurn
    case noMoto
    case noStopping
    case stop
    case giveWay
    case sharpCurve(Bool)   // true = left curve, false = right curve

    static func fromMapSign(_ kind: MapVnSignKind) -> LV3DSignKind {
        switch kind {
        case .speedLimit(let kmh): return .speedLimit(kmh)
        case .noEntry: return .noEntry
        case .noLeftTurn: return .noTurn(true)
        case .noRightTurn: return .noTurn(false)
        case .noUTurn: return .noUTurn
        case .noMoto, .noCars: return .noMoto
        case .noStopping: return .noStopping
        case .stop: return .stop
        case .giveWay: return .giveWay
        case .roundabout: return .roundabout
        case .laneAllocation: return .laneAllocation("LÀN Ô TÔ\nXE MÁY")
        case .pedestrianCrossing: return .laneAllocation("ĐI BỘ")
        case .sharpCurveLeft: return .sharpCurve(true)
        case .sharpCurveRight: return .sharpCurve(false)
        case .intersectionAhead, .speedBump: return .sharpCurve(false)
        case .speedCamera(let lim):
            if let l = lim, l > 0 { return .speedLimit(l) }
            return .speedCamera
        case .redLightCamera:
            return .speedCamera
        }
    }
}

struct LV3DSignBadgeModel: Equatable {
    let id: String
    let kind: LV3DSignKind
    let title: String
    let distanceMeters: Int

    var distanceText: String {
        if distanceMeters >= 1000 {
            return String(format: "%.1f km", Double(distanceMeters) / 1000.0)
        }
        return "\(max(0, distanceMeters))m"
    }
}

struct LV3DRoadSideSignPlacement {
    let id: String
    let kind: LV3DSignKind
    let position: SIMD3<Float>
    /// Heading of approaching traffic in radians (0 = North / -Z, +pi/2 = East / +X).
    let trafficHeadingRad: Float
}

// MARK: - Right-Hand Traffic Lane-Hugging Guidance Ribbon Solver

/// Computes a smooth, Vietnam right-hand-traffic compliant lane guidance path in local ENU meters.
/// Shifts early into the turn lane (before QCVN 41 solid line 2.2) and never crosses into oncoming lanes.
enum LV3DLaneRibbonSolver {
    static let standardLaneWidth: Float = 3.20

    /// Computes lateral offset (in meters to the right of road centerline) for right-hand traffic.
    static func targetLateralOffsetMeters(
        laneCount: Int,
        isOneWay: Bool,
        maneuver: LV3DManeuverDirection,
        distanceToManeuverM: Double?
    ) -> Float {
        let clampedLanes = max(2, min(6, laneCount))
        let lanesPerDirection = isOneWay ? clampedLanes : max(1, clampedLanes / 2)
        let w = standardLaneWidth

        let innerLaneOffset: Float
        let outerLaneOffset: Float
        if isOneWay {
            let halfWidth = Float(lanesPerDirection) * w * 0.5
            innerLaneOffset = -halfWidth + w * 0.5
            outerLaneOffset = halfWidth - w * 0.5
        } else {
            // Two-way Vietnam road: right-hand traffic strictly occupies +X > 0 relative to yellow centerline.
            innerLaneOffset = w * 0.5
            outerLaneOffset = (Float(lanesPerDirection) - 0.5) * w
        }

        let cruiseOffset: Float = (lanesPerDirection >= 3) ? (innerLaneOffset + w) : outerLaneOffset

        let desiredLaneOffset: Float
        switch maneuver {
        case .left, .uTurn:
            desiredLaneOffset = innerLaneOffset
        case .right:
            desiredLaneOffset = outerLaneOffset
        case .straight, .roundabout:
            desiredLaneOffset = cruiseOffset
        }

        guard let dist = distanceToManeuverM, maneuver != .straight else {
            return cruiseOffset
        }

        // Smooth lane-change transition between 95m and 32m before intersection (before Vach 2.2 solid line).
        let startShiftM = 95.0
        let endShiftM = 32.0
        if dist >= startShiftM {
            return cruiseOffset
        } else if dist <= endShiftM {
            return desiredLaneOffset
        } else {
            let tRaw = (startShiftM - dist) / (startShiftM - endShiftM)
            let t = Float(tRaw * tRaw * (3.0 - 2.0 * tRaw))
            return cruiseOffset + (desiredLaneOffset - cruiseOffset) * t
        }
    }

    /// Builds local ENU 3D points along an `MKPolyline` clipped to a forward window `[0, maxAheadM]`
    /// from the ego coordinate, offset smoothly into the legal right-hand lane.
    static func buildLaneHuggingPoints(
        polyline: MKPolyline,
        egoCoord: CLLocationCoordinate2D,
        projection: LV3DENUProjection,
        laneCount: Int,
        isOneWay: Bool,
        maneuver: LV3DManeuverDirection,
        distanceToManeuverM: Double?,
        maxAheadM: Double = 140.0
    ) -> [SIMD3<Float>] {
        let count = polyline.pointCount
        guard count >= 2 else { return [] }
        let rawPts = polyline.points()

        var projected: [SIMD3<Float>] = []
        projected.reserveCapacity(count)
        for i in 0..<count {
            projected.append(projection.project(rawPts[i].coordinate, altitude: 0.22))
        }

        let egoLocal = projection.project(egoCoord, altitude: 0.22)
        var bestSeg = 0
        var bestT: Float = 0
        var bestDistSq: Float = .greatestFiniteMagnitude

        for i in 0..<(projected.count - 1) {
            let a = projected[i]
            let b = projected[i + 1]
            let abx = b.x - a.x
            let abz = b.z - a.z
            let lenSq = abx * abx + abz * abz
            guard lenSq > 1e-4 else { continue }
            let apx = egoLocal.x - a.x
            let apz = egoLocal.z - a.z
            let t = max(0, min(1, (apx * abx + apz * abz) / lenSq))
            let px = a.x + abx * t
            let pz = a.z + abz * t
            let dx = egoLocal.x - px
            let dz = egoLocal.z - pz
            let dSq = dx * dx + dz * dz
            if dSq < bestDistSq {
                bestDistSq = dSq
                bestSeg = i
                bestT = t
            }
        }

        var spine: [SIMD3<Float>] = []
        let startA = projected[bestSeg]
        let startB = projected[bestSeg + 1]
        var cursor = SIMD3<Float>(
            startA.x + (startB.x - startA.x) * bestT,
            0.22,
            startA.z + (startB.z - startA.z) * bestT
        )
        spine.append(cursor)

        var traveled: Double = 0.0
        var segIdx = bestSeg
        while segIdx < projected.count - 1 && traveled < maxAheadM {
            let target = projected[segIdx + 1]
            let dx = target.x - cursor.x
            let dz = target.z - cursor.z
            let segLen = Double(hypot(dx, dz))
            if segLen < 0.5 {
                segIdx += 1
                continue
            }
            let remaining = maxAheadM - traveled
            let stepDist = min(segLen, remaining)
            let subdivisions = max(1, Int(ceil(stepDist / 4.5)))
            for s in 1...subdivisions {
                let frac = Float((Double(s) / Double(subdivisions)) * (stepDist / segLen))
                let pt = SIMD3<Float>(cursor.x + dx * frac, 0.22, cursor.z + dz * frac)
                spine.append(pt)
            }
            traveled += stepDist
            cursor = target
            segIdx += 1
        }

        guard spine.count >= 2 else { return [] }

        var result: [SIMD3<Float>] = []
        result.reserveCapacity(spine.count)
        var accumDist: Double = 0.0
        for i in 0..<spine.count {
            let curr = spine[i]
            if i > 0 {
                let prev = spine[i - 1]
                accumDist += Double(hypot(curr.x - prev.x, curr.z - prev.z))
            }
            let nextPt = i < spine.count - 1 ? spine[i + 1] : curr
            let prevPt = i > 0 ? spine[i - 1] : curr
            let tx = nextPt.x - prevPt.x
            let tz = nextPt.z - prevPt.z
            let tLen = max(0.001, hypot(tx, tz))
            // In RealityKit (+X East, -Z North): forward tangent (tx, tz) -> right-hand perpendicular is (-tz, tx)
            let rx = -tz / tLen
            let rz = tx / tLen

            let remToManeuver: Double? = distanceToManeuverM.map { max(0.0, $0 - accumDist) }
            let lateralOffset = targetLateralOffsetMeters(
                laneCount: laneCount,
                isOneWay: isOneWay,
                maneuver: maneuver,
                distanceToManeuverM: remToManeuver
            )
            let safeOffset = isOneWay ? lateralOffset : max(1.65, lateralOffset)
            result.append(SIMD3<Float>(curr.x + rx * safeOffset, 0.24, curr.z + rz * safeOffset))
        }
        return result
    }
}
