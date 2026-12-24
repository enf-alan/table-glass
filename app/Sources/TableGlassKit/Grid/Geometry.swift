import Foundation

/// A geometry value read from the bytes a server stores it in: PostGIS writes them as hex (EWKB), MySQL puts
/// the number of the coordinate system in front of plain WKB.
public struct Geometry: Equatable, Sendable {
    public indirect enum Shape: Equatable, Sendable {
        case point([Double])
        case line([[Double]])
        case polygon([[[Double]]])
        case multiPoint([Shape])
        case multiLine([Shape])
        case multiPolygon([Shape])
        case collection([Shape])
    }

    public let shape: Shape
    /// The coordinate system; 0 is none.
    public let srid: Int
    public let hasZ: Bool
    public let hasM: Bool

    // MARK: Reading

    /// Whether a column of this type holds geometry.
    public static func isGeometry(type name: String) -> Bool {
        let type = name.lowercased()
        return ["geometry", "geography", "point", "linestring", "polygon", "multipoint", "multilinestring", "multipolygon", "geometrycollection"]
            .contains { type == $0 || type.hasPrefix($0 + "(") }
    }

    public init?(_ value: GridValue?) {
        switch value {
        case .binary(let data):
            self.init(mysql: data)
        case .text(let text):
            // 21 bytes are the shortest there is: a point without a coordinate system.
            guard text.count >= 42, text.hasPrefix("0"), let data = try? HexText.data(text) else { return nil }
            self.init(wkb: data)
        default:
            return nil
        }
    }

    public init?(mysql data: Data) {
        guard data.count > 9 else { return nil }
        let bytes = [UInt8](data)
        let srid = Int(UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24)
        // MySQL gives the latitude first where the coordinate system says so, but stores the longitude first.
        self.init(wkb: Data(bytes[4...]), srid: srid)
    }

    public init?(wkb data: Data, srid outer: Int = 0) {
        var reader = Reader(bytes: [UInt8](data))
        guard let read = reader.shape(), reader.isAtEnd else { return nil }
        shape = read
        srid = reader.srid ?? outer
        hasZ = reader.hasZ
        hasM = reader.hasM
    }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0
        var srid: Int?
        var hasZ = false
        var hasM = false
        var isAtEnd: Bool { at == bytes.count }

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func number(little: Bool) -> UInt32? {
            guard at + 4 <= bytes.count else { return nil }
            defer { at += 4 }
            let part = bytes[at..<at + 4].map(UInt32.init)
            return little ? part[0] | part[1] << 8 | part[2] << 16 | part[3] << 24 : part[3] | part[2] << 8 | part[1] << 16 | part[0] << 24
        }

        mutating func double(little: Bool) -> Double? {
            guard at + 8 <= bytes.count else { return nil }
            defer { at += 8 }
            let part = little ? bytes[at..<at + 8].reversed() : Array(bytes[at..<at + 8])
            return Double(bitPattern: part.reduce(0) { $0 << 8 | UInt64($1) })
        }

        mutating func points(_ count: Int, _ size: Int, little: Bool) -> [[Double]]? {
            // A wrong count must not ask for more memory than the value has bytes.
            guard count >= 0, count <= (bytes.count - at) / (8 * size) else { return nil }
            var out: [[Double]] = []
            for _ in 0..<count {
                var point: [Double] = []
                for _ in 0..<size {
                    guard let next = double(little: little) else { return nil }
                    point.append(next)
                }
                out.append(point)
            }
            return out
        }

        mutating func shape(depth: Int = 0) -> Shape? {
            guard depth < 32, at < bytes.count, bytes[at] <= 1 else { return nil }
            let little = bytes[at] == 1
            at += 1
            guard var kind = number(little: little) else { return nil }
            var z = false, m = false
            if kind & 0x8000_0000 != 0 { z = true }
            if kind & 0x4000_0000 != 0 { m = true }
            if kind & 0x2000_0000 != 0 {
                guard let read = number(little: little) else { return nil }
                srid = Int(read)
            }
            kind &= 0x0FFF_FFFF
            if (1000..<4000).contains(kind) {
                z = z || kind / 1000 != 2
                m = m || kind / 1000 != 1
                kind %= 1000
            }
            hasZ = hasZ || z
            hasM = hasM || m
            let size = 2 + (z ? 1 : 0) + (m ? 1 : 0)
            if kind == 1 { return points(1, size, little: little)?.first.map(Shape.point) }
            guard let count = number(little: little).map(Int.init), count <= bytes.count else { return nil }
            switch kind {
            case 2:
                return points(count, size, little: little).map(Shape.line)
            case 3:
                var rings: [[[Double]]] = []
                for _ in 0..<count {
                    guard let length = number(little: little), let ring = points(Int(length), size, little: little) else { return nil }
                    rings.append(ring)
                }
                return .polygon(rings)
            case 4...7:
                var parts: [Shape] = []
                for _ in 0..<count {
                    guard let part = shape(depth: depth + 1) else { return nil }
                    parts.append(part)
                }
                return kind == 4 ? .multiPoint(parts) : kind == 5 ? .multiLine(parts) : kind == 6 ? .multiPolygon(parts) : .collection(parts)
            default:
                return nil
            }
        }
    }

    // MARK: Writing

    /// The value as people read it: "SRID=4326;POINT(13.4 52.5)".
    public var wkt: String { (srid == 0 ? "" : "SRID=\(srid);") + write(shape) }

    private func write(_ shape: Shape, name: Bool = true) -> String {
        let tag = hasZ && hasM ? " ZM " : hasM ? " M " : hasZ ? " Z " : ""
        func list(_ points: [[Double]]) -> String { "(" + points.map(Self.point).joined(separator: ",") + ")" }
        func named(_ kind: String, _ body: String) -> String { name ? (body == "()" ? "\(kind)\(tag == "" ? " " : tag)EMPTY" : kind + tag + body) : body }
        func bodies(_ parts: [Shape]) -> String { "(" + parts.map { write($0, name: false) }.joined(separator: ",") + ")" }
        switch shape {
        case .point(let at): return at.allSatisfy(\.isNaN) ? named("POINT", "()") : named("POINT", "(\(Self.point(at)))")
        case .line(let points): return named("LINESTRING", list(points))
        case .polygon(let rings): return named("POLYGON", "(" + rings.map(list).joined(separator: ",") + ")")
        case .multiPoint(let parts): return named("MULTIPOINT", bodies(parts))
        case .multiLine(let parts): return named("MULTILINESTRING", bodies(parts))
        case .multiPolygon(let parts): return named("MULTIPOLYGON", bodies(parts))
        case .collection(let parts):
            return named("GEOMETRYCOLLECTION", "(" + parts.map { write($0) }.joined(separator: ",") + ")")
        }
    }

    private static func point(_ numbers: [Double]) -> String {
        numbers.map { $0 == $0.rounded() && abs($0) < 1e15 ? String(format: "%.0f", $0) : "\($0)" }.joined(separator: " ")
    }

    // MARK: For the map

    /// The single shapes, those inside collections too.
    public var parts: [Shape] {
        func flat(_ shape: Shape) -> [Shape] {
            switch shape {
            case .point, .line, .polygon: [shape]
            case .multiPoint(let all), .multiLine(let all), .multiPolygon(let all), .collection(let all): all.flatMap(flat)
            }
        }
        return flat(shape)
    }

    /// Whether the coordinates are longitude and latitude, so that a map can show them.
    public var isOnEarth: Bool {
        guard [0, 4326, 4269, 4258].contains(srid) else { return false }
        let all = parts.flatMap { part -> [[Double]] in
            switch part {
            case .point(let at): [at]
            case .line(let points): points
            case .polygon(let rings): rings.flatMap { $0 }
            default: []
            }
        }
        return !all.isEmpty && all.allSatisfy { $0.count >= 2 && abs($0[0]) <= 180 && abs($0[1]) <= 90 }
    }
}
