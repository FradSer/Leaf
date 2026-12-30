@testable import Leaf
import Foundation
import MapKit
import Testing

@Test func cancelledMapParsing() async {
    let work = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try MapDiagram(#"{"type":"Point","coordinates":[114,22]}"#, topoJSON: false)
    }
    await #expect(throws: CancellationError.self) { try await work.value }
}

// Standalone and offline. No map view is created, so no map tiles are requested.
func checkMaps() throws {
    func expect(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "MapDiagramTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    let geo = try MapDiagram("""
    {"type":"FeatureCollection","features":[
      {"type":"Feature","geometry":null},
      {"type":"Feature","properties":{"name":"深圳湾","description":"A point"},"geometry":{
        "type":"GeometryCollection","geometries":[
          {"type":"Point","coordinates":[114,22,0]},
          {"type":"MultiPoint","coordinates":[[1,2],[2,3]]},
          {"type":"MultiLineString","coordinates":[[[1,2],[3,4]]]},
          {"type":"MultiPolygon","coordinates":[[[[1,2],[8,2],[8,8],[1,2]],[[5,3],[6,3],[6,4],[5,3]]]]}
        ]}}
    ]}
    """, topoJSON: false)
    try expect(geo.features.count == 5 && geo.features[0].title == "深圳湾" && geo.features[0].subtitle == "A point", "Feature metadata")
    try expect(MapDiagram.raisedTitles(in: geo.features).isEmpty, "Point labels clear of a northbound line")
    guard case .polygon(let shell, let holes) = geo.features[4].geometry else { try expect(false, "MultiPolygon"); return }
    try expect(shell.count == 4 && holes.count == 1 && holes[0].count == 4, "Polygon hole")

    let route = try MapDiagram("""
    {"type":"FeatureCollection","features":[
      {"type":"Feature","geometry":{"type":"LineString","coordinates":[[113.9498,22.5162],[113.954,22.512],[114,23]]}},
      {"type":"Feature","geometry":{"type":"Point","coordinates":[114,23]}},
      {"type":"Feature","properties":{"name":"起点"},"geometry":{"type":"Point","coordinates":[113.9498,22.5162]}}
    ]}
    """, topoJSON: false)
    try expect(MapDiagram.raisedTitles(in: route.features) == [CGPoint(x: 113.9498, y: 22.5162)],
               "Only the named point at the descending route needs a raised label")

    let topo = try MapDiagram("""
    {"type":"Topology","transform":{"translate":[110,20],"scale":[0.5,0.25]},
     "objects":{"route":{"type":"GeometryCollection","geometries":[
        {"type":"Point","coordinates":[8,8]},
        {"type":"LineString","arcs":[0,-2]},
        {"type":"Polygon","arcs":[[0,-2,2]]}]}},
     "arcs":[[[0,0],[8,0]],[[8,8],[0,-8]],[[8,8],[-8,-8]]]}
    """, topoJSON: true)
    try expect(topo.features.count == 3, "Topology object count")
    guard case .point(let point) = topo.features[0].geometry,
          case .line(let line) = topo.features[1].geometry,
          case .polygon(let ring, _) = topo.features[2].geometry else { try expect(false, "Topology shapes"); return }
    try expect(point.longitude == 114 && point.latitude == 22, "Transformed point")
    try expect(MapDiagram.raisedTitles(in: topo.features) == [CGPoint(x: 114, y: 22)], "Reversed arc endpoint label")
    try expect(line.map(\.longitude) == [110, 114, 114] && line.map(\.latitude) == [20,20,22], "Joined, reversed delta arcs")
    try expect(ring.count == 4 && ring.last?.longitude == 110, "Ring closure")

    let raw = try MapDiagram("""
    {"type":"Topology","objects":{"line":{"type":"LineString","arcs":[-1]}},"arcs":[[[2,3],[4,5]]]}
    """, topoJSON: true)
    guard case .line(let path) = raw.features[0].geometry else { try expect(false, "LineString"); return }
    try expect(path.map(\.longitude) == [4, 2], "Unquantized arcs use absolute positions")
    for invalid in [
        #"{"type":"Point","coordinates":[true,1]}"#,
        #"{"type":"Point","coordinates":[0,91]}"#,
        #"{"type":"LineString","coordinates":[[1,2]]}"#,
        #"{"type":"Polygon","coordinates":[[[0,0],[0,1],[1,1],[1,0]]]}"#,
        #"{"type":"Topology","objects":{"p":{"type":"LineString","arcs":[-2]}},"arcs":[[[1,2],[2,3]]]}"#,
        #"{"type":"Topology","objects":{"p":{"type":"LineString","arcs":[0,0]}},"arcs":[[[1,2],[2,3]]]}"#,
        #"{"type":"Topology","objects":{"p":{"type":"Point","coordinates":[1,2]}},"arcs":[],"transform":{"scale":[1,1,1],"translate":[0,0]}}"#,
        #"{"type":"Topology","objects":{"p":{"type":"Point","coordinates":[1,2.5]}},"arcs":[],"transform":{"scale":[1,1],"translate":[0,0]}}"#,
    ] {
        let diagram = try? MapDiagram(invalid, topoJSON: invalid.contains("Topology"))
        try expect(diagram == nil, "Invalid map accepted")
    }
}

@Test(arguments: [false, true])
func mapDiagramFitsRouteAndMarkersAcrossDateLine(topo: Bool) throws {
    let geoJSON = """
    {"type":"GeometryCollection","geometries":[
      {"type":"LineString","coordinates":[[179.9,46],[-179.9,46.1]]},
      {"type":"MultiPoint","coordinates":[[179.9,46],[-179.9,46.1]]}
    ]}
    """
    let topoJSON = """
    {"type":"Topology","objects":{
      "route":{"type":"LineString","arcs":[-1]},
      "ends":{"type":"MultiPoint","coordinates":[[179.9,46],[-179.9,46.1]]}
    },"arcs":[[[179.9,46],[-179.9,46.1]]]}
    """
    let map = try MapDiagram(topo ? topoJSON : geoJSON, topoJSON: topo)
    var area = MapDiagram.Extent()
    for feature in map.features {
        switch feature.geometry {
        case .point(let coordinate):
            let p = MKMapPoint(coordinate)
            area.include(MKMapRect(x: p.x, y: p.y, width: 1, height: 1))
        case .line(let path):
            area.include(MKPolyline(coordinates: path, count: path.count).boundingMapRect)
        default: Issue.record("Unexpected geometry")
        }
    }
    let region = MKCoordinateRegion(area.bounds)
    #expect(abs(region.span.longitudeDelta - 0.2) < 0.001)
    #expect(abs(abs(region.center.longitude) - 180) < 0.001)
    #expect(abs(region.span.latitudeDelta - 0.1) < 0.001)
}

@Test func mapDiagramFitsMarkersAcrossPrimeMeridian() {
    var area = MapDiagram.Extent()
    for longitude in [-0.1, 0.1] {
        let p = MKMapPoint(CLLocationCoordinate2D(latitude: 51, longitude: longitude))
        area.include(MKMapRect(x: p.x, y: p.y, width: 1, height: 1))
    }
    let region = MKCoordinateRegion(area.bounds)
    #expect(abs(region.span.longitudeDelta - 0.2) < 0.001)
    #expect(abs(region.center.longitude) < 0.001)
}
