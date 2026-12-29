#include "ShioriMapCore/PMTilesReader.hpp"
#include "ShioriMapCore/ZlibCompat.hpp"
#include <algorithm>
#include <cstring>

namespace shiori {

namespace {

inline uint64_t readLE64(const uint8_t* p) noexcept {
    uint64_t v = 0;
    std::memcpy(&v, p, 8);
    return v;
}

inline int32_t readLE32S(const uint8_t* p) noexcept {
    int32_t v = 0;
    std::memcpy(&v, p, 4);
    return v;
}

inline bool readVarint(const uint8_t*& p, const uint8_t* end, uint64_t& out) noexcept {
    uint64_t val = 0;
    unsigned shift = 0;
    while (p < end && shift < 64) {
        const uint8_t b = *p++;
        val |= static_cast<uint64_t>(b & 0x7Fu) << shift;
        if ((b & 0x80u) == 0) {
            out = val;
            return true;
        }
        shift += 7;
    }
    return false;
}

inline void hilbertRotate(uint64_t n, uint64_t& x, uint64_t& y, uint64_t rx, uint64_t ry) noexcept {
    if (ry == 0) {
        if (rx == 1) {
            x = n - 1 - x;
            y = n - 1 - y;
        }
        const uint64_t t = x;
        x = y;
        y = t;
    }
}

} // namespace

uint64_t PMTilesReader::zxyToTileId(int z, uint32_t x, uint32_t y) noexcept {
    if (z <= 0) return 0;
    if (z > 26) return UINT64_MAX;
    const uint64_t base_id = ((1ULL << (2 * z)) - 1ULL) / 3ULL;
    const uint64_t n = 1ULL << z;
    uint64_t tx = x;
    uint64_t ty = y;
    uint64_t d = 0;
    for (uint64_t s = n >> 1; s > 0; s >>= 1) {
        const uint64_t rx = (tx & s) ? 1ULL : 0ULL;
        const uint64_t ry = (ty & s) ? 1ULL : 0ULL;
        d += s * s * ((3ULL * rx) ^ ry);
        hilbertRotate(s, tx, ty, rx, ry);
    }
    return base_id + d;
}

bool PMTilesReader::gunzipBytes(const uint8_t* src, size_t src_len, std::vector<uint8_t>& out) {
    out.clear();
    if (!src || src_len == 0) return false;
    z_stream zs{};
    zs.next_in = const_cast<Bytef*>(reinterpret_cast<const Bytef*>(src));
    zs.avail_in = static_cast<uInt>(src_len);
    // 16 + MAX_WBITS enables automatic gzip header detection; 32 + MAX_WBITS supports both gzip and zlib
    if (inflateInit2(&zs, 32 + MAX_WBITS) != Z_OK) return false;

    uint8_t chunk[32768];
    int ret = Z_OK;
    while (ret == Z_OK) {
        zs.next_out = chunk;
        zs.avail_out = sizeof(chunk);
        ret = inflate(&zs, Z_NO_FLUSH);
        const size_t have = sizeof(chunk) - zs.avail_out;
        if (have > 0) {
            out.insert(out.end(), chunk, chunk + have);
        }
    }
    inflateEnd(&zs);
    return ret == Z_STREAM_END;
}

bool PMTilesReader::decodeDirectory(const uint8_t* data, size_t len, uint8_t compression,
                                    std::vector<PMTilesDirEntry>& out) {
    out.clear();
    std::vector<uint8_t> decomp;
    const uint8_t* p = data;
    const uint8_t* end = data + len;
    if (compression == 2) {
        if (!gunzipBytes(data, len, decomp)) return false;
        p = decomp.data();
        end = decomp.data() + decomp.size();
    } else if (compression != 1 && compression != 0) {
        return false;
    }

    uint64_t num_entries = 0;
    if (!readVarint(p, end, num_entries) || num_entries > 10'000'000ULL) return false;
    out.resize(static_cast<size_t>(num_entries));

    uint64_t last_id = 0;
    for (size_t i = 0; i < out.size(); ++i) {
        uint64_t delta = 0;
        if (!readVarint(p, end, delta)) return false;
        last_id += delta;
        out[i].tile_id = last_id;
    }
    for (size_t i = 0; i < out.size(); ++i) {
        uint64_t rl = 0;
        if (!readVarint(p, end, rl)) return false;
        out[i].run_length = static_cast<uint32_t>(rl);
    }
    for (size_t i = 0; i < out.size(); ++i) {
        uint64_t sz = 0;
        if (!readVarint(p, end, sz)) return false;
        out[i].length = static_cast<uint32_t>(sz);
    }
    for (size_t i = 0; i < out.size(); ++i) {
        uint64_t off = 0;
        if (!readVarint(p, end, off)) return false;
        if (off == 0 && i > 0) {
            out[i].offset = out[i - 1].offset + out[i - 1].length;
        } else {
            out[i].offset = (off > 0) ? (off - 1ULL) : 0ULL;
        }
    }
    return true;
}

const PMTilesDirEntry* PMTilesReader::findEntry(const std::vector<PMTilesDirEntry>& entries,
                                                uint64_t tile_id) noexcept {
    if (entries.empty()) return nullptr;
    size_t lo = 0;
    size_t hi = entries.size();
    while (lo < hi) {
        const size_t mid = lo + ((hi - lo) >> 1);
        if (entries[mid].tile_id <= tile_id) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    if (lo == 0) return nullptr;
    const auto& cand = entries[lo - 1];
    if (cand.run_length == 0) {
        return &cand; // Leaf directory pointer covering [cand.tile_id, next_entry.tile_id)
    }
    if (tile_id >= cand.tile_id && tile_id < cand.tile_id + cand.run_length) {
        return &cand;
    }
    return nullptr;
}

bool PMTilesReader::open(const std::filesystem::path& pmtiles_path) {
    close();
    if (!file_.open(pmtiles_path) || file_.size() < 127) {
        close();
        return false;
    }
    const uint8_t* base = file_.data();
    if (std::memcmp(base, "PMTiles", 7) != 0 || base[7] != 3) {
        close();
        return false;
    }

    header_.root_dir_offset = readLE64(base + 8);
    header_.root_dir_length = readLE64(base + 16);
    header_.metadata_offset = readLE64(base + 24);
    header_.metadata_length = readLE64(base + 32);
    header_.leaf_dirs_offset = readLE64(base + 40);
    header_.leaf_dirs_length = readLE64(base + 48);
    header_.tile_data_offset = readLE64(base + 56);
    header_.tile_data_length = readLE64(base + 64);
    header_.addressed_tiles_count = readLE64(base + 72);
    header_.tile_entries_count = readLE64(base + 80);
    header_.tile_contents_count = readLE64(base + 88);
    header_.clustered = base[96];
    header_.internal_compression = base[97];
    header_.tile_compression = base[98];
    header_.tile_type = base[99];
    header_.min_zoom = base[100];
    header_.max_zoom = base[101];
    header_.min_lon_e7 = readLE32S(base + 102);
    header_.min_lat_e7 = readLE32S(base + 106);
    header_.max_lon_e7 = readLE32S(base + 110);
    header_.max_lat_e7 = readLE32S(base + 114);
    header_.center_zoom = base[118];
    header_.center_lon_e7 = readLE32S(base + 119);
    header_.center_lat_e7 = readLE32S(base + 123);

    if (header_.root_dir_offset + header_.root_dir_length > file_.size()) {
        close();
        return false;
    }
    if (!decodeDirectory(base + header_.root_dir_offset,
                         static_cast<size_t>(header_.root_dir_length),
                         header_.internal_compression,
                         root_entries_)) {
        close();
        return false;
    }
    return true;
}

void PMTilesReader::close() noexcept {
    {
        std::lock_guard<std::mutex> lk(leaf_mutex_);
        leaf_cache_.clear();
    }
    root_entries_.clear();
    header_ = PMTilesHeader{};
    file_.close();
}

std::vector<uint8_t> PMTilesReader::getTile(int z, int x, int y) const {
    if (!file_.isOpen() || z < header_.min_zoom || z > header_.max_zoom || x < 0 || y < 0) {
        return {};
    }
    const uint64_t tid = zxyToTileId(z, static_cast<uint32_t>(x), static_cast<uint32_t>(y));
    PMTilesDirEntry cur_entry{};
    bool has_entry = false;
    if (const PMTilesDirEntry* found = findEntry(root_entries_, tid)) {
        cur_entry = *found;
        has_entry = true;
    }
    if (!has_entry) return {};

    // Follow up to 3 leaf directory levels (PMTiles v3 max depth).
    // Always copy PMTilesDirEntry by value while holding leaf_mutex_ so concurrent
    // leaf_cache_.clear() evictions can never invalidate a pointer held by another thread.
    int depth = 0;
    while (has_entry && cur_entry.run_length == 0 && depth++ < 3) {
        const uint64_t leaf_abs_off = header_.leaf_dirs_offset + cur_entry.offset;
        const uint32_t leaf_len = cur_entry.length;
        if (leaf_abs_off + leaf_len > file_.size()) return {};

        {
            std::lock_guard<std::mutex> lk(leaf_mutex_);
            auto it = leaf_cache_.find(leaf_abs_off);
            if (it != leaf_cache_.end()) {
                if (const PMTilesDirEntry* found = findEntry(it->second, tid)) {
                    cur_entry = *found;
                    has_entry = true;
                } else {
                    has_entry = false;
                }
                continue;
            }
        }

        std::vector<PMTilesDirEntry> decoded;
        if (!decodeDirectory(file_.data() + leaf_abs_off, leaf_len, header_.internal_compression, decoded)) {
            return {};
        }
        {
            std::lock_guard<std::mutex> lk(leaf_mutex_);
            if (leaf_cache_.size() > 256) leaf_cache_.clear();
            auto [ins_it, _] = leaf_cache_.emplace(leaf_abs_off, std::move(decoded));
            if (const PMTilesDirEntry* found = findEntry(ins_it->second, tid)) {
                cur_entry = *found;
                has_entry = true;
            } else {
                has_entry = false;
            }
        }
    }

    if (!has_entry || cur_entry.run_length == 0 || cur_entry.length == 0) return {};
    const uint64_t tile_abs_off = header_.tile_data_offset + cur_entry.offset;
    if (tile_abs_off + cur_entry.length > file_.size()) return {};

    const uint8_t* ptr = file_.data() + tile_abs_off;
    if (header_.tile_compression == 2) {
        std::vector<uint8_t> out;
        if (gunzipBytes(ptr, cur_entry.length, out)) return out;
        return {};
    }
    return std::vector<uint8_t>(ptr, ptr + cur_entry.length);
}

} // namespace shiori
