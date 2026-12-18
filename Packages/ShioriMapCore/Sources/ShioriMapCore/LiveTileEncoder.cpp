#include "ShioriMapCore/LiveTileEncoder.hpp"
#include "ShioriMapCore/SnetRoadGraph.hpp"
#include "ShioriMapCore/SqliteAlertEngine.hpp"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <ctime>
#include <map>
#include <string>
#include <unordered_map>

namespace shiori {

namespace {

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

struct MvtVal {
    enum class Kind : uint8_t { String, Int } kind = Kind::String;
    std::string s;
    int64_t i = 0;
    bool operator<(const MvtVal& o) const {
        if (kind != o.kind) return kind < o.kind;
        return (kind == Kind::String) ? (s < o.s) : (i < o.i);
    }
};

class MiniMvtLayer {
public:
    MiniMvtLayer(std::string name, uint32_t extent) : name_(std::move(name)), extent_(extent) {}
    bool empty() const noexcept { return features_.empty(); }

    uint32_t internKey(const std::string& k) {
        auto it = key_idx_.find(k);
        if (it != key_idx_.end()) return it->second;
        const uint32_t id = static_cast<uint32_t>(keys_.size());
        keys_.push_back(k);
        key_idx_.emplace(k, id);
        return id;
    }
    uint32_t internStr(const std::string& s) { return internVal({MvtVal::Kind::String, s, 0}); }
    uint32_t internInt(int64_t n) { return internVal({MvtVal::Kind::Int, {}, n}); }

    void addPoint(int32_t px, int32_t py, const std::vector<uint32_t>& tags) {
        std::vector<uint32_t> geom = {1u | (1u << 3), zigZag32(px), zigZag32(py)};
        emit(1, geom, tags);
    }

    void addClippedLine(const std::vector<std::pair<int32_t, int32_t>>& pts,
                        int32_t cmin, int32_t cmax,
                        const std::vector<uint32_t>& tags) {
        if (pts.size() < 2) return;
        const double xmin = cmin, xmax = cmax, ymin = cmin, ymax = cmax;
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
                    std::clamp<int32_t>(static_cast<int32_t>(std::llround(x0)), cmin, cmax),
                    std::clamp<int32_t>(static_cast<int32_t>(std::llround(y0)), cmin, cmax)};
                const std::pair<int32_t, int32_t> p1{
                    std::clamp<int32_t>(static_cast<int32_t>(std::llround(x1)), cmin, cmax),
                    std::clamp<int32_t>(static_cast<int32_t>(std::llround(y1)), cmin, cmax)};
                if (p0 == p1) continue;
                if (!cur.empty() && cur.back() != p0) flush();
                if (cur.empty()) cur.push_back(p0);
                cur.push_back(p1);
            } else {
                flush();
            }
        }
        flush();
    }

    void appendTo(std::vector<uint8_t>& tile_buf) const {
        if (features_.empty()) return;
        std::vector<uint8_t> lb;
        lb.reserve(4096);
        writeVarint(lb, (15u << 3) | 0u); writeVarint(lb, 2u); // version = 2
        writeTagAndBytes(lb, 1, name_.data(), name_.size());
        for (const auto& f : features_) writeTagAndBytes(lb, 2, f.data(), f.size());
        for (const auto& k : keys_) writeTagAndBytes(lb, 3, k.data(), k.size());
        for (const auto& v : vals_) {
            std::vector<uint8_t> vb;
            if (v.kind == MvtVal::Kind::String) {
                writeTagAndBytes(vb, 1, v.s.data(), v.s.size());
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
        if (!tags.empty()) {
            std::vector<uint8_t> tb;
            for (uint32_t t : tags) writeVarint(tb, t);
            writeTagAndBytes(fb, 2, tb.data(), tb.size());
        }
        writeVarint(fb, (3u << 3) | 0u); writeVarint(fb, gtype);
        std::vector<uint8_t> gb;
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

} // namespace

std::vector<uint8_t> LiveTileEncoder::encodeLiveTile(
    int z, int tile_x, int tile_y,
    const SnetRoadGraph* graph,
    const SqliteAlertEngine* alerts,
    bool include_traffic,
    uint32_t extent,
    bool has_traffic_time,
    uint16_t traffic_mmdd,
    uint16_t traffic_hhmm,
    uint8_t traffic_wday_bit) {

    if (z < 11) return {};
    const Twd97Box bbox = GeoProjection::webMercatorTileToTwd97Box(z, tile_x, tile_y);
    const double pad_x = (bbox.max_x - bbox.min_x) * 0.12;
    const double pad_y = (bbox.max_y - bbox.min_y) * 0.12;
    const Twd97Box qbox{bbox.min_x - pad_x, bbox.min_y - pad_y, bbox.max_x + pad_x, bbox.max_y + pad_y};
    const int32_t cmin = -128;
    const int32_t cmax = static_cast<int32_t>(extent) + 128;

    MiniMvtLayer traffic_layer("traffic", extent);
    MiniMvtLayer section_layer("section_zones", extent);
    MiniMvtLayer cameras_layer("cameras", extent);

    // 1. Section speed corridors (z >= 11)
    if (alerts && alerts->isOpen()) {
        const uint32_t k_spd = section_layer.internKey("speed_limit");
        const uint32_t k_sid = section_layer.internKey("start_camera_id");
        for (const auto& corr : alerts->sectionCorridors()) {
            if (corr.max_x < qbox.min_x || corr.min_x > qbox.max_x ||
                corr.max_y < qbox.min_y || corr.min_y > qbox.max_y) continue;
            std::vector<std::pair<int32_t, int32_t>> pts;
            pts.reserve(corr.polyline.size());
            for (const auto& c : corr.polyline) {
                const Wgs84Coord ll = GeoProjection::twd97ToWgs84(c.x, c.y);
                int32_t px = 0, py = 0;
                GeoProjection::wgs84ToTileLocal(ll.lon, ll.lat, z, tile_x, tile_y, extent, px, py);
                pts.push_back({px, py});
            }
            if (pts.size() >= 2) {
                section_layer.addClippedLine(pts, cmin, cmax, {
                    k_spd, section_layer.internInt(corr.speed_limit_kmh),
                    k_sid, section_layer.internInt(corr.start_camera_id)
                });
            }
        }
    }

    // 2. Time-of-day offline traffic congestion segments (LOS >= 3 only, z >= 11)
    if (include_traffic && graph && graph->isOpen() && graph->trafficCorridorCount() > 0) {
        uint16_t eval_mmdd = traffic_mmdd, eval_hhmm = traffic_hhmm;
        uint8_t eval_wday = traffic_wday_bit;
        if (!has_traffic_time) {
            const std::time_t now_t = std::time(nullptr);
            std::tm ltm{};
#ifdef _WIN32
            localtime_s(&ltm, &now_t);
#else
            localtime_r(&now_t, &ltm);
#endif
            eval_mmdd = static_cast<uint16_t>((ltm.tm_mon + 1) * 100 + ltm.tm_mday);
            eval_hhmm = static_cast<uint16_t>(ltm.tm_hour * 100 + ltm.tm_min);
            eval_wday = static_cast<uint8_t>(1u << (ltm.tm_wday % 7));
        }

        // One feature per travel direction: geometry always runs in the direction of travel so the
        // style can offset each ribbon to its own (right-hand) side of the road.
        const uint32_t k_los = traffic_layer.internKey("los");
        const uint32_t k_rnk = traffic_layer.internKey("rank");
        const uint32_t k_spd = traffic_layer.internKey("speed");
        const uint32_t k_one = traffic_layer.internKey("oneway");
        const auto trf_links = graph->collectTrafficLinksInTwd97Box(qbox, z);
        for (uint32_t gl : trf_links) {
            const auto& cl = graph->link(gl);
            const bool two_way = cl.allowSE() && cl.allowES();
            std::vector<std::pair<int32_t, int32_t>> pts;
            for (int d = 0; d < 2; ++d) {
                const bool forward = (d == 0);
                if (forward ? !cl.allowSE() : !cl.allowES()) continue;
                const auto st = graph->queryOfflineTraffic(gl, forward, eval_mmdd, eval_hhmm, eval_wday);
                if (st.los < 3u) continue;
                if (pts.empty()) {
                    const auto poly = graph->linkPolyline(gl);
                    if (poly.size() < 2) break;
                    pts.reserve(poly.size());
                    for (const auto& c : poly) {
                        const Wgs84Coord ll = GeoProjection::twd97ToWgs84(c.x, c.y);
                        int32_t px = 0, py = 0;
                        GeoProjection::wgs84ToTileLocal(ll.lon, ll.lat, z, tile_x, tile_y, extent, px, py);
                        pts.push_back({px, py});
                    }
                }
                std::vector<std::pair<int32_t, int32_t>> dir_pts = pts;
                if (!forward) std::reverse(dir_pts.begin(), dir_pts.end());
                traffic_layer.addClippedLine(dir_pts, cmin, cmax, {
                    k_los, traffic_layer.internInt(st.los),
                    k_rnk, traffic_layer.internInt(cl.frc),
                    k_spd, traffic_layer.internInt(st.speed_kmh),
                    k_one, traffic_layer.internInt(two_way ? 0 : 1)
                });
            }
        }
    }

    // 3. Speed Cameras & AI Tech Enforcement symbols (z >= 15)
    if (z >= 15 && alerts && alerts->isOpen()) {
        const uint32_t k_type = cameras_layer.internKey("camera_type");
        const uint32_t k_spd = cameras_layer.internKey("speed_limit");
        const uint32_t k_lbl = cameras_layer.internKey("label");
        const uint32_t k_id = cameras_layer.internKey("camera_id");
        const uint32_t k_ext = cameras_layer.internKey("section_length");
        const uint32_t k_road = cameras_layer.internKey("road_name");

        const auto cams = alerts->collectCamerasInTwd97Box(bbox);
        std::unordered_map<int64_t, uint8_t> dedup;
        for (const auto& cam : cams) {
            int32_t px = 0, py = 0;
            GeoProjection::wgs84ToTileLocal(cam.wgs84.lon, cam.wgs84.lat, z, tile_x, tile_y, extent, px, py);
            if (px < 0 || px > static_cast<int32_t>(extent) || py < 0 || py > static_cast<int32_t>(extent)) continue;

            const int64_t skey = (static_cast<int64_t>(static_cast<int32_t>(cam.x) / 16) << 32) |
                                 static_cast<uint32_t>(static_cast<int32_t>(cam.y) / 16);
            if (dedup.count(skey) > 0 && !cam.isSection()) continue;
            dedup[skey] = static_cast<uint8_t>(cam.camera_type);

            std::string lbl;
            switch (cam.camera_type) {
                case CameraType::SectionStart:
                    lbl = cam.speed_limit_kmh > 0 ? ("區間" + std::to_string(cam.speed_limit_kmh)) : "區間起點";
                    break;
                case CameraType::SectionEnd:
                    lbl = "區間終";
                    break;
                case CameraType::AiEnforcement:
                    if (cam.enforcement_tag_count == 1) {
                        switch (cam.enforcement_tags) {
                            case kTagPedestrianYield: lbl = "未禮讓行人"; break;
                            case kTagRedLight: lbl = "闖紅燈"; break;
                            case kTagDoubleWhiteLine: lbl = "跨雙白線"; break;
                            case kTagImproperTurn: lbl = "違規轉彎"; break;
                            case kTagScooterTwoStage: lbl = "兩段左轉"; break;
                            case kTagScooterBox: lbl = "佔停等區"; break;
                            case kTagBoxJunction: lbl = "路口淨空"; break;
                            case kTagIllegalUturn: lbl = "違規迴轉"; break;
                            case kTagNoise: lbl = "噪音取締"; break;
                            case kTagDoubleYellowLine: lbl = "跨雙黃線"; break;
                            case kTagChannelization: lbl = "跨槽化線"; break;
                            case kTagSignViolation: lbl = "違反標誌"; break;
                            default: lbl = "科技執法"; break;
                        }
                    } else {
                        lbl = "科技執法";
                    }
                    break;
                case CameraType::RedLightSpeed:
                    lbl = cam.speed_limit_kmh > 0 ? std::to_string(cam.speed_limit_kmh) : "闖紅燈";
                    break;
                case CameraType::RedLight:
                    lbl = "闖紅燈";
                    break;
                case CameraType::MobileSpeed:
                    lbl = cam.speed_limit_kmh > 0 ? std::to_string(cam.speed_limit_kmh) : "流動測速";
                    break;
                case CameraType::FixedSpeed:
                default:
                    lbl = cam.speed_limit_kmh > 0 ? std::to_string(cam.speed_limit_kmh) : "固定測速";
                    break;
            }

            cameras_layer.addPoint(px, py, {
                k_type, cameras_layer.internStr(std::string(cameraTypeKey(cam.camera_type))),
                k_spd, cameras_layer.internInt(cam.speed_limit_kmh),
                k_lbl, cameras_layer.internStr(lbl),
                k_id, cameras_layer.internInt(cam.camera_id),
                k_ext, cameras_layer.internInt(cam.section_length_m),
                k_road, cameras_layer.internStr(cam.road_name)
            });
        }
    }

    std::vector<uint8_t> out;
    out.reserve(4096);
    section_layer.appendTo(out);
    traffic_layer.appendTo(out);
    cameras_layer.appendTo(out);
    return out;
}

} // namespace shiori
