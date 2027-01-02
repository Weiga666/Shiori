#include "builder_common.hpp"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <limits>
#include <queue>
#include <sstream>
#include <thread>
#include <unordered_map>

namespace shiori_builder {

namespace {

class StringPoolBuilder {
public:
    StringPoolBuilder() {
        buf_.push_back('\0'); // offset 0 == empty string
    }
    uint32_t intern(const std::string& s) {
        if (s.empty()) return 0;
        auto it = map_.find(s);
        if (it != map_.end()) return it->second;
        const uint32_t off = static_cast<uint32_t>(buf_.size());
        buf_.insert(buf_.end(), s.begin(), s.end());
        buf_.push_back('\0');
        map_.emplace(s, off);
        return off;
    }
    const std::vector<char>& bytes() const noexcept { return buf_; }
private:
    std::vector<char> buf_;
    std::unordered_map<std::string, uint32_t> map_;
};

std::vector<uint32_t> parseUintCsv(const std::string& csv) {
    std::vector<uint32_t> out;
    if (csv.empty()) return out;
    const char* p = csv.c_str();
    while (*p) {
        char* end = nullptr;
        unsigned long v = std::strtoul(p, &end, 10);
        if (end == p) break;
        out.push_back(static_cast<uint32_t>(v));
        p = (*end == ',') ? (end + 1) : end;
    }
    return out;
}

// Compute 8 strategic Taiwan ALT landmarks (forward & backward fastest car travel seconds) in parallel
void computeAltLandmarks(
    const std::vector<shiori::SnetNode>& nodes,
    const std::vector<shiori::SnetLink>& links,
    const std::vector<shiori::SnetAdjEdge>& adj,
    std::vector<uint16_t>& out_fwd,
    std::vector<uint16_t>& out_bwd,
    uint32_t& out_lm_count) {

    // 8 geographic corners/hubs spanning Taiwan Island (TWD97 Easting, Northing)
    static constexpr std::pair<double, double> kHubs[8] = {
        {325000.0, 2781000.0}, // Keelung / NE
        {298000.0, 2770000.0}, // Taipei / NW
        {247000.0, 2743000.0}, // Hsinchu
        {216000.0, 2673000.0}, // Taichung
        {170000.0, 2545000.0}, // Tainan
        {180000.0, 2504000.0}, // Kaohsiung / SW
        {327000.0, 2738000.0}, // Yilan / E
        {264000.0, 2517000.0}  // Taitung / SE
    };

    const size_t N = nodes.size();
    out_lm_count = 8;
    out_fwd.assign(N * out_lm_count, 0xFFFFu);
    out_bwd.assign(N * out_lm_count, 0xFFFFu);
    if (N == 0 || links.empty()) return;

    // Pick closest main-road node (frc <= 3, Car-allowed) for each hub
    std::vector<uint32_t> lm_nodes(out_lm_count, 0);
    for (uint32_t k = 0; k < out_lm_count; ++k) {
        double best_d = 1e18;
        uint32_t best_n = 0;
        for (uint32_t gl = 0; gl < links.size(); ++gl) {
            const auto& cl = links[gl];
            if (cl.frc > 3 || (cl.allow_mask & shiori::kAccessCar) == 0 || !cl.allowSE()) continue;
            const auto& nd = nodes[cl.u_node];
            const double d = std::hypot(nd.x - kHubs[k].first, nd.y - kHubs[k].second);
            if (d < best_d) { best_d = d; best_n = cl.u_node; }
        }
        lm_nodes[k] = best_n;
    }

    // Build reverse CSR adjacency for backward landmark Dijkstra
    std::vector<uint32_t> rev_cnt(N + 1, 0);
    for (const auto& e : adj) {
        const auto& cl = links[e.link_id];
        if ((cl.allow_mask & 0x001u) == 0) continue;
        if (!(e.forward_se ? cl.allowSE() : cl.allowES())) continue;
        rev_cnt[e.to_node + 1]++;
    }
    for (size_t i = 1; i <= N; ++i) rev_cnt[i] += rev_cnt[i - 1];
    struct RevEdge { uint32_t from_node; uint32_t link_id; uint8_t fwd_se; };
    std::vector<RevEdge> rev_edges(rev_cnt.back());
    std::vector<uint32_t> rev_pos = rev_cnt;
    for (uint32_t u = 0; u < N; ++u) {
        for (uint32_t ei = nodes[u].adj_begin; ei < nodes[u].adj_end; ++ei) {
            const auto& e = adj[ei];
            const auto& cl = links[e.link_id];
            if ((cl.allow_mask & 0x001u) == 0) continue;
            if (!(e.forward_se ? cl.allowSE() : cl.allowES())) continue;
            rev_edges[rev_pos[e.to_node]++] = {u, e.link_id, e.forward_se};
        }
    }

    auto edgeMinSec = [&](uint32_t lid, bool fwd_se) noexcept -> float {
        const auto& cl = links[lid];
        uint8_t spd = fwd_se ? cl.speed_se : cl.speed_es;
        if (spd == 0) spd = std::max(cl.speed_se, cl.speed_es);
        if (spd < 30) spd = (cl.frc == 0) ? 110 : (cl.frc == 1 ? 80 : 50);
        // Admissible lower-bound speed (10% faster than posted + fastest FRC weight 0.92)
        const float max_mps = static_cast<float>(std::max<int>(spd, 30)) * 1.12f / 3.6f;
        return (static_cast<float>(cl.length_m) / max_mps) * 0.90f;
    };

    auto runOneLandmark = [&](uint32_t k) {
        using PQItem = std::pair<float, uint32_t>;
        const float kInf = std::numeric_limits<float>::infinity();
        std::vector<float> dist(N, kInf);
        std::priority_queue<PQItem, std::vector<PQItem>, std::greater<PQItem>> pq;

        // Forward from lm_nodes[k]
        dist[lm_nodes[k]] = 0.0f;
        pq.push({0.0f, lm_nodes[k]});
        while (!pq.empty()) {
            const auto [d, u] = pq.top(); pq.pop();
            if (d > dist[u]) continue;
            const auto& nd = nodes[u];
            for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                const auto& e = adj[ei];
                const auto& cl = links[e.link_id];
                if ((cl.allow_mask & 0x001u) == 0) continue;
                if (!(e.forward_se ? cl.allowSE() : cl.allowES())) continue;
                const float ndist = d + edgeMinSec(e.link_id, e.forward_se != 0);
                if (ndist < dist[e.to_node]) {
                    dist[e.to_node] = ndist;
                    pq.push({ndist, e.to_node});
                }
            }
        }
        for (size_t i = 0; i < N; ++i) {
            if (dist[i] < 65534.0f) out_fwd[i * out_lm_count + k] = static_cast<uint16_t>(dist[i]);
        }

        // Backward to lm_nodes[k]
        std::fill(dist.begin(), dist.end(), kInf);
        dist[lm_nodes[k]] = 0.0f;
        pq.push({0.0f, lm_nodes[k]});
        while (!pq.empty()) {
            const auto [d, v] = pq.top(); pq.pop();
            if (d > dist[v]) continue;
            for (uint32_t ri = rev_cnt[v]; ri < rev_cnt[v + 1]; ++ri) {
                const auto& re = rev_edges[ri];
                const float ndist = d + edgeMinSec(re.link_id, re.fwd_se != 0);
                if (ndist < dist[re.from_node]) {
                    dist[re.from_node] = ndist;
                    pq.push({ndist, re.from_node});
                }
            }
        }
        for (size_t i = 0; i < N; ++i) {
            if (dist[i] < 65534.0f) out_bwd[i * out_lm_count + k] = static_cast<uint16_t>(dist[i]);
        }
    };

    std::vector<std::thread> workers;
    workers.reserve(out_lm_count);
    for (uint32_t k = 0; k < out_lm_count; ++k) {
        workers.emplace_back(runOneLandmark, k);
    }
    for (auto& t : workers) t.join();
}

} // namespace

bool buildRoutingSnet(sqlite3* db, const std::filesystem::path& out_snet, BuildStats& stats) {
    const auto t0 = std::chrono::steady_clock::now();
    auto sec = [&]() { return std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count(); };
    std::cout << "[SNET] Building routing.snet from ShioriMaster.gpkg...\n";

    shiori::SnetHeader hdr{};
    std::memcpy(hdr.magic, shiori::kSnetMagic, 8);
    hdr.version = shiori::kSnetVersion;
    hdr.build_timestamp_utc = static_cast<uint64_t>(std::time(nullptr));

    // 1. Read meta
    {
        sqlite3_stmt* st = nullptr;
        if (sqlite3_prepare_v2(db, "SELECT key, value FROM meta;", -1, &st, nullptr) == SQLITE_OK) {
            while (sqlite3_step(st) == SQLITE_ROW) {
                const std::string k = colText(st, 0);
                const std::string v = colText(st, 1);
                if (k == "network_epoch") stats.network_epoch = v;
                else if (k == "routing_turn_cost_sec") hdr.routing_params.turn_cost_sec = std::strtof(v.c_str(), nullptr);
                else if (k == "routing_uturn_cost_sec") hdr.routing_params.uturn_cost_sec = std::strtof(v.c_str(), nullptr);
                else if (k == "routing_reroute_uturn_cost_dist_m") hdr.routing_params.reroute_uturn_cost_dist_m = std::strtof(v.c_str(), nullptr);
                else if (k == "routing_reroute_uturn_cost_add_sec") hdr.routing_params.reroute_uturn_cost_add_sec = std::strtof(v.c_str(), nullptr);
                else if (k == "routing_add_cost_freeway_exit_sec") hdr.routing_params.add_cost_freeway_exit_sec = std::strtof(v.c_str(), nullptr);
                else if (k == "routing_add_cost_enter_service_area_sec") hdr.routing_params.add_cost_enter_service_area_sec = std::strtof(v.c_str(), nullptr);
                else if (k == "routing_heuristic_speed_kmh") hdr.routing_params.heuristic_speed_kmh = std::strtof(v.c_str(), nullptr);
                else if (k == "routing_heuristic_speed_scooter_kmh") hdr.routing_params.heuristic_speed_scooter_kmh = std::strtof(v.c_str(), nullptr);
                else if (k == "routing_no_highway_mode_speed_kmh") hdr.routing_params.no_highway_mode_speed_kmh = std::strtof(v.c_str(), nullptr);
            }
            sqlite3_finalize(st);
        }
    }
    std::strncpy(hdr.network_epoch, stats.network_epoch.c_str(), sizeof(hdr.network_epoch) - 1);

    // 2. Load road_nodes
    std::vector<shiori::SnetNode> nodes;
    {
        sqlite3_stmt* st = nullptr;
        sqlite3_prepare_v2(db, "SELECT MAX(node_id) FROM road_nodes;", -1, &st, nullptr);
        uint32_t max_nid = 0;
        if (sqlite3_step(st) == SQLITE_ROW) max_nid = static_cast<uint32_t>(sqlite3_column_int64(st, 0));
        sqlite3_finalize(st);
        nodes.resize(static_cast<size_t>(max_nid) + 1u);

        sqlite3_prepare_v2(db, "SELECT node_id, x_twd97, y_twd97 FROM road_nodes;", -1, &st, nullptr);
        while (sqlite3_step(st) == SQLITE_ROW) {
            const uint32_t nid = static_cast<uint32_t>(sqlite3_column_int64(st, 0));
            if (nid < nodes.size()) {
                nodes[nid].x = sqlite3_column_int(st, 1);
                nodes[nid].y = sqlite3_column_int(st, 2);
            }
        }
        sqlite3_finalize(st);
    }

    // 3. Load road_links & shape points
    StringPoolBuilder str_pool;
    std::vector<shiori::SnetLink> links;
    std::vector<shiori::SnetPoint97> shape_pts;
    uint32_t traffic_monitored = 0;
    uint32_t dangling_links = 0;
    {
        sqlite3_stmt* st = nullptr;
        sqlite3_prepare_v2(db, "SELECT MAX(link_id) FROM road_links;", -1, &st, nullptr);
        uint32_t max_lid = 0;
        if (sqlite3_step(st) == SQLITE_ROW) max_lid = static_cast<uint32_t>(sqlite3_column_int64(st, 0));
        sqlite3_finalize(st);
        links.resize(static_cast<size_t>(max_lid) + 1u);
        shape_pts.reserve(links.size() * 3);

        sqlite3_prepare_v2(db,
            "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, length_m,"
            "speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, is_ramp,"
            "signal_fwd, signal_bwd, freeway_connected, width_level, height_limit_m, weight_limit_t,"
            "traffic_tracked_fwd, traffic_tracked_bwd, traffic_region_tier, traffic_profile_slot, geom "
            "FROM road_links;", -1, &st, nullptr);
        std::vector<shiori::Wgs84Coord> wgs_pts;
        while (sqlite3_step(st) == SQLITE_ROW) {
            const uint32_t lid = static_cast<uint32_t>(sqlite3_column_int64(st, 0));
            if (lid >= links.size()) continue;
            auto& cl = links[lid];
            cl.u_node = static_cast<uint32_t>(sqlite3_column_int64(st, 1));
            cl.v_node = static_cast<uint32_t>(sqlite3_column_int64(st, 2));
            if (cl.u_node >= nodes.size() || cl.v_node >= nodes.size()) {
                dangling_links++;
                continue;
            }
            cl.name_str_off = str_pool.intern(colText(st, 3));
            cl.rno_str_off = str_pool.intern(colText(st, 4));
            cl.frc = roadClassFromText(colText(st, 5));
            cl.road_form = roadFormFromText(colText(st, 6));
            const std::string oneway = colText(st, 7);
            cl.length_m = static_cast<uint16_t>(std::clamp(sqlite3_column_int(st, 8), 1, 65535));
            cl.speed_se = static_cast<uint8_t>(sqlite3_column_int(st, 9));
            cl.speed_es = static_cast<uint8_t>(sqlite3_column_int(st, 10));
            cl.allow_mask = static_cast<uint16_t>(
                (sqlite3_column_int(st, 11) ? shiori::kAccessCar : 0u) |
                (sqlite3_column_int(st, 12) ? shiori::kAccessBigBike : 0u) |
                (sqlite3_column_int(st, 13) ? shiori::kAccessScooter : 0u));
            uint8_t fl = 0;
            if (oneway == "both" || oneway == "forward") fl |= 0x01u;
            if (oneway == "both" || oneway == "backward") fl |= 0x02u;
            if (sqlite3_column_int(st, 14)) fl |= 0x04u;
            if (sqlite3_column_int(st, 15)) fl |= 0x08u;
            if (sqlite3_column_int(st, 16)) fl |= 0x10u;
            if (sqlite3_column_int(st, 17)) fl |= 0x40u;
            if (sqlite3_column_int(st, 18)) fl |= 0x80u;
            cl.flags = fl;
            cl.link_flags = sqlite3_column_int(st, 19) ? 0x01u : 0x00u;
            cl.width_dm = static_cast<uint8_t>(sqlite3_column_int(st, 20));
            cl.height_limit_cm = static_cast<uint16_t>(std::clamp(std::llround(sqlite3_column_double(st, 21) * 100.0), 0LL, 65535LL));
            cl.weight_limit_dt = static_cast<uint16_t>(std::clamp(std::llround(sqlite3_column_double(st, 22) * 10.0), 0LL, 65535LL));
            cl.traffic_meta = static_cast<uint8_t>(
                (sqlite3_column_int(st, 23) ? 0x01u : 0u) |
                (sqlite3_column_int(st, 24) ? 0x02u : 0u) |
                ((static_cast<unsigned>(sqlite3_column_int(st, 25)) & 0x03u) << 2) |
                ((static_cast<unsigned>(sqlite3_column_int(st, 26)) & 0x0Fu) << 4));
            if ((cl.traffic_meta & 0x03u) != 0) traffic_monitored++;

            const auto* gblob = static_cast<const uint8_t*>(sqlite3_column_blob(st, 27));
            const int gbytes = sqlite3_column_bytes(st, 27);
            if (gblob && gbytes > 0 && decodeGpkgLineString(gblob, static_cast<size_t>(gbytes), wgs_pts) && wgs_pts.size() >= 2) {
                cl.geom_pt_begin = static_cast<uint32_t>(shape_pts.size());
                cl.geom_pt_count = static_cast<uint16_t>(std::min<size_t>(wgs_pts.size(), 65535u));
                for (uint16_t k = 0; k < cl.geom_pt_count; ++k) {
                    const auto p97 = shiori::GeoProjection::wgs84ToTwd97(wgs_pts[k].lon, wgs_pts[k].lat);
                    shape_pts.push_back({static_cast<int32_t>(std::llround(p97.x)),
                                         static_cast<int32_t>(std::llround(p97.y))});
                }
                // Precompute 18.0m departure (@u) and arrival (@v) tangent headings into SnetLink::reserved0 (C5):
                // low byte = u->v depart @u (1..255), high byte = u->v arrive @v (1..255), 0 = unset/degenerate sliver.
                auto encodeHeadingU8 = [](double deg) noexcept -> uint8_t {
                    if (!std::isfinite(deg) || deg < 0.0) return 0u;
                    double d = std::fmod(deg, 360.0);
                    if (d < 0.0) d += 360.0;
                    const int bin = static_cast<int>(std::floor(d * (255.0 / 360.0) + 0.5)) % 255;
                    return static_cast<uint8_t>(bin + 1);
                };
                constexpr double kLookM = 18.0;
                constexpr double kMinDispM = 0.25;
                const shiori::SnetPoint97* pts = shape_pts.data() + cl.geom_pt_begin;
                const size_t npts = cl.geom_pt_count;
                uint8_t dep_u_code = 0u;
                uint8_t arr_v_code = 0u;
                if (npts >= 2u) {
                    // Departure tangent at u (pts[0] -> point at 18.0m arc length, clamped to pts[n-1])
                    {
                        const double p0x = static_cast<double>(pts[0].x);
                        const double p0y = static_cast<double>(pts[0].y);
                        double acc = 0.0;
                        bool found = false;
                        for (size_t i = 0; i + 1 < npts; ++i) {
                            const double ax = static_cast<double>(pts[i].x), ay = static_cast<double>(pts[i].y);
                            const double bx = static_cast<double>(pts[i + 1].x), by = static_cast<double>(pts[i + 1].y);
                            const double seg = std::hypot(bx - ax, by - ay);
                            if (acc + seg >= kLookM && seg > 1e-6) {
                                const double f = (kLookM - acc) / seg;
                                const double qx = ax + f * (bx - ax);
                                const double qy = ay + f * (by - ay);
                                if (std::hypot(qx - p0x, qy - p0y) >= kMinDispM) {
                                    dep_u_code = encodeHeadingU8(shiori::GeoProjection::planarBearingDeg(p0x, p0y, qx, qy));
                                    found = true;
                                }
                                break;
                            }
                            acc += seg;
                        }
                        if (!found) {
                            const double ex = static_cast<double>(pts[npts - 1].x);
                            const double ey = static_cast<double>(pts[npts - 1].y);
                            if (std::hypot(ex - p0x, ey - p0y) >= kMinDispM) {
                                dep_u_code = encodeHeadingU8(shiori::GeoProjection::planarBearingDeg(p0x, p0y, ex, ey));
                            }
                        }
                    }
                    // Arrival tangent at v (point 18.0m before pts[n-1] -> pts[n-1], clamped to pts[0])
                    {
                        const double p1x = static_cast<double>(pts[npts - 1].x);
                        const double p1y = static_cast<double>(pts[npts - 1].y);
                        double acc = 0.0;
                        bool found = false;
                        for (size_t i = npts - 1; i > 0; --i) {
                            const double ax = static_cast<double>(pts[i].x), ay = static_cast<double>(pts[i].y);
                            const double bx = static_cast<double>(pts[i - 1].x), by = static_cast<double>(pts[i - 1].y);
                            const double seg = std::hypot(bx - ax, by - ay);
                            if (acc + seg >= kLookM && seg > 1e-6) {
                                const double f = (kLookM - acc) / seg;
                                const double qx = ax + f * (bx - ax);
                                const double qy = ay + f * (by - ay);
                                if (std::hypot(p1x - qx, p1y - qy) >= kMinDispM) {
                                    arr_v_code = encodeHeadingU8(shiori::GeoProjection::planarBearingDeg(qx, qy, p1x, p1y));
                                    found = true;
                                }
                                break;
                            }
                            acc += seg;
                        }
                        if (!found) {
                            const double sx = static_cast<double>(pts[0].x);
                            const double sy = static_cast<double>(pts[0].y);
                            if (std::hypot(p1x - sx, p1y - sy) >= kMinDispM) {
                                arr_v_code = encodeHeadingU8(shiori::GeoProjection::planarBearingDeg(sx, sy, p1x, p1y));
                            }
                        }
                    }
                }
                cl.reserved0 = shiori::SnetLink::packTangentCodes(dep_u_code, arr_v_code);
            }
        }
        sqlite3_finalize(st);
    }

    // 3b. Mark compound-junction internal links via SnetLink::flags bit 5 (0x20u) without altering road_form or signal bits
    {
        sqlite3_stmt* st = nullptr;
        if (sqlite3_prepare_v2(db, "SELECT internal_link_ids FROM junction_groups;", -1, &st, nullptr) == SQLITE_OK) {
            size_t jg_groups = 0;
            size_t jg_links_marked = 0;
            while (sqlite3_step(st) == SQLITE_ROW) {
                ++jg_groups;
                const auto lids = parseUintCsv(colText(st, 0));
                for (uint32_t lid : lids) {
                    if (lid < links.size() && links[lid].length_m > 0) {
                        if ((links[lid].flags & 0x20u) == 0) {
                            links[lid].flags |= 0x20u;
                            ++jg_links_marked;
                        }
                    }
                }
            }
            sqlite3_finalize(st);
            std::cout << "  [SNET] Junction groups: marked " << jg_links_marked
                      << " internal links (flags |= 0x20u) across " << jg_groups << " groups\n";
        } else {
            std::cout << "  [SNET] INFO: junction_groups table not present (legacy GPKG); skipping junction internal flags\n";
        }
    }

    stats.nodes = nodes.size();
    stats.links = links.size();
    hdr.traffic_corridor_count = traffic_monitored > 0 ? 6874u : 0u;
    hdr.traffic_monitored_links = traffic_monitored;
    stats.traffic_corridors = hdr.traffic_corridor_count;
    std::cout << "  Loaded " << nodes.size() << " nodes, " << links.size() << " links, "
              << shape_pts.size() << " shape pts (dangling=" << dangling_links << ") [" << sec() << "s]\n";

    // 4. Build CSR adjacency list
    std::vector<uint32_t> deg(nodes.size(), 0);
    for (uint32_t gl = 0; gl < links.size(); ++gl) {
        const auto& cl = links[gl];
        if (cl.length_m == 0) continue;
        deg[cl.u_node]++;
        deg[cl.v_node]++;
    }
    uint32_t cursor = 0;
    for (size_t i = 0; i < nodes.size(); ++i) {
        nodes[i].adj_begin = cursor;
        cursor += deg[i];
        nodes[i].adj_end = cursor;
    }
    std::vector<shiori::SnetAdjEdge> adj_edges(cursor);
    std::vector<uint32_t> write_pos(nodes.size());
    for (size_t i = 0; i < nodes.size(); ++i) write_pos[i] = nodes[i].adj_begin;
    for (uint32_t gl = 0; gl < links.size(); ++gl) {
        const auto& cl = links[gl];
        if (cl.length_m == 0) continue;
        adj_edges[write_pos[cl.u_node]++] = {gl, cl.v_node, 1, {0, 0, 0}};
        adj_edges[write_pos[cl.v_node]++] = {gl, cl.u_node, 0, {0, 0, 0}};
    }

    // 5. Build 500m Uniform Spatial Grid across Taiwan + Penghu + Kinmen + Matsu TWD97 bounds
    // Note: Kinmen (lon ~118.2..118.5) projects to negative TWD97 Easting (x_twd97 ~ -39,000..-3,000),
    // and Matsu reaches y_twd97 ~ 2,920,000. Must NOT drop x < 50000!
    int32_t min_x = INT32_MAX, max_x = INT32_MIN, min_y = INT32_MAX, max_y = INT32_MIN;
    for (const auto& nd : nodes) {
        if (nd.x < -60000 || nd.x > 450000 || nd.y < 2350000 || nd.y > 2960000) continue;
        min_x = std::min(min_x, nd.x); max_x = std::max(max_x, nd.x);
        min_y = std::min(min_y, nd.y); max_y = std::max(max_y, nd.y);
    }
    constexpr int32_t kCell = 500;
    hdr.grid_min_x = static_cast<int32_t>(std::floor(static_cast<double>(min_x) / kCell) - 1.0) * kCell;
    hdr.grid_min_y = static_cast<int32_t>(std::floor(static_cast<double>(min_y) / kCell) - 1.0) * kCell;
    hdr.grid_cell_m = kCell;
    hdr.grid_nx = std::max(1, (max_x - hdr.grid_min_x) / kCell + 2);
    hdr.grid_ny = std::max(1, (max_y - hdr.grid_min_y) / kCell + 2);
    const size_t total_cells = static_cast<size_t>(hdr.grid_nx) * static_cast<size_t>(hdr.grid_ny);
    std::vector<uint32_t> grid_offsets(total_cells + 1, 0);

    auto linkGridRange = [&](uint32_t gl, int32_t& gx0, int32_t& gx1, int32_t& gy0, int32_t& gy1) -> bool {
        const auto& cl = links[gl];
        if (cl.length_m == 0) return false;
        const auto& nu = nodes[cl.u_node];
        const auto& nv = nodes[cl.v_node];
        int32_t lx0 = std::min(nu.x, nv.x), lx1 = std::max(nu.x, nv.x);
        int32_t ly0 = std::min(nu.y, nv.y), ly1 = std::max(nu.y, nv.y);
        // Include ALL intermediate shape points so curved mountain roads, loop interchange ramps,
        // and bending tunnels are indexed in EVERY 500m grid cell their geometry passes through!
        const uint32_t p_end = std::min<uint32_t>(cl.geom_pt_begin + cl.geom_pt_count, static_cast<uint32_t>(shape_pts.size()));
        for (uint32_t pi = cl.geom_pt_begin; pi < p_end; ++pi) {
            const auto& pt = shape_pts[pi];
            if (pt.x < lx0) lx0 = pt.x;
            if (pt.x > lx1) lx1 = pt.x;
            if (pt.y < ly0) ly0 = pt.y;
            if (pt.y > ly1) ly1 = pt.y;
        }
        if (lx1 < hdr.grid_min_x || ly1 < hdr.grid_min_y) return false;
        gx0 = std::clamp((lx0 - hdr.grid_min_x) / kCell, 0, hdr.grid_nx - 1);
        gx1 = std::clamp((lx1 - hdr.grid_min_x) / kCell, 0, hdr.grid_nx - 1);
        gy0 = std::clamp((ly0 - hdr.grid_min_y) / kCell, 0, hdr.grid_ny - 1);
        gy1 = std::clamp((ly1 - hdr.grid_min_y) / kCell, 0, hdr.grid_ny - 1);
        return (gx1 - gx0 <= 64 && gy1 - gy0 <= 64);
    };

    for (uint32_t gl = 0; gl < links.size(); ++gl) {
        int32_t gx0, gx1, gy0, gy1;
        if (!linkGridRange(gl, gx0, gx1, gy0, gy1)) continue;
        for (int32_t gy = gy0; gy <= gy1; ++gy)
            for (int32_t gx = gx0; gx <= gx1; ++gx)
                grid_offsets[static_cast<size_t>(gy) * hdr.grid_nx + gx + 1]++;
    }
    for (size_t i = 1; i <= total_cells; ++i) grid_offsets[i] += grid_offsets[i - 1];
    std::vector<uint32_t> grid_links(grid_offsets.back());
    std::vector<uint32_t> gpos = grid_offsets;
    for (uint32_t gl = 0; gl < links.size(); ++gl) {
        int32_t gx0, gx1, gy0, gy1;
        if (!linkGridRange(gl, gx0, gx1, gy0, gy1)) continue;
        for (int32_t gy = gy0; gy <= gy1; ++gy)
            for (int32_t gx = gx0; gx <= gx1; ++gx)
                grid_links[gpos[static_cast<size_t>(gy) * hdr.grid_nx + gx]++] = gl;
    }

    // 6. Compute 8 Taiwan ALT Landmarks in parallel!
    std::cout << "  Computing 8-landmark ALT table across " << nodes.size() << " nodes...\n";
    std::vector<uint16_t> lm_fwd, lm_bwd;
    computeAltLandmarks(nodes, links, adj_edges, lm_fwd, lm_bwd, hdr.landmark_count);
    std::cout << "  ALT landmarks ready [" << sec() << "s]\n";

    // 7. Load routing metadata tables into sorted flat arrays
    std::vector<uint64_t> static_prohibited;
    std::vector<shiori::SnetTimeDomain> time_domains;
    std::vector<shiori::SnetMultiNoTurn> multi_noturn;
    std::vector<shiori::SnetKeyIndexPair> noturn_by_exit, noturn_by_entry;
    std::vector<uint32_t> hook_turns;
    std::vector<shiori::SnetLaneConn> lane_conns;
    std::vector<uint32_t> lane_targets;
    std::vector<shiori::SnetLaneTemplate> lane_templates;
    std::vector<shiori::SnetSignpost> signposts;
    std::vector<uint32_t> signpost_states;
    std::vector<shiori::SnetKeyIndexPair> signpost_by_first;
    std::vector<shiori::SnetJunctionView> junction_views;
    std::vector<uint32_t> jv_links;
    std::vector<shiori::SnetKeyIndexPair> jv_by_start;
    std::vector<shiori::SnetKey64IndexPair> jv_by_final;
    std::vector<shiori::SnetMileage> mileages;
    std::vector<shiori::SnetTrafficTd> traffic_td;
    std::vector<shiori::SnetOpenShoulderZone> open_shoulders;
    std::vector<shiori::SnetOpenShoulderSched> open_shoulder_scheds;
    std::vector<shiori::SnetKeyIndexPair> open_shoulder_states;
    std::vector<shiori::SnetRoadkill> roadkill;
    std::vector<shiori::SnetHighwayFacility> highway_facilities;

    sqlite3_stmt* st = nullptr;
    // time_domains
    if (sqlite3_prepare_v2(db, "SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows ORDER BY window_id;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            const uint32_t id = static_cast<uint32_t>(sqlite3_column_int64(st, 0));
            if (id >= time_domains.size()) time_domains.resize(id + 1u);
            time_domains[id] = {
                mmddFromText(colText(st, 1)),
                mmddFromText(colText(st, 2)),
                hhmmFromText(colText(st, 3)),
                hhmmFromText(colText(st, 4))
            };
        }
        sqlite3_finalize(st);
    }

    // turn_restrictions
    if (sqlite3_prepare_v2(db, "SELECT rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            const std::string kind = colText(st, 0);
            const auto states = parseLinkPath(colText(st, 1));
            const uint16_t vmask = static_cast<uint16_t>(
                (sqlite3_column_int(st, 2) ? shiori::kAccessCar : 0u) |
                (sqlite3_column_int(st, 3) ? shiori::kAccessBigBike : 0u) |
                (sqlite3_column_int(st, 4) ? shiori::kAccessScooter : 0u));
            const uint8_t days = daysMaskFromText(colText(st, 5));
            const auto tds = parseUintCsv(colText(st, 6));
            const bool all_vehicles = (vmask == (shiori::kAccessCar | shiori::kAccessBigBike | shiori::kAccessScooter));
            const bool has_window = std::any_of(tds.begin(), tds.end(), [](uint32_t t) { return t != 0; });
            if (kind == "no_turn" && states.size() == 2 && all_vehicles && !has_window && days == 0x7Fu) {
                static_prohibited.push_back((static_cast<uint64_t>(states[0] >> 1) << 32) | (states[1] >> 1));
            } else if (states.size() >= 2 && states.size() <= 8 && vmask != 0) {
                shiori::SnetMultiNoTurn r{};
                r.length = static_cast<uint8_t>(states.size());
                for (size_t k = 0; k < states.size(); ++k) r.states[k] = states[k];
                for (size_t k = 0; k < tds.size() && k < 4; ++k) r.td_ids[k] = static_cast<uint16_t>(tds[k]);
                r.days_mask = days;
                r.vehicle_mask = vmask;
                const uint32_t ridx = static_cast<uint32_t>(multi_noturn.size());
                multi_noturn.push_back(r);
                noturn_by_entry.push_back({r.states[0], ridx});
                noturn_by_exit.push_back({r.states[r.length - 1], ridx});
            }
        }
        sqlite3_finalize(st);
    }
    std::sort(static_prohibited.begin(), static_prohibited.end());
    static_prohibited.erase(std::unique(static_prohibited.begin(), static_prohibited.end()), static_prohibited.end());
    auto cmpKey32 = [](const shiori::SnetKeyIndexPair& a, const shiori::SnetKeyIndexPair& b) {
        return (a.key != b.key) ? (a.key < b.key) : (a.index < b.index);
    };
    std::sort(noturn_by_exit.begin(), noturn_by_exit.end(), cmpKey32);
    std::sort(noturn_by_entry.begin(), noturn_by_entry.end(), cmpKey32);

    // scooter two-stage left turns
    if (sqlite3_prepare_v2(db, "SELECT link_id, direction FROM scooter_two_stage_turns;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            const uint32_t gl = static_cast<uint32_t>(sqlite3_column_int64(st, 0));
            const bool se = colText(st, 1) != "backward";
            hook_turns.push_back((gl << 1) | (se ? 0u : 1u));
        }
        sqlite3_finalize(st);
    }
    std::sort(hook_turns.begin(), hook_turns.end());
    hook_turns.erase(std::unique(hook_turns.begin(), hook_turns.end()), hook_turns.end());

    // lane_connections (sorted by from_link_id)
    if (sqlite3_prepare_v2(db, "SELECT from_link_id, first_lane, lane_count, lane_arrows, to_link_ids FROM lane_connections ORDER BY from_link_id, first_lane;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            shiori::SnetLaneConn lc{};
            lc.in_link_id = static_cast<uint32_t>(sqlite3_column_int64(st, 0));
            lc.start_lane = static_cast<uint8_t>(std::max(0, sqlite3_column_int(st, 1) - 1));
            lc.lane_count = static_cast<uint8_t>(std::min(sqlite3_column_int(st, 2), 8));
            const auto arrows = laneArrowsFromText(colText(st, 3));
            for (size_t k = 0; k < arrows.size() && k < 8; ++k) lc.arrows[k] = arrows[k];
            const auto tgts = parseUintCsv(colText(st, 4));
            lc.target_begin = static_cast<uint32_t>(lane_targets.size());
            lc.target_count = static_cast<uint8_t>(std::min<size_t>(tgts.size(), 255u));
            for (uint8_t k = 0; k < lc.target_count; ++k) lane_targets.push_back(tgts[k]);
            lane_conns.push_back(lc);
        }
        sqlite3_finalize(st);
    }

    // (lane templates are not part of schema v2)

    // signposts
    if (sqlite3_prepare_v2(db, "SELECT link_path, exit_label, destination_text, board_style, is_secondary FROM signposts;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            const auto seq = parseLinkPath(colText(st, 0));
            if (seq.size() < 2) continue;
            shiori::SnetSignpost sp{};
            sp.state_begin = static_cast<uint32_t>(signpost_states.size());
            sp.state_count = static_cast<uint32_t>(seq.size());
            for (uint32_t s : seq) signpost_states.push_back(s);
            sp.exit_str_off = str_pool.intern(colText(st, 1));
            sp.dest_str_off = str_pool.intern(colText(st, 2));
            const std::string style = colText(st, 3);
            sp.board_style = (style == "freeway_green") ? shiori::kBoardFreewayGreen
                           : (style == "expressway_blue") ? shiori::kBoardExpresswayBlue : shiori::kBoardArterialBlue;
            sp.is_secondary = static_cast<uint32_t>(sqlite3_column_int(st, 4));
            const uint32_t sp_idx = static_cast<uint32_t>(signposts.size());
            signposts.push_back(sp);
            signpost_by_first.push_back({seq.front(), sp_idx});
        }
        sqlite3_finalize(st);
    }
    std::sort(signpost_by_first.begin(), signpost_by_first.end(), cmpKey32);

    // junction_views
    if (sqlite3_prepare_v2(db, "SELECT view_kind, link_ids, image_key, '', night_image_key FROM junction_views;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            const std::string kind = colText(st, 0);
            const auto seq = parseUintCsv(colText(st, 1));
            if (seq.size() < 2) continue;
            shiori::SnetJunctionView jv{};
            jv.link_begin = static_cast<uint32_t>(jv_links.size());
            jv.link_count = static_cast<uint32_t>(seq.size());
            for (uint32_t gl : seq) jv_links.push_back(gl);
            jv.day_str_off = str_pool.intern(colText(st, 2));
            jv.overlay_str_off = str_pool.intern(colText(st, 3));
            jv.night_str_off = str_pool.intern(colText(st, 4));
            jv.kind = (kind == "real_photo") ? 1u : 0u;
            const uint32_t jv_idx = static_cast<uint32_t>(junction_views.size());
            junction_views.push_back(jv);
            if (jv.kind == 0) {
                jv_by_start.push_back({seq.front(), jv_idx});
            }
            const uint64_t final_key = (static_cast<uint64_t>(seq[seq.size() - 2]) << 32) | seq.back();
            jv_by_final.push_back({final_key, jv_idx, 0});
        }
        sqlite3_finalize(st);
    }
    std::sort(jv_by_start.begin(), jv_by_start.end(), cmpKey32);
    std::sort(jv_by_final.begin(), jv_by_final.end(), [](const auto& a, const auto& b) {
        return (a.key != b.key) ? (a.key < b.key) : (a.index < b.index);
    });

    // road_mileages
    if (sqlite3_prepare_v2(db, "SELECT link_id, offset_m, km_marker FROM road_mileage_markers ORDER BY link_id, offset_m;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            mileages.push_back({
                static_cast<uint32_t>(sqlite3_column_int64(st, 0)),
                static_cast<float>(sqlite3_column_double(st, 1)),
                static_cast<uint16_t>(sqlite3_column_int(st, 2)),
                0
            });
        }
        sqlite3_finalize(st);
    }

    // traffic_time_overrides
    if (sqlite3_prepare_v2(db, "SELECT link_id, direction, speed_kmh, date_from, date_to, time_from, time_to, days, extra_day_flags FROM traffic_time_overrides ORDER BY link_id;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            traffic_td.push_back({
                static_cast<uint32_t>(sqlite3_column_int64(st, 0)),
                static_cast<uint8_t>(colText(st, 1) != "backward" ? 1 : 0),
                static_cast<uint8_t>(sqlite3_column_int(st, 2)),
                mmddFromText(colText(st, 3)),
                mmddFromText(colText(st, 4)),
                hhmmFromText(colText(st, 5)),
                hhmmFromText(colText(st, 6)),
                static_cast<uint16_t>(daysMaskFromText(colText(st, 7)) | static_cast<uint16_t>(sqlite3_column_int(st, 8)))
            });
        }
        sqlite3_finalize(st);
    }

    // open_shoulders (schedules JSON written by the master normalizer)
    if (sqlite3_prepare_v2(db, "SELECT zone_id, speed_limit_kmh, length_m, link_path, schedules FROM open_shoulders;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            shiori::SnetOpenShoulderZone z{};
            z.id = static_cast<uint32_t>(sqlite3_column_int64(st, 0));
            z.speed_limit_kmh = static_cast<uint16_t>(sqlite3_column_int(st, 1));
            z.length_m = static_cast<float>(sqlite3_column_double(st, 2));
            z.sched_begin = static_cast<uint32_t>(open_shoulder_scheds.size());
            const std::string sj = colText(st, 4);
            auto field = [&](size_t from, const char* key) -> std::string {
                const std::string pat = std::string("\"") + key + "\": \"";
                size_t p = sj.find(pat, from);
                if (p == std::string::npos) return {};
                p += pat.size();
                const size_t e = sj.find('"', p);
                return (e == std::string::npos) ? std::string{} : sj.substr(p, e - p);
            };
            auto intField = [&](size_t from, const char* key) -> unsigned {
                const std::string pat = std::string("\"") + key + "\": ";
                size_t p = sj.find(pat, from);
                return (p == std::string::npos) ? 0u : static_cast<unsigned>(std::strtoul(sj.c_str() + p + pat.size(), nullptr, 10));
            };
            size_t pos = 0;
            while ((pos = sj.find('{', pos)) != std::string::npos) {
                shiori::SnetOpenShoulderSched sc{};
                sc.start_mmdd = mmddFromText(field(pos, "date_from"));
                sc.end_mmdd = mmddFromText(field(pos, "date_to"));
                sc.start_hhmm = hhmmFromText(field(pos, "time_from"));
                sc.end_hhmm = hhmmFromText(field(pos, "time_to"));
                sc.weekday_flags = daysMaskFromText(field(pos, "days")) | intField(pos, "extra_day_flags");
                open_shoulder_scheds.push_back(sc);
                z.sched_count++;
                pos += 1;
            }
            const uint32_t zidx = static_cast<uint32_t>(open_shoulders.size());
            open_shoulders.push_back(z);
            for (uint32_t s : parseLinkPath(colText(st, 3))) {
                open_shoulder_states.push_back({s, zidx});
            }
        }
        sqlite3_finalize(st);
    }
    std::sort(open_shoulder_states.begin(), open_shoulder_states.end(), cmpKey32);

    // wildlife_zones
    if (sqlite3_prepare_v2(db, "SELECT zone_id, link_id, direction, offset_m, geom FROM wildlife_zones;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            const uint32_t gl = static_cast<uint32_t>(sqlite3_column_int64(st, 1));
            const bool se = colText(st, 2) != "backward";
            double lon = 0, lat = 0;
            const auto* gb = static_cast<const uint8_t*>(sqlite3_column_blob(st, 4));
            decodeGpkgPoint(gb, static_cast<size_t>(std::max(0, sqlite3_column_bytes(st, 4))), lon, lat);
            const auto p97 = shiori::GeoProjection::wgs84ToTwd97(lon, lat);
            roadkill.push_back({
                (gl << 1) | (se ? 0u : 1u),
                static_cast<uint32_t>(sqlite3_column_int64(st, 0)),
                static_cast<float>(p97.x), static_cast<float>(p97.y),
                static_cast<float>(sqlite3_column_double(st, 3)), 0
            });
        }
        sqlite3_finalize(st);
    }
    std::sort(roadkill.begin(), roadkill.end(), [](const auto& a, const auto& b) { return a.state < b.state; });

    // highway_facilities
    if (sqlite3_prepare_v2(db, "SELECT link_id, direction, name, facility_code, geom FROM highway_facilities;", -1, &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) {
            const uint32_t gl = static_cast<uint32_t>(sqlite3_column_int64(st, 0));
            const bool se = colText(st, 1) != "backward";
            double lon = 0, lat = 0;
            const auto* gb = static_cast<const uint8_t*>(sqlite3_column_blob(st, 4));
            decodeGpkgPoint(gb, static_cast<size_t>(std::max(0, sqlite3_column_bytes(st, 4))), lon, lat);
            const auto p97 = shiori::GeoProjection::wgs84ToTwd97(lon, lat);
            highway_facilities.push_back({
                (gl << 1) | (se ? 0u : 1u),
                static_cast<int32_t>(std::llround(p97.x)),
                static_cast<int32_t>(std::llround(p97.y)),
                str_pool.intern(colText(st, 2)),
                str_pool.intern(colText(st, 3)),
                0
            });
        }
        sqlite3_finalize(st);
    }

    // 8. Serialize 8-byte aligned SNET0001 file
    std::ofstream ofs(out_snet, std::ios::binary | std::ios::trunc);
    if (!ofs.is_open()) {
        std::cerr << "[SNET ERROR] Cannot open output: " << out_snet.string() << "\n";
        return false;
    }
    ofs.write(reinterpret_cast<const char*>(&hdr), sizeof(hdr));
    uint64_t file_pos = sizeof(hdr);

    auto writeSection = [&](shiori::SnetSectionId sid, const void* ptr, uint64_t count, size_t elem_size) {
        // Align to 8 bytes
        const uint64_t pad = (8u - (file_pos & 7u)) & 7u;
        if (pad > 0) {
            const char zeros[8]{};
            ofs.write(zeros, static_cast<std::streamsize>(pad));
            file_pos += pad;
        }
        const uint64_t nbytes = count * elem_size;
        hdr.sections[sid] = {file_pos, count, nbytes};
        if (nbytes > 0) {
            ofs.write(reinterpret_cast<const char*>(ptr), static_cast<std::streamsize>(nbytes));
            file_pos += nbytes;
        }
    };

    writeSection(shiori::SNET_SEC_NODES, nodes.data(), nodes.size(), sizeof(shiori::SnetNode));
    writeSection(shiori::SNET_SEC_LINKS, links.data(), links.size(), sizeof(shiori::SnetLink));
    writeSection(shiori::SNET_SEC_ADJ_EDGES, adj_edges.data(), adj_edges.size(), sizeof(shiori::SnetAdjEdge));
    writeSection(shiori::SNET_SEC_SHAPE_PTS, shape_pts.data(), shape_pts.size(), sizeof(shiori::SnetPoint97));
    writeSection(shiori::SNET_SEC_GRID_OFFSETS, grid_offsets.data(), grid_offsets.size(), sizeof(uint32_t));
    writeSection(shiori::SNET_SEC_GRID_LINKS, grid_links.data(), grid_links.size(), sizeof(uint32_t));
    writeSection(shiori::SNET_SEC_LANDMARK_FWD, lm_fwd.data(), lm_fwd.size(), sizeof(uint16_t));
    writeSection(shiori::SNET_SEC_LANDMARK_BWD, lm_bwd.data(), lm_bwd.size(), sizeof(uint16_t));
    writeSection(shiori::SNET_SEC_STATIC_PROHIBITED, static_prohibited.data(), static_prohibited.size(), sizeof(uint64_t));
    writeSection(shiori::SNET_SEC_TIME_DOMAINS, time_domains.data(), time_domains.size(), sizeof(shiori::SnetTimeDomain));
    writeSection(shiori::SNET_SEC_MULTI_NOTURN, multi_noturn.data(), multi_noturn.size(), sizeof(shiori::SnetMultiNoTurn));
    writeSection(shiori::SNET_SEC_NOTURN_BY_EXIT, noturn_by_exit.data(), noturn_by_exit.size(), sizeof(shiori::SnetKeyIndexPair));
    writeSection(shiori::SNET_SEC_NOTURN_BY_ENTRY, noturn_by_entry.data(), noturn_by_entry.size(), sizeof(shiori::SnetKeyIndexPair));
    writeSection(shiori::SNET_SEC_HOOK_TURNS, hook_turns.data(), hook_turns.size(), sizeof(uint32_t));
    writeSection(shiori::SNET_SEC_LANE_CONNS, lane_conns.data(), lane_conns.size(), sizeof(shiori::SnetLaneConn));
    writeSection(shiori::SNET_SEC_LANE_TARGETS, lane_targets.data(), lane_targets.size(), sizeof(uint32_t));
    writeSection(shiori::SNET_SEC_LANE_TEMPLATES, lane_templates.data(), lane_templates.size(), sizeof(shiori::SnetLaneTemplate));
    writeSection(shiori::SNET_SEC_SIGNPOSTS, signposts.data(), signposts.size(), sizeof(shiori::SnetSignpost));
    writeSection(shiori::SNET_SEC_SIGNPOST_STATES, signpost_states.data(), signpost_states.size(), sizeof(uint32_t));
    writeSection(shiori::SNET_SEC_SIGNPOST_BY_FIRST, signpost_by_first.data(), signpost_by_first.size(), sizeof(shiori::SnetKeyIndexPair));
    writeSection(shiori::SNET_SEC_JUNCTION_VIEWS, junction_views.data(), junction_views.size(), sizeof(shiori::SnetJunctionView));
    writeSection(shiori::SNET_SEC_JV_LINKS, jv_links.data(), jv_links.size(), sizeof(uint32_t));
    writeSection(shiori::SNET_SEC_JV_BY_START, jv_by_start.data(), jv_by_start.size(), sizeof(shiori::SnetKeyIndexPair));
    writeSection(shiori::SNET_SEC_JV_BY_FINAL, jv_by_final.data(), jv_by_final.size(), sizeof(shiori::SnetKey64IndexPair));
    writeSection(shiori::SNET_SEC_MILEAGES, mileages.data(), mileages.size(), sizeof(shiori::SnetMileage));
    writeSection(shiori::SNET_SEC_TRAFFIC_TD, traffic_td.data(), traffic_td.size(), sizeof(shiori::SnetTrafficTd));
    writeSection(shiori::SNET_SEC_OPEN_SHOULDERS, open_shoulders.data(), open_shoulders.size(), sizeof(shiori::SnetOpenShoulderZone));
    writeSection(shiori::SNET_SEC_OPEN_SHOULDER_SCHEDS, open_shoulder_scheds.data(), open_shoulder_scheds.size(), sizeof(shiori::SnetOpenShoulderSched));
    writeSection(shiori::SNET_SEC_OPEN_SHOULDER_STATES, open_shoulder_states.data(), open_shoulder_states.size(), sizeof(shiori::SnetKeyIndexPair));
    writeSection(shiori::SNET_SEC_ROADKILL, roadkill.data(), roadkill.size(), sizeof(shiori::SnetRoadkill));
    writeSection(shiori::SNET_SEC_HIGHWAY_FACILITIES, highway_facilities.data(), highway_facilities.size(), sizeof(shiori::SnetHighwayFacility));
    writeSection(shiori::SNET_SEC_STRING_POOL, str_pool.bytes().data(), str_pool.bytes().size(), 1);

    ofs.seekp(0, std::ios::beg);
    ofs.write(reinterpret_cast<const char*>(&hdr), sizeof(hdr));
    ofs.close();

    const double mb = static_cast<double>(file_pos) / (1024.0 * 1024.0);
    std::cout << "[SNET] Done: " << out_snet.string() << " (" << std::fixed << std::setprecision(2) << mb
              << " MB) in " << sec() << "s\n";
    return true;
}

} // namespace shiori_builder
