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

    // 1. Section speed corridors (z >= 11) with smooth transparent endpoint fade-in / fade-out (`alpha` in 0..100)
    if (alerts && alerts->isOpen()) {
        const uint32_t k_spd = section_layer.internKey("speed_limit");
        const uint32_t k_sid = section_layer.internKey("start_camera_id");
        const uint32_t k_alpha = section_layer.internKey("alpha");
        const int kSecSteps = (z >= 14) ? 6 : 4;

        auto emitSectionSlice = [&](const std::vector<Twd97Coord>& poly, const std::vector<double>& cum,
                                    double d0, double d1, uint8_t spd, int32_t sid, int64_t alpha_pct) {
            if (d1 <= d0 + 0.5 || poly.size() < 2) return;
            std::vector<std::pair<int32_t, int32_t>> px_pts;
            px_pts.reserve(poly.size() + 2);
            auto pushTwd = [&](double tx, double ty) {
                const Wgs84Coord ll = GeoProjection::twd97ToWgs84(tx, ty);
                int32_t px = 0, py = 0;
                GeoProjection::wgs84ToTileLocal(ll.lon, ll.lat, z, tile_x, tile_y, extent, px, py);
                if (px_pts.empty() || px_pts.back().first != px || px_pts.back().second != py) {
                    px_pts.push_back({px, py});
                }
            };
            auto interpAt = [&](double target_d) {
                auto it = std::lower_bound(cum.begin(), cum.end(), target_d);
                size_t idx = static_cast<size_t>(it - cum.begin());
                if (idx == 0) { pushTwd(poly[0].x, poly[0].y); return; }
                if (idx >= poly.size()) { pushTwd(poly.back().x, poly.back().y); return; }
                const double seg = cum[idx] - cum[idx - 1];
                const double t = (seg > 1e-6) ? std::clamp((target_d - cum[idx - 1]) / seg, 0.0, 1.0) : 0.0;
                pushTwd(poly[idx - 1].x + (poly[idx].x - poly[idx - 1].x) * t,
                        poly[idx - 1].y + (poly[idx].y - poly[idx - 1].y) * t);
            };
            interpAt(d0);
            for (size_t i = 1; i + 1 < poly.size(); ++i) {
                if (cum[i] > d0 + 0.1 && cum[i] < d1 - 0.1) {
                    pushTwd(poly[i].x, poly[i].y);
                }
            }
            interpAt(d1);
            if (px_pts.size() < 2) return;
            section_layer.addClippedLine(px_pts, cmin, cmax, {
                k_spd, section_layer.internInt(spd),
                k_sid, section_layer.internInt(sid),
                k_alpha, section_layer.internInt(alpha_pct)
            });
        };

        for (const auto& corr : alerts->sectionCorridors()) {
            if (corr.max_x < qbox.min_x || corr.min_x > qbox.max_x ||
                corr.max_y < qbox.min_y || corr.min_y > qbox.max_y) continue;
            const auto& poly = corr.polyline;
            if (poly.size() < 2) continue;

            std::vector<double> cum(poly.size(), 0.0);
            for (size_t i = 1; i < poly.size(); ++i) {
                cum[i] = cum[i - 1] + std::hypot(poly[i].x - poly[i - 1].x, poly[i].y - poly[i - 1].y);
            }
            const double total_len = cum.back();
            if (total_len < 2.0) continue;

            const double fade_len = std::min(120.0, total_len * 0.22);
            if (fade_len > 3.0) {
                const double step = fade_len / static_cast<double>(kSecSteps);
                for (int s = 0; s < kSecSteps; ++s) {
                    const double t = (static_cast<double>(s) + 0.5) / static_cast<double>(kSecSteps);
                    const int64_t a = std::clamp<int64_t>(static_cast<int64_t>(std::llround(t * 100.0)), 8, 96);
                    emitSectionSlice(poly, cum, step * s, step * (s + 1), corr.speed_limit_kmh, corr.start_camera_id, a);
                }
                const double mid_end = total_len - fade_len;
                if (mid_end > fade_len + 1.0) {
                    emitSectionSlice(poly, cum, fade_len, mid_end, corr.speed_limit_kmh, corr.start_camera_id, 100);
                }
                for (int s = 0; s < kSecSteps; ++s) {
                    const double t = (static_cast<double>(s) + 0.5) / static_cast<double>(kSecSteps);
                    const int64_t a = std::clamp<int64_t>(static_cast<int64_t>(std::llround((1.0 - t) * 100.0)), 8, 96);
                    emitSectionSlice(poly, cum, mid_end + step * s, mid_end + step * (s + 1), corr.speed_limit_kmh, corr.start_camera_id, a);
                }
            } else {
                emitSectionSlice(poly, cum, 0.0, total_len, corr.speed_limit_kmh, corr.start_camera_id, 100);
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
        // Smooth color transitions at LOS changes and transparent fade-in/out at open endpoints
        // are emitted as abutting micro-segments (`los_x10` in 30..50, `alpha` in 0..100).
        const uint32_t k_los = traffic_layer.internKey("los");
        const uint32_t k_los10 = traffic_layer.internKey("los_x10");
        const uint32_t k_alpha = traffic_layer.internKey("alpha");
        const uint32_t k_rnk = traffic_layer.internKey("rank");
        const uint32_t k_spd = traffic_layer.internKey("speed");
        const uint32_t k_one = traffic_layer.internKey("oneway");

        auto adj_edges = graph->adjEdges();
        auto neighborTrafficLos = [&](uint32_t cur_gl, uint32_t node_id, bool incoming,
                                      double ref_dx, double ref_dy, uint32_t cur_name_off) -> uint8_t {
            if (node_id >= graph->nodeCount()) return 0u;
            const auto& nd = graph->node(node_id);
            double best_score = 0.25; // cos(angle) > 0.25 (~75 deg) = continuing corridor
            uint8_t best_los = 0u;
            for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                const auto& e = adj_edges[ei];
                if (e.link_id == cur_gl || e.link_id >= graph->linkCount()) continue;
                const auto& ncl = graph->link(e.link_id);
                // If incoming to node_id, travel direction along neighbor is opposite of leaving node_id.
                const bool nfwd = incoming ? (e.forward_se == 0) : (e.forward_se != 0);
                if (nfwd ? !ncl.allowSE() : !ncl.allowES()) continue;
                const auto nst = graph->queryOfflineTraffic(e.link_id, nfwd, eval_mmdd, eval_hhmm, eval_wday);
                if (nst.los < 3u) continue;

                const auto nraw = graph->linkPointsRaw(e.link_id);
                if (nraw.size() < 2) continue;
                double dx = 0.0, dy = 0.0;
                if (incoming) {
                    const auto& pa = nfwd ? nraw[nraw.size() - 2] : nraw[1];
                    const auto& pb = nfwd ? nraw.back() : nraw.front();
                    dx = static_cast<double>(pb.x) - static_cast<double>(pa.x);
                    dy = static_cast<double>(pb.y) - static_cast<double>(pa.y);
                } else {
                    const auto& pa = nfwd ? nraw.front() : nraw.back();
                    const auto& pb = nfwd ? nraw[1] : nraw[nraw.size() - 2];
                    dx = static_cast<double>(pb.x) - static_cast<double>(pa.x);
                    dy = static_cast<double>(pb.y) - static_cast<double>(pa.y);
                }
                const double len = std::hypot(dx, dy);
                if (len < 1e-3) continue;
                double score = (dx * ref_dx + dy * ref_dy) / len;
                if (cur_name_off != 0u && ncl.name_str_off == cur_name_off) score += 0.15;
                if (score > best_score) {
                    best_score = score;
                    best_los = nst.los;
                }
            }
            return best_los;
        };

        auto sliceAndEmit = [&](const std::vector<Twd97Coord>& poly, const std::vector<double>& cum,
                                double d0, double d1,
                                uint8_t base_los, int64_t los_x10, int64_t alpha_pct,
                                uint8_t frc, uint8_t speed_kmh, int64_t oneway_flag) {
            if (d1 <= d0 + 0.25 || poly.size() < 2) return;
            std::vector<std::pair<int32_t, int32_t>> px_pts;
            px_pts.reserve(poly.size() + 2);
            auto pushTwd = [&](double tx, double ty) {
                const Wgs84Coord ll = GeoProjection::twd97ToWgs84(tx, ty);
                int32_t px = 0, py = 0;
                GeoProjection::wgs84ToTileLocal(ll.lon, ll.lat, z, tile_x, tile_y, extent, px, py);
                if (px_pts.empty() || px_pts.back().first != px || px_pts.back().second != py) {
                    px_pts.push_back({px, py});
                }
            };
            auto interpAt = [&](double target_d) {
                auto it = std::lower_bound(cum.begin(), cum.end(), target_d);
                size_t idx = static_cast<size_t>(it - cum.begin());
                if (idx == 0) { pushTwd(poly[0].x, poly[0].y); return; }
                if (idx >= poly.size()) { pushTwd(poly.back().x, poly.back().y); return; }
                const double seg = cum[idx] - cum[idx - 1];
                const double t = (seg > 1e-6) ? std::clamp((target_d - cum[idx - 1]) / seg, 0.0, 1.0) : 0.0;
                pushTwd(poly[idx - 1].x + (poly[idx].x - poly[idx - 1].x) * t,
                        poly[idx - 1].y + (poly[idx].y - poly[idx - 1].y) * t);
            };
            interpAt(d0);
            for (size_t i = 1; i + 1 < poly.size(); ++i) {
                if (cum[i] > d0 + 0.05 && cum[i] < d1 - 0.05) {
                    pushTwd(poly[i].x, poly[i].y);
                }
            }
            interpAt(d1);
            if (px_pts.size() < 2) return;
            traffic_layer.addClippedLine(px_pts, cmin, cmax, {
                k_los, traffic_layer.internInt(base_los),
                k_los10, traffic_layer.internInt(los_x10),
                k_alpha, traffic_layer.internInt(alpha_pct),
                k_rnk, traffic_layer.internInt(frc),
                k_spd, traffic_layer.internInt(speed_kmh),
                k_one, traffic_layer.internInt(oneway_flag)
            });
        };

        const int kSteps = (z >= 14) ? 6 : (z >= 13 ? 4 : 3);
        const auto trf_links = graph->collectTrafficLinksInTwd97Box(qbox, z);
        for (uint32_t gl : trf_links) {
            const auto& cl = graph->link(gl);
            const bool two_way = cl.allowSE() && cl.allowES();
            const int64_t oneway_flag = two_way ? 0 : 1;
            std::vector<Twd97Coord> base_poly;
            for (int d = 0; d < 2; ++d) {
                const bool forward = (d == 0);
                if (forward ? !cl.allowSE() : !cl.allowES()) continue;
                const auto st = graph->queryOfflineTraffic(gl, forward, eval_mmdd, eval_hhmm, eval_wday);
                if (st.los < 3u) continue;
                if (base_poly.empty()) {
                    base_poly = graph->linkPolyline(gl);
                    if (base_poly.size() < 2) break;
                }
                std::vector<Twd97Coord> poly = base_poly;
                if (!forward) std::reverse(poly.begin(), poly.end());

                std::vector<double> cum(poly.size(), 0.0);
                for (size_t i = 1; i < poly.size(); ++i) {
                    cum[i] = cum[i - 1] + std::hypot(poly[i].x - poly[i - 1].x, poly[i].y - poly[i - 1].y);
                }
                const double total_len = cum.back();
                if (total_len < 0.5) continue;

                // Start & end unit vectors along travel direction
                double s_dx = poly[1].x - poly[0].x, s_dy = poly[1].y - poly[0].y;
                double s_l = std::hypot(s_dx, s_dy);
                if (s_l > 1e-3) { s_dx /= s_l; s_dy /= s_l; }
                double e_dx = poly.back().x - poly[poly.size() - 2].x;
                double e_dy = poly.back().y - poly[poly.size() - 2].y;
                double e_l = std::hypot(e_dx, e_dy);
                if (e_l > 1e-3) { e_dx /= e_l; e_dy /= e_l; }

                const uint32_t start_node = forward ? cl.u_node : cl.v_node;
                const uint32_t end_node = forward ? cl.v_node : cl.u_node;
                const uint8_t prev_los = (s_l > 1e-3)
                    ? neighborTrafficLos(gl, start_node, true, s_dx, s_dy, cl.name_str_off) : 0u;
                const uint8_t next_los = (e_l > 1e-3)
                    ? neighborTrafficLos(gl, end_node, false, e_dx, e_dy, cl.name_str_off) : 0u;

                const bool start_open = (prev_los < 3u);
                const bool start_blend = (!start_open && prev_los != st.los);
                const bool end_open = (next_los < 3u);
                const bool end_blend = (!end_open && next_los != st.los);

                double start_len = (start_open || start_blend)
                    ? std::min(start_open ? 36.0 : 42.0, total_len * 0.44) : 0.0;
                double end_len = (end_open || end_blend)
                    ? std::min(end_open ? 36.0 : 42.0, total_len * 0.44) : 0.0;
                if (start_len + end_len > total_len * 0.92) {
                    const double scale = (total_len * 0.92) / (start_len + end_len);
                    start_len *= scale;
                    end_len *= scale;
                }

                const double my10 = static_cast<double>(st.los) * 10.0;
                if (start_len > 1.5) {
                    const double step = start_len / static_cast<double>(kSteps);
                    const double mid10 = start_blend ? 0.5 * (static_cast<double>(prev_los) * 10.0 + my10) : my10;
                    for (int s = 0; s < kSteps; ++s) {
                        const double t = (static_cast<double>(s) + 0.5) / static_cast<double>(kSteps);
                        const int64_t a = start_open ? std::clamp<int64_t>(static_cast<int64_t>(std::llround(t * 100.0)), 8, 95) : 100;
                        const int64_t l10 = start_blend ? static_cast<int64_t>(std::llround(mid10 + (my10 - mid10) * t)) : static_cast<int64_t>(my10);
                        sliceAndEmit(poly, cum, step * s, step * (s + 1), st.los, l10, a, cl.frc, st.speed_kmh, oneway_flag);
                    }
                } else {
                    start_len = 0.0;
                }

                const double mid_end = (end_len > 1.5) ? (total_len - end_len) : total_len;
                if (mid_end > start_len + 0.5) {
                    sliceAndEmit(poly, cum, start_len, mid_end, st.los, static_cast<int64_t>(my10), 100, cl.frc, st.speed_kmh, oneway_flag);
                }

                if (end_len > 1.5) {
                    const double step = end_len / static_cast<double>(kSteps);
                    const double mid10 = end_blend ? 0.5 * (my10 + static_cast<double>(next_los) * 10.0) : my10;
                    for (int s = 0; s < kSteps; ++s) {
                        const double t = (static_cast<double>(s) + 0.5) / static_cast<double>(kSteps);
                        const int64_t a = end_open ? std::clamp<int64_t>(static_cast<int64_t>(std::llround((1.0 - t) * 100.0)), 8, 95) : 100;
                        const int64_t l10 = end_blend ? static_cast<int64_t>(std::llround(my10 + (mid10 - my10) * t)) : static_cast<int64_t>(my10);
                        sliceAndEmit(poly, cum, mid_end + step * s, mid_end + step * (s + 1), st.los, l10, a, cl.frc, st.speed_kmh, oneway_flag);
                    }
                }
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

        const auto cams = alerts->collectDisplayCamerasInTwd97Box(bbox);
        // Never merge or drop speed cameras! Only AI enforcement clusters are pre-merged per intersection in
        // SqliteAlertEngine; every fixed/mobile/red-light/section camera renders independently on the map.
        // If two distinct cameras share virtually the exact same tile pixel (< 6px), fan them out slightly so
        // both icons and speed limits stay legible instead of overlapping into a single dot.
        std::unordered_map<int64_t, int> pixel_slot_count;
        for (const auto& cam : cams) {
            int32_t px = 0, py = 0;
            GeoProjection::wgs84ToTileLocal(cam.wgs84.lon, cam.wgs84.lat, z, tile_x, tile_y, extent, px, py);
            if (px < 0 || px > static_cast<int32_t>(extent) || py < 0 || py > static_cast<int32_t>(extent)) continue;

            if (cam.camera_type != CameraType::AiEnforcement && !cam.isSection()) {
                const int64_t pkey = (static_cast<int64_t>(px / 24) << 32) | static_cast<uint32_t>(py / 24);
                const int slot = pixel_slot_count[pkey]++;
                if (slot > 0) {
                    static constexpr int32_t kOffX[4] = {0, 26, -26, 0};
                    static constexpr int32_t kOffY[4] = {0, 0, 0, -26};
                    const int idx = slot % 4;
                    px = std::clamp<int32_t>(px + kOffX[idx], 0, static_cast<int32_t>(extent));
                    py = std::clamp<int32_t>(py + kOffY[idx], 0, static_cast<int32_t>(extent));
                }
            }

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
