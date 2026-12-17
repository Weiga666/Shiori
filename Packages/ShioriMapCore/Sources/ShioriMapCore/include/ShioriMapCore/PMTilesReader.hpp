#pragma once
#include "ShioriMapCore/MappedFile.hpp"
#include <cstdint>
#include <filesystem>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace shiori {

struct PMTilesHeader {
    uint64_t root_dir_offset = 0;
    uint64_t root_dir_length = 0;
    uint64_t metadata_offset = 0;
    uint64_t metadata_length = 0;
    uint64_t leaf_dirs_offset = 0;
    uint64_t leaf_dirs_length = 0;
    uint64_t tile_data_offset = 0;
    uint64_t tile_data_length = 0;
    uint64_t addressed_tiles_count = 0;
    uint64_t tile_entries_count = 0;
    uint64_t tile_contents_count = 0;
    uint8_t clustered = 0;
    uint8_t internal_compression = 1; // 1=none, 2=gzip
    uint8_t tile_compression = 1;     // 1=none, 2=gzip
    uint8_t tile_type = 1;            // 1=mvt
    uint8_t min_zoom = 0;
    uint8_t max_zoom = 15;
    int32_t min_lon_e7 = 0;
    int32_t min_lat_e7 = 0;
    int32_t max_lon_e7 = 0;
    int32_t max_lat_e7 = 0;
    uint8_t center_zoom = 12;
    int32_t center_lon_e7 = 0;
    int32_t center_lat_e7 = 0;
};

struct PMTilesDirEntry {
    uint64_t tile_id = 0;
    uint64_t offset = 0;
    uint32_t length = 0;
    uint32_t run_length = 0; // 0 => leaf directory
};

// Pure C++20 zero-dependency PMTiles v3 reader backed by mmap + zlib.
// Returns decompressed Mapbox Vector Tile (.mvt) payloads directly for MapLibre Native.
class PMTilesReader {
public:
    bool open(const std::filesystem::path& pmtiles_path);
    void close() noexcept;

    bool isOpen() const noexcept { return file_.isOpen(); }
    const PMTilesHeader& header() const noexcept { return header_; }
    uint8_t minZoom() const noexcept { return header_.min_zoom; }
    uint8_t maxZoom() const noexcept { return header_.max_zoom; }
    uint64_t tileCount() const noexcept { return header_.addressed_tiles_count; }

    // Fetch raw (uncompressed) MVT bytes for (z, x, y). Empty vector => HTTP 204 empty tile.
    std::vector<uint8_t> getTile(int z, int x, int y) const;

    // Standard PMTiles v3 Hilbert-curve tile ID conversion
    static uint64_t zxyToTileId(int z, uint32_t x, uint32_t y) noexcept;

    // Shared helper to decompress gzip / deflate buffers
    static bool gunzipBytes(const uint8_t* src, size_t src_len, std::vector<uint8_t>& out);

private:
    static bool decodeDirectory(const uint8_t* data, size_t len, uint8_t compression,
                                std::vector<PMTilesDirEntry>& out);
    static const PMTilesDirEntry* findEntry(const std::vector<PMTilesDirEntry>& entries, uint64_t tile_id) noexcept;

    MappedFile file_;
    PMTilesHeader header_{};
    std::vector<PMTilesDirEntry> root_entries_;
    mutable std::mutex leaf_mutex_;
    mutable std::unordered_map<uint64_t, std::vector<PMTilesDirEntry>> leaf_cache_;
};

} // namespace shiori
