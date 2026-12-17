#pragma once
#include "ShioriMapCore/GeoProjection.hpp"
#include <cstdint>
#include <vector>

namespace shiori {

class SnetRoadGraph;
class SqliteAlertEngine;

// Ultra-lightweight MVT v2.1 Protobuf encoder exclusively for dynamic overlay layers
// ("traffic", "section_zones", "cameras") served via the `shiori-live` MapLibre vector source.
// All static basemap layers (polygons, boundaries, roads, 3D buildings, road_labels, traffic_lights)
// are served zero-CPU directly from pre-compiled `basemap.pmtiles` via `shiori-base`!
class LiveTileEncoder {
public:
    static std::vector<uint8_t> encodeLiveTile(
        int z, int tile_x, int tile_y,
        const SnetRoadGraph* graph,
        const SqliteAlertEngine* alerts,
        bool include_traffic = true,
        uint32_t extent = 4096,
        bool has_traffic_time = false,
        uint16_t traffic_mmdd = 101,
        uint16_t traffic_hhmm = 1200,
        uint8_t traffic_wday_bit = 0x7Fu);
};

} // namespace shiori
