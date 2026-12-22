import Foundation

/// Builds a MapLibre Native v8 JSON Style using Shiori's Dual Vector Source architecture:
/// - `shiori-base`: Pre-compiled PMTiles v3 (`z5–z15`, GPU overzoomed smoothly to z18) for polygons, boundaries,
///   hierarchical Taiwan roads, 3D extruded buildings, road labels, and traffic lights.
/// - `shiori-live`: Lightweight dynamic MVT source for 15-minute offline traffic ribbons, section speed corridors,
///   and hot-updatable speed/enforcement cameras from `alerts.sqlite`.
public enum MapStyleGenerator {
    public static func makeStyleJSONData(
        isDark: Bool,
        accentHex: String,
        highContrast: Bool,
        showTrafficOverlay: Bool = true,
        mapVersionTag: String = "1"
    ) -> Data {
        let bg = isDark ? "#0B111E" : (highContrast ? "#F8FAFC" : "#EDF1F6")
        let landTown = isDark ? "#0F172A" : "#F3F6FA"
        let water = isDark ? "#0D3254" : "#9EC8FA"
        // Refined, low-saturation botanical palette so greenery blends organically into the map
        let greeneryWood = isDark ? "#0E1E22" : "#E2EFE4"
        let park = isDark ? "#112426" : "#D6EAD9"
        let sportsTurf = isDark ? "#13282B" : "#D2E7DC"
        let roadSurface = isDark ? "#1D2C44" : "#DDE4EE"
        let sectionZoneTint = isDark ? "#A78BFA" : "#8B5CF6"
        let sectionZoneCasing = isDark ? "#5B21B6" : "#6D28D9"

        let roadAlley = isDark ? "#24334B" : (highContrast ? "#CBD5E1" : "#FFFFFF")
        let roadLocal = isDark ? "#2F4361" : (highContrast ? "#E2E8F0" : "#FFFFFF")
        // Modern Nordic slate-blue progression in Light Mode (no yellow), harmonizing with Dark Mode & high-contrast route/traffic lines
        let roadUrban = isDark ? "#415A82" : (highContrast ? "#DCE6F4" : "#E4ECF7")
        let roadArterial = isDark ? "#597BA8" : (highContrast ? "#B8CEE9" : "#C5D7EE")
        let roadRamp = isDark ? "#3E628E" : "#89ACD4"
        let roadRampCasing = isDark ? "#172740" : "#567496"
        let roadExpress = isDark ? "#245496" : "#3A72C4"
        let roadExpressCasing = isDark ? "#122B52" : "#224885"
        let roadFreeway = isDark ? "#1E634A" : "#2D8B66"
        let roadFreewayCasing = isDark ? "#0E3326" : "#1A5C42"
        let roadCasing = isDark ? "#0D1626" : "#A2B2C5"
        let roadArterialCasing = isDark ? "#0D1626" : "#7D94B0"
        let tunnelCasing = isDark ? "#475569" : "#64748B"
        let tunnelCoreDefault = isDark ? "#1E293B" : "#CBD5E1"
        let tunnelCoreExpress = isDark ? "#1B3B6B" : "#6D94CE"
        let tunnelCoreFreeway = isDark ? "#164A37" : "#5AA687"

        let tunnelRankHi: [Any] = ["<=", ["get", "rank"], 1]
        let tunnelRankArt: [Any] = ["<=", ["get", "rank"], 5]
        func tunnelWidthStop(_ hi: Double, _ art: Double, _ other: Double) -> [Any] {
            ["case", tunnelRankHi, hi, tunnelRankArt, art, other]
        }
        let tunnelCasingWidth: [Any] = [
            "interpolate", ["exponential", 1.55], ["zoom"],
            5, ["case", tunnelRankHi, 1.3, 0.9] as [Any],
            10, tunnelWidthStop(2.5, 2.2, 1.4),
            14, tunnelWidthStop(6.0, 7.0, 4.4),
            16, tunnelWidthStop(12.2, 13.0, 8.6),
            18, tunnelWidthStop(24.0, 24.0, 16.0)
        ]
        let tunnelCoreWidth: [Any] = [
            "interpolate", ["exponential", 1.55], ["zoom"],
            5, ["case", tunnelRankHi, 0.85, 0.6] as [Any],
            10, tunnelWidthStop(1.7, 1.5, 0.9),
            14, tunnelWidthStop(4.4, 5.2, 3.0),
            16, tunnelWidthStop(9.6, 10.4, 6.4),
            18, tunnelWidthStop(19.6, 19.8, 12.4)
        ]
        let tunnelCoreColor: [Any] = [
            "match", ["get", "rank"],
            0, tunnelCoreFreeway,
            1, tunnelCoreExpress,
            tunnelCoreDefault
        ]

        let bldColor = isDark ? "#1D2E4A" : "#CBD5E1"
        let textColor = isDark ? "#F8FAFC" : "#0F172A"
        let textHalo = isDark ? "#0B111E" : "#FFFFFF"

        let trafficModerate = isDark ? "#F2C14E" : "#E0A21B"
        let trafficSlow = isDark ? "#F47C3C" : "#EA580C"
        let trafficCongested = isDark ? "#E5384D" : "#C81E2C"

        // Administrative boundaries (`boundaries` layer: level = county / town)
        // Smooth fade-in after tile minzoom (county z6, town z10) so tiles never pop in.
        let boundaryColor = isDark ? "#475569" : "#94A3B8"
        let isCounty: [Any] = ["==", ["get", "level"], "county"]
        func bndStop(_ county: Double, _ town: Double) -> [Any] {
            ["case", isCounty, county, town]
        }
        let boundaryWidth: [Any] = ["interpolate", ["linear"], ["zoom"],
                                    6, bndStop(0.9, 0.5),
                                    12, bndStop(1.6, 0.9),
                                    16, bndStop(2.2, 1.3)]
        let boundaryOpacity: [Any] = ["interpolate", ["linear"], ["zoom"],
                                      6.0, 0.0,
                                      7.2, bndStop(0.55, 0.0),
                                      10.5, bndStop(0.58, 0.0),
                                      12.0, bndStop(0.60, 0.38),
                                      14.0, bndStop(0.60, 0.45)]
        let boundaryLayer: [String: Any] = [
            "id": "admin-boundaries",
            "type": "line",
            "source": "shiori-base",
            "source-layer": "boundaries",
            "layout": ["line-join": "round"] as [String: Any],
            "paint": [
                "line-color": boundaryColor,
                "line-width": boundaryWidth,
                "line-dasharray": [4, 3],
                "line-opacity": boundaryOpacity
            ] as [String: Any]
        ]

        // Clean 4-tier polygon stacking:
        // 1) Base land (`admin_area`, `urban_area`)
        // 2) Institutional / campus / road surfaces (z13+, BELOW greenery so school/sports parks never get buried!)
        // 3) Greenery (`greenery`, `park`, `sports`, z11+, ABOVE land & campus so greenery stays visible at every zoom!)
        // 4) Water (`water_river`, `water_lake`, ON TOP so rivers & park ponds always render cleanly!)
        let baseLandLayer: [String: Any] = [
            "id": "polygons-base-land",
            "type": "fill",
            "source": "shiori-base",
            "source-layer": "polygons",
            "filter": ["match", ["get", "class"], ["admin_area", "urban_area"], true, false] as [Any],
            "paint": [
                "fill-color": landTown,
                "fill-opacity": 0.94
            ] as [String: Any]
        ]
        let detailSurfaceColor: [Any] = [
            "match", ["get", "class"],
            ["road_surface", "highway_surface"], roadSurface,
            "tunnel_surface", isDark ? "#172554" : "#E2E8F0",
            isDark ? "#131D30" : "#E7ECF2"
        ]
        let detailSurfaceLayer: [String: Any] = [
            "id": "polygons-detail-surface",
            "type": "fill",
            "source": "shiori-base",
            "source-layer": "polygons",
            "minzoom": 13,
            "filter": ["match", ["get", "class"], ["water_river", "water_lake", "admin_area", "urban_area", "park", "greenery", "sports"], false, true] as [Any],
            "paint": [
                "fill-color": detailSurfaceColor,
                "fill-opacity": ["interpolate", ["linear"], ["zoom"], 13.4, 0.0, 14.6, isDark ? 0.72 : 0.78] as [Any]
            ] as [String: Any]
        ]
        let greeneryColor: [Any] = [
            "match", ["get", "class"],
            "park", park,
            "sports", sportsTurf,
            greeneryWood
        ]
        let greeneryLayer: [String: Any] = [
            "id": "polygons-greenery",
            "type": "fill",
            "source": "shiori-base",
            "source-layer": "polygons",
            "minzoom": 11,
            "filter": ["match", ["get", "class"], ["greenery", "park", "sports"], true, false] as [Any],
            "paint": [
                "fill-color": greeneryColor,
                "fill-opacity": ["interpolate", ["linear"], ["zoom"], 11.2, 0.0, 12.5, isDark ? 0.82 : 0.88] as [Any]
            ] as [String: Any]
        ]
        let waterLayer: [String: Any] = [
            "id": "polygons-water",
            "type": "fill",
            "source": "shiori-base",
            "source-layer": "polygons",
            "filter": ["match", ["get", "class"], ["water_river", "water_lake"], true, false] as [Any],
            "paint": [
                "fill-color": water,
                "fill-opacity": 0.96
            ] as [String: Any]
        ]

        // Traffic ribbon expressions: smooth color gradient across LOS junctions (`los_x10` in 30..50),
        // transparent endpoint fade-in/out (`alpha` in 0..100), and zoom-based fade-in/out (no hard filter pops).
        let rankIsHighway: [Any] = ["<=", ["get", "rank"], 1]
        let rankIsArterial: [Any] = ["<=", ["get", "rank"], 4]
        let isOneWay: [Any] = ["==", ["get", "oneway"], 1]
        func widthStop(_ highway: Double, _ arterial: Double, _ other: Double) -> [Any] {
            ["case", rankIsHighway, highway, rankIsArterial, arterial, other]
        }
        func offsetStop(_ v: Double) -> [Any] {
            ["case", isOneWay, 0, v]
        }
        let losTen: [Any] = ["number", ["get", "los_x10"], 30]
        let edgeAlpha: [Any] = ["/", ["number", ["get", "alpha"], 100], 100.0]
        // At z11.3..12.6 only slow/congested (los >= 4) fade in; moderate (los 3) fades in smoothly from z12.6..13.8.
        let slowVisibility: [Any] = ["interpolate", ["linear"], losTen, 30, 0.0, 40, 1.0]
        let slowAndAlpha: [Any] = ["*", edgeAlpha, slowVisibility]
        let opacityZ12: [Any] = ["*", 0.85, slowAndAlpha]
        let opacityZ13: [Any] = ["*", 0.88, edgeAlpha]
        let opacityZ16: [Any] = ["*", 0.92, edgeAlpha]
        let trafficColor: [Any] = [
            "interpolate", ["linear"], losTen,
            30, trafficModerate,
            40, trafficSlow,
            50, trafficCongested
        ]
        let trafficWidth: [Any] = ["interpolate", ["exponential", 1.5], ["zoom"],
                                   11, widthStop(1.6, 1.0, 1.0),
                                   14, widthStop(3.0, 2.4, 1.8),
                                   17, widthStop(5.0, 4.2, 3.2),
                                   19, widthStop(7.0, 6.0, 4.6)]
        // Each direction is drawn on its own right-hand side (Taiwan drives on the right); one-way stays centred.
        let trafficOffset: [Any] = ["interpolate", ["exponential", 1.5], ["zoom"],
                                    12, offsetStop(0.8), 15, offsetStop(2.2), 17, offsetStop(3.6), 19, offsetStop(5.4)]
        let trafficLayout: [String: Any] = [
            "visibility": showTrafficOverlay ? "visible" : "none",
            "line-cap": "butt",
            "line-join": "round"
        ]
        let trafficOpacity: [Any] = [
            "interpolate", ["linear"], ["zoom"],
            11.3, 0.0,
            12.6, opacityZ12,
            13.8, opacityZ13,
            16.0, opacityZ16
        ]
        let trafficPaint: [String: Any] = [
            "line-color": trafficColor,
            "line-opacity": trafficOpacity,
            "line-width": trafficWidth,
            "line-offset": trafficOffset
        ]
        let trafficLayer: [String: Any] = [
            "id": "traffic-condition-overlay",
            "type": "line",
            "source": "shiori-live",
            "source-layer": "traffic",
            "minzoom": 11,
            "layout": trafficLayout,
            "paint": trafficPaint
        ]

        let layers: [[String: Any]] = [
            [
                "id": "background",
                "type": "background",
                "paint": ["background-color": bg]
            ],
            baseLandLayer,
            detailSurfaceLayer,
            greeneryLayer,
            waterLayer,
            boundaryLayer,

            // PASS 0: Underground Tunnel Roads (rendered BELOW all surface roads with dashed casing & translucent muted core)
            [
                "id": "roads-tunnel-casing",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 5,
                "filter": ["==", ["get", "tunnel"], 1],
                "layout": ["line-cap": "butt", "line-join": "round"],
                "paint": [
                    "line-color": tunnelCasing,
                    "line-dasharray": [2.4, 2.0],
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 5.5, 0.32, 10.0, 0.52, 15.0, isDark ? 0.62 : 0.66],
                    "line-width": tunnelCasingWidth
                ]
            ],
            [
                "id": "roads-tunnel-core",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 5,
                "filter": ["==", ["get", "tunnel"], 1],
                "layout": ["line-cap": "butt", "line-join": "round"],
                "paint": [
                    "line-color": tunnelCoreColor,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 5.5, 0.34, 10.0, 0.46, 15.0, isDark ? 0.50 : 0.54],
                    "line-width": tunnelCoreWidth
                ]
            ],

            // PASS 1: Surface Road Casings below Road Cores
            [
                "id": "roads-alley-casing",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 13,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], [">=", ["get", "rank"], 8]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadCasing,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 13.5, 0.0, 14.0, 0.55, 14.6, 0.94],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 13, 1.0, 14, 2.0, 15, 2.9, 16, 4.4, 17, 6.6, 18, 9.8]
                ]
            ],
            [
                "id": "roads-local-casing",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 12,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 7]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadCasing,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 12.0, 0.25, 13.0, 0.95],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 12, 1.1, 13, 1.8, 14, 2.9, 15, 4.6, 16, 7.0, 17, 10.2, 18, 14.8]
                ]
            ],
            [
                "id": "roads-urban-casing",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 10,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 6]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadCasing,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 10.2, 0.0, 11.4, 0.96],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 10, 1.3, 12, 2.6, 14, 5.0, 15, 7.4, 16, 10.6, 17, 15.0, 18, 20.6]
                ]
            ],
            [
                "id": "roads-arterial-secondary-casing",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 9,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], [">=", ["get", "rank"], 4], ["<=", ["get", "rank"], 5]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadArterialCasing,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 9.5, 0.0, 11.0, 1.0],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 9, 1.4, 10, 2.0, 12, 4.0, 14, 7.2, 15, 9.8, 16, 13.4, 17, 18.2, 18, 24.5]
                ]
            ],
            [
                "id": "roads-arterial-casing",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 8,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 3]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadArterialCasing,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 8.6, 0.0, 10.1, 1.0],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 8, 1.4, 10, 2.3, 12, 4.2, 14, 7.4, 15, 10.0, 16, 13.6, 17, 18.4, 18, 24.8]
                ]
            ],
            [
                "id": "roads-ramp-casing",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 9,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 2]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadRampCasing,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 9.6, 0.0, 11.3, 0.95],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 9, 1.4, 12, 3.4, 14, 6.4, 15, 8.8, 16, 12.0, 17, 16.4, 18, 22.0]
                ]
            ],
            [
                "id": "roads-expressway-casing",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 5,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 1]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadExpressCasing,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 5.6, 0.0, 7.2, 1.0],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 5, 1.1, 8, 1.8, 10, 2.3, 12, 3.2, 14, 5.8, 15, 8.2, 16, 11.8, 17, 16.8, 18, 23.0]
                ]
            ],
            [
                "id": "roads-freeway-casing",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 5,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 0]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadFreewayCasing,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 5.0, 0.40, 6.4, 1.0],
                    // Slimmer far/mid-zoom widths so dual-carriageway Taiwan freeways stay crisp and never blur together
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 5, 1.3, 8, 2.0, 10, 2.6, 12, 3.4, 13, 4.4, 14, 6.0, 15, 8.6, 16, 12.4, 17, 17.6, 18, 24.5]
                ]
            ],

            // PASS 2: Surface Road Cores (zero-pop LOD fade)
            [
                "id": "roads-alley-core",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 13,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], [">=", ["get", "rank"], 8]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadAlley,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 13.5, 0.0, 14.0, 0.62, 14.6, 1.0],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 13, 0.65, 14, 1.25, 15, 1.9, 16, 3.0, 17, 4.8, 18, 7.4]
                ]
            ],
            [
                "id": "roads-local-core",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 12,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 7]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadLocal,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 12.0, 0.30, 13.0, 1.0],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 12, 0.7, 13, 1.15, 14, 2.0, 15, 3.3, 16, 5.4, 17, 8.2, 18, 12.2]
                ]
            ],
            [
                "id": "roads-urban-core",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 10,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 6]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadUrban,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 10.2, 0.0, 11.4, 1.0],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 10, 0.85, 12, 1.7, 14, 3.6, 15, 5.6, 16, 8.5, 17, 12.5, 18, 17.6]
                ]
            ],
            [
                "id": "roads-arterial-secondary-core",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 9,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], [">=", ["get", "rank"], 4], ["<=", ["get", "rank"], 5]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadArterial,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 9.5, 0.0, 11.0, 1.0],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 9, 0.9, 10, 1.3, 12, 2.9, 14, 5.6, 15, 8.0, 16, 11.2, 17, 15.6, 18, 21.4]
                ]
            ],
            [
                "id": "roads-arterial-core",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 8,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 3]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadArterial,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 8.6, 0.0, 10.1, 1.0],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 8, 0.9, 10, 1.6, 12, 3.0, 14, 5.8, 15, 8.2, 16, 11.4, 17, 15.8, 18, 21.6]
                ]
            ],
            [
                "id": "roads-ramp-core",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 9,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 2]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadRamp,
                    "line-blur": 0.25,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 9.6, 0.0, 11.3, 0.96],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 9, 0.9, 12, 2.3, 14, 4.8, 15, 6.8, 16, 9.6, 17, 13.4, 18, 18.6]
                ]
            ],
            [
                "id": "roads-expressway-core",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 5,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 1]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadExpress,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 5.6, 0.0, 7.2, 1.0],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 5, 0.75, 8, 1.25, 10, 1.65, 12, 2.35, 14, 4.4, 15, 6.5, 16, 9.6, 17, 14.0, 18, 19.6]
                ]
            ],
            [
                "id": "roads-freeway-core",
                "type": "line",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 5,
                "filter": ["all", ["!=", ["get", "tunnel"], 1], ["==", ["get", "rank"], 0]],
                "layout": ["line-cap": "round", "line-join": "round"],
                "paint": [
                    "line-color": roadFreeway,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 5.0, 0.45, 6.4, 1.0],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 5, 0.9, 8, 1.4, 10, 1.9, 12, 2.5, 13, 3.3, 14, 4.6, 15, 6.8, 16, 10.2, 17, 14.8, 18, 21.0]
                ]
            ],

            // Subtle One-Way Street Arrows (`shiori-base`, z >= 15, unobtrusive fade-in)
            [
                "id": "roads-oneway-arrows",
                "type": "symbol",
                "source": "shiori-base",
                "source-layer": "roads",
                "minzoom": 15,
                "filter": ["all", ["==", ["get", "oneway"], 1], ["!=", ["get", "tunnel"], 1]],
                "layout": [
                    "symbol-placement": "line",
                    "symbol-spacing": 115,
                    "icon-image": isDark ? "shiori-icon-oneway-dark" : "shiori-icon-oneway-light",
                    "icon-size": ["interpolate", ["linear"], ["zoom"], 15, 0.56, 17, 0.72, 18, 0.84],
                    "icon-rotation-alignment": "map",
                    "icon-pitch-alignment": "map",
                    "icon-allow-overlap": false,
                    "icon-ignore-placement": false,
                    "icon-padding": 8
                ],
                "paint": [
                    "icon-opacity": ["interpolate", ["linear"], ["zoom"], 15.3, 0.0, 16.3, isDark ? 0.34 : 0.38]
                ]
            ],

            // PASS 3: Dynamic Offline Traffic Ribbons (`shiori-live`)
            trafficLayer,

            // 3D Extruded Ground Buildings (`shiori-base`, Overture Maps 3D z >= 15 with height-tiered tonal depth)
            [
                "id": "buildings-3d",
                "type": "fill-extrusion",
                "source": "shiori-base",
                "source-layer": "buildings",
                "minzoom": 15,
                "filter": ["==", ["coalesce", ["get", "min_height"], 0], 0],
                "paint": [
                    "fill-extrusion-color": [
                        "interpolate", ["linear"], ["coalesce", ["get", "height"], 10],
                        6, isDark ? "#192740" : "#D6DEE8",
                        20, bldColor,
                        60, isDark ? "#263D63" : "#B8C7D9",
                        150, isDark ? "#335180" : "#9FB4CC"
                    ],
                    "fill-extrusion-height": ["coalesce", ["get", "height"], 10],
                    "fill-extrusion-base": 0,
                    "fill-extrusion-opacity": ["interpolate", ["linear"], ["zoom"], 15.0, 0.0, 15.4, isDark ? 0.80 : 0.68]
                ]
            ],
            // 3D Floating Elevated Structures (skybridges, elevated MRT stations & overhangs at real `min_height` above roads)
            [
                "id": "buildings-3d-elevated",
                "type": "fill-extrusion",
                "source": "shiori-base",
                "source-layer": "buildings",
                "minzoom": 15,
                "filter": [">", ["coalesce", ["get", "min_height"], 0], 0],
                "paint": [
                    "fill-extrusion-color": isDark ? "#334E78" : "#A9BED6",
                    "fill-extrusion-height": ["coalesce", ["get", "height"], 12],
                    "fill-extrusion-base": ["coalesce", ["get", "min_height"], 0],
                    "fill-extrusion-opacity": ["interpolate", ["linear"], ["zoom"], 15.0, 0.0, 15.4, isDark ? 0.56 : 0.50]
                ]
            ],

            // Section Speed Enforcement Corridors (`shiori-live`, semi-transparent light purple with start/end fade-in & fade-out)
            [
                "id": "section-zones-road-casing",
                "type": "line",
                "source": "shiori-live",
                "source-layer": "section_zones",
                "minzoom": 11,
                "layout": ["line-cap": "butt", "line-join": "round"],
                "paint": [
                    "line-color": sectionZoneCasing,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 11.5, 0.0, 12.8, ["*", isDark ? 0.36 : 0.32, edgeAlpha]],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 11, 3.8, 14, 7.6, 16, 12.2, 17, 16.2]
                ]
            ],
            [
                "id": "section-zones-road-color",
                "type": "line",
                "source": "shiori-live",
                "source-layer": "section_zones",
                "minzoom": 11,
                "layout": ["line-cap": "butt", "line-join": "round"],
                "paint": [
                    "line-color": sectionZoneTint,
                    "line-opacity": ["interpolate", ["linear"], ["zoom"], 11.5, 0.0, 12.8, ["*", isDark ? 0.54 : 0.48, edgeAlpha]],
                    "line-width": ["interpolate", ["exponential", 1.55], ["zoom"], 11, 2.6, 14, 5.8, 16, 9.8, 17, 13.4]
                ]
            ],

            // Road Names (`shiori-base`)
            [
                "id": "road-labels",
                "type": "symbol",
                "source": "shiori-base",
                "source-layer": "road_labels",
                "minzoom": 13,
                "layout": [
                    "text-field": ["get", "name"],
                    "text-font": ["Noto Sans Regular"],
                    "text-size": ["interpolate", ["linear"], ["zoom"], 13, highContrast ? 12.0 : 10.5, 16, highContrast ? 14.5 : 12.5, 18, highContrast ? 16.0 : 14.0],
                    "text-rotation-alignment": "map",
                    "text-rotate": ["coalesce", ["get", "angle_deg"], 0],
                    "text-padding": 18,
                    "text-allow-overlap": false,
                    "text-ignore-placement": false
                ],
                "paint": [
                    "text-color": textColor,
                    "text-halo-color": textHalo,
                    "text-halo-width": 1.6,
                    "text-opacity": ["interpolate", ["linear"], ["zoom"], 13.5, 0.0, 14.5, 1.0]
                ]
            ],

            // Traffic Lights (`shiori-base`, z >= 15)
            [
                "id": "traffic-lights-symbol",
                "type": "symbol",
                "source": "shiori-base",
                "source-layer": "traffic_lights",
                "minzoom": 15,
                "layout": [
                    "icon-image": "shiori-icon-traffic-light",
                    "icon-size": ["interpolate", ["exponential", 1.4], ["zoom"], 15, 0.54, 16, 0.70, 17, 0.86],
                    "icon-allow-overlap": false,
                    "icon-padding": 4
                ],
                "paint": [
                    "icon-opacity": ["interpolate", ["linear"], ["zoom"], 15.2, 0.0, 15.8, 1.0]
                ]
            ],

            // Speed Cameras & Enforcement POIs (`shiori-live`, hot-updatable via alerts.sqlite!)
            [
                "id": "speed-cameras-symbol",
                "type": "symbol",
                "source": "shiori-live",
                "source-layer": "cameras",
                "minzoom": 15,
                "layout": [
                    "icon-image": [
                        "match", ["get", "camera_type"],
                        ["section_start", "section_end"], "shiori-icon-camera-section",
                        ["red_light", "red_light_speed", "ai_enforcement"], "shiori-icon-camera-redlight",
                        "shiori-icon-camera-fixed"
                    ],
                    "icon-size": ["interpolate", ["exponential", 1.4], ["zoom"], 15, 0.74, 16, 0.88, 17, 1.0],
                    "icon-anchor": "center",
                    "icon-offset": [0, 0],
                    "icon-pitch-alignment": "viewport",
                    "icon-rotation-alignment": "viewport",
                    "icon-allow-overlap": true,
                    "text-field": ["get", "label"],
                    "text-font": ["Noto Sans Regular"],
                    "text-size": ["interpolate", ["linear"], ["zoom"], 15, 10.5, 17, 12.0],
                    "text-offset": [0, 1.45],
                    "text-anchor": "top",
                    "text-optional": true
                ],
                "paint": [
                    "icon-opacity": ["interpolate", ["linear"], ["zoom"], 15.2, 0.0, 15.8, 1.0],
                    "text-opacity": ["interpolate", ["linear"], ["zoom"], 15.2, 0.0, 15.8, 1.0],
                    "text-color": "#FFFFFF",
                    "text-halo-color": "#991B1B",
                    "text-halo-width": 1.8
                ]
            ]
        ]

        let appVer = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let safeTag = mapVersionTag.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "1"

        let json: [String: Any] = [
            "version": 8,
            "name": isDark ? "Shiori-LiquidDark" : "Shiori-LiquidLight",
            "center": [121.564468, 25.033964],
            "zoom": 16.0,
            "pitch": 48,
            "glyphs": "https://shiori.local/glyphs/{fontstack}/{range}.pbf",
            "sources": [
                "shiori-base": [
                    "type": "vector",
                    "tiles": ["https://shiori.local/base/{z}/{x}/{y}.mvt?v=\(appVer)-\(safeTag)"],
                    "minzoom": 5,
                    "maxzoom": 15
                ],
                "shiori-live": [
                    "type": "vector",
                    "tiles": ["https://shiori.local/live/{z}/{x}/{y}.mvt?v=\(appVer)-\(safeTag)"],
                    "minzoom": 11,
                    "maxzoom": 16
                ]
            ],
            "layers": layers
        ]

        return (try? JSONSerialization.data(withJSONObject: json, options: [])) ?? Data()
    }
}
