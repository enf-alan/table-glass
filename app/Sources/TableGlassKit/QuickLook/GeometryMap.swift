import MapKit
import SwiftUI

/// A geometry value drawn on a map; without coordinates on earth it is drawn on a plain sheet.
struct GeometryMap: View {
    let geometry: Geometry
    let showsPins: Bool
    @Environment(\.colorScheme) private var scheme

    private var parts: [Geometry.Shape] { geometry.parts }
    private func colour(_ key: ThemeColor) -> Color { (scheme == .dark ? AppStyle.standardDark : .standardLight)[key] }
    private func fill(_ index: Int) -> Color { colour([.mapFill1, .mapFill2, .mapFill3][index % 3]) }

    var body: some View {
        if geometry.isOnEarth { map } else { sheet }
    }

    private static func place(_ at: [Double]) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: at[1], longitude: at[0]) }

    /// Where the pins stand: a point itself, else the first point of the line or the ring.
    private var pins: [[Double]] {
        parts.compactMap { part in
            switch part {
            case .point(let at): at
            case .line(let points): points.first
            case .polygon(let rings): rings.first?.first
            default: nil
            }
        }
    }

    /// The part of the earth to show at first, with room around the shapes.
    private var region: MKCoordinateRegion {
        let all = Self.points(parts)
        let west = all.map { $0[0] }.min() ?? 0, east = all.map { $0[0] }.max() ?? 0
        let south = all.map { $0[1] }.min() ?? 0, north = all.map { $0[1] }.max() ?? 0
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2),
            span: MKCoordinateSpan(latitudeDelta: min(max((north - south) * 1.4, 0.02), 170), longitudeDelta: min(max((east - west) * 1.4, 0.02), 350))
        )
    }

    private var map: some View {
        EarthMap(region: region, pins: showsPins ? pins.map(Self.place) : []) { context, at in
            draw(in: context, pins: false) { at(Self.place($0)) }
        }
        .uiID("quick.map", text: geometry.wkt)
    }

    private static func points(_ parts: [Geometry.Shape]) -> [[Double]] {
        parts.flatMap { part -> [[Double]] in
            switch part {
            case .point(let at): [at]
            case .line(let points): points
            case .polygon(let rings): rings.flatMap { $0 }
            default: []
            }
        }.filter { $0.count >= 2 && $0[0].isFinite && $0[1].isFinite }
    }

    private func draw(in context: GraphicsContext, pins showsDots: Bool, at: ([Double]) -> CGPoint?) {
        func path(_ points: [[Double]], closed: Bool) -> Path {
            Path { path in
                path.addLines(points.compactMap(at))
                if closed { path.closeSubpath() }
            }
        }
        func dot(_ point: [Double], _ colour: Color) {
            guard point.count >= 2, point[0].isFinite, point[1].isFinite, let centre = at(point) else { return }
            context.fill(Path(ellipseIn: CGRect(x: centre.x - 4, y: centre.y - 4, width: 8, height: 8)), with: .color(colour))
        }
        for (index, part) in parts.enumerated() {
            switch part {
            case .line(let points):
                context.stroke(path(points, closed: false), with: .color(colour(.mapOutline)), lineWidth: 2)
            case .polygon(let rings):
                var whole = Path()
                for ring in rings { whole.addPath(path(ring, closed: true)) }
                context.fill(whole, with: .color(fill(index)), style: FillStyle(eoFill: true))
                context.stroke(whole, with: .color(colour(.mapOutline)), lineWidth: 2)
            case .point(let point): dot(point, colour(.mapOutline))
            default: break
            }
        }
        if showsDots { for pin in pins { dot(pin, .red) } }
    }

    /// Coordinates that are no longitude and latitude: the shape in its own box, the y axis upwards.
    private var sheet: some View {
        Canvas { context, size in
            let all = Self.points(parts)
            guard let left = all.map({ $0[0] }).min(), let right = all.map({ $0[0] }).max(),
                  let bottom = all.map({ $0[1] }).min(), let top = all.map({ $0[1] }).max()
            else { return }
            let margin = 24.0
            let scale = min((size.width - 2 * margin) / max(right - left, 1e-9), (size.height - 2 * margin) / max(top - bottom, 1e-9))
            draw(in: context, pins: showsPins) { point in
                CGPoint(x: size.width / 2 + (point[0] - (left + right) / 2) * min(scale, 1e9), y: size.height / 2 - (point[1] - (bottom + top) / 2) * min(scale, 1e9))
            }
        }
        .overlay(alignment: .topLeading) {
            Text("No longitude and latitude\(geometry.srid == 0 ? "" : " (SRID \(geometry.srid))"): drawn without a map")
                .font(.caption).foregroundStyle(.secondary).padding(8)
        }
        .uiID("quick.map", text: geometry.wkt)
    }
}

/// The map of macOS with the shapes drawn on a view above it, so that they are there too when no map comes
/// from the network.
private struct EarthMap: NSViewRepresentable {
    typealias Drawing = (GraphicsContext, @escaping (CLLocationCoordinate2D) -> CGPoint?) -> Void
    let region: MKCoordinateRegion
    let pins: [CLLocationCoordinate2D]
    let drawing: Drawing

    private struct Shapes: View {
        let map: MKMapView
        let moves: Int
        let drawing: Drawing

        var body: some View {
            Canvas { context, size in
                drawing(context) { place in
                    let point = map.convert(place, toPointTo: map)
                    return CGPoint(x: point.x, y: map.isFlipped ? point.y : size.height - point.y)
                }
            }
        }
    }

    final class ShapesHost: NSHostingView<AnyView> {
        // Clicks and scrolling belong to the map.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var drawing: Drawing?
        let shapes = ShapesHost(rootView: AnyView(EmptyView()))
        private var moves = 0

        func redraw(_ map: MKMapView) {
            guard let drawing else { return }
            moves += 1
            shapes.rootView = AnyView(Shapes(map: map, moves: moves, drawing: drawing))
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { redraw(mapView) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsZoomControls = true
        map.setRegion(region, animated: false)
        let shapes = context.coordinator.shapes
        shapes.frame = map.bounds
        shapes.autoresizingMask = [.width, .height]
        shapes.safeAreaRegions = []
        shapes.layer?.zPosition = 1
        map.addSubview(shapes)
        return map
    }

    func updateNSView(_ map: MKMapView, context: Context) {
        context.coordinator.drawing = drawing
        if map.annotations.count != pins.count {
            map.removeAnnotations(map.annotations)
            map.addAnnotations(pins.map { MKPointAnnotation(coordinate: $0, title: "\($0.latitude), \($0.longitude)", subtitle: nil) })
        }
        context.coordinator.redraw(map)
    }
}
