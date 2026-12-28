#include "builder_common.hpp"
#include "ShioriMapCore/PMTilesReader.hpp"
#include "ShioriMapCore/ZlibCompat.hpp"
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <map>
#include <string>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace shiori_builder {

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr int kMinZoom = 5;
constexpr int kMaxZoom = 15;
constexpr uint32_t kMvtExtent = 4096;
constexpr int32_t kClipMin = -64;
constexpr int32_t kClipMax = 4160;
// Fixed-point Web Mercator precision at z=15 * 4096 = 2^27 (0.298m per unit, exact 1:1 with z15 MVT pixels!)
constexpr int kMercShift = 27;
constexpr double kMercScale = static_cast<double>(1u << kMercShift);

struct MercPt {
    int32_t x = 0;
    int32_t y = 0;
};

inline MercPt wgs84ToMerc27(double lon, double lat) noexcept {
    const double clat = std::clamp(lat, -85.05112878, 85.05112878);
    const double nx = (lon + 180.0) / 360.0;
    const double lat_rad = clat * kPi / 180.0;
    const double ny = (1.0 - std::log(std::tan(lat_rad) + 1.0 / std::cos(lat_rad)) / kPi) * 0.5;
    return {
        static_cast<int32_t>(std::llround(std::clamp(nx, 0.0, 1.0) * kMercScale)),
        static_cast<int32_t>(std::llround(std::clamp(ny, 0.0, 1.0) * kMercScale))
    };
}

inline uint64_t packTileKey(uint32_t tx, uint32_t ty) noexcept {
    return (static_cast<uint64_t>(tx) << 32) | static_cast<uint64_t>(ty);
}

inline void writeVarint(std::vector<uint8_t>& buf, uint64_t val) {
    while (val >= 0x80u) {
        buf.push_back(static_cast<uint8_t>((val & 0x7Fu) | 0x80u));
        val >>= 7;
    }
    buf.push_back(static_cast<uint8_t>(val));
}

inline uint32_t zigZag32(int32_t n) noexcept {
    return (static_cast<uint32_t>(n) << 1) ^ static_cast<uint32_t>(n >> 31);
}

inline void writeTagAndBytes(std::vector<uint8_t>& buf, uint32_t field_num, const void* data, size_t len) {
    writeVarint(buf, (static_cast<uint64_t>(field_num) << 3) | 2u);
    writeVarint(buf, len);
    const auto* bytes = static_cast<const uint8_t*>(data);
    buf.insert(buf.end(), bytes, bytes + len);
}

inline void writeLE64(uint8_t* dst, uint64_t v) noexcept { std::memcpy(dst, &v, 8); }
inline void writeLE32S(uint8_t* dst, int32_t v) noexcept { std::memcpy(dst, &v, 4); }

bool gzipBytes(const uint8_t* src, size_t len, std::vector<uint8_t>& out, int level = 6) {
    out.clear();
    if (!src || len == 0) return false;
    z_stream zs{};
    if (deflateInit2(&zs, level, Z_DEFLATED, 16 + MAX_WBITS, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
        return false;
    }
    zs.next_in = reinterpret_cast<const Bytef*>(src);
    zs.avail_in = static_cast<uInt>(len);
    uint8_t chunk[32768];
    int ret = Z_OK;
    while (ret == Z_OK) {
        zs.next_out = chunk;
        zs.avail_out = sizeof(chunk);
        ret = deflate(&zs, Z_FINISH);
        const size_t have = sizeof(chunk) - zs.avail_out;
        if (have > 0) out.insert(out.end(), chunk, chunk + have);
    }
    deflateEnd(&zs);
    return ret == Z_STREAM_END;
}

// ============================================================================
// Self-Contained MVT v2.1 Layer Builder (Cohen-Sutherland + Sutherland-Hodgman)
// ============================================================================
struct MvtVal {
    enum class Kind : uint8_t { String, Float, Int } kind = Kind::String;
    std::string s;
    float f = 0.0f;
    int64_t i = 0;
    bool operator<(const MvtVal& o) const {
        if (kind != o.kind) return kind < o.kind;
        if (kind == Kind::String) return s < o.s;
        if (kind == Kind::Float) return f < o.f;
        return i < o.i;
    }
};

class MvtLayer {
public:
    MvtLayer(std::string name, uint32_t extent = kMvtExtent) : name_(std::move(name)), extent_(extent) {}
    bool empty() const noexcept { return features_.empty(); }

    uint32_t internKey(const std::string& k) {
        auto it = key_idx_.find(k);
        if (it != key_idx_.end()) return it->second;
        const uint32_t id = static_cast<uint32_t>(keys_.size());
        keys_.push_back(k);
        key_idx_.emplace(k, id);
        return id;
    }
    uint32_t internStr(const std::string& s) { return internVal({MvtVal::Kind::String, s, 0.0f, 0}); }
    uint32_t internFloat(float v) {
        const float r = std::round(v * 10.0f) / 10.0f;
        return internVal({MvtVal::Kind::Float, {}, r, 0});
    }
    uint32_t internInt(int64_t n) { return internVal({MvtVal::Kind::Int, {}, 0.0f, n}); }

    void addPoint(int32_t px, int32_t py, const std::vector<uint32_t>& tags) {
        std::vector<uint32_t> geom = {1u | (1u << 3), zigZag32(px), zigZag32(py)};
        emit(1, geom, tags);
    }

    void addClippedLine(const std::vector<std::pair<int32_t, int32_t>>& pts,
                        const std::vector<uint32_t>& tags) {
        if (pts.size() < 2) return;
        const double xmin = kClipMin, xmax = kClipMax, ymin = kClipMin, ymax = kClipMax;
        auto outcode = [&](double x, double y) noexcept -> uint8_t {
            uint8_t c = 0;
            if (x < xmin) c |= 1u; else if (x > xmax) c |= 2u;
            if (y < ymin) c |= 4u; else if (y > ymax) c |= 8u;
            return c;
        };
        std::vector<std::pair<int32_t, int32_t>> cur;
        auto flush = [&]() {
            if (cur.size() < 2) { cur.clear(); return; }
            std::vector<uint32_t> geom;
            geom.reserve(2 + cur.size() * 2);
            geom.push_back(1u | (1u << 3));
            geom.push_back(zigZag32(cur[0].first));
            geom.push_back(zigZag32(cur[0].second));
            geom.push_back(2u | (static_cast<uint32_t>(cur.size() - 1) << 3));
            int32_t cx = cur[0].first, cy = cur[0].second;
            for (size_t i = 1; i < cur.size(); ++i) {
                geom.push_back(zigZag32(cur[i].first - cx));
                geom.push_back(zigZag32(cur[i].second - cy));
                cx = cur[i].first; cy = cur[i].second;
            }
            emit(2, geom, tags);
            cur.clear();
        };

        for (size_t i = 0; i + 1 < pts.size(); ++i) {
            double x0 = pts[i].first, y0 = pts[i].second;
            double x1 = pts[i + 1].first, y1 = pts[i + 1].second;
            uint8_t c0 = outcode(x0, y0), c1 = outcode(x1, y1);
            bool accept = false;
            while (true) {
                if ((c0 | c1) == 0u) { accept = true; break; }
                if ((c0 & c1) != 0u) break;
                const uint8_t co = c0 ? c0 : c1;
                double x = 0, y = 0;
                if (co & 8u) { x = x0 + (x1 - x0) * (ymax - y0) / (y1 - y0); y = ymax; }
                else if (co & 4u) { x = x0 + (x1 - x0) * (ymin - y0) / (y1 - y0); y = ymin; }
                else if (co & 2u) { y = y0 + (y1 - y0) * (xmax - x0) / (x1 - x0); x = xmax; }
                else { y = y0 + (y1 - y0) * (xmin - x0) / (x1 - x0); x = xmin; }
                if (co == c0) { x0 = x; y0 = y; c0 = outcode(x0, y0); }
                else { x1 = x; y1 = y; c1 = outcode(x1, y1); }
            }
            if (accept) {
                const std::pair<int32_t, int32_t> p0{
                    std::clamp<int32_t>(static_cast<int32_t>(std::llround(x0)), kClipMin, kClipMax),
                    std::clamp<int32_t>(static_cast<int32_t>(std::llround(y0)), kClipMin, kClipMax)};
                const std::pair<int32_t, int32_t> p1{
                    std::clamp<int32_t>(static_cast<int32_t>(std::llround(x1)), kClipMin, kClipMax),
                    std::clamp<int32_t>(static_cast<int32_t>(std::llround(y1)), kClipMin, kClipMax)};
                if (p0 == p1) continue;
                if (!cur.empty() && cur.back() != p0) flush();
                if (cur.empty()) cur.push_back(p0);
                cur.push_back(p1);
            } else if (!cur.empty()) {
                flush();
            }
        }
        flush();
    }

    static std::vector<std::pair<int32_t, int32_t>> clipPolygonRing(
        const std::vector<std::pair<int32_t, int32_t>>& poly) {
        if (poly.size() < 3) return {};
        struct DPt { double x; double y; };
        std::vector<DPt> cur;
        cur.reserve(poly.size() + 4);
        for (const auto& p : poly) cur.push_back({static_cast<double>(p.first), static_cast<double>(p.second)});

        auto clipEdge = [](const std::vector<DPt>& in, int edge, double bound) -> std::vector<DPt> {
            std::vector<DPt> res;
            if (in.empty()) return res;
            res.reserve(in.size() + 2);
            auto inside = [&](const DPt& p) noexcept -> bool {
                if (edge == 0) return p.x >= bound;
                if (edge == 1) return p.x <= bound;
                if (edge == 2) return p.y >= bound;
                return p.y <= bound;
            };
            auto intersect = [&](const DPt& s, const DPt& e) noexcept -> DPt {
                if (edge == 0 || edge == 1) {
                    const double dx = e.x - s.x;
                    const double t = (std::abs(dx) > 1e-9) ? ((bound - s.x) / dx) : 0.0;
                    return {bound, s.y + t * (e.y - s.y)};
                }
                const double dy = e.y - s.y;
                const double t = (std::abs(dy) > 1e-9) ? ((bound - s.y) / dy) : 0.0;
                return {s.x + t * (e.x - s.x), bound};
            };
            DPt s = in.back();
            bool s_in = inside(s);
            for (const DPt& e : in) {
                const bool e_in = inside(e);
                if (e_in) {
                    if (!s_in) res.push_back(intersect(s, e));
                    res.push_back(e);
                } else if (s_in) {
                    res.push_back(intersect(s, e));
                }
                s = e;
                s_in = e_in;
            }
            return res;
        };

        cur = clipEdge(cur, 0, kClipMin); if (cur.size() < 3) return {};
        cur = clipEdge(cur, 1, kClipMax); if (cur.size() < 3) return {};
        cur = clipEdge(cur, 2, kClipMin); if (cur.size() < 3) return {};
        cur = clipEdge(cur, 3, kClipMax); if (cur.size() < 3) return {};

        std::vector<std::pair<int32_t, int32_t>> out;
        out.reserve(cur.size());
        for (const auto& dp : cur) {
            const std::pair<int32_t, int32_t> ip{
                std::clamp<int32_t>(static_cast<int32_t>(std::llround(dp.x)), kClipMin, kClipMax),
                std::clamp<int32_t>(static_cast<int32_t>(std::llround(dp.y)), kClipMin, kClipMax)};
            if (out.empty() || out.back() != ip) out.push_back(ip);
        }
        if (out.size() >= 2 && out.front() == out.back()) out.pop_back();
        return (out.size() >= 3) ? out : std::vector<std::pair<int32_t, int32_t>>{};
    }

    static int64_t signedRingArea2(const std::vector<std::pair<int32_t, int32_t>>& ring) noexcept {
        int64_t a2 = 0;
        for (size_t i = 0; i < ring.size(); ++i) {
            const auto& p0 = ring[i];
            const auto& p1 = ring[(i + 1) % ring.size()];
            a2 += static_cast<int64_t>(p0.first) * p1.second - static_cast<int64_t>(p1.first) * p0.second;
        }
        return a2;
    }

    void addClippedPolygon(const std::vector<std::pair<int32_t, int32_t>>& ring,
                           const std::vector<uint32_t>& tags) {
        auto clipped = clipPolygonRing(ring);
        if (clipped.size() < 3) return;
        const int64_t a2 = signedRingArea2(clipped);
        if (a2 == 0) return;
        // MVT v2.1 Y-down coordinates: positive signed area == clockwise exterior ring
        if (a2 < 0) std::reverse(clipped.begin(), clipped.end());

        std::vector<uint32_t> geom;
        geom.reserve(3 + clipped.size() * 2);
        geom.push_back(1u | (1u << 3)); // MoveTo(1)
        geom.push_back(zigZag32(clipped[0].first));
        geom.push_back(zigZag32(clipped[0].second));
        geom.push_back(2u | (static_cast<uint32_t>(clipped.size() - 1) << 3)); // LineTo(N-1)
        int32_t cx = clipped[0].first, cy = clipped[0].second;
        for (size_t i = 1; i < clipped.size(); ++i) {
            geom.push_back(zigZag32(clipped[i].first - cx));
            geom.push_back(zigZag32(clipped[i].second - cy));
            cx = clipped[i].first; cy = clipped[i].second;
        }
        geom.push_back(7u | (1u << 3)); // ClosePath(1)
        emit(3, geom, tags);
    }

    void encodeIntoTile(std::vector<uint8_t>& tile_buf) const {
        if (features_.empty()) return;
        std::vector<uint8_t> lb;
        lb.reserve(features_.size() * 24 + 128);
        writeVarint(lb, (15u << 3) | 0u); writeVarint(lb, 2u);
        writeTagAndBytes(lb, 1, name_.data(), name_.size());
        for (const auto& f : features_) writeTagAndBytes(lb, 2, f.data(), f.size());
        for (const auto& k : keys_) writeTagAndBytes(lb, 3, k.data(), k.size());
        for (const auto& v : vals_) {
            std::vector<uint8_t> vb;
            if (v.kind == MvtVal::Kind::String) {
                writeTagAndBytes(vb, 1, v.s.data(), v.s.size());
            } else if (v.kind == MvtVal::Kind::Float) {
                writeVarint(vb, (2u << 3) | 5u);
                uint32_t bits = 0;
                std::memcpy(&bits, &v.f, 4);
                vb.push_back(static_cast<uint8_t>(bits & 0xFFu));
                vb.push_back(static_cast<uint8_t>((bits >> 8) & 0xFFu));
                vb.push_back(static_cast<uint8_t>((bits >> 16) & 0xFFu));
                vb.push_back(static_cast<uint8_t>((bits >> 24) & 0xFFu));
            } else {
                writeVarint(vb, (4u << 3) | 0u);
                writeVarint(vb, static_cast<uint64_t>(v.i));
            }
            writeTagAndBytes(lb, 4, vb.data(), vb.size());
        }
        writeVarint(lb, (5u << 3) | 0u); writeVarint(lb, extent_);
        writeTagAndBytes(tile_buf, 3, lb.data(), lb.size());
    }

private:
    uint32_t internVal(const MvtVal& v) {
        auto it = val_idx_.find(v);
        if (it != val_idx_.end()) return it->second;
        const uint32_t id = static_cast<uint32_t>(vals_.size());
        vals_.push_back(v);
        val_idx_.emplace(v, id);
        return id;
    }

    void emit(uint32_t gtype, const std::vector<uint32_t>& geom, const std::vector<uint32_t>& tags) {
        std::vector<uint8_t> fb;
        fb.reserve(geom.size() * 3 + tags.size() * 2 + 8);
        if (!tags.empty()) {
            std::vector<uint8_t> tb;
            for (uint32_t t : tags) writeVarint(tb, t);
            writeTagAndBytes(fb, 2, tb.data(), tb.size());
        }
        writeVarint(fb, (3u << 3) | 0u); writeVarint(fb, gtype);
        std::vector<uint8_t> gb;
        gb.reserve(geom.size() * 3);
        for (uint32_t g : geom) writeVarint(gb, g);
        writeTagAndBytes(fb, 4, gb.data(), gb.size());
        features_.push_back(std::move(fb));
    }

    std::string name_;
    uint32_t extent_;
    std::vector<std::string> keys_;
    std::unordered_map<std::string, uint32_t> key_idx_;
    std::vector<MvtVal> vals_;
    std::map<MvtVal, uint32_t> val_idx_;
    std::vector<std::vector<uint8_t>> features_;
};

// ============================================================================
// Compact In-Memory Feature Geometry Pools
// ============================================================================
struct CompactRoad {
    uint32_t pt_off = 0;
    uint16_t pt_cnt = 0;
    uint8_t rank = 8;
    uint8_t min_zoom = 14;
    int32_t min_x = 0, min_y = 0, max_x = 0, max_y = 0;
    uint32_t name_id = 0; // 0 = unnamed
    uint8_t oneway = 0;   // 0 = two-way / suppressed dual-carriageway, 1 = forward, 2 = backward
    uint8_t is_tunnel = 0;
};

struct CompactPoly {
    uint32_t pt_off = 0;
    uint32_t pt_cnt = 0;
    int32_t min_x = 0, min_y = 0, max_x = 0, max_y = 0;
    uint8_t class_id = 0;
    uint8_t draw_order = 1; // 0=town/border, 1=park/landuse, 2=water, 3=road_surface/tunnel
    uint8_t lod_level = 0;
    uint8_t min_zoom = 13;
    uint8_t max_zoom = 15;
};

struct CompactBoundary {
    uint32_t pt_off = 0;
    uint32_t pt_cnt = 0;
    bool is_town = false;
    int32_t min_x = 0, min_y = 0, max_x = 0, max_y = 0;
};

struct CompactBuilding {
    uint32_t pt_off = 0;
    uint16_t pt_cnt = 0;
    uint16_t height_dm = 100;     // top elevation in decimeters (e.g. 100 = 10.0m)
    uint16_t min_height_dm = 0;   // base elevation in decimeters (0 = ground, >0 = floating skybridge/elevated station)
    int32_t min_x = 0, min_y = 0, max_x = 0, max_y = 0;
};

struct ProducedTile {
    uint64_t tile_id = 0;
    std::vector<uint8_t> gz_bytes;
};

inline uint8_t mapRoadRank(int frc, bool is_ramp) noexcept {
    if (frc == 0 && !is_ramp) return 0; // National Freeway
    if (frc == 1 && !is_ramp) return 1; // Expressway / Viaduct
    if (is_ramp) return 2;              // Interchange / Ramp bridge
    if (frc == 2) return 3;             // Primary Provincial
    if (frc == 3) return 4;             // Arterial (忠孝/中山/羅斯福/重慶)
    if (frc == 4) return 5;             // Major / County Road
    if (frc == 5 || frc == 6) return 6; // Urban Main & Collector Boulevards (仁愛/信義/敦化/南京/市民/民生/和平/復興/松江/建國/新生)
    if (frc == 7) return 7;             // Local Street
    return 8;                           // Alley / Lane / Track
}

inline uint8_t minZoomForRank(uint8_t rank) noexcept {
    switch (rank) {
        case 0: return 5;
        case 1: return 5;
        case 2: return 9;
        case 3: return 8;
        case 4: return 9;
        case 5: return 10;
        case 6: return 10;
        case 7: return 12;
        default: return 13;
    }
}

// land_class (normalized master schema v2) -> draw order / zoom range.
// detail_level 'overview' polygons cover z5-z12, 'detail' polygons z11/13-z15.
std::string normalizePolyClass(const std::string& cls, uint8_t& out_order, uint8_t& out_minz, uint8_t& out_maxz, bool overview) {
    const bool is_water = (cls == "water_river" || cls == "water_lake");
    if (overview) {
        out_minz = 5;
        out_maxz = 12;
        if (cls == "admin_area") { out_order = 0; return cls; }
        out_order = is_water ? 2 : 1;
        return cls;
    }
    out_maxz = 15;
    if (cls == "urban_area") { out_order = 0; out_minz = 11; return cls; }
    if (is_water) { out_order = 2; out_minz = 11; return cls; }
    if (cls == "park" || cls == "greenery") { out_order = 1; out_minz = 11; return cls; }
    if (cls == "road_surface" || cls == "highway_surface" || cls == "tunnel_surface") {
        out_order = 3; out_minz = 13; return cls;
    }
    out_order = 1;
    out_minz = 13;
    return cls;
}

// PMTiles v3 directory serializer
struct DirEntryWrite {
    uint64_t tile_id = 0;
    uint64_t offset = 0;
    uint32_t length = 0;
    uint32_t run_length = 1;
};

std::vector<uint8_t> serializeAndGzipDirectory(const std::vector<DirEntryWrite>& entries) {
    std::vector<uint8_t> raw;
    raw.reserve(entries.size() * 8 + 16);
    writeVarint(raw, entries.size());
    uint64_t last_id = 0;
    for (const auto& e : entries) {
        writeVarint(raw, e.tile_id - last_id);
        last_id = e.tile_id;
    }
    for (const auto& e : entries) writeVarint(raw, e.run_length);
    for (const auto& e : entries) writeVarint(raw, e.length);
    for (size_t i = 0; i < entries.size(); ++i) {
        if (i > 0 && entries[i].offset == entries[i - 1].offset + entries[i - 1].length) {
            writeVarint(raw, 0);
        } else {
            writeVarint(raw, entries[i].offset + 1ULL);
        }
    }
    std::vector<uint8_t> gz;
    gzipBytes(raw.data(), raw.size(), gz, 6);
    return gz;
}

inline uint64_t fnv1a64(const uint8_t* p, size_t n) noexcept {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < n; ++i) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

inline int32_t mercToTilePx(int32_t m, uint32_t tile_coord, int z) noexcept {
    const int tile_shift = kMercShift - z;
    const int32_t origin = static_cast<int32_t>(tile_coord << tile_shift);
    const int px_shift = kMaxZoom - z; // 15 - z (0 at z=15!)
    if (px_shift == 0) return m - origin;
    return (m - origin) >> px_shift;
}

// Simplify pixel polyline at lower zooms (keeps first & last vertex intact)
void simplifyPixelLine(std::vector<std::pair<int32_t, int32_t>>& pts, int32_t min_manhattan) {
    if (pts.size() <= 2 || min_manhattan <= 0) return;
    std::vector<std::pair<int32_t, int32_t>> out;
    out.reserve(pts.size());
    out.push_back(pts.front());
    for (size_t i = 1; i + 1 < pts.size(); ++i) {
        const auto& prev = out.back();
        if (std::abs(pts[i].first - prev.first) + std::abs(pts[i].second - prev.second) >= min_manhattan) {
            out.push_back(pts[i]);
        }
    }
    if (out.back() != pts.back()) out.push_back(pts.back());
    pts.swap(out);
}

} // namespace

bool buildBasemapPMTiles(sqlite3* master_db, const std::filesystem::path& out_pmtiles, BuildStats& stats) {
    const auto t0 = std::chrono::steady_clock::now();
    std::printf("[ShioriMapBuilder] Compiling basemap.pmtiles (z%d-z%d, extent=%u)...\n", kMinZoom, kMaxZoom, kMvtExtent);

    // ------------------------------------------------------------------------
    // 1. Load road_links & traffic light points
    // ------------------------------------------------------------------------
    std::vector<MercPt> road_pts;
    road_pts.reserve(7'500'000);
    std::vector<CompactRoad> roads;
    roads.reserve(1'600'000);
    std::vector<std::pair<uint32_t, uint32_t>> road_endpoints;
    road_endpoints.reserve(1'600'000);
    std::vector<std::string> road_names = {""};
    std::unordered_map<std::string, uint32_t> name_intern;
    name_intern.reserve(120'000);

    std::unordered_map<int64_t, MercPt> traffic_lights; // node_id (>=0) or synthetic junction_group key (<0) -> MercPt
    traffic_lights.reserve(120'000);

    std::vector<shiori::Wgs84Coord> tmp_line;
    {
        sqlite3_stmt* st = nullptr;
        const char* sql =
            "SELECT from_node, to_node, name, road_class, road_form, oneway, is_ramp, is_tunnel, signal_fwd, signal_bwd, geom FROM road_links";
        if (sqlite3_prepare_v2(master_db, sql, -1, &st, nullptr) != SQLITE_OK) {
            std::fprintf(stderr, "[PMTiles] Failed preparing road_links query: %s\n", sqlite3_errmsg(master_db));
            return false;
        }
        while (sqlite3_step(st) == SQLITE_ROW) {
            const uint32_t u_node = static_cast<uint32_t>(sqlite3_column_int64(st, 0));
            const uint32_t v_node = static_cast<uint32_t>(sqlite3_column_int64(st, 1));
            const std::string name = colText(st, 2);
            const int frc = static_cast<int>(roadClassFromText(colText(st, 3)));
            const std::string form = colText(st, 4);
            const std::string oneway_str = colText(st, 5);
            const bool is_ramp = sqlite3_column_int(st, 6) != 0;
            const bool is_tunnel = sqlite3_column_int(st, 7) != 0;
            const bool tl_se = sqlite3_column_int(st, 8) != 0;
            const bool tl_es = sqlite3_column_int(st, 9) != 0;
            const auto* blob = static_cast<const uint8_t*>(sqlite3_column_blob(st, 10));
            const int blen = sqlite3_column_bytes(st, 10);
            if (!blob || blen < 16 || !decodeGpkgLineString(blob, static_cast<size_t>(blen), tmp_line) || tmp_line.size() < 2) {
                continue;
            }

            CompactRoad cr{};
            cr.pt_off = static_cast<uint32_t>(road_pts.size());
            cr.pt_cnt = static_cast<uint16_t>(std::min<size_t>(tmp_line.size(), 65535));
            cr.rank = mapRoadRank(frc, is_ramp);
            cr.min_zoom = minZoomForRank(cr.rank);
            cr.is_tunnel = is_tunnel ? 1u : 0u;
            // Eligible surface one-way streets (exclude tunnels, freeways, expressways, ramps, roundabouts, fast/slow lanes, connectors)
            if (!is_tunnel && cr.rank >= 3 && (oneway_str == "forward" || oneway_str == "backward") &&
                (form == "normal" || form == "divided_road" || form == "frontage_road" || form == "under_viaduct")) {
                cr.oneway = (oneway_str == "backward") ? 2u : 1u;
            }
            if (!name.empty()) {
                auto it = name_intern.find(name);
                if (it != name_intern.end()) {
                    cr.name_id = it->second;
                } else {
                    const uint32_t id = static_cast<uint32_t>(road_names.size());
                    road_names.push_back(name);
                    name_intern.emplace(name, id);
                    cr.name_id = id;
                }
            }

            int32_t minx = INT32_MAX, miny = INT32_MAX, maxx = INT32_MIN, maxy = INT32_MIN;
            for (size_t i = 0; i < cr.pt_cnt; ++i) {
                const MercPt mp = wgs84ToMerc27(tmp_line[i].lon, tmp_line[i].lat);
                road_pts.push_back(mp);
                minx = std::min(minx, mp.x); miny = std::min(miny, mp.y);
                maxx = std::max(maxx, mp.x); maxy = std::max(maxy, mp.y);
            }
            cr.min_x = minx; cr.min_y = miny; cr.max_x = maxx; cr.max_y = maxy;
            if (!is_tunnel) {
                if (tl_se) traffic_lights.emplace(static_cast<int64_t>(v_node), road_pts[cr.pt_off + cr.pt_cnt - 1]);
                if (tl_es) traffic_lights.emplace(static_cast<int64_t>(u_node), road_pts[cr.pt_off]);
            }
            roads.push_back(cr);
            road_endpoints.emplace_back(u_node, v_node);
        }
        sqlite3_finalize(st);
    }

    // Unify compound-junction traffic lights visually via junction_groups (gracefully skipped for legacy GPKGs without table)
    {
        sqlite3_stmt* jg_st = nullptr;
        const char* jg_sql = "SELECT node_ids, center_lon, center_lat, has_signal FROM junction_groups;";
        if (sqlite3_prepare_v2(master_db, jg_sql, -1, &jg_st, nullptr) == SQLITE_OK) {
            const size_t before_tl = traffic_lights.size();
            size_t jg_groups = 0;
            size_t jg_removed_nodes = 0;
            size_t jg_added_signals = 0;
            while (sqlite3_step(jg_st) == SQLITE_ROW) {
                ++jg_groups;
                const std::string nids_csv = colText(jg_st, 0);
                const char* p = nids_csv.c_str();
                while (*p) {
                    char* end = nullptr;
                    unsigned long nid = std::strtoul(p, &end, 10);
                    if (end == p) break;
                    jg_removed_nodes += traffic_lights.erase(static_cast<int64_t>(nid));
                    p = (*end == ',') ? (end + 1) : end;
                }
                if (sqlite3_column_int(jg_st, 3) != 0) {
                    const double clon = sqlite3_column_double(jg_st, 1);
                    const double clat = sqlite3_column_double(jg_st, 2);
                    const int64_t synth_key = -static_cast<int64_t>(jg_groups);
                    traffic_lights.emplace(synth_key, wgs84ToMerc27(clon, clat));
                    ++jg_added_signals;
                }
            }
            sqlite3_finalize(jg_st);
            std::printf("  [PMTiles] Junction groups unified: %zu groups, removed %zu raw signal nodes, added %zu unified signals (%zu -> %zu)\n",
                        jg_groups, jg_removed_nodes, jg_added_signals, before_tl, traffic_lights.size());
        } else {
            std::printf("  [PMTiles] INFO: junction_groups table not present (legacy GPKG); keeping %zu raw traffic lights\n",
                        traffic_lights.size());
        }
    }

    // Filter out dual-carriageway two-way arterials (e.g. Zhongxiao E Rd / Civic Blvd / Xibin Hwy) where an
    // opposing one-way carriageway runs closely parallel (< 38m same name, or < 24m unnamed), leaving genuine
    // surface one-way streets & alleys (e.g. Renai Rd, Xinyi Rd, Lishui St, one-way lanes/alleys)!
    {
        struct OnewayCand {
            uint32_t rid = 0;
            uint32_t name_id = 0;
            double mx = 0.0, my = 0.0; // WebMercator-27 pixel units (~0.27m/px at Taiwan lat 24N)
            double dx = 0.0, dy = 0.0;
        };
        constexpr double kPxPerMeter = 1.0 / 0.273; // ~3.66 px/m at lat 24 deg
        constexpr int32_t kCellPx = 200;          // ~55m grid cell
        std::vector<OnewayCand> cands;
        cands.reserve(100'000);
        std::unordered_map<int64_t, std::vector<uint32_t>> ow_grid;
        ow_grid.reserve(65'536);

        for (uint32_t rid = 0; rid < static_cast<uint32_t>(roads.size()); ++rid) {
            const auto& r = roads[rid];
            if (r.oneway == 0 || r.pt_cnt < 2) continue;
            const auto& p0 = road_pts[r.pt_off];
            const auto& p1 = road_pts[r.pt_off + r.pt_cnt - 1];
            double vx = static_cast<double>(p1.x - p0.x);
            double vy = static_cast<double>(p1.y - p0.y);
            if (r.oneway == 2) { vx = -vx; vy = -vy; }
            const double vlen = std::hypot(vx, vy);
            if (vlen < 12.0) { // Skip ultra-short (< 3.5m) stubs
                roads[rid].oneway = 0;
                continue;
            }
            const auto& pmid = road_pts[r.pt_off + r.pt_cnt / 2];
            const double mx = static_cast<double>(pmid.x);
            const double my = static_cast<double>(pmid.y);
            const uint32_t ci = static_cast<uint32_t>(cands.size());
            cands.push_back({rid, r.name_id, mx, my, vx / vlen, vy / vlen});
            const int32_t gx = static_cast<int32_t>(std::floor(mx / kCellPx));
            const int32_t gy = static_cast<int32_t>(std::floor(my / kCellPx));
            const int64_t gkey = (static_cast<int64_t>(gx) << 32) | static_cast<uint32_t>(gy);
            ow_grid[gkey].push_back(ci);
        }

        const double same_name_r2 = (38.0 * kPxPerMeter) * (38.0 * kPxPerMeter);
        const double unnamed_r2 = (24.0 * kPxPerMeter) * (24.0 * kPxPerMeter);
        size_t kept_ow = 0;
        for (const auto& c : cands) {
            const int32_t gx = static_cast<int32_t>(std::floor(c.mx / kCellPx));
            const int32_t gy = static_cast<int32_t>(std::floor(c.my / kCellPx));
            bool is_dual = false;
            for (int32_t ox = -1; ox <= 1 && !is_dual; ++ox) {
                for (int32_t oy = -1; oy <= 1 && !is_dual; ++oy) {
                    const int64_t gkey = (static_cast<int64_t>(gx + ox) << 32) | static_cast<uint32_t>(gy + oy);
                    auto it = ow_grid.find(gkey);
                    if (it == ow_grid.end()) continue;
                    for (uint32_t oi : it->second) {
                        const auto& o = cands[oi];
                        if (o.rid == c.rid) continue;
                        if (c.dx * o.dx + c.dy * o.dy > -0.55) continue; // Not opposite direction
                        const double dx = c.mx - o.mx, dy = c.my - o.my;
                        const double d2 = dx * dx + dy * dy;
                        if (c.name_id != 0 && c.name_id == o.name_id && d2 <= same_name_r2) {
                            is_dual = true;
                            break;
                        }
                        if (d2 <= unnamed_r2 && (c.name_id == 0 || o.name_id == 0)) {
                            is_dual = true;
                            break;
                        }
                    }
                }
            }
            if (is_dual) {
                roads[c.rid].oneway = 0;
            } else {
                ++kept_ow;
            }
        }
        std::printf("  [PMTiles] One-way surface street filter: %zu / %zu candidates kept\n", kept_ow, cands.size());
    }
    std::printf("  [PMTiles] Loaded %zu roads (%zu verts), %zu traffic lights\n",
                roads.size(), road_pts.size(), traffic_lights.size());

    // Stitch connected same-rank road links into continuous polylines for z5-z14 so short
    // links (10-30m) NEVER collapse independently into dotted gaps when zoomed out!
    // (z15 still renders per-link `roads` so per-link `oneway` arrows remain exact.)
    std::vector<MercPt> merged_pts;
    std::vector<CompactRoad> merged_roads;
    {
        const size_t n_roads = roads.size();
        std::unordered_map<uint32_t, std::vector<uint32_t>> node_inc;
        node_inc.reserve(n_roads);
        for (uint32_t rid = 0; rid < static_cast<uint32_t>(n_roads); ++rid) {
            const auto [u, v] = road_endpoints[rid];
            node_inc[u].push_back(rid);
            if (v != u) node_inc[v].push_back(rid);
        }

        std::vector<uint8_t> visited(n_roads, 0);
        merged_pts.reserve(road_pts.size());
        merged_roads.reserve(n_roads / 2);
        std::vector<MercPt> chain;
        chain.reserve(256);

        auto dirVec = [&](uint32_t rid, bool from_u) -> std::pair<double, double> {
            const auto& r = roads[rid];
            const MercPt& pa = from_u ? road_pts[r.pt_off] : road_pts[r.pt_off + r.pt_cnt - 1];
            const MercPt& pb = from_u ? road_pts[r.pt_off + 1] : road_pts[r.pt_off + r.pt_cnt - 2];
            double dx = static_cast<double>(pb.x - pa.x);
            double dy = static_cast<double>(pb.y - pa.y);
            const double l = std::hypot(dx, dy);
            return (l > 1e-3) ? std::make_pair(dx / l, dy / l) : std::make_pair(0.0, 0.0);
        };

        auto pickNext = [&](uint32_t node_id, uint8_t rank, uint8_t is_tunnel, uint32_t name_id,
                            double ref_dx, double ref_dy) -> std::pair<uint32_t, bool> {
            auto it = node_inc.find(node_id);
            if (it == node_inc.end()) return {UINT32_MAX, true};
            uint32_t best_id = UINT32_MAX;
            bool best_fwd = true;
            double best_score = -2.0;
            for (uint32_t cand : it->second) {
                if (visited[cand]) continue;
                const auto& cr = roads[cand];
                if (cr.rank != rank || cr.is_tunnel != is_tunnel) continue;
                const auto [cu, cv] = road_endpoints[cand];
                const bool fwd = (cu == node_id);
                if (!fwd && cv != node_id) continue;
                const auto [cdx, cdy] = dirVec(cand, fwd);
                const double dot = ref_dx * cdx + ref_dy * cdy;
                const bool same_name = (name_id != 0 && cr.name_id == name_id);
                const bool unnamed_bridge = (name_id == 0 || cr.name_id == 0);
                // Prefer exact same road name; allow smooth continuation (>= ~60 deg, dot > 0.25) across unnamed connectors
                if (!same_name && !unnamed_bridge && dot < 0.45) continue;
                if (dot < -0.25 && !same_name) continue;
                double score = dot + (same_name ? 2.0 : (unnamed_bridge ? 0.4 : 0.0));
                if (score > best_score) {
                    best_score = score;
                    best_id = cand;
                    best_fwd = fwd;
                }
            }
            return {best_id, best_fwd};
        };

        for (uint32_t start_rid = 0; start_rid < static_cast<uint32_t>(n_roads); ++start_rid) {
            if (visited[start_rid]) continue;
            visited[start_rid] = 1;
            const auto& sr = roads[start_rid];
            const uint8_t rank = sr.rank;
            const uint8_t is_tunnel = sr.is_tunnel;
            uint32_t chain_name = sr.name_id;

            chain.clear();
            for (uint16_t k = 0; k < sr.pt_cnt; ++k) chain.push_back(road_pts[sr.pt_off + k]);
            uint32_t head_node = road_endpoints[start_rid].first;
            uint32_t tail_node = road_endpoints[start_rid].second;

            // Extend forward from tail_node
            while (chain.size() < 220) {
                const MercPt& p1 = chain[chain.size() - 2];
                const MercPt& p2 = chain.back();
                double rdx = static_cast<double>(p2.x - p1.x), rdy = static_cast<double>(p2.y - p1.y);
                const double rl = std::hypot(rdx, rdy);
                if (rl > 1e-3) { rdx /= rl; rdy /= rl; }
                const auto [nxt, fwd] = pickNext(tail_node, rank, is_tunnel, chain_name, rdx, rdy);
                if (nxt == UINT32_MAX) break;
                visited[nxt] = 1;
                const auto& nr = roads[nxt];
                if (chain_name == 0 && nr.name_id != 0) chain_name = nr.name_id;
                if (fwd) {
                    for (uint16_t k = 1; k < nr.pt_cnt; ++k) chain.push_back(road_pts[nr.pt_off + k]);
                    tail_node = road_endpoints[nxt].second;
                } else {
                    for (int k = static_cast<int>(nr.pt_cnt) - 2; k >= 0; --k) chain.push_back(road_pts[nr.pt_off + k]);
                    tail_node = road_endpoints[nxt].first;
                }
                if (tail_node == head_node) break;
            }

            // Extend backward from head_node (reverse chain, extend tail, then keep)
            if (chain.size() < 220 && head_node != tail_node) {
                std::reverse(chain.begin(), chain.end());
                std::swap(head_node, tail_node);
                while (chain.size() < 220) {
                    const MercPt& p1 = chain[chain.size() - 2];
                    const MercPt& p2 = chain.back();
                    double rdx = static_cast<double>(p2.x - p1.x), rdy = static_cast<double>(p2.y - p1.y);
                    const double rl = std::hypot(rdx, rdy);
                    if (rl > 1e-3) { rdx /= rl; rdy /= rl; }
                    const auto [nxt, fwd] = pickNext(tail_node, rank, is_tunnel, chain_name, rdx, rdy);
                    if (nxt == UINT32_MAX) break;
                    visited[nxt] = 1;
                    const auto& nr = roads[nxt];
                    if (chain_name == 0 && nr.name_id != 0) chain_name = nr.name_id;
                    if (fwd) {
                        for (uint16_t k = 1; k < nr.pt_cnt; ++k) chain.push_back(road_pts[nr.pt_off + k]);
                        tail_node = road_endpoints[nxt].second;
                    } else {
                        for (int k = static_cast<int>(nr.pt_cnt) - 2; k >= 0; --k) chain.push_back(road_pts[nr.pt_off + k]);
                        tail_node = road_endpoints[nxt].first;
                    }
                    if (tail_node == head_node) break;
                }
            }

            CompactRoad mr{};
            mr.pt_off = static_cast<uint32_t>(merged_pts.size());
            mr.pt_cnt = static_cast<uint16_t>(std::min<size_t>(chain.size(), 65535));
            mr.rank = rank;
            mr.min_zoom = sr.min_zoom;
            mr.name_id = chain_name;
            mr.is_tunnel = is_tunnel;
            int32_t minx = INT32_MAX, miny = INT32_MAX, maxx = INT32_MIN, maxy = INT32_MIN;
            for (uint16_t k = 0; k < mr.pt_cnt; ++k) {
                const auto& mp = chain[k];
                merged_pts.push_back(mp);
                minx = std::min(minx, mp.x); miny = std::min(miny, mp.y);
                maxx = std::max(maxx, mp.x); maxy = std::max(maxy, mp.y);
            }
            mr.min_x = minx; mr.min_y = miny; mr.max_x = maxx; mr.max_y = maxy;
            merged_roads.push_back(mr);
        }
        road_endpoints.clear();
        road_endpoints.shrink_to_fit();
        std::printf("  [PMTiles] Merged z5-z14 road chains: %zu links -> %zu continuous polylines\n",
                    n_roads, merged_roads.size());
    }

    // ------------------------------------------------------------------------
    // 2. Load basemap_polygons & admin_polygons (boundaries)
    // ------------------------------------------------------------------------
    std::vector<MercPt> poly_pts;
    poly_pts.reserve(10'000'000);
    std::vector<CompactPoly> polys;
    polys.reserve(1'200'000);
    std::vector<std::string> poly_classes;
    std::unordered_map<std::string, uint8_t> poly_class_map;
    auto internPolyClass = [&](const std::string& cls) -> uint8_t {
        auto it = poly_class_map.find(cls);
        if (it != poly_class_map.end()) return it->second;
        const uint8_t id = static_cast<uint8_t>(poly_classes.size());
        poly_classes.push_back(cls);
        poly_class_map.emplace(cls, id);
        return id;
    };

    std::vector<std::vector<std::vector<shiori::Wgs84Coord>>> tmp_polys;
    {
        sqlite3_stmt* st = nullptr;
        if (sqlite3_prepare_v2(master_db, "SELECT land_class, detail_level, geom FROM basemap_polygons", -1, &st, nullptr) == SQLITE_OK) {
            while (sqlite3_step(st) == SQLITE_ROW) {
                const std::string raw_cls = colText(st, 0);
                const bool overview = colText(st, 1) == "overview";
                const int lod = overview ? 3 : 0;
                const auto* blob = static_cast<const uint8_t*>(sqlite3_column_blob(st, 2));
                const int blen = sqlite3_column_bytes(st, 2);
                if (!blob || blen < 24 || !decodeGpkgPolygons(blob, static_cast<size_t>(blen), tmp_polys)) continue;

                uint8_t order = 1, minz = 13, maxz = 15;
                const std::string norm_cls = normalizePolyClass(raw_cls, order, minz, maxz, overview);
                const uint8_t cls_id = internPolyClass(norm_cls);

                for (const auto& poly : tmp_polys) {
                    if (poly.empty() || poly[0].size() < 3) continue;
                    const auto& outer = poly[0];
                    CompactPoly cp{};
                    cp.pt_off = static_cast<uint32_t>(poly_pts.size());
                    cp.pt_cnt = static_cast<uint32_t>(outer.size());
                    cp.class_id = cls_id;
                    cp.draw_order = order;
                    cp.lod_level = static_cast<uint8_t>(lod);
                    cp.min_zoom = minz;
                    cp.max_zoom = maxz;
                    int32_t minx = INT32_MAX, miny = INT32_MAX, maxx = INT32_MIN, maxy = INT32_MIN;
                    for (const auto& c : outer) {
                        const MercPt mp = wgs84ToMerc27(c.lon, c.lat);
                        poly_pts.push_back(mp);
                        minx = std::min(minx, mp.x); miny = std::min(miny, mp.y);
                        maxx = std::max(maxx, mp.x); maxy = std::max(maxy, mp.y);
                    }
                    cp.min_x = minx; cp.min_y = miny; cp.max_x = maxx; cp.max_y = maxy;
                    polys.push_back(cp);
                }
            }
            sqlite3_finalize(st);
        }
    }

    // Administrative boundary polylines (admin_boundary_lines: county = 縣市界, town = 鄉鎮市區界).
    std::vector<MercPt> bnd_pts;
    std::vector<CompactBoundary> boundaries;
    {
        sqlite3_stmt* st = nullptr;
        if (sqlite3_prepare_v2(master_db, "SELECT boundary_level, geom FROM admin_boundary_lines", -1, &st, nullptr) == SQLITE_OK) {
            while (sqlite3_step(st) == SQLITE_ROW) {
                const bool is_town = colText(st, 0) == "town";
                const auto* blob = static_cast<const uint8_t*>(sqlite3_column_blob(st, 1));
                const int blen = sqlite3_column_bytes(st, 1);
                if (!blob || blen < 16 || !decodeGpkgLineString(blob, static_cast<size_t>(blen), tmp_line) || tmp_line.size() < 2) continue;
                CompactBoundary cb{};
                cb.pt_off = static_cast<uint32_t>(bnd_pts.size());
                cb.pt_cnt = static_cast<uint32_t>(tmp_line.size());
                cb.is_town = is_town;
                int32_t minx = INT32_MAX, miny = INT32_MAX, maxx = INT32_MIN, maxy = INT32_MIN;
                for (const auto& c : tmp_line) {
                    const MercPt mp = wgs84ToMerc27(c.lon, c.lat);
                    bnd_pts.push_back(mp);
                    minx = std::min(minx, mp.x); miny = std::min(miny, mp.y);
                    maxx = std::max(maxx, mp.x); maxy = std::max(maxy, mp.y);
                }
                cb.min_x = minx; cb.min_y = miny; cb.max_x = maxx; cb.max_y = maxy;
                boundaries.push_back(cb);
            }
            sqlite3_finalize(st);
        }
    }
    std::printf("  [PMTiles] Loaded %zu polygons (%zu verts), %zu admin boundaries\n",
                polys.size(), poly_pts.size(), boundaries.size());

    // ------------------------------------------------------------------------
    // 3. Multi-threaded tile generation zoom-by-zoom (z5 -> z15)
    // ------------------------------------------------------------------------
    const unsigned hw_threads = std::max(1u, std::min(12u, std::thread::hardware_concurrency()));
    std::vector<ProducedTile> all_tiles;
    all_tiles.reserve(45'000);

    // Buildings loaded only when entering z=15 to keep peak RAM low
    std::vector<MercPt> bld_pts;
    std::vector<CompactBuilding> buildings;

    for (int z = kMinZoom; z <= kMaxZoom; ++z) {
        const auto z_t0 = std::chrono::steady_clock::now();
        const int tile_shift = kMercShift - z;
        const int32_t pad_merc = (1 << (kMaxZoom - z)) * 64; // 64px MVT buffer in merc27 units
        const uint32_t max_tile = (1u << z) - 1u;

        auto toTileRange = [&](int32_t minv, int32_t maxv, uint32_t& t0_out, uint32_t& t1_out) noexcept {
            const int32_t lo = std::max<int32_t>(0, minv - pad_merc);
            const int32_t hi = std::min<int32_t>((1 << kMercShift) - 1, maxv + pad_merc);
            t0_out = std::min<uint32_t>(max_tile, static_cast<uint32_t>(lo >> tile_shift));
            t1_out = std::min<uint32_t>(max_tile, static_cast<uint32_t>(hi >> tile_shift));
        };

        struct TileBucket {
            std::vector<uint32_t> poly_ids;
            std::vector<uint32_t> bnd_ids;
            std::vector<uint32_t> road_ids;
            std::vector<MercPt> tl_pts;
            std::vector<uint32_t> bld_ids;
        };

        std::unordered_map<uint64_t, TileBucket> buckets;
        buckets.reserve(z == 15 ? 24000 : (z >= 13 ? 8000 : 1024));

        // Bin roads: use stitched continuous polylines for z <= 14 (zero gaps/dots), per-link at z == 15 (exact oneway)
        const auto& active_roads = (z <= 14) ? merged_roads : roads;
        const auto& active_road_pts = (z <= 14) ? merged_pts : road_pts;
        // MVT extent is 4096 per tile (16 MVT units = 1 CSS px on a 256px tile).
        // Drop isolated ultra-short surface-road stubs / intersection crossovers at low zoom so they never render as stray dots
        // when drawn with round line caps, while keeping freeways/expressways (rank <= 1) and all continuous boulevards intact.
        const int32_t surface_min_span_mvt = (z <= 10) ? 32 : (z == 11 ? 24 : (z == 12 ? 16 : (z == 13 ? 8 : 0)));
        const int32_t surface_min_span_merc = surface_min_span_mvt << (kMaxZoom - z);
        const int32_t hwy_min_span_merc = (z <= 11) ? (8 << (kMaxZoom - z)) : 0;
        for (uint32_t i = 0; i < active_roads.size(); ++i) {
            const auto& r = active_roads[i];
            if (z < r.min_zoom) continue;
            const int32_t min_span_merc = (r.rank <= 1) ? hwy_min_span_merc : surface_min_span_merc;
            if (min_span_merc > 0 && (r.max_x - r.min_x) + (r.max_y - r.min_y) < min_span_merc) continue;
            uint32_t tx0, tx1, ty0, ty1;
            toTileRange(r.min_x, r.max_x, tx0, tx1);
            toTileRange(r.min_y, r.max_y, ty0, ty1);
            for (uint32_t tx = tx0; tx <= tx1; ++tx) {
                for (uint32_t ty = ty0; ty <= ty1; ++ty) {
                    buckets[packTileKey(tx, ty)].road_ids.push_back(i);
                }
            }
        }

        // Bin polygons
        const int32_t min_poly_span_merc = (z <= 12) ? (2 << (kMaxZoom - z)) : ((z <= 14) ? (1 << (kMaxZoom - z)) : 0);
        for (uint32_t i = 0; i < polys.size(); ++i) {
            const auto& p = polys[i];
            if (z < p.min_zoom || z > p.max_zoom) continue;
            if (min_poly_span_merc > 0 && (p.max_x - p.min_x) < min_poly_span_merc && (p.max_y - p.min_y) < min_poly_span_merc) {
                continue;
            }
            uint32_t tx0, tx1, ty0, ty1;
            toTileRange(p.min_x, p.max_x, tx0, tx1);
            toTileRange(p.min_y, p.max_y, ty0, ty1);
            for (uint32_t tx = tx0; tx <= tx1; ++tx) {
                for (uint32_t ty = ty0; ty <= ty1; ++ty) {
                    buckets[packTileKey(tx, ty)].poly_ids.push_back(i);
                }
            }
        }

        // Bin boundaries (z >= 6)
        if (z >= 6) {
            for (uint32_t i = 0; i < boundaries.size(); ++i) {
                const auto& b = boundaries[i];
                if (b.is_town && z < 10) continue; // town lines only from z10; county lines from z6
                uint32_t tx0, tx1, ty0, ty1;
                toTileRange(b.min_x, b.max_x, tx0, tx1);
                toTileRange(b.min_y, b.max_y, ty0, ty1);
                for (uint32_t tx = tx0; tx <= tx1; ++tx) {
                    for (uint32_t ty = ty0; ty <= ty1; ++ty) {
                        buckets[packTileKey(tx, ty)].bnd_ids.push_back(i);
                    }
                }
            }
        }

        // At z == 15: load buildings & bin traffic lights + buildings
        if (z == 15) {
            for (const auto& [nid, mp] : traffic_lights) {
                const uint32_t tx = std::min(max_tile, static_cast<uint32_t>(mp.x >> tile_shift));
                const uint32_t ty = std::min(max_tile, static_cast<uint32_t>(mp.y >> tile_shift));
                buckets[packTileKey(tx, ty)].tl_pts.push_back(mp);
            }

            bld_pts.reserve(19'000'000);
            buildings.reserve(3'500'000);
            sqlite3_stmt* st = nullptr;
            bool has_min_h = (sqlite3_prepare_v2(master_db, "SELECT height_m, min_height_m, geom FROM basemap_buildings", -1, &st, nullptr) == SQLITE_OK);
            if (!has_min_h) {
                sqlite3_prepare_v2(master_db, "SELECT height_m, 0.0, geom FROM basemap_buildings", -1, &st, nullptr);
            }
            size_t elevated_blds = 0;
            if (st != nullptr) {
                while (sqlite3_step(st) == SQLITE_ROW) {
                    const float hm = std::max(4.0f, static_cast<float>(sqlite3_column_double(st, 0)));
                    const float raw_min_hm = std::max(0.0f, static_cast<float>(sqlite3_column_double(st, 1)));
                    const auto* blob = static_cast<const uint8_t*>(sqlite3_column_blob(st, 2));
                    const int blen = sqlite3_column_bytes(st, 2);
                    if (!blob || blen < 24 || !decodeGpkgPolygons(blob, static_cast<size_t>(blen), tmp_polys)) continue;
                    const uint16_t min_dm = static_cast<uint16_t>(std::clamp<int>(static_cast<int>(std::lround(raw_min_hm * 10.0f)), 0, 5800));
                    uint16_t h_dm = static_cast<uint16_t>(std::clamp<int>(static_cast<int>(std::lround(hm * 10.0f)), 40, 6000));
                    if (min_dm > 0 && h_dm < min_dm + 20) {
                        h_dm = static_cast<uint16_t>(std::min<int>(6000, static_cast<int>(min_dm) + 30));
                    }
                    for (const auto& poly : tmp_polys) {
                        if (poly.empty() || poly[0].size() < 3) continue;
                        const auto& outer = poly[0];
                        CompactBuilding cb{};
                        cb.pt_off = static_cast<uint32_t>(bld_pts.size());
                        cb.pt_cnt = static_cast<uint16_t>(std::min<size_t>(outer.size(), 65535));
                        cb.height_dm = h_dm;
                        cb.min_height_dm = min_dm;
                        if (min_dm > 0) ++elevated_blds;
                        int32_t minx = INT32_MAX, miny = INT32_MAX, maxx = INT32_MIN, maxy = INT32_MIN;
                        for (size_t k = 0; k < cb.pt_cnt; ++k) {
                            const MercPt mp = wgs84ToMerc27(outer[k].lon, outer[k].lat);
                            bld_pts.push_back(mp);
                            minx = std::min(minx, mp.x); miny = std::min(miny, mp.y);
                            maxx = std::max(maxx, mp.x); maxy = std::max(maxy, mp.y);
                        }
                        cb.min_x = minx; cb.min_y = miny; cb.max_x = maxx; cb.max_y = maxy;
                        const uint32_t bid = static_cast<uint32_t>(buildings.size());
                        buildings.push_back(cb);

                        uint32_t tx0, tx1, ty0, ty1;
                        toTileRange(minx, maxx, tx0, tx1);
                        toTileRange(miny, maxy, ty0, ty1);
                        for (uint32_t tx = tx0; tx <= tx1; ++tx) {
                            for (uint32_t ty = ty0; ty <= ty1; ++ty) {
                                buckets[packTileKey(tx, ty)].bld_ids.push_back(bid);
                            }
                        }
                    }
                }
                sqlite3_finalize(st);
            }
            std::printf("  [PMTiles] Loaded %zu 3D buildings (%zu verts, %zu floating min_height>0) for z15\n",
                        buildings.size(), bld_pts.size(), elevated_blds);
        }

        // Flatten bucket keys for lock-free parallel worker distribution
        std::vector<std::pair<uint64_t, const TileBucket*>> work_items;
        work_items.reserve(buckets.size());
        for (const auto& [k, b] : buckets) {
            work_items.emplace_back(k, &b);
        }

        std::vector<std::vector<ProducedTile>> thread_out(hw_threads);
        std::atomic<size_t> next_idx{0};
        const int32_t road_simp_px = (z <= 9) ? 3 : ((z <= 12) ? 2 : 0);
        const int32_t poly_simp_px = (z <= 10) ? 3 : ((z <= 12) ? 2 : 0);

        auto worker = [&](unsigned tid) {
            auto& local_tiles = thread_out[tid];
            local_tiles.reserve(work_items.size() / hw_threads + 16);
            std::vector<std::pair<int32_t, int32_t>> px_buf;
            std::vector<uint8_t> raw_mvt;
            std::vector<uint32_t> sorted_polys;

            while (true) {
                const size_t idx = next_idx.fetch_add(1, std::memory_order_relaxed);
                if (idx >= work_items.size()) break;

                const uint64_t key = work_items[idx].first;
                const uint32_t tx = static_cast<uint32_t>(key >> 32);
                const uint32_t ty = static_cast<uint32_t>(key & 0xFFFFFFFFULL);
                const TileBucket& tb = *work_items[idx].second;

                MvtLayer lyr_polys("polygons");
                MvtLayer lyr_bnds("boundaries");
                MvtLayer lyr_roads("roads");
                MvtLayer lyr_labels("road_labels");
                MvtLayer lyr_tl("traffic_lights");
                MvtLayer lyr_blds("buildings");

                // 1. Polygons (sorted by draw_order so rivers & road surfaces stay above town fill!)
                if (!tb.poly_ids.empty()) {
                    sorted_polys = tb.poly_ids;
                    std::sort(sorted_polys.begin(), sorted_polys.end(), [&](uint32_t a, uint32_t b) {
                        return polys[a].draw_order < polys[b].draw_order;
                    });
                    const uint32_t k_class = lyr_polys.internKey("class");
                    for (uint32_t pid : sorted_polys) {
                        const auto& p = polys[pid];
                        px_buf.clear();
                        px_buf.reserve(p.pt_cnt);
                        for (uint32_t i = 0; i < p.pt_cnt; ++i) {
                            const auto& mp = poly_pts[p.pt_off + i];
                            const std::pair<int32_t, int32_t> pt{mercToTilePx(mp.x, tx, z), mercToTilePx(mp.y, ty, z)};
                            if (px_buf.empty() ||
                                (poly_simp_px == 0 ? (px_buf.back() != pt)
                                                   : (std::abs(pt.first - px_buf.back().first) + std::abs(pt.second - px_buf.back().second) >= poly_simp_px))) {
                                px_buf.push_back(pt);
                            }
                        }
                        if (px_buf.size() >= 3) {
                            const uint32_t v_cls = lyr_polys.internStr(poly_classes[p.class_id]);
                            lyr_polys.addClippedPolygon(px_buf, {k_class, v_cls});
                        }
                    }
                }

                // 2. Admin boundaries
                if (!tb.bnd_ids.empty()) {
                    const uint32_t k_level = lyr_bnds.internKey("level");
                    for (uint32_t bid : tb.bnd_ids) {
                        const auto& b = boundaries[bid];
                        px_buf.clear();
                        px_buf.reserve(b.pt_cnt + 1);
                        for (uint32_t i = 0; i < b.pt_cnt; ++i) {
                            const auto& mp = bnd_pts[b.pt_off + i];
                            px_buf.emplace_back(mercToTilePx(mp.x, tx, z), mercToTilePx(mp.y, ty, z));
                        }
                        simplifyPixelLine(px_buf, z <= 10 ? 3 : (z <= 13 ? 2 : 0));
                        lyr_bnds.addClippedLine(px_buf, {k_level, lyr_bnds.internStr(b.is_town ? "town" : "county")});
                    }
                }

                // 3. Roads + Road Labels
                if (!tb.road_ids.empty()) {
                    const uint32_t k_rank = lyr_roads.internKey("rank");
                    const uint32_t k_oneway = (z >= 15) ? lyr_roads.internKey("oneway") : 0;
                    uint32_t k_tunnel = UINT32_MAX;
                    const uint32_t k_lname = (z >= 13) ? lyr_labels.internKey("name") : 0;
                    const uint32_t k_langle = (z >= 13) ? lyr_labels.internKey("angle_deg") : 0;
                    std::unordered_set<uint64_t> label_dedup;
                    std::vector<uint32_t> r_tags;
                    r_tags.reserve(6);

                    for (uint32_t rid : tb.road_ids) {
                        const auto& r = active_roads[rid];
                        px_buf.clear();
                        px_buf.reserve(r.pt_cnt);
                        for (uint16_t i = 0; i < r.pt_cnt; ++i) {
                            const auto& mp = active_road_pts[r.pt_off + i];
                            const std::pair<int32_t, int32_t> pt{mercToTilePx(mp.x, tx, z), mercToTilePx(mp.y, ty, z)};
                            if (px_buf.empty() || px_buf.back() != pt) px_buf.push_back(pt);
                        }
                        simplifyPixelLine(px_buf, road_simp_px);
                        if (px_buf.size() < 2) continue;

                        if (z >= 15 && r.oneway == 2) {
                            std::reverse(px_buf.begin(), px_buf.end());
                        }
                        const uint32_t v_rank = lyr_roads.internInt(r.rank);
                        r_tags.clear();
                        r_tags.push_back(k_rank);
                        r_tags.push_back(v_rank);
                        if (z >= 15 && r.oneway != 0) {
                            r_tags.push_back(k_oneway);
                            r_tags.push_back(lyr_roads.internInt(1));
                        }
                        if (r.is_tunnel != 0) {
                            if (k_tunnel == UINT32_MAX) k_tunnel = lyr_roads.internKey("tunnel");
                            r_tags.push_back(k_tunnel);
                            r_tags.push_back(lyr_roads.internInt(1));
                        }
                        lyr_roads.addClippedLine(px_buf, r_tags);

                        // Emit road label at z >= 13 for eligible road classes
                        if (z >= 13 && r.name_id != 0) {
                            const bool allow_lbl = (z >= 15) || (z == 14 && r.rank <= 7) || (z == 13 && r.rank <= 5);
                            if (allow_lbl) {
                                const size_t mid = px_buf.size() / 2;
                                const auto& p_mid = px_buf[mid];
                                if (p_mid.first >= 48 && p_mid.first <= 4048 && p_mid.second >= 48 && p_mid.second <= 4048) {
                                    const uint64_t cell = (static_cast<uint64_t>(r.name_id) << 16) |
                                                          (static_cast<uint64_t>(p_mid.first / 512) << 8) |
                                                          static_cast<uint64_t>(p_mid.second / 512);
                                    if (label_dedup.insert(cell).second) {
                                        const auto& pa = px_buf[mid > 0 ? mid - 1 : 0];
                                        const auto& pb = px_buf[mid + 1 < px_buf.size() ? mid + 1 : px_buf.size() - 1];
                                        double ang = std::atan2(static_cast<double>(pb.second - pa.second),
                                                                static_cast<double>(pb.first - pa.first)) * 180.0 / kPi;
                                        while (ang > 90.0) ang -= 180.0;
                                        while (ang < -90.0) ang += 180.0;
                                        lyr_labels.addPoint(p_mid.first, p_mid.second, {
                                            k_lname, lyr_labels.internStr(road_names[r.name_id]),
                                            k_langle, lyr_labels.internInt(static_cast<int64_t>(std::llround(ang)))
                                        });
                                    }
                                }
                            }
                        }
                    }
                }

                // 4. Traffic lights (z15)
                if (!tb.tl_pts.empty()) {
                    for (const auto& mp : tb.tl_pts) {
                        const int32_t px = mercToTilePx(mp.x, tx, z);
                        const int32_t py = mercToTilePx(mp.y, ty, z);
                        if (px >= 0 && px <= 4096 && py >= 0 && py <= 4096) {
                            lyr_tl.addPoint(px, py, {});
                        }
                    }
                }

                // 5. 3D Buildings (z15)
                if (!tb.bld_ids.empty()) {
                    const uint32_t k_height = lyr_blds.internKey("height");
                    uint32_t k_min_height = UINT32_MAX;
                    for (uint32_t bid : tb.bld_ids) {
                        const auto& b = buildings[bid];
                        px_buf.clear();
                        px_buf.reserve(b.pt_cnt);
                        for (uint16_t i = 0; i < b.pt_cnt; ++i) {
                            const auto& mp = bld_pts[b.pt_off + i];
                            const std::pair<int32_t, int32_t> pt{mercToTilePx(mp.x, tx, z), mercToTilePx(mp.y, ty, z)};
                            if (px_buf.empty() || px_buf.back() != pt) px_buf.push_back(pt);
                        }
                        if (px_buf.size() >= 3) {
                            const float hm = static_cast<float>(b.height_dm) * 0.1f;
                            if (b.min_height_dm > 0) {
                                if (k_min_height == UINT32_MAX) k_min_height = lyr_blds.internKey("min_height");
                                const float mhm = static_cast<float>(b.min_height_dm) * 0.1f;
                                lyr_blds.addClippedPolygon(px_buf, {k_height, lyr_blds.internFloat(hm), k_min_height, lyr_blds.internFloat(mhm)});
                            } else {
                                lyr_blds.addClippedPolygon(px_buf, {k_height, lyr_blds.internFloat(hm)});
                            }
                        }
                    }
                }

                raw_mvt.clear();
                lyr_polys.encodeIntoTile(raw_mvt);
                lyr_bnds.encodeIntoTile(raw_mvt);
                lyr_roads.encodeIntoTile(raw_mvt);
                lyr_blds.encodeIntoTile(raw_mvt);
                lyr_labels.encodeIntoTile(raw_mvt);
                lyr_tl.encodeIntoTile(raw_mvt);

                if (!raw_mvt.empty()) {
                    ProducedTile pt;
                    pt.tile_id = shiori::PMTilesReader::zxyToTileId(z, tx, ty);
                    if (gzipBytes(raw_mvt.data(), raw_mvt.size(), pt.gz_bytes, 6)) {
                        local_tiles.push_back(std::move(pt));
                    }
                }
            }
        };

        std::vector<std::thread> threads;
        threads.reserve(hw_threads);
        for (unsigned t = 0; t < hw_threads; ++t) threads.emplace_back(worker, t);
        for (auto& th : threads) th.join();

        size_t z_count = 0;
        for (auto& v : thread_out) {
            z_count += v.size();
            for (auto& pt : v) all_tiles.push_back(std::move(pt));
        }
        const double z_sec = std::chrono::duration<double>(std::chrono::steady_clock::now() - z_t0).count();
        std::printf("  [PMTiles] z=%2d -> %6zu tiles (%.2fs)\n", z, z_count, z_sec);

        if (z == 15) {
            bld_pts.clear(); bld_pts.shrink_to_fit();
            buildings.clear(); buildings.shrink_to_fit();
        }
    }

    // ------------------------------------------------------------------------
    // 4. Sort by Hilbert tile_id, deduplicate identical blobs, build PMTiles v3
    // ------------------------------------------------------------------------
    std::sort(all_tiles.begin(), all_tiles.end(), [](const ProducedTile& a, const ProducedTile& b) {
        return a.tile_id < b.tile_id;
    });

    // Deduplicate identical compressed tile blobs + RLE merge adjacent tile_ids
    struct BlobRef { uint64_t offset; uint32_t length; size_t sample_idx; };
    std::unordered_map<uint64_t, std::vector<BlobRef>> blob_dedup;
    blob_dedup.reserve(all_tiles.size());

    std::vector<DirEntryWrite> dir_entries;
    dir_entries.reserve(all_tiles.size());
    std::vector<size_t> unique_blob_indices;
    unique_blob_indices.reserve(all_tiles.size());
    uint64_t cur_tile_data_off = 0;

    for (size_t i = 0; i < all_tiles.size(); ++i) {
        const auto& t = all_tiles[i];
        const uint64_t h = fnv1a64(t.gz_bytes.data(), t.gz_bytes.size());
        uint64_t blob_off = 0;
        const uint32_t blob_len = static_cast<uint32_t>(t.gz_bytes.size());
        bool matched = false;
        auto& bucket = blob_dedup[h];
        for (const auto& cand : bucket) {
            if (cand.length == blob_len && all_tiles[cand.sample_idx].gz_bytes == t.gz_bytes) {
                blob_off = cand.offset;
                matched = true;
                break;
            }
        }
        if (!matched) {
            blob_off = cur_tile_data_off;
            cur_tile_data_off += blob_len;
            unique_blob_indices.push_back(i);
            bucket.push_back({blob_off, blob_len, i});
        }

        if (!dir_entries.empty()) {
            auto& prev = dir_entries.back();
            if (prev.tile_id + prev.run_length == t.tile_id &&
                prev.offset == blob_off && prev.length == blob_len) {
                prev.run_length++;
                continue;
            }
        }
        dir_entries.push_back({t.tile_id, blob_off, blob_len, 1});
    }

    // Build root directory (with automatic PMTiles v3 leaf splitting if root > 16 KB!)
    std::vector<uint8_t> root_dir_gz = serializeAndGzipDirectory(dir_entries);
    std::vector<uint8_t> leaf_dirs_blob;

    if (root_dir_gz.size() > 16384) {
        std::vector<DirEntryWrite> root_entries;
        constexpr size_t kLeafSize = 4096;
        for (size_t start = 0; start < dir_entries.size(); start += kLeafSize) {
            const size_t end = std::min(dir_entries.size(), start + kLeafSize);
            std::vector<DirEntryWrite> chunk(dir_entries.begin() + static_cast<ptrdiff_t>(start),
                                             dir_entries.begin() + static_cast<ptrdiff_t>(end));
            const std::vector<uint8_t> leaf_gz = serializeAndGzipDirectory(chunk);
            const uint64_t leaf_off = leaf_dirs_blob.size();
            leaf_dirs_blob.insert(leaf_dirs_blob.end(), leaf_gz.begin(), leaf_gz.end());
            root_entries.push_back({chunk.front().tile_id, leaf_off, static_cast<uint32_t>(leaf_gz.size()), 0});
        }
        root_dir_gz = serializeAndGzipDirectory(root_entries);
    }

    const std::string meta_json =
        R"({"name":"Shiori Taiwan Basemap","format":"pbf","type":"baselayer","minzoom":5,"maxzoom":15,)"
        R"("vector_layers":[{"id":"polygons","minzoom":5,"maxzoom":15},{"id":"boundaries","minzoom":6,"maxzoom":15},)"
        R"({"id":"roads","minzoom":5,"maxzoom":15},{"id":"buildings","minzoom":15,"maxzoom":15},)"
        R"({"id":"road_labels","minzoom":13,"maxzoom":15},{"id":"traffic_lights","minzoom":15,"maxzoom":15}]})";
    std::vector<uint8_t> meta_gz;
    gzipBytes(reinterpret_cast<const uint8_t*>(meta_json.data()), meta_json.size(), meta_gz, 6);

    const uint64_t root_off = 127ULL;
    const uint64_t meta_off = root_off + root_dir_gz.size();
    const uint64_t leaf_off = meta_off + meta_gz.size();
    const uint64_t tile_off = leaf_off + leaf_dirs_blob.size();

    uint8_t hdr[127]{};
    std::memcpy(hdr, "PMTiles", 7);
    hdr[7] = 3;
    writeLE64(hdr + 8, root_off);
    writeLE64(hdr + 16, root_dir_gz.size());
    writeLE64(hdr + 24, meta_off);
    writeLE64(hdr + 32, meta_gz.size());
    writeLE64(hdr + 40, leaf_off);
    writeLE64(hdr + 48, leaf_dirs_blob.size());
    writeLE64(hdr + 56, tile_off);
    writeLE64(hdr + 64, cur_tile_data_off);
    writeLE64(hdr + 72, all_tiles.size());
    writeLE64(hdr + 80, dir_entries.size());
    writeLE64(hdr + 88, unique_blob_indices.size());
    hdr[96] = 1; // clustered
    hdr[97] = 2; // internal gzip
    hdr[98] = 2; // tile gzip
    hdr[99] = 1; // MVT
    hdr[100] = static_cast<uint8_t>(kMinZoom);
    hdr[101] = static_cast<uint8_t>(kMaxZoom);
    writeLE32S(hdr + 102, 1180000000); // min_lon 118.0
    writeLE32S(hdr + 106, 218000000);  // min_lat 21.8
    writeLE32S(hdr + 110, 1222000000); // max_lon 122.2
    writeLE32S(hdr + 114, 264000000);  // max_lat 26.4
    hdr[118] = 12;
    writeLE32S(hdr + 119, 1215644680); // Taipei 101 center
    writeLE32S(hdr + 123, 250339640);

    std::ofstream ofs(out_pmtiles, std::ios::binary | std::ios::trunc);
    if (!ofs) {
        std::fprintf(stderr, "[PMTiles] Failed creating %s\n", out_pmtiles.string().c_str());
        return false;
    }
    ofs.write(reinterpret_cast<const char*>(hdr), sizeof(hdr));
    ofs.write(reinterpret_cast<const char*>(root_dir_gz.data()), static_cast<std::streamsize>(root_dir_gz.size()));
    ofs.write(reinterpret_cast<const char*>(meta_gz.data()), static_cast<std::streamsize>(meta_gz.size()));
    if (!leaf_dirs_blob.empty()) {
        ofs.write(reinterpret_cast<const char*>(leaf_dirs_blob.data()), static_cast<std::streamsize>(leaf_dirs_blob.size()));
    }
    for (size_t idx : unique_blob_indices) {
        const auto& b = all_tiles[idx].gz_bytes;
        ofs.write(reinterpret_cast<const char*>(b.data()), static_cast<std::streamsize>(b.size()));
    }
    ofs.close();

    stats.tiles = all_tiles.size();
    const double total_sec = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    const double mb = static_cast<double>(std::filesystem::file_size(out_pmtiles)) / (1024.0 * 1024.0);
    std::printf("[ShioriMapBuilder] Wrote %s (%.2f MB, %zu tiles, %zu unique blobs, root=%zuB, leaves=%zuB) in %.2fs\n",
                out_pmtiles.filename().string().c_str(), mb, all_tiles.size(), unique_blob_indices.size(),
                root_dir_gz.size(), leaf_dirs_blob.size(), total_sec);
    return true;
}

} // namespace shiori_builder
