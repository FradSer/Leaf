import AppKit
import MapKit

// Both formats become value types before crossing to the main actor.
struct MapDiagram: Sendable {
    typealias Path = [CLLocationCoordinate2D]
    enum Geometry: Sendable {
        case point(CLLocationCoordinate2D)
        case line(Path)
        case polygon(Path, holes: [Path])
    }
    struct Feature: Sendable {
        let geometry: Geometry
        let title: String
        let subtitle: String?
    }
    let features: [Feature]

    init(_ source: String, topoJSON: Bool) throws {
        try Task.checkCancellation()
        guard source.utf8.count <= 2_097_152 else { throw MapError.limit }
        guard let root = try? JSONSerialization.jsonObject(with: Data(source.utf8)) as? Object else {
            throw MapError(String(localized: "Check the JSON format of the map."))
        }
        let reader = Reader()
        if topoJSON {
            try reader.topology(root)
        } else {
            try reader.read(root)
        }
        guard !reader.features.isEmpty else { throw MapError(String(localized: "This map has no geometry to display.")) }
        features = reader.features
    }

    @MainActor func makeView(reusing view: NSView? = nil) -> NSView {
        let map = view as? DiagramMap ?? DiagramMap(frame: .zero)
        map.display(features)
        return map
    }

    // A standard marker puts its title below the pin. Move it only where
    // an adjoining route would run through that space on a north-up map.
    static func raisedTitles(in features: [Feature]) -> Set<CGPoint> {
        var points = Set<CGPoint>(), ends = Set<CGPoint>()
        for feature in features {
            switch feature.geometry {
            case .point(let point) where !feature.title.isEmpty:
                points.insert(point.position)
            case .line(let path):
                let last = path.count - 1
                if path[0].latitude > path[1].latitude { ends.insert(path[0].position) }
                if path[last].latitude > path[last - 1].latitude { ends.insert(path[last].position) }
            default: break
            }
        }
        return points.intersection(ends)
    }

    // A route across the date line can extend into either adjacent copy of
    // the map. Fit its markers and overlays together in the narrower world.
    struct Extent {
        private var standard = MKMapRect.null
        private var wrapped = MKMapRect.null

        var bounds: MKMapRect {
            standard.width > MKMapRect.world.midX && wrapped.width < standard.width ? wrapped : standard
        }

        mutating func include(_ rect: MKMapRect) {
            guard !rect.isNull else { return }
            standard = standard.union(rect)
            let dx = rect.midX < MKMapRect.world.midX ? MKMapRect.world.width : 0
            wrapped = wrapped.union(rect.offsetBy(dx: dx, dy: 0))
        }
    }

    private struct MapError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
        static let limit = MapError(String(localized: "This map is too large. Reduce the number of shapes or coordinates."))
        static let invalid = MapError(String(localized: "Check the geometry types, coordinates, and arcs in the map."))
    }

    private typealias Object = [String: Any]
    private final class Reader {
        var features: [Feature] = []
        private var arcs: [Path]?
        private var transform: (scale: CGPoint, translate: CGPoint)?
        private var remaining = 100_000

        // Check cancellation in batches for both individual points and whole arcs.
        private func consume(_ count: Int) throws {
            let next = remaining - count
            guard next >= 0 else { throw MapError.limit }
            if next / 1024 != remaining / 1024 { try Task.checkCancellation() }
            remaining = next
        }

        func topology(_ root: Object) throws {
            guard root["type"] as? String == "Topology", let objects = root["objects"] as? [String: Object],
                  let paths = root["arcs"] as? [Any] else {
                throw MapError(String(localized: "The map is missing Topology, objects, or arcs."))
            }
            if let t = root["transform"] {
                guard let t = t as? Object, let scale = t["scale"] as? [NSNumber], scale.count == 2,
                      let translation = t["translate"] as? [NSNumber], translation.count == 2 else {
                    throw MapError(String(localized: "The TopoJSON scale and translate arrays must each contain two numbers."))
                }
                transform = try (pair(scale), pair(translation))
            }
            arcs = try paths.map { path in
                let positions = try array(path)
                guard positions.count >= 2 else { throw MapError.invalid }
                var origin = CGPoint.zero
                return try positions.map { value in
                    let p = try pair(value)
                    // Only quantized arcs are delta encoded. Each arc starts at zero.
                    origin = transform == nil ? p : CGPoint(x: origin.x + p.x, y: origin.y + p.y)
                    return try coordinate(origin)
                }
            }
            for key in objects.keys.sorted() { try read(objects[key], title: key) }
        }

        func read(_ value: Any?, title: String = "", subtitle: String? = nil, depth: Int = 0) throws {
            try Task.checkCancellation()
            guard depth < 24, let item = value as? Object else { throw MapError.invalid }
            if item["type"] is NSNull, arcs != nil { return }
            guard let type = item["type"] as? String else { throw MapError.invalid }
            let properties = item["properties"] as? Object ?? [:]
            let label = properties["title"] as? String ?? properties["name"] as? String
            let id = (item["id"] as? String) ?? (item["id"] as? NSNumber)?.stringValue
            let name = String((label ?? id ?? title).prefix(80))
            let info = (properties["description"] as? String).map { String($0.prefix(160)) } ?? subtitle
            func add(_ geometry: Geometry) throws {
                guard features.count < 2_000 else { throw MapError.limit }
                features.append(Feature(geometry: geometry, title: name, subtitle: info))
            }
            func polygon(_ value: Any?) throws {
                let rings = try array(value).map { try path($0, ring: true) }
                guard let shell = rings.first else { throw MapError.invalid }
                try add(.polygon(shell, holes: Array(rings.dropFirst())))
            }
            let paths = item[arcs == nil ? "coordinates" : "arcs"]
            switch type {
            case "Feature" where arcs == nil:
                if item["geometry"] is NSNull { return }
                try read(item["geometry"], title: name, subtitle: info, depth: depth + 1)
            case "FeatureCollection" where arcs == nil, "GeometryCollection":
                for child in try array(item[type == "FeatureCollection" ? "features" : "geometries"]) {
                    try read(child, title: name, subtitle: info, depth: depth + 1)
                }
            case "Point": try add(.point(coordinate(pair(item["coordinates"]))))
            case "MultiPoint":
                for point in try array(item["coordinates"]) { try add(.point(coordinate(pair(point)))) }
            case "LineString": try add(.line(path(paths)))
            case "MultiLineString":
                for line in try array(paths) { try add(.line(path(line))) }
            case "Polygon": try polygon(paths)
            case "MultiPolygon":
                for part in try array(paths) { try polygon(part) }
            default: throw MapError(String(localized: "Leaf doesn’t support the geometry type “\(type.prefix(40))”."))
            }
        }

        private func path(_ value: Any?, ring: Bool = false) throws -> Path {
            let items = try array(value)
            var line = Path()
            if let arcs {
                for reference in items {
                    guard let n = reference as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                          let i = n as? Int, arcs.indices.contains(i < 0 ? ~i : i) else {
                        throw MapError(String(localized: "The TopoJSON arc index is invalid."))
                    }
                    let arc = arcs[i < 0 ? ~i : i]
                    // Bound the expanded coordinates, including repeated references.
                    try consume(arc.count)
                    if let last = line.last {
                        guard same(last, i < 0 ? arc.last : arc.first) else {
                            throw MapError(String(localized: "Adjacent TopoJSON arcs must share an endpoint."))
                        }
                        line.removeLast()
                    }
                    if i < 0 { line.append(contentsOf: arc.reversed()) }
                    else { line.append(contentsOf: arc) }
                }
            } else {
                line = try items.map { try coordinate(pair($0)) }
            }
            guard line.count >= 2 else { throw MapError(String(localized: "A line needs at least two coordinates.")) }
            if ring && (line.count < 4 || !same(line[0], line.last)) {
                throw MapError(String(localized: "A polygon needs at least four coordinates. The first and last must match."))
            }
            return line
        }

        private func same(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D?) -> Bool {
            a.longitude == b?.longitude && a.latitude == b?.latitude
        }
        private func array(_ value: Any?) throws -> [Any] {
            guard let values = value as? [Any] else { throw MapError.invalid }
            return values
        }
        private func pair(_ value: Any?) throws -> CGPoint {
            guard let pair = value as? [NSNumber], pair.count >= 2,
                  pair.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite })
            else { throw MapError.invalid }
            return CGPoint(x: pair[0].doubleValue, y: pair[1].doubleValue)
        }
        private func coordinate(_ p: CGPoint) throws -> CLLocationCoordinate2D {
            try consume(1)
            var x = p.x, y = p.y
            if let t = transform {
                guard x.rounded() == x, y.rounded() == y else {
                    throw MapError(String(localized: "TopoJSON coordinates must be integers when using a transform."))
                }
                x = x * t.scale.x + t.translate.x
                y = y * t.scale.y + t.translate.y
            }
            let point = CLLocationCoordinate2D(latitude: y, longitude: x)
            guard CLLocationCoordinate2DIsValid(point) else {
                throw MapError(String(localized: "Enter longitude (±180°) first, then latitude (±90°)."))
            }
            return point
        }
    }
}

private extension CLLocationCoordinate2D {
    var position: CGPoint { CGPoint(x: longitude, y: latitude) }
}

private final class RouteMarker: MKMarkerAnnotationView {
    private let caption = NSTextField(labelWithString: "")

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        titleVisibility = .hidden
        subtitleVisibility = .hidden
        clipsToBounds = false
        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        caption.lineBreakMode = .byTruncatingTail
        caption.drawsBackground = true
        caption.backgroundColor = .textBackgroundColor.withAlphaComponent(0.92)
        caption.wantsLayer = true
        caption.layer?.cornerRadius = 4
        caption.layer?.masksToBounds = true
        caption.setAccessibilityElement(false)
        caption.translatesAutoresizingMaskIntoConstraints = false
        addSubview(caption)
        NSLayoutConstraint.activate([
            caption.centerXAnchor.constraint(equalTo: centerXAnchor),
            caption.bottomAnchor.constraint(equalTo: topAnchor, constant: -4),
            caption.widthAnchor.constraint(lessThanOrEqualToConstant: 76)
        ])
    }
    required init?(coder: NSCoder) { nil }

    override func prepareForDisplay() {
        super.prepareForDisplay()
        guard let point = annotation as? MKPointAnnotation else { return }
        caption.stringValue = point.title ?? ""
        // Without a detail view, a title-only marker just enlarges on selection.
        let location = String(format: "%.5f, %.5f", point.coordinate.longitude, point.coordinate.latitude)
        detailCalloutAccessoryView = NSTextField(labelWithString: location)
        caption.isHidden = isSelected
        setAccessibilityLabel(caption.stringValue)
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
        caption.isHidden = selected
    }
}

private final class DiagramMap: MKMapView, MKMapViewDelegate {
    override func scrollWheel(with event: NSEvent) {
        if let scroll = enclosingScrollView, scroll.documentView is NSTextView, !event.modifierFlags.contains(.option) {
            scroll.scrollWheel(with: event)
        } else { super.scrollWheel(with: event) }
    }

    private var extent = MKMapRect.null
    private var raisedTitles = Set<CGPoint>()

    func display(_ features: [MapDiagram.Feature]) {
        if delegate == nil {
            let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
            config.pointOfInterestFilter = .excludingAll
            preferredConfiguration = config
            isPitchEnabled = false
            showsZoomControls = true
            register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: "pin")
            register(RouteMarker.self, forAnnotationViewWithReuseIdentifier: "route")
            delegate = self
        } else {
            removeOverlays(overlays)
            removeAnnotations(annotations)
        }
        var area = MapDiagram.Extent()
        raisedTitles = MapDiagram.raisedTitles(in: features)
        var shapes = [any MKOverlay]()
        var pins = [MKShape]()
        for feature in features {
            let shape: MKShape
            switch feature.geometry {
            case .point(let coordinate):
                shape = MKPointAnnotation(coordinate: coordinate)
                let point = MKMapPoint(coordinate)
                area.include(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
            case .line(let path):
                shape = MKPolyline(coordinates: path, count: path.count)
            case .polygon(let ring, let holes):
                let inner = holes.map { MKPolygon(coordinates: $0, count: $0.count) }
                shape = MKPolygon(coordinates: ring, count: ring.count, interiorPolygons: inner)
            }
            shape.title = feature.title
            shape.subtitle = feature.subtitle
            if let overlay = shape as? MKOverlay {
                shapes.append(overlay)
                area.include(overlay.boundingMapRect)
            } else {
                if feature.title.isEmpty {
                    shape.title = String(format: "%.5f, %.5f", shape.coordinate.longitude, shape.coordinate.latitude)
                }
                pins.append(shape)
            }
        }
        extent = area.bounds
        addOverlays(shapes, level: .aboveLabels)
        addAnnotations(pins)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard !extent.isNull, bounds.width > 60, bounds.height > 60 else { return }
        let target = extent
        extent = .null
        let padding = min(42, min(bounds.width, bounds.height) / 5)
        let top = raisedTitles.isEmpty ? padding : min(72, bounds.height / 3)
        let inset = NSEdgeInsets(top: top, left: padding, bottom: padding, right: padding)
        let rect = target.insetBy(dx: min(0, (target.width - 6000) / 2), dy: min(0, (target.height - 6000) / 2))
        setVisibleMapRect(rect, edgePadding: inset, animated: false)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard let point = annotation as? MKPointAnnotation else { return nil }
        let id = raisedTitles.contains(point.coordinate.position) ? "route" : "pin"
        guard let marker = dequeueReusableAnnotationView(withIdentifier: id, for: point) as? MKMarkerAnnotationView else { return nil }
        marker.markerTintColor = .systemBlue
        marker.canShowCallout = true
        marker.clusteringIdentifier = "pin"
        return marker
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let polygon = overlay as? MKPolygon {
            let renderer = MKPolygonRenderer(polygon: polygon)
            renderer.fillColor = NSColor.systemPurple.withAlphaComponent(0.24)
            renderer.strokeColor = .systemPurple
            renderer.lineWidth = 2
            return renderer
        }
        let renderer = MKPolylineRenderer(overlay: overlay)
        renderer.strokeColor = .systemBlue
        renderer.lineWidth = 3
        return renderer
    }
}
