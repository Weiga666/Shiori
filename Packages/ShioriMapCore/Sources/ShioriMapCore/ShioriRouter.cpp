#include "ShioriMapCore/ShioriRouter.hpp"
#include "ShioriMapCore/VoiceKeys.hpp"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <ctime>
#include <limits>
#include <queue>
#include <unordered_map>

namespace shiori {

namespace {

constexpr float kInf = std::numeric_limits<float>::infinity();

void resolveEvalTime(const RouteOptions& opts, uint16_t& out_mmdd, uint16_t& out_hhmm, uint8_t& out_wday_bit) noexcept {
    if (opts.has_eval_time) {
        out_mmdd = opts.eval_mmdd;
        out_hhmm = opts.eval_hhmm;
        out_wday_bit = opts.eval_weekday_bit;
        return;
    }
    const std::time_t now = std::time(nullptr);
    std::tm local_tm{};
#if defined(_WIN32)
    localtime_s(&local_tm, &now);
#else
    localtime_r(&now, &local_tm);
#endif
    out_mmdd = static_cast<uint16_t>((local_tm.tm_mon + 1) * 100 + local_tm.tm_mday);
    out_hhmm = static_cast<uint16_t>(local_tm.tm_hour * 100 + local_tm.tm_min);
    out_wday_bit = static_cast<uint8_t>(1u << (local_tm.tm_wday % 7));
}

inline double angleDiffDeg(double a, double b) noexcept {
    return std::abs(std::fmod(a - b + 540.0, 360.0) - 180.0);
}

inline double signedAngleDeltaDeg(double from_brg, double to_brg) noexcept {
    double d = to_brg - from_brg;
    while (d > 180.0) d -= 360.0;
    while (d < -180.0) d += 360.0;
    return d;
}

// Bug #20 Fix: Computes true road chord bearing over ~22m of arc length (eliminating 1.5m-3m
// vertex quantization kinks at intersection flare nodes).
double polylineChordBearing(const std::vector<Twd97Coord>& poly, bool from_start, double target_arc_m = 22.0) noexcept {
    if (poly.size() < 2) return -1.0;
    if (from_start) {
        const Twd97Coord origin = poly.front();
        double acc = 0.0;
        for (size_t i = 0; i + 1 < poly.size(); ++i) {
            const double seg = GeoProjection::planarDistance(poly[i].x, poly[i].y, poly[i + 1].x, poly[i + 1].y);
            if (acc + seg >= target_arc_m && seg > 1e-6) {
                const double t = std::clamp((target_arc_m - acc) / seg, 0.0, 1.0);
                const double tx = poly[i].x + t * (poly[i + 1].x - poly[i].x);
                const double ty = poly[i].y + t * (poly[i + 1].y - poly[i].y);
                return GeoProjection::planarBearingDeg(origin.x, origin.y, tx, ty);
            }
            acc += seg;
        }
        if (acc < 0.2) return -1.0;
        return GeoProjection::planarBearingDeg(origin.x, origin.y, poly.back().x, poly.back().y);
    } else {
        const Twd97Coord tip = poly.back();
        double acc = 0.0;
        for (size_t i = poly.size() - 1; i > 0; --i) {
            const double seg = GeoProjection::planarDistance(poly[i].x, poly[i].y, poly[i - 1].x, poly[i - 1].y);
            if (acc + seg >= target_arc_m && seg > 1e-6) {
                const double t = std::clamp((target_arc_m - acc) / seg, 0.0, 1.0);
                const double sx = poly[i].x + t * (poly[i - 1].x - poly[i].x);
                const double sy = poly[i].y + t * (poly[i - 1].y - poly[i].y);
                return GeoProjection::planarBearingDeg(sx, sy, tip.x, tip.y);
            }
            acc += seg;
        }
        if (acc < 0.2) return -1.0;
        return GeoProjection::planarBearingDeg(poly.front().x, poly.front().y, tip.x, tip.y);
    }
}

double walkRouteChordBearing(const std::vector<Twd97Coord>& route_pts, size_t anchor_idx,
                             size_t min_idx, size_t max_idx, bool forward, double target_arc_m = 22.0) noexcept {
    if (route_pts.size() < 2 || anchor_idx >= route_pts.size()) return -1.0;
    const Twd97Coord anchor = route_pts[anchor_idx];
    double acc = 0.0;
    if (forward) {
        const size_t limit = std::min(max_idx, route_pts.size() - 1);
        if (anchor_idx >= limit) return -1.0;
        for (size_t i = anchor_idx; i < limit; ++i) {
            const double seg = GeoProjection::planarDistance(
                route_pts[i].x, route_pts[i].y, route_pts[i + 1].x, route_pts[i + 1].y);
            if (acc + seg >= target_arc_m && seg > 1e-6) {
                const double t = std::clamp((target_arc_m - acc) / seg, 0.0, 1.0);
                const double tx = route_pts[i].x + t * (route_pts[i + 1].x - route_pts[i].x);
                const double ty = route_pts[i].y + t * (route_pts[i + 1].y - route_pts[i].y);
                return GeoProjection::planarBearingDeg(anchor.x, anchor.y, tx, ty);
            }
            acc += seg;
        }
        if (acc < 0.2) return -1.0;
        return GeoProjection::planarBearingDeg(anchor.x, anchor.y, route_pts[limit].x, route_pts[limit].y);
    } else {
        const size_t floor_idx = std::min(min_idx, anchor_idx);
        if (anchor_idx <= floor_idx) return -1.0;
        for (size_t i = anchor_idx; i > floor_idx; --i) {
            const double seg = GeoProjection::planarDistance(
                route_pts[i].x, route_pts[i].y, route_pts[i - 1].x, route_pts[i - 1].y);
            if (acc + seg >= target_arc_m && seg > 1e-6) {
                const double t = std::clamp((target_arc_m - acc) / seg, 0.0, 1.0);
                const double sx = route_pts[i].x + t * (route_pts[i - 1].x - route_pts[i].x);
                const double sy = route_pts[i].y + t * (route_pts[i - 1].y - route_pts[i].y);
                return GeoProjection::planarBearingDeg(sx, sy, anchor.x, anchor.y);
            }
            acc += seg;
        }
        if (acc < 0.2) return -1.0;
        return GeoProjection::planarBearingDeg(route_pts[floor_idx].x, route_pts[floor_idx].y, anchor.x, anchor.y);
    }
}

// Bug #20 Fix: Normalize Taiwan boulevard section suffixes ("一段".."十段", "(快車道)", "(慢車道)")
// so crossing e.g. 仁愛路三段 -> 仁愛路四段 on a straight corridor never emits a false turn!
std::string normalizeRoadBaseName(const std::string& raw) {
    std::string s = raw;
    auto stripSuffix = [&](const char* suffix) {
        const size_t slen = std::strlen(suffix);
        if (s.size() >= slen && s.compare(s.size() - slen, slen, suffix) == 0) {
            s.resize(s.size() - slen);
            return true;
        }
        return false;
    };
    stripSuffix("(\xE5\xBF\xAB\xE8\xBB\x8A\xE9\x81\x93)"); // (快車道)
    stripSuffix("(\xE6\x85\xA2\xE8\xBB\x8A\xE9\x81\x93)"); // (慢車道)
    stripSuffix("\xE5\xBF\xAB\xE8\xBB\x8A\xE9\x81\x93");   // 快車道
    stripSuffix("\xE6\x85\xA2\xE8\xBB\x8A\xE9\x81\x93");   // 慢車道
    static constexpr const char* kSections[] = {
        "\xE4\xB8\x80\xE6\xAE\xB5", "\xE4\xBA\x8C\xE6\xAE\xB5", "\xE4\xB8\x89\xE6\xAE\xB5",
        "\xE5\x9B\x9B\xE6\xAE\xB5", "\xE4\xBA\x94\xE6\xAE\xB5", "\xE5\x85\xAD\xE6\xAE\xB5",
        "\xE4\xB8\x83\xE6\xAE\xB5", "\xE5\x85\xAB\xE6\xAE\xB5", "\xE4\xB9\x9D\xE6\xAE\xB5",
        "\xE5\x8D\x81\xE6\xAE\xB5"
    };
    for (const char* sec : kSections) {
        if (stripSuffix(sec)) break;
    }
    return s;
}

inline bool isAsciiDigitR(char c) noexcept {
    return c >= '0' && c <= '9';
}

inline bool isAlleyCharAtR(std::string_view s, size_t pos, size_t& out_step_back) noexcept {
    const char c = s[pos];
    if (isAsciiDigitR(c) || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) {
        out_step_back = 1;
        return true;
    }
    if (pos >= 2 &&
        static_cast<uint8_t>(s[pos - 2]) == 0xE4 &&
        static_cast<uint8_t>(s[pos - 1]) == 0xB9 &&
        static_cast<uint8_t>(s[pos]) == 0x8B) { // "之"
        out_step_back = 3;
        return true;
    }
    return false;
}

inline bool endsWithAnyR(std::string_view s, std::initializer_list<std::string_view> suffixes) noexcept {
    for (std::string_view suf : suffixes) {
        if (s.size() >= suf.size() && s.substr(s.size() - suf.size()) == suf) return true;
    }
    return false;
}

std::string normalizeTaiwanRoadText(std::string_view input) {
    std::string out;
    out.reserve(input.size());
    for (size_t i = 0; i < input.size();) {
        const uint8_t b0 = static_cast<uint8_t>(input[i]);
        if (b0 == ' ' || b0 == '\t' || b0 == '\r' || b0 == '\n') {
            ++i;
            continue;
        }
        // UTF-8 "臺" -> "台"
        if (i + 2 < input.size() && b0 == 0xE8 &&
            static_cast<uint8_t>(input[i + 1]) == 0x87 &&
            static_cast<uint8_t>(input[i + 2]) == 0xBA) {
            out.append("\xE5\x8F\xB0");
            i += 3;
            continue;
        }
        // Fullwidth ASCII -> Halfwidth ASCII
        if (i + 2 < input.size() && b0 == 0xEF) {
            const uint8_t b1 = static_cast<uint8_t>(input[i + 1]);
            const uint8_t b2 = static_cast<uint8_t>(input[i + 2]);
            if (b1 == 0xBC && b2 >= 0x81 && b2 <= 0xBF) {
                out.push_back(static_cast<char>(b2 - 0x60));
                i += 3;
                continue;
            }
            if (b1 == 0xBD && b2 >= 0x80 && b2 <= 0x9E) {
                out.push_back(static_cast<char>(b2 - 0x20));
                i += 3;
                continue;
            }
        }
        out.push_back(static_cast<char>(b0));
        ++i;
    }
    static constexpr const char* kArabicSec[9] = {
        "1\xE6\xAE\xB5", "2\xE6\xAE\xB5", "3\xE6\xAE\xB5",
        "4\xE6\xAE\xB5", "5\xE6\xAE\xB5", "6\xE6\xAE\xB5",
        "7\xE6\xAE\xB5", "8\xE6\xAE\xB5", "9\xE6\xAE\xB5"
    };
    static constexpr const char* kChineseSec[9] = {
        "\xE4\xB8\x80\xE6\xAE\xB5", "\xE4\xBA\x8C\xE6\xAE\xB5", "\xE4\xB8\x89\xE6\xAE\xB5",
        "\xE5\x9B\x9B\xE6\xAE\xB5", "\xE4\xBA\x94\xE6\xAE\xB5", "\xE5\x85\xAD\xE6\xAE\xB5",
        "\xE4\xB8\x83\xE6\xAE\xB5", "\xE5\x85\xAB\xE6\xAE\xB5", "\xE4\xB9\x9D\xE6\xAE\xB5"
    };
    for (int k = 0; k < 9; ++k) {
        const std::string_view from = kArabicSec[k];
        const std::string_view to = kChineseSec[k];
        size_t pos = 0;
        while ((pos = out.find(from, pos)) != std::string::npos) {
            out.replace(pos, from.size(), to);
            pos += to.size();
        }
    }
    return out;
}

void stripLaneAnnotationsR(std::string& s) {
    while (!s.empty() && s.back() == ')') {
        const size_t open = s.rfind('(');
        if (open == std::string::npos) break;
        s.erase(open);
    }
    static constexpr const char* kLaneSuffixes[] = {
        "\xE6\xA9\x9F\xE6\x85\xA2\xE8\xBB\x8A\xE9\x81\x93", // 機慢車道
        "\xE5\xBF\xAB\xE8\xBB\x8A\xE9\x81\x93",             // 快車道
        "\xE6\x85\xA2\xE8\xBB\x8A\xE9\x81\x93",             // 慢車道
        "\xE6\xA9\x9F\xE8\xBB\x8A\xE9\x81\x93"              // 機車道
    };
    bool stripped = true;
    while (stripped) {
        stripped = false;
        for (const char* suf : kLaneSuffixes) {
            const size_t slen = std::strlen(suf);
            if (s.size() > slen && s.compare(s.size() - slen, slen, suf) == 0) {
                s.erase(s.size() - slen);
                stripped = true;
                break;
            }
        }
    }
}

void splitLaneAndSubAlleyR(std::string_view alley_raw, std::string& out_lane, std::string& out_sub) {
    out_lane.clear();
    out_sub.clear();
    if (alley_raw.empty()) return;
    std::string a = normalizeTaiwanRoadText(alley_raw);
    static constexpr std::string_view kXiang = "\xE5\xB7\xB7"; // 巷
    static constexpr std::string_view kNong = "\xE5\xBC\x84";  // 弄
    const size_t xp = a.find(kXiang);
    if (xp != std::string::npos) {
        out_lane = a.substr(0, xp + kXiang.size());
        const size_t np = a.find(kNong, xp + kXiang.size());
        if (np != std::string::npos) {
            out_sub = a.substr(xp + kXiang.size(), (np + kNong.size()) - (xp + kXiang.size()));
        }
    } else {
        const size_t np = a.find(kNong);
        if (np != std::string::npos) {
            out_sub = a.substr(0, np + kNong.size());
        }
    }
}

void splitRoadAndAlleyR(std::string_view raw, std::string& out_road, std::string& out_alley) {
    out_road.clear();
    out_alley.clear();
    if (raw.empty()) return;
    std::string rem = normalizeTaiwanRoadText(raw);
    stripLaneAnnotationsR(rem);
    if (rem.empty()) return;

    // Strip optional leading postal code and county prefix
    size_t p0 = 0;
    while (p0 < rem.size() && isAsciiDigitR(rem[p0])) ++p0;
    if (p0 > 0 && p0 <= 6 && p0 < rem.size()) rem.erase(0, p0);
    static constexpr const char* kCounties[] = {
        "\xE5\x8F\xB0\xE5\x8C\x97\xE5\xB8\x82", "\xE6\x96\xB0\xE5\x8C\x97\xE5\xB8\x82",
        "\xE6\xA1\x83\xE5\x9C\x92\xE5\xB8\x82", "\xE5\x8F\xB0\xE4\xB8\xAD\xE5\xB8\x82",
        "\xE5\x8F\xB0\xE5\x8D\x97\xE5\xB8\x82", "\xE9\xAB\x98\xE9\x9B\x84\xE5\xB8\x82",
        "\xE5\x9F\xBA\xE9\x9A\x86\xE5\xB8\x82", "\xE6\x96\xB0\xE7\xAB\xB9\xE5\xB8\x82",
        "\xE5\x98\x89\xE7\xBE\xA9\xE5\xB8\x82", "\xE6\x96\xB0\xE7\xAB\xB9\xE7\xB8\xA3",
        "\xE8\x8B\x97\xE6\xA0\x97\xE7\xB8\xA3", "\xE5\xBD\xB0\xE5\x8C\x96\xE7\xB8\xA3",
        "\xE5\x8D\x97\xE6\x8A\x95\xE7\xB8\xA3", "\xE9\x9B\xB2\xE6\x9E\x97\xE7\xB8\xA3",
        "\xE5\x98\x89\xE7\xBE\xA9\xE7\xB8\xA3", "\xE5\xB1\x8F\xE6\x9D\xB1\xE7\xB8\xA3",
        "\xE5\xAE\x9C\xE8\x98\xAD\xE7\xB8\xA3", "\xE8\x8A\xB1\xE8\x93\xAE\xE7\xB8\xA3",
        "\xE5\x8F\xB0\xE6\x9D\xB1\xE7\xB8\xA3", "\xE6\xBE\x8E\xE6\xB9\x96\xE7\xB8\xA3",
        "\xE9\x87\x91\xE9\x96\x80\xE7\xB8\xA3", "\xE9\x80\xA3\xE6\xB1\x9F\xE7\xB8\xA3"
    };
    for (const char* cname : kCounties) {
        const size_t clen = std::strlen(cname);
        if (rem.size() > clen && rem.compare(0, clen, cname) == 0) {
            rem.erase(0, clen);
            break;
        }
    }

    static constexpr std::string_view kXiang = "\xE5\xB7\xB7"; // 巷
    static constexpr std::string_view kNong = "\xE5\xBC\x84";  // 弄
    const size_t xp = rem.find(kXiang);
    const size_t np = rem.find(kNong);
    size_t first_pos = std::string::npos;
    size_t first_len = 0;
    bool first_is_xiang = false;
    if (xp != std::string::npos && (np == std::string::npos || xp < np)) {
        first_pos = xp;
        first_len = kXiang.size();
        first_is_xiang = true;
    } else if (np != std::string::npos) {
        first_pos = np;
        first_len = kNong.size();
    }

    if (first_pos != std::string::npos && first_pos > 0) {
        size_t tok_start = first_pos;
        while (tok_start > 0) {
            size_t step = 0;
            if (!isAlleyCharAtR(rem, tok_start - 1, step)) break;
            tok_start -= step;
        }
        if (tok_start < first_pos && tok_start >= 3) {
            std::string road_cand = rem.substr(0, tok_start);
            stripLaneAnnotationsR(road_cand);
            size_t alley_end = first_pos + first_len;
            if (first_is_xiang && np != std::string::npos && np > alley_end) {
                size_t scan = np;
                bool ok = (scan > alley_end);
                while (scan > alley_end && ok) {
                    size_t step = 0;
                    if (!isAlleyCharAtR(rem, scan - 1, step) || scan < alley_end + step) {
                        ok = false;
                        break;
                    }
                    scan -= step;
                }
                if (ok && scan == alley_end) alley_end = np + kNong.size();
            }
            out_road = std::move(road_cand);
            out_alley = rem.substr(tok_start, alley_end - tok_start);
            return;
        }
    }

    // Split doorplate number if present after 路/街/道/段/線
    for (size_t i = 3; i < rem.size(); ++i) {
        if (isAsciiDigitR(rem[i]) &&
            endsWithAnyR(std::string_view(rem.data(), i),
                         {"\xE8\xB7\xAF", "\xE8\xA1\x97", "\xE9\x81\x93", "\xE6\xAE\xB5", "\xE7\xB7\x9A"})) {
            out_road = rem.substr(0, i);
            stripLaneAnnotationsR(out_road);
            return;
        }
    }
    out_road = std::move(rem);
}

enum class DestRoadMatchKind : uint8_t {
    ExactFull = 0,
    SameLane = 1,
    SameBaseRoad = 2,
    Unnamed = 3,
    Mismatch = 4
};

struct DestRoadHint {
    bool has_hint = false;
    bool has_alley = false;
    std::string road;
    std::string base_road;
    std::string lane;
    std::string sub_alley;
};

DestRoadHint buildDestRoadHint(const RouteOptions& opts) {
    DestRoadHint h{};
    std::string embedded_alley;
    splitRoadAndAlleyR(opts.dest_road_name, h.road, embedded_alley);
    if (!opts.dest_alley_token.empty()) {
        splitLaneAndSubAlleyR(opts.dest_alley_token, h.lane, h.sub_alley);
    } else if (!embedded_alley.empty()) {
        splitLaneAndSubAlleyR(embedded_alley, h.lane, h.sub_alley);
    }
    h.base_road = normalizeRoadBaseName(h.road);
    h.has_alley = !h.lane.empty() || !h.sub_alley.empty();
    h.has_hint = !h.road.empty() || h.has_alley;
    return h;
}

DestRoadMatchKind classifyDestRoadMatch(const DestRoadHint& hint, std::string_view raw_link_name) {
    if (raw_link_name.empty()) return DestRoadMatchKind::Unnamed;
    std::string link_road, link_alley, link_lane, link_sub;
    splitRoadAndAlleyR(raw_link_name, link_road, link_alley);
    splitLaneAndSubAlleyR(link_alley, link_lane, link_sub);
    if (link_road.empty() && link_lane.empty() && link_sub.empty()) {
        return DestRoadMatchKind::Unnamed;
    }

    const bool link_has_alley = !link_lane.empty() || !link_sub.empty();
    if (!hint.has_alley) {
        // Non-alley destination MUST NEVER match a lane/alley link (e.g. 仁愛路四段 vs 仁愛路四段112巷)!
        if (link_has_alley) return DestRoadMatchKind::Mismatch;
        if (!hint.road.empty() && link_road == hint.road) return DestRoadMatchKind::ExactFull;
        if (!hint.base_road.empty() && !link_road.empty() && normalizeRoadBaseName(link_road) == hint.base_road) {
            return DestRoadMatchKind::SameBaseRoad;
        }
        return DestRoadMatchKind::Mismatch;
    }

    // Alley/sub-alley destination
    if (!hint.road.empty() && link_road != hint.road) {
        // Different base/section road
        return DestRoadMatchKind::Mismatch;
    }
    if (link_lane == hint.lane && link_sub == hint.sub_alley) {
        return DestRoadMatchKind::ExactFull;
    }
    if (!hint.lane.empty() && link_lane == hint.lane && !hint.sub_alley.empty() && link_sub.empty()) {
        return DestRoadMatchKind::SameLane;
    }
    return DestRoadMatchKind::Mismatch;
}

bool projectPointOntoPolyline(const std::vector<Twd97Coord>& poly,
                              const Twd97Coord& pt,
                              Twd97Coord& out_proj,
                              double& out_dist_m,
                              double& out_frac,
                              double& out_arc_m,
                              double& out_total_len_m) noexcept {
    if (poly.size() < 2) return false;
    double total_len = 0.0;
    double min_d2 = 1e18;
    double best_arc = 0.0;
    Twd97Coord best_pt = poly.front();
    for (size_t k = 0; k + 1 < poly.size(); ++k) {
        const double ax = poly[k].x, ay = poly[k].y;
        const double bx = poly[k + 1].x, by = poly[k + 1].y;
        const double vx = bx - ax, vy = by - ay;
        const double l2 = vx * vx + vy * vy;
        const double sl = std::sqrt(l2);
        const double t = (l2 > 1e-6) ? std::clamp(((pt.x - ax) * vx + (pt.y - ay) * vy) / l2, 0.0, 1.0) : 0.0;
        const double px = ax + t * vx, py = ay + t * vy;
        const double d2 = (pt.x - px) * (pt.x - px) + (pt.y - py) * (pt.y - py);
        if (d2 < min_d2) {
            min_d2 = d2;
            best_pt = {px, py};
            best_arc = total_len + t * sl;
        }
        total_len += sl;
    }
    out_proj = best_pt;
    out_dist_m = std::sqrt(min_d2);
    out_arc_m = best_arc;
    out_total_len_m = total_len;
    out_frac = (total_len > 1e-3) ? std::clamp(best_arc / total_len, 0.0, 1.0) : 0.0;
    return true;
}

// Local tangent bearing strictly within a single directed link polyline (NEVER crosses link endpoints/corners!)
double localTangentBearingOnLink(const std::vector<Twd97Coord>& dir_poly, double arc_m) noexcept {
    if (dir_poly.size() < 2) return 0.0;
    std::vector<double> cum(dir_poly.size(), 0.0);
    for (size_t k = 0; k + 1 < dir_poly.size(); ++k) {
        cum[k + 1] = cum[k] + GeoProjection::planarDistance(
            dir_poly[k].x, dir_poly[k].y, dir_poly[k + 1].x, dir_poly[k + 1].y);
    }
    const double total = cum.back();
    if (total < 1e-3) return 0.0;
    const double clamped = std::clamp(arc_m, 0.0, total);
    size_t seg_k = 0;
    for (size_t k = 0; k + 1 < dir_poly.size(); ++k) {
        seg_k = k;
        if (clamped <= cum[k + 1] + 1e-6) break;
    }
    if (cum[seg_k + 1] - cum[seg_k] >= 2.0) {
        return GeoProjection::planarBearingDeg(
            dir_poly[seg_k].x, dir_poly[seg_k].y, dir_poly[seg_k + 1].x, dir_poly[seg_k + 1].y);
    }
    // Micro-segment smoothing strictly inside dir_poly [0, size-1]
    size_t lo = seg_k;
    size_t hi = seg_k + 1;
    while (cum[hi] - cum[lo] < 8.0 && (lo > 0 || hi + 1 < dir_poly.size())) {
        if (hi + 1 < dir_poly.size() && (lo == 0 || (cum[hi + 1] - clamped) <= (clamped - cum[lo - 1]))) {
            ++hi;
        } else if (lo > 0) {
            --lo;
        } else {
            break;
        }
    }
    if (GeoProjection::planarDistance(dir_poly[lo].x, dir_poly[lo].y, dir_poly[hi].x, dir_poly[hi].y) > 1e-3) {
        return GeoProjection::planarBearingDeg(dir_poly[lo].x, dir_poly[lo].y, dir_poly[hi].x, dir_poly[hi].y);
    }
    return GeoProjection::planarBearingDeg(dir_poly.front().x, dir_poly.front().y, dir_poly.back().x, dir_poly.back().y);
}

// Signed lateral offset of `raw_dest` relative to travel tangent bearing (+ = left, - = right in ENU).
inline double computeSignedLateralOffsetM(const Twd97Coord& raw_dest,
                                          const Twd97Coord& proj_pt,
                                          double tangent_brg_deg) noexcept {
    constexpr double kDegToRad = 3.14159265358979323846 / 180.0;
    const double rad = tangent_brg_deg * kDegToRad;
    const double vx = std::sin(rad);
    const double vy = std::cos(rad);
    const double dx = raw_dest.x - proj_pt.x;
    const double dy = raw_dest.y - proj_pt.y;
    return vx * dy - vy * dx;
}

struct DestCandidate {
    uint32_t global_link_id = UINT32_MAX;
    bool forward_se = true;
    double fraction_along_link = 0.0; // fraction along original SE link polyline
    Twd97Coord projected_pt{};
    double distance_m = 0.0;
    double tangent_brg_dir = 0.0;
    double signed_lat_m = 0.0;
    bool road_matched = false;
    bool has_opposite_carriageway = false;
    bool is_grade_sep = false;
    bool has_alley = false;
    std::string norm_key;  // normalized road + alley key for opposite-carriageway grouping
    std::string base_road; // normalized base road name (without section/alley) for section-boundary pairing
    float dest_state_penalty_sec = 0.0f;
    float total_seed_cost_sec = 0.0f;
    uint32_t entry_node = 0;
};

template <typename EdgeCostFn>
std::vector<DestCandidate> collectDestinationCandidates(
    const SnetRoadGraph& net,
    const Twd97Coord& dest_twd,
    const RouteOptions& opts,
    const DestRoadHint& hint,
    double radius_m,
    EdgeCostFn&& edge_cost_fn,
    const RoadSnapResult* force_guard_snap = nullptr) {
    auto raw_snaps = net.collectCandidateSnaps(
        dest_twd.x, dest_twd.y, opts.vehicle, RoadLayerFilter::Auto, radius_m, opts.unlock_bigbike_freeway, 256);

    auto hasLinkInRaw = [&](uint32_t lid) -> bool {
        for (const auto& rs : raw_snaps) {
            if (rs.global_link_id == lid) return true;
        }
        return false;
    };

    uint32_t valid_pinned_gl = UINT32_MAX;
    if (opts.has_pinned_dest_link && opts.pinned_dest_link_id < net.linkCount()) {
        const uint32_t pin_gl = opts.pinned_dest_link_id;
        const auto& pin_cl = net.link(pin_gl);
        if ((pin_cl.allowSE() || pin_cl.allowES()) &&
            SnetRoadGraph::isVehicleAllowed(pin_cl, opts.vehicle, opts.unlock_bigbike_freeway)) {
            const std::string pin_name = net.roadName(pin_cl.name_str_off);
            const bool name_ok = !hint.has_hint ||
                (classifyDestRoadMatch(hint, pin_name) <= DestRoadMatchKind::SameBaseRoad);
            if (name_ok) {
                const auto poly = net.linkPolyline(pin_gl);
                Twd97Coord proj{};
                double dist = 0.0, frac = 0.0, arc = 0.0, tot = 0.0;
                if (projectPointOntoPolyline(poly, dest_twd, proj, dist, frac, arc, tot) && dist <= radius_m) {
                    valid_pinned_gl = pin_gl;
                    if (!hasLinkInRaw(pin_gl)) {
                        RoadSnapResult pr{};
                        pr.global_link_id = pin_gl;
                        pr.link_length_m = pin_cl.length_m;
                        pr.projected_pt = proj;
                        pr.distance_m = dist;
                        pr.fraction_along_link = frac;
                        pr.road_name = pin_name;
                        pr.road_frc = pin_cl.frc;
                        pr.is_elevated = pin_cl.isElevated();
                        pr.is_ramp = pin_cl.isRamp();
                        pr.is_tunnel = pin_cl.isTunnel() || pin_cl.isUnderpass() || pin_cl.isTrueTunnel();
                        raw_snaps.push_back(std::move(pr));
                    }
                }
            }
        }
    }

    if (force_guard_snap != nullptr && force_guard_snap->global_link_id < net.linkCount() &&
        !hasLinkInRaw(force_guard_snap->global_link_id)) {
        raw_snaps.push_back(*force_guard_snap);
    }

    if (raw_snaps.empty()) {
        if (auto fb = net.snapToRoad(dest_twd.x, dest_twd.y, opts.vehicle, RoadLayerFilter::Auto,
                                     500.0, std::nullopt, opts.unlock_bigbike_freeway)) {
            raw_snaps.push_back(*fb);
        }
    }
    if (raw_snaps.empty()) return {};

    // Precompute nearby road-class context for class-based anti-alley & frontage safeguards
    bool has_frc7_within_35m = false;
    bool has_major_within_30m = false;
    bool has_arterial_within_28m = false;
    bool has_public_road_within_75m = false;
    bool has_exact_minor_or_rest_match = false;
    double min_dist_surface_open = 1e9;
    for (const auto& rs : raw_snaps) {
        const auto& cl = net.link(rs.global_link_id);
        const bool gsep = cl.isElevated() || cl.isRamp() || cl.isTunnel() || cl.isUnderpass() || cl.isTrueTunnel();
        const std::string rn = net.roadName(cl.name_str_off);
        if (hint.has_hint && (cl.frc >= 9u || cl.isRestrictedLane())) {
            if (rs.global_link_id == valid_pinned_gl ||
                classifyDestRoadMatch(hint, rn) <= DestRoadMatchKind::SameLane) {
                has_exact_minor_or_rest_match = true;
            }
        }
        if (gsep || cl.isRestrictedLane()) continue;
        min_dist_surface_open = std::min(min_dist_surface_open, rs.distance_m);
        if (cl.frc <= 7u && rs.distance_m <= 75.0) has_public_road_within_75m = true;
        if (cl.frc <= 7u && rs.distance_m <= 35.0) has_frc7_within_35m = true;
        if (cl.frc <= 7u && rs.distance_m <= 30.0) has_major_within_30m = true;
        if (cl.frc <= 5u && rs.distance_m <= 28.0) {
            std::string tmp_r, tmp_a;
            splitRoadAndAlleyR(rn, tmp_r, tmp_a);
            if (tmp_a.empty()) has_arterial_within_28m = true;
        }
    }

    std::vector<DestCandidate> cands;
    cands.reserve(raw_snaps.size() * 2);
    for (const auto& rs : raw_snaps) {
        const uint32_t gl = rs.global_link_id;
        const auto& cl = net.link(gl);
        const bool gsep = cl.isElevated() || cl.isRamp() || cl.isTunnel() || cl.isUnderpass() || cl.isTrueTunnel();
        const std::string rname = net.roadName(cl.name_str_off);
        std::string l_road, l_alley;
        splitRoadAndAlleyR(rname, l_road, l_alley);
        const std::string norm_key = l_road + l_alley;
        const std::string base_road = normalizeRoadBaseName(l_road);
        const bool link_has_alley = !l_alley.empty();
        const auto poly_se = net.linkPolyline(gl);
        if (poly_se.size() < 2) continue;
        double total_len = 0.0;
        for (size_t k = 0; k + 1 < poly_se.size(); ++k) {
            total_len += GeoProjection::planarDistance(
                poly_se[k].x, poly_se[k].y, poly_se[k + 1].x, poly_se[k + 1].y);
        }

        const auto addDir = [&](bool fwd_se) {
            auto dir_poly = poly_se;
            if (!fwd_se) std::reverse(dir_poly.begin(), dir_poly.end());
            const double frac_dir = fwd_se ? rs.fraction_along_link : (1.0 - rs.fraction_along_link);
            const double tang_brg = localTangentBearingOnLink(dir_poly, frac_dir * total_len);
            const double slat = computeSignedLateralOffsetM(dest_twd, rs.projected_pt, tang_brg);

            DestCandidate dc{};
            dc.global_link_id = gl;
            dc.forward_se = fwd_se;
            dc.fraction_along_link = rs.fraction_along_link;
            dc.projected_pt = rs.projected_pt;
            dc.distance_m = rs.distance_m;
            dc.tangent_brg_dir = tang_brg;
            dc.signed_lat_m = slat;
            dc.is_grade_sep = gsep;
            dc.has_alley = link_has_alley;
            dc.norm_key = norm_key;
            dc.base_road = base_road;
            dc.entry_node = fwd_se ? cl.u_node : cl.v_node;
            cands.push_back(std::move(dc));
        };
        if (cl.allowSE()) addDir(true);
        if (cl.allowES()) addDir(false);
    }

    // Detect divided opposite-direction carriageways for every LEFT-side surface candidate (`signed_lat_m >= 1.0`):
    // - Handles one-way + one-way divided boulevards, fast+slow lanes (even if fast lane is tagged bidirectional),
    //   mixed one-way + two-way divided transitions (e.g. 復興街), curved/diagonal junction entries on the wrong
    //   carriageway (e.g. 光復南路100號, angleDiff >= 100 deg), section-boundary splits (same base_road),
    //   and unnamed anti-parallel divided corridors (angleDiff >= 150 deg, sep <= 45m).
    // - Never falsely flags genuine single-direction one-way streets (e.g. 信義路四段), since all same-road
    //   links there travel in the same direction (angleDiff < 45 deg) and have no right-side partner.
    for (size_t i = 0; i < cands.size(); ++i) {
        auto& ci = cands[i];
        if (ci.signed_lat_m < 1.0 || ci.is_grade_sep) continue;
        const auto& cli = net.link(ci.global_link_id);
        if (cli.isRestrictedLane()) continue;
        for (size_t j = 0; j < cands.size(); ++j) {
            if (i == j) continue;
            const auto& cj = cands[j];
            if (cj.global_link_id == ci.global_link_id) continue;
            if (cj.is_grade_sep || cj.signed_lat_m > -1.0) continue;
            const auto& clj = net.link(cj.global_link_id);
            if (clj.isRestrictedLane()) continue;

            const double sep_m = GeoProjection::planarDistance(
                ci.projected_pt.x, ci.projected_pt.y, cj.projected_pt.x, cj.projected_pt.y);
            if (sep_m > 80.0) continue;

            const double ang = angleDiffDeg(ci.tangent_brg_dir, cj.tangent_brg_dir);
            const bool exact_same_road = !ci.norm_key.empty() && (cj.norm_key == ci.norm_key);
            const bool same_base_arterial = !ci.has_alley && !cj.has_alley &&
                                            !ci.base_road.empty() && (cj.base_road == ci.base_road) &&
                                            sep_m <= 60.0;
            const bool unnamed_antiparallel = (ci.norm_key.empty() || cj.norm_key.empty()) &&
                                              cli.frc <= 6u && clj.frc <= 6u &&
                                              std::abs(static_cast<int>(cli.frc) - static_cast<int>(clj.frc)) <= 1 &&
                                              ang >= 150.0 && sep_m <= 45.0 &&
                                              cj.distance_m <= ci.distance_m + 20.0;
            if ((exact_same_road && ang >= 100.0) ||
                (same_base_arterial && ang >= 115.0) ||
                unnamed_antiparallel) {
                ci.has_opposite_carriageway = true;
                break;
            }
        }
    }

    // Collect context for No-Hint frontage/right-side protection & soft-pin opposite-carriageway exemption.
    bool has_right_arterial_within_28m = false;
    std::vector<std::string> near_frontage_norm_keys;
    std::vector<std::string> near_frontage_base_roads;
    if (!hint.has_hint && min_dist_surface_open < 1e8) {
        for (const auto& dc : cands) {
            if (dc.is_grade_sep) continue;
            const auto& cl = net.link(dc.global_link_id);
            if (cl.isRestrictedLane()) continue;
            if (cl.frc <= 5u && !dc.has_alley && dc.distance_m <= 28.0 && dc.signed_lat_m <= -1.0) {
                has_right_arterial_within_28m = true;
            }
            if (dc.distance_m <= min_dist_surface_open + 12.0) {
                if (!dc.norm_key.empty()) near_frontage_norm_keys.push_back(dc.norm_key);
                if (!dc.has_alley && !dc.base_road.empty()) near_frontage_base_roads.push_back(dc.base_road);
            }
        }
    }

    auto matchesNearFrontageRoad = [&](const DestCandidate& dc) -> bool {
        if (!dc.norm_key.empty()) {
            for (const auto& nk : near_frontage_norm_keys) {
                if (nk == dc.norm_key) return true;
            }
        }
        if (!dc.has_alley && !dc.base_road.empty()) {
            for (const auto& br : near_frontage_base_roads) {
                if (br == dc.base_road) return true;
            }
        }
        return false;
    };

    // If a soft (non-strict) pinned_dest_link_id sits strictly on the LEFT-side carriageway of a divided
    // road while prefer_right_side_arrival is enabled, allow its same-road RIGHT-side opposite carriageway
    // to compete without paying the +180s non-pinned penalty!
    bool soft_pin_wrong_side_divided = false;
    std::string pinned_norm_key;
    std::string pinned_base_road;
    if (valid_pinned_gl != UINT32_MAX && opts.prefer_right_side_arrival && !opts.strict_pinned_dest) {
        bool saw_pin = false;
        bool all_pin_wrong_div = true;
        for (const auto& dc : cands) {
            if (dc.global_link_id != valid_pinned_gl) continue;
            saw_pin = true;
            if (pinned_norm_key.empty()) pinned_norm_key = dc.norm_key;
            if (pinned_base_road.empty() && !dc.has_alley) pinned_base_road = dc.base_road;
            if (!(dc.signed_lat_m >= 1.0 && dc.has_opposite_carriageway)) {
                all_pin_wrong_div = false;
            }
        }
        soft_pin_wrong_side_divided = saw_pin && all_pin_wrong_div;
    }

    // Pre-pass: compute match quality & minimum distance among matched surface candidates so that:
    //   1) `SameLane` / `SameBaseRoad` candidates 20..60m away NEVER steal from an `ExactFull` or explicitly
    //      pinned link right in front of the doorplate when `prefer_right_side_arrival` penalizes its Left dir.
    //   2) Adjacent same-road blocks 30..80m away NEVER short-stop ahead of the doorplate link just to evade
    //      a right-side block loop (e.g. L426240 at 56m vs L426241 at 8m).
    bool has_exact_full_surface_match = false;
    double min_matched_surface_dist = 1e9;
    std::vector<DestRoadMatchKind> cand_match_kinds(cands.size(), DestRoadMatchKind::Unnamed);
    for (size_t i = 0; i < cands.size(); ++i) {
        const auto& dc = cands[i];
        const auto& cl = net.link(dc.global_link_id);
        const bool is_pin = (dc.global_link_id == valid_pinned_gl);
        if (hint.has_hint) {
            cand_match_kinds[i] = is_pin
                ? DestRoadMatchKind::ExactFull
                : classifyDestRoadMatch(hint, net.roadName(cl.name_str_off));
            if (!dc.is_grade_sep && !cl.isRestrictedLane()) {
                if (cand_match_kinds[i] == DestRoadMatchKind::ExactFull) {
                    has_exact_full_surface_match = true;
                    min_matched_surface_dist = std::min(min_matched_surface_dist, dc.distance_m);
                } else if (!has_exact_full_surface_match &&
                           cand_match_kinds[i] <= DestRoadMatchKind::SameBaseRoad) {
                    min_matched_surface_dist = std::min(min_matched_surface_dist, dc.distance_m);
                }
            }
        }
    }
    if (has_exact_full_surface_match) {
        min_matched_surface_dist = 1e9;
        for (size_t i = 0; i < cands.size(); ++i) {
            const auto& dc = cands[i];
            const auto& cl = net.link(dc.global_link_id);
            if (!dc.is_grade_sep && !cl.isRestrictedLane() &&
                cand_match_kinds[i] == DestRoadMatchKind::ExactFull) {
                min_matched_surface_dist = std::min(min_matched_surface_dist, dc.distance_m);
            }
        }
    }

    // Compute dest_state_penalty_sec (seconds; NEVER added to reported ETA or distance!)
    // Strict penalty ordering invariant:
    //   Matched+Right (~10s) < Matched+TwoWayLeft (+110..240s) < Matched+DividedLeft (+480s) < RoadMismatch (+560s)
    // so A* prefers looping onto the right side of the matched road, gracefully degrades to Left on true
    // dead-ends / extreme detours, and NEVER abandons the matched road for an unrelated cross-street!
    for (size_t i = 0; i < cands.size(); ++i) {
        auto& dc = cands[i];
        const auto& cl = net.link(dc.global_link_id);
        float pen = 0.0f;

        const bool is_explicit_pin = (dc.global_link_id == valid_pinned_gl);
        const bool is_soft_pin_right_partner =
            soft_pin_wrong_side_divided && !is_explicit_pin && dc.signed_lat_m <= -1.0 && !dc.is_grade_sep &&
            ((!pinned_norm_key.empty() && dc.norm_key == pinned_norm_key) ||
             (!pinned_base_road.empty() && !dc.has_alley && dc.base_road == pinned_base_road));
        bool is_exact_full_match = false;

        if (hint.has_hint) {
            if (is_explicit_pin || is_soft_pin_right_partner) {
                pen += 0.0f;
                dc.road_matched = true;
                is_exact_full_match = true;
            } else {
                const auto mk = cand_match_kinds[i];
                switch (mk) {
                    case DestRoadMatchKind::ExactFull:
                        pen += 0.0f;
                        dc.road_matched = true;
                        is_exact_full_match = true;
                        break;
                    case DestRoadMatchKind::SameLane:
                        pen += has_exact_full_surface_match ? 160.0f : 18.0f;
                        dc.road_matched = true;
                        break;
                    case DestRoadMatchKind::SameBaseRoad:
                        pen += has_exact_full_surface_match ? 200.0f : 35.0f;
                        dc.road_matched = true;
                        break;
                    case DestRoadMatchKind::Mismatch:
                        pen += 560.0f;
                        dc.road_matched = false;
                        break;
                    case DestRoadMatchKind::Unnamed:
                        pen += 580.0f;
                        dc.road_matched = false;
                        break;
                }
                if (valid_pinned_gl != UINT32_MAX && !is_soft_pin_right_partner) {
                    pen += 140.0f;
                }
            }
        } else if (is_explicit_pin || is_soft_pin_right_partner) {
            dc.road_matched = true;
        } else if (valid_pinned_gl != UINT32_MAX) {
            // Honor an explicit verified pinned_dest_link_id when no road-name hint competes with it
            pen += 180.0f;
        }

        // Road-class & grade-separation safeguards (skip grade-sep penalty only when caller explicitly pins this link)
        if (dc.is_grade_sep && !is_explicit_pin) pen += 150.0f;
        // Only penalize restricted/campus lanes when a road-name hint is present or a public road lies within 75m;
        // pins dropped deep inside a campus/compound (>75m from any public road) remain cleanly routable inside.
        if (cl.isRestrictedLane() && (hint.has_hint || has_public_road_within_75m)) pen += 90.0f;
        if (!is_exact_full_match && !is_explicit_pin) {
            if (cl.frc >= 10u) pen += 60.0f;
            else if (cl.frc == 9u && has_frc7_within_35m) pen += 40.0f;
        }
        if (!hint.has_alley && cl.frc >= 8u && has_major_within_30m) pen += 120.0f;
        // Prevent No-Hint arterial pins (Google Maps / map tap / POI) from escaping into a rear/side named alley
        // (many Taiwan alleys are tagged frc=7 in OSM!) when a major arterial lies right in front of the building.
        if (!hint.has_alley && has_arterial_within_28m && dc.has_alley && cl.frc >= 7u &&
            (hint.has_hint || (min_dist_surface_open < 1e8 && dc.distance_m >= min_dist_surface_open + 8.0))) {
            pen += 280.0f;
        }

        // Taiwan right-hand-traffic arrival side penalty
        if (opts.prefer_right_side_arrival && dc.signed_lat_m >= 1.0) {
            if (dc.has_opposite_carriageway) {
                // Physical divided boulevard / opposite carriageway: never stop across a median unless right-side is unreachable
                pen += 480.0f;
            } else if (cl.allowSE() && cl.allowES()) {
                // Two-way road: require clear lateral offset (>= 1.5m) so centerline pins (ArrivalSide::Ahead)
                // never trigger needless U-turns; calibrated by road hierarchy so urban arterials & streets
                // loop/U-turn to arrive Right while true dead-ends or multi-km rural detours gracefully stay Left.
                if (dc.signed_lat_m >= 1.5) {
                    if (cl.frc <= 5u) {
                        pen += 240.0f;
                    } else if (cl.frc <= 7u) {
                        pen += 180.0f;
                    } else {
                        pen += 110.0f;
                    }
                }
            } else if (!hint.has_hint && has_right_arterial_within_28m && (cl.frc >= 7u || dc.has_alley)) {
                // No-hint pin next to a major arterial: prevent a one-way side/back alley (Left) from beating the arterial (Right)
                pen += 180.0f;
            }
        }

        // When the destination explicitly matches a frc>=9 lane or restricted_lane campus road, offset the
        // one-time A* entry gate surcharge (+150s/+210s) on non-matching candidates so routing genuinely enters it.
        if (hint.has_hint && has_exact_minor_or_rest_match && !dc.road_matched) {
            pen += 210.0f;
        }

        // Prevent same-road short-stopping onto an adjacent block 30..80m away from the actual doorplate link
        // just to evade a right-side block loop (while leaving <= 15m margin for divided carriageway width!).
        if (hint.has_hint && dc.road_matched && !dc.is_grade_sep && min_matched_surface_dist < 1e8) {
            const double match_excess_m = dc.distance_m - min_matched_surface_dist;
            if (match_excess_m > 15.0) {
                pen += static_cast<float>((match_excess_m - 15.0) * 6.0);
            }
        }

        // When no road-name hint is given and no frc<=7 street lies within 35m (pin dropped deep inside an
        // alley block), prevent A* from stopping on a completely different street >20m farther away just
        // to evade the frc>=9 gate surcharge (+150s) and rat-running edge multiplier.
        if (!hint.has_hint && !has_frc7_within_35m && !has_major_within_30m &&
            min_dist_surface_open < 1e8 && dc.distance_m > min_dist_surface_open + 20.0) {
            pen += 220.0f;
        }

        // When no road-name hint is given (Google Maps / map tap / POI without parsed road name), deter
        // unrelated far-away streets/alleys from hijacking the destination to evade a right-side block loop
        // on the actual frontage road, while exempting same-road opposite carriageways.
        if (!hint.has_hint && valid_pinned_gl == UINT32_MAX && min_dist_surface_open < 1e8 &&
            !dc.is_grade_sep && !matchesNearFrontageRoad(dc)) {
            const double excess_m = dc.distance_m - min_dist_surface_open;
            if (excess_m > 12.0) {
                pen += static_cast<float>((excess_m - 12.0) * 8.0);
            }
        }

        // Geometric distance cost: 0.8 s/m within 40m, plus 1.0 s/m progressive slope beyond 40m
        // (max 158s at 110m — well below the +560s road-name mismatch penalty).
        const double extra_dist_m = std::max(0.0, dc.distance_m - 40.0);
        pen += static_cast<float>(dc.distance_m * 0.8 + extra_dist_m * 1.0);
        dc.dest_state_penalty_sec = pen;

        const double partial_frac = dc.forward_se ? dc.fraction_along_link : (1.0 - dc.fraction_along_link);
        dc.total_seed_cost_sec = pen + static_cast<float>(partial_frac * edge_cost_fn(dc.global_link_id, cl, dc.forward_se));
    }

    if (opts.has_pinned_dest_link && opts.strict_pinned_dest) {
        if (valid_pinned_gl == UINT32_MAX) {
            return {};
        }
        cands.erase(
            std::remove_if(cands.begin(), cands.end(),
                           [&](const DestCandidate& dc) { return dc.global_link_id != valid_pinned_gl; }),
            cands.end());
        return cands;
    }

    std::sort(cands.begin(), cands.end(), [](const DestCandidate& a, const DestCandidate& b) {
        if (a.dest_state_penalty_sec != b.dest_state_penalty_sec) {
            return a.dest_state_penalty_sec < b.dest_state_penalty_sec;
        }
        return a.distance_m < b.distance_m;
    });
    if (cands.size() > 32) {
        cands.resize(32);
    }
    return cands;
}

void populateArrivalInfo(RouteResult& res,
                         Wgs84Coord raw_dest,
                         const Twd97Coord& dest_twd,
                         const DestCandidate& win_cand,
                         const SnetRoadGraph& net) {
    res.raw_destination = raw_dest;
    res.snapped_destination = GeoProjection::twd97ToWgs84(win_cand.projected_pt.x, win_cand.projected_pt.y);
    res.destination_link_id = win_cand.global_link_id;
    auto win_poly = net.linkPolyline(win_cand.global_link_id);
    if (!win_cand.forward_se) std::reverse(win_poly.begin(), win_poly.end());
    double total_len = 0.0;
    for (size_t k = 0; k + 1 < win_poly.size(); ++k) {
        total_len += GeoProjection::planarDistance(
            win_poly[k].x, win_poly[k].y, win_poly[k + 1].x, win_poly[k + 1].y);
    }
    const double frac_dir = win_cand.forward_se ? win_cand.fraction_along_link : (1.0 - win_cand.fraction_along_link);
    const double hdg = localTangentBearingOnLink(win_poly, frac_dir * total_len);
    const double slat = computeSignedLateralOffsetM(dest_twd, win_cand.projected_pt, hdg);
    res.destination_approach_heading_deg = hdg;
    res.destination_lateral_offset_m = slat;
    if (slat >= 2.0) {
        res.arrival_side = ArrivalSide::Left;
    } else if (slat <= -2.0) {
        res.arrival_side = ArrivalSide::Right;
    } else {
        res.arrival_side = ArrivalSide::Ahead;
    }
    res.destination_road_matched = win_cand.road_matched;
}

// Bug #20 Fix: Check whether transition_node has an alternative vehicle-allowed outgoing branch
// continuing straighter (a genuine multi-branch fork, aligning with direction classifier).
bool hasCompetingStraightBranch(const SnetRoadGraph& net, uint32_t node_id,
                                uint32_t prev_gl, uint32_t cur_gl,
                                double prev_bearing, double chosen_abs_delta,
                                VehicleType vt, bool unlock_bigbike) {
    if (prev_bearing < 0.0 || node_id >= net.nodeCount()) return false;
    const auto& nd = net.node(node_id);
    const auto& edges = net.adjEdges();
    for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
        const auto& e = edges[ei];
        if (e.link_id == prev_gl || e.link_id == cur_gl) continue;
        const auto& alt = net.link(e.link_id);
        if (!SnetRoadGraph::isVehicleAllowed(alt, vt, unlock_bigbike)) continue;
        auto alt_poly = net.linkPolyline(e.link_id);
        if (!e.forward_se) std::reverse(alt_poly.begin(), alt_poly.end());
        const double alt_brg = polylineChordBearing(alt_poly, true, 22.0);
        if (alt_brg < 0.0) continue;
        const double alt_abs = std::abs(signedAngleDeltaDeg(prev_bearing, alt_brg));
        if (alt_abs <= 28.0 || alt_abs + 10.0 < chosen_abs_delta) {
            return true;
        }
    }
    return false;
}

// Bug #72 Fix: Detects shallow Y-shaped diverging forks (e.g. ZhongAn Bridge parallel/diverging decks)
// where two or more forward-drivable branches split at a small angle (< 30 deg) without crossing into a turn.
// Strictly requires legal outgoing travel direction (allowSE/allowES) and filters out minor surface alleys
// or straight-through boulevard continuations (preserving Bug #20).
// Returns -1 (keep left), +1 (keep right), or 0 (no diverging fork).
int detectDivergingForkSide(const SnetRoadGraph& net, uint32_t node_id,
                            uint32_t prev_gl, uint32_t cur_gl,
                            double prev_bearing, double cur_bearing,
                            VehicleType vt, bool unlock_bigbike) {
    if (prev_bearing < 0.0 || cur_bearing < 0.0 || node_id >= net.nodeCount()) return 0;
    const auto& cur_cl = net.link(cur_gl);
    const auto& prev_cl = net.link(prev_gl);
    const double chosen_delta = signedAngleDeltaDeg(prev_bearing, cur_bearing);
    // Item #1 (v1.0.20) Fix: When entering a curved viaduct ramp that turns right alongside a parallel surface road
    // (e.g. 敦化南路快車道 -> 敦化南路入口匝道 vs 基隆路三段, +21 deg vs +48 deg), allow wider ramp fork angles
    // so the ramp is still accurately classified as LEFT of the competing branch (fork_side = -1 -> 靠左上匝道)!
    const double max_chosen_delta = cur_cl.isRamp() ? 72.0 : 48.0;
    const double max_alt_delta = cur_cl.isRamp() ? 85.0 : 45.0;
    if (std::abs(chosen_delta) > max_chosen_delta) return 0;

    const bool on_elevated_or_highway =
        cur_cl.frc <= 1 || prev_cl.frc <= 1 ||
        cur_cl.isElevated() || prev_cl.isElevated() ||
        cur_cl.isRamp() || prev_cl.isRamp();
    const std::string cur_base = (cur_cl.name_str_off != 0) ? normalizeRoadBaseName(net.roadName(cur_cl.name_str_off)) : "";
    const std::string prev_base = (prev_cl.name_str_off != 0) ? normalizeRoadBaseName(net.roadName(prev_cl.name_str_off)) : "";
    const bool surface_name_changed = (!cur_base.empty() && !prev_base.empty() && cur_base != prev_base);
    // On a flat surface city boulevard (not elevated/bridge/ramp/expressway), driving straight (< 12 deg)
    // without changing road name past a side slip lane or viaduct ramp must NOT emit Keep Left/Right (Bug #20),
    // EXCEPT when a dedicated fast lane genuinely Y-splits into TWO diverging fast-lane carriageways
    // (e.g. 敦化南路二段快車道 left branch to Keelung Viaduct ramp vs right branch to Keelung Rd surface)!
    const bool fast_lane_split_only =
        (!on_elevated_or_highway && std::abs(chosen_delta) < 12.0 && !surface_name_changed &&
         cur_cl.isFastLane() && prev_cl.isFastLane());
    if (!on_elevated_or_highway && std::abs(chosen_delta) < 12.0 && !surface_name_changed && !fast_lane_split_only) {
        return 0;
    }

    const auto& nd = net.node(node_id);
    const auto& edges = net.adjEdges();
    bool has_alt_left = false;
    bool has_alt_right = false;
    double max_sep = 0.0;
    // When entering a ramp at a shallow parallel-gore fork (e.g. 祥和路 -> 中安大橋入口匝道, where the gore diverges
    // +9.6 deg over the first 15m before running nearly parallel at 30m -> 6.3 deg), measure BOTH branches over the
    // same 15m gore chord so left-side on-ramps are NEVER misclassified as default 靠右上匝道!
    double cur_gore_brg = cur_bearing;
    if (cur_cl.isRamp()) {
        for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
            const auto& e = edges[ei];
            if (e.link_id != cur_gl) continue;
            auto cpoly = net.linkPolyline(cur_gl);
            if (!e.forward_se) std::reverse(cpoly.begin(), cpoly.end());
            const double b15 = polylineChordBearing(cpoly, true, 15.0);
            if (b15 >= 0.0) cur_gore_brg = b15;
            break;
        }
    }
    const double min_edge_sep = cur_cl.isRamp() ? 3.5 : 6.0;
    const double min_final_sep = cur_cl.isRamp() ? 3.5 : 6.5;

    for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
        const auto& e = edges[ei];
        if (e.link_id == prev_gl || e.link_id == cur_gl) continue;
        const auto& alt = net.link(e.link_id);
        // Critical: alternative branch MUST be drivable OUT of node_id (not an oncoming or merging one-way link!)
        if (!(e.forward_se ? alt.allowSE() : alt.allowES())) continue;
        if (!SnetRoadGraph::isVehicleAllowed(alt, vt, unlock_bigbike)) continue;
        if (net.isTurnProhibited(prev_gl, e.link_id)) continue;
        if (alt.isRoundabout()) continue;
        if (fast_lane_split_only && !alt.isFastLane()) continue;
        // On surface corridors, ignore internal intersection box stubs (fac==11); when entering a ramp,
        // keep fac==11 if it is the competing surface road (e.g. 敦化南路快車道 -> 敦化南路入口匝道 vs 基隆路三段)!
        if (alt.isJunctionInternal() && !cur_cl.isRamp()) continue;

        // Ignore minor side streets / alleys branching off a major road
        if (!on_elevated_or_highway && !fast_lane_split_only && !alt.isRamp() && !alt.isElevated() && cur_cl.frc > 3) {
            continue;
        }
        // When entering a high-class viaduct/highway ramp (frc 1-2) from a surface arterial (prev_cl.frc 4-6),
        // the competing surface continuation has alt.frc ~= prev_cl.frc, NOT an alley — do not filter it out!
        const uint8_t ref_frc = cur_cl.isRamp() ? std::max(cur_cl.frc, prev_cl.frc) : cur_cl.frc;
        if (alt.frc >= ref_frc + 2 && !alt.isRamp() && !alt.isElevated()) {
            continue;
        }
        // Driving straight on a main highway/expressway (!isRamp) past an off-ramp or lower-class exit
        // on the same road name with tiny deflection (< 10 deg) is NOT a Y-fork — do not nag at every passed exit!
        if (!cur_cl.isRamp() && (alt.isRamp() || alt.frc > cur_cl.frc) &&
            std::abs(chosen_delta) < 10.0 && !cur_base.empty() && cur_base == prev_base) {
            continue;
        }
        auto alt_poly = net.linkPolyline(e.link_id);
        if (!e.forward_se) std::reverse(alt_poly.begin(), alt_poly.end());
        const double alt_brg30 = polylineChordBearing(alt_poly, true, 30.0);
        const double alt_brg15 = cur_cl.isRamp() ? polylineChordBearing(alt_poly, true, 15.0) : -1.0;
        const double alt_brg = (cur_cl.isRamp() && alt_brg15 >= 0.0) ? alt_brg15 : alt_brg30;
        if (alt_brg < 0.0) continue;
        const double alt_delta = signedAngleDeltaDeg(prev_bearing, alt_brg);
        if (std::abs(alt_delta) > max_alt_delta) continue;
        double sep = signedAngleDeltaDeg(cur_cl.isRamp() ? cur_gore_brg : cur_bearing, alt_brg);
        if (cur_cl.isRamp() && alt_brg30 >= 0.0) {
            const double sep30 = signedAngleDeltaDeg(cur_bearing, alt_brg30);
            if (std::abs(sep30) > std::abs(sep)) sep = sep30;
        }
        if (std::abs(sep) < min_edge_sep) continue;
        if (cur_cl.isRamp() && std::abs(sep) > 55.0) continue;
        max_sep = std::max(max_sep, std::abs(sep));
        if (sep > 0.0) {
            has_alt_right = true;
        } else {
            has_alt_left = true;
        }
    }
    if (max_sep < min_final_sep) return 0;
    if (has_alt_right && !has_alt_left) return -1; // Keep Left
    if (has_alt_left && !has_alt_right) return +1; // Keep Right
    if (has_alt_left && has_alt_right) {
        if (chosen_delta <= -6.0) return -1;
        if (chosen_delta >= 6.0) return +1;
    }
    return 0;
}

// Thread-local generation-stamped workspace for Directed-Edge Bidirectional A* (DEF-02):
// State ID `s = (global_link_id << 1) | (forward_se ? 0u : 1u)`.
// Eliminates O(N) zero-fill overhead per route while guaranteeing thread-safe concurrent routing!
struct EdgeAStarWorkspace {
    uint32_t gen = 1;
    std::vector<uint32_t> seen_f;
    std::vector<uint32_t> seen_b;
    std::vector<float> g_f;
    std::vector<float> g_b;
    std::vector<float> dist_f;
    std::vector<uint32_t> parent_f;
    std::vector<uint32_t> parent_b;
    std::vector<uint32_t> dest_idx_b;
    std::vector<uint8_t> closed_f;
    std::vector<uint8_t> closed_b;

    void prepare(size_t num_states) {
        if (seen_f.size() < num_states) {
            seen_f.assign(num_states, 0);
            seen_b.assign(num_states, 0);
            g_f.resize(num_states, kInf);
            g_b.resize(num_states, kInf);
            dist_f.resize(num_states, kInf);
            parent_f.resize(num_states, UINT32_MAX);
            parent_b.resize(num_states, UINT32_MAX);
            dest_idx_b.resize(num_states, UINT32_MAX);
            closed_f.resize(num_states, 0);
            closed_b.resize(num_states, 0);
        }
        ++gen;
        if (gen == 0) {
            std::fill(seen_f.begin(), seen_f.end(), 0u);
            std::fill(seen_b.begin(), seen_b.end(), 0u);
            gen = 1;
        }
    }

    inline float getGf(uint32_t s) const noexcept { return (seen_f[s] == gen) ? g_f[s] : kInf; }
    inline float getGb(uint32_t s) const noexcept { return (seen_b[s] == gen) ? g_b[s] : kInf; }
    inline float getDistF(uint32_t s) const noexcept { return (seen_f[s] == gen) ? dist_f[s] : kInf; }
    inline uint32_t getDestIdxB(uint32_t s) const noexcept { return (seen_b[s] == gen) ? dest_idx_b[s] : UINT32_MAX; }
    inline bool isClosedF(uint32_t s) const noexcept { return (seen_f[s] == gen) && (closed_f[s] != 0); }
    inline bool isClosedB(uint32_t s) const noexcept { return (seen_b[s] == gen) && (closed_b[s] != 0); }

    inline void setF(uint32_t s, float cost, uint32_t par, float dist_m = 0.0f) noexcept {
        seen_f[s] = gen;
        g_f[s] = cost;
        dist_f[s] = dist_m;
        parent_f[s] = par;
        closed_f[s] = 0;
    }

    inline void setB(uint32_t s, float cost, uint32_t par, uint32_t dest_idx = UINT32_MAX) noexcept {
        seen_b[s] = gen;
        g_b[s] = cost;
        parent_b[s] = par;
        dest_idx_b[s] = dest_idx;
        closed_b[s] = 0;
    }
};

// Slices a TWD97 polyline between arc-length fractions [f0, f1] (where 0 <= f0 <= f1 <= 1)
std::vector<Twd97Coord> slicePolylineSubrange(const std::vector<Twd97Coord>& poly, double f0, double f1) {
    if (poly.size() < 2) return poly;
    double total = 0.0;
    std::vector<double> cum(poly.size(), 0.0);
    for (size_t i = 0; i + 1 < poly.size(); ++i) {
        total += GeoProjection::planarDistance(poly[i].x, poly[i].y, poly[i + 1].x, poly[i + 1].y);
        cum[i + 1] = total;
    }
    if (total < 1e-3) return {poly.front(), poly.back()};

    const double d0 = std::clamp(f0, 0.0, 1.0) * total;
    const double d1 = std::clamp(f1, 0.0, 1.0) * total;
    auto interpAt = [&](double target_d) -> Twd97Coord {
        for (size_t i = 0; i + 1 < poly.size(); ++i) {
            if (target_d <= cum[i + 1] || i + 2 == poly.size()) {
                const double seg = cum[i + 1] - cum[i];
                const double t = (seg > 1e-6) ? std::clamp((target_d - cum[i]) / seg, 0.0, 1.0) : 0.0;
                return {poly[i].x + t * (poly[i + 1].x - poly[i].x),
                        poly[i].y + t * (poly[i + 1].y - poly[i].y)};
            }
        }
        return poly.back();
    };

    std::vector<Twd97Coord> out;
    out.push_back(interpAt(d0));
    for (size_t i = 1; i + 1 < poly.size(); ++i) {
        if (cum[i] > d0 + 0.05 && cum[i] < d1 - 0.05) {
            out.push_back(poly[i]);
        }
    }
    out.push_back(interpAt(d1));
    return out;
}

// Realistic Taiwan travel time (seconds) for accurate ETA (Bug #13 + Req #67 Offline Traffic DB).
// Accounts for urban traffic density by road class (FRC), signal delay, and offline traffic profiles.
double realisticEdgeTravelSeconds(const SnetRoadGraph& net, uint32_t global_link_id,
                                  const SnetLink& cl, bool forward_se,
                                  const RouteOptions& opts,
                                  uint16_t eval_mmdd, uint16_t eval_hhmm, uint8_t eval_wday_bit,
                                  double* out_freeflow_sec = nullptr,
                                  uint8_t* out_traffic_los = nullptr) noexcept {
    uint8_t posted = forward_se ? cl.speed_se : cl.speed_es;
    if (posted == 0) posted = std::max<uint8_t>(cl.speed_se, cl.speed_es);
    if (posted < 15) posted = (cl.frc >= 7) ? 25 : 40;

    // Empirical Taiwan moving cruise-to-posted speed factor by FRC
    // (Paired with explicit per-signal wait + turn delay below so urban stops are NOT double-counted!)
    double factor = 0.62;
    if (cl.frc == 0) {
        factor = 0.90; // National Freeway (~90-100 km/h on 100-110 limit)
    } else if (cl.frc == 1) {
        factor = 0.84; // Urban Elevated Expressway / Provincial Expressway
    } else if (cl.frc == 2) {
        factor = 0.74; // Highway / Ramp / Major Interchange
    } else if (cl.frc <= 4) {
        factor = 0.68; // Primary Arterial / County Road
    } else if (cl.frc <= 6) {
        factor = 0.62; // Urban Main Street
    } else if (cl.frc == 7) {
        factor = 0.54; // Local Street
    } else {
        factor = 0.45; // Narrow Alley
    }

    double base_kmh = static_cast<double>(posted) * factor;
    if (cl.isRamp()) base_kmh = std::min(base_kmh, 36.0);
    if (cl.isRoundabout()) base_kmh = std::min(base_kmh, 28.0);
    if (opts.vehicle == VehicleType::Scooter) {
        base_kmh = std::min(base_kmh, (cl.frc <= 2) ? 58.0 : 42.0);
    }
    base_kmh = std::max(base_kmh, 12.0);

    const bool has_tl = forward_se ? cl.hasTrafficLightSE() : cl.hasTrafficLightES();
    // Avoid double-counting traffic lights on tiny internal intersection-box / divided-median stubs (< 24m)
    // where OSM tags `highway=traffic_signals` on both sides of the exact same divided intersection!
    const bool count_tl = has_tl && cl.frc >= 2 && !cl.isJunctionInternal() && cl.length_m >= 24u;
    const double tl_sec = count_tl ? 11.0 : 0.0;
    const double freeflow_sec = static_cast<double>(cl.length_m) / (base_kmh * (1000.0 / 3600.0)) + tl_sec;
    if (out_freeflow_sec) *out_freeflow_sec = freeflow_sec;

    double eff_kmh = base_kmh;
    uint8_t los = 0u;
    if (opts.use_offline_traffic) {
        const TrafficLinkStatus ts = net.queryOfflineTraffic(global_link_id, forward_se, eval_mmdd, eval_hhmm, eval_wday_bit);
        los = ts.los;
        if (ts.is_monitored && ts.speed_kmh > 0u && ts.los >= 3u) {
            eff_kmh = std::min(eff_kmh, static_cast<double>(ts.speed_kmh));
            eff_kmh = std::max(eff_kmh, 8.0);
        }
    }
    if (out_traffic_los) *out_traffic_los = los;

    double sec = static_cast<double>(cl.length_m) / (eff_kmh * (1000.0 / 3600.0)) + tl_sec;
    if (count_tl && los >= 4u) {
        // Extra queue cycle wait at congested signalized intersections
        sec += (los >= 5u) ? 10.0 : 5.0;
    }
    return sec;
}

// Fast O(1) planar bearing of a directed link using endpoint nodes (zero geometry decompression in A* loop!)
inline double linkChordBearingDeg(const SnetRoadGraph& net, const SnetLink& cl, bool forward_se) noexcept {
    const auto& n0 = net.node(forward_se ? cl.u_node : cl.v_node);
    const auto& n1 = net.node(forward_se ? cl.v_node : cl.u_node);
    return GeoProjection::planarBearingDeg(n0.x, n0.y, n1.x, n1.y);
}

// Market-mainstream turn & hierarchy transition cost (Valhalla / OSRM style, in real driving seconds).
// Clean, physically interpretable costs without stacked defensive magic multipliers.
inline float turnTransitionPenaltySec(const SnetRoadGraph& net,
                                      uint32_t in_gl,
                                      const SnetLink& in_cl, bool in_se,
                                      const SnetLink& out_cl, bool out_se,
                                      const RouteOptions& opts,
                                      float* out_real_turn_sec = nullptr) noexcept {
    const double b_in = linkChordBearingDeg(net, in_cl, in_se);
    const double b_out = linkChordBearingDeg(net, out_cl, out_se);
    double delta = b_out - b_in;
    while (delta > 180.0) delta -= 360.0;
    while (delta < -180.0) delta += 360.0;
    const double abs_d = std::abs(delta);

    float real_turn = 0.0f;
    float routing_extra = 0.0f;
    if (abs_d >= 135.0) {
        real_turn = 14.0f;
        // Standard mainstream U-turn deterrence (~30s normal, ~49s on reroute)
        routing_extra = opts.is_reroute ? 35.0f : 16.0f;
        // Deter geometrically implausible >=150° parallel fast<->slow or layer gore hairpin spikes
        const bool is_layer_gore_hairpin = (in_cl.isElevated() != out_cl.isElevated()) && abs_d >= 135.0;
        const bool is_parallel_lane_gore_hairpin = abs_d >= 150.0 && (
            (in_cl.isFastLane() && out_cl.isSlowLane()) ||
            (in_cl.isSlowLane() && out_cl.isFastLane()) ||
            ((in_cl.isFastLane() || in_cl.isSlowLane() || out_cl.isFastLane() || out_cl.isSlowLane()) &&
             in_cl.name_str_off != 0u && in_cl.name_str_off == out_cl.name_str_off));
        if (is_layer_gore_hairpin || is_parallel_lane_gore_hairpin) {
            routing_extra += 180.0f;
        }
    } else if (abs_d >= 122.0) {
        // Acute hairpin reversal (122..135 deg, e.g. T-junction dual-carriageway stub reversal):
        // prevent bypassing signalized/two-stage turns via sharp hairpin shortcuts.
        real_turn = 12.0f;
        routing_extra = opts.is_reroute ? 28.0f : 14.0f;
    } else if (delta <= -45.0) {
        real_turn = 8.0f;  // Left turn yielding to oncoming traffic
        routing_extra = (opts.vehicle == VehicleType::Scooter) ? 4.0f : 2.0f;
        // White-plate scooter two-stage left turn adds ~1 signal cycle (~22s real + 3s routing)
        if (opts.vehicle == VehicleType::Scooter &&
            !in_cl.isElevated() && in_cl.frc >= 2u &&
            !out_cl.isRamp() && !out_cl.isRoundabout() &&
            net.hasHookTurn(in_gl, in_se)) {
            real_turn += 22.0f;
            routing_extra += 3.0f;
        }
    } else if (delta >= 55.0) {
        real_turn = 4.0f;  // Right turn yielding to crosswalk
        routing_extra = 1.0f;
    } else if (abs_d >= 25.0) {
        real_turn = 1.0f;
    }

    // Mainstream hierarchy transition cost (Valhalla standard): deter residential/alley rat-running off major roads
    if (in_cl.frc <= 4 && out_cl.frc >= 7) {
        routing_extra += 14.0f;
    }
    // Campus / private / service-road & service-area rat-running deterrence (routing_extra only — never inflates ETA!):
    // - Legitimate destinations inside a campus/private driveway pay entry ONCE (cancels out across gates).
    // - Legitimate origins leaving a campus/private driveway pay exit ONCE.
    // - Through-traffic cutting across pays BOTH entry + exit!
    // Gate 1 Conditions #2 & #3:
    //   * Mutually exclusive `std::max` (NO +840s double-stacking of RestrictedLane + frc>=9!).
    //   * Exempt ramps, junction connectors, roundabouts, underpasses, tunnels, service areas, and
    //     short signalized crossings (length <= 35m with either SE or ES signal) from frc>=9 gate penalty.
    auto isExemptServiceTransition = [](const SnetLink& cl) noexcept -> bool {
        if (cl.isRamp() || cl.isJunctionInternal() || cl.isRoundabout() ||
            cl.isUnderpass() || cl.isTunnel() || cl.form() == SnetRoadForm::ServiceArea) {
            return true;
        }
        if (cl.frc == 9u && cl.length_m <= 35u &&
            (cl.hasTrafficLightSE() || cl.hasTrafficLightES()) &&
            !cl.isRestrictedLane()) {
            return true;
        }
        return false;
    };
    if (in_cl.form() != SnetRoadForm::ServiceArea && out_cl.form() == SnetRoadForm::ServiceArea) {
        routing_extra += std::max(240.0f, net.routingParams().add_cost_enter_service_area_sec);
    }
    float gate_pen = 0.0f;
    if (!in_cl.isRestrictedLane() && out_cl.isRestrictedLane()) {
        gate_pen = std::max(gate_pen, 210.0f);
    } else if (in_cl.isRestrictedLane() && !out_cl.isRestrictedLane()) {
        gate_pen = std::max(gate_pen, 210.0f);
    }
    const bool in_svc = (in_cl.frc >= 9u) && !isExemptServiceTransition(in_cl);
    const bool out_svc = (out_cl.frc >= 9u) && !isExemptServiceTransition(out_cl);
    if (!in_svc && out_svc) {
        if (in_cl.frc <= 7u) gate_pen = std::max(gate_pen, 150.0f);
        else if (in_cl.frc == 8u) gate_pen = std::max(gate_pen, 90.0f);
    } else if (in_svc && !out_svc) {
        if (out_cl.frc <= 7u) gate_pen = std::max(gate_pen, 150.0f);
        else if (out_cl.frc == 8u) gate_pen = std::max(gate_pen, 90.0f);
    }
    routing_extra += gate_pen;
    // Expressway / Freeway Exit & Re-entry Friction (routing_extra only — never inflates displayed ETA):
    // Prevents "exit freeway/expressway onto parallel surface/ramp and re-enter" ping-pong loops
    // under peak offline traffic or slight geometry shortcuts (e.g. 環河快 -> 西園路二段 -> 環河南路).
    // Note: Straight same-deck elevated bridge continuations (e.g. 中山高架 -> 中山橋 -> 中山高架)
    // are not exits/merges.
    const bool same_deck_viaduct_bridge =
        (in_cl.isElevated() && out_cl.isElevated() && !in_cl.isRamp() && !out_cl.isRamp() && abs_d < 30.0);
    if (!same_deck_viaduct_bridge && in_cl.frc <= 1 && !in_cl.isRamp() && (out_cl.isRamp() || out_cl.frc >= 2)) {
        routing_extra += (in_cl.frc == 0) ? 26.0f : 22.0f;
        if (abs_d >= 45.0 && !out_cl.isRamp()) {
            routing_extra += 20.0f;
        }
    }
    const bool in_is_grade_sep =
        (in_cl.frc <= 1 || in_cl.isFreewayConnected() || (in_cl.isRamp() && in_cl.isElevated()));
    const bool out_enters_grade_sep =
        (out_cl.frc <= 1 || out_cl.isFreewayConnected() || (out_cl.isRamp() && out_cl.isElevated()));
    if (!same_deck_viaduct_bridge && !in_is_grade_sep && out_enters_grade_sep) {
        routing_extra += 20.0f;
    }
    // Gentle straight-corridor tie-breaker when turning onto a different street name.
    // Exempt entering a surface channelized slip lane (entry-only so through-traffic never dives into side slip lanes).
    const bool out_is_surface_slip =
        (out_cl.isRamp() && out_cl.frc >= 2 && !out_cl.isElevated() && !out_cl.isFreewayConnected());
    if (!out_is_surface_slip && in_cl.name_str_off != 0 && in_cl.name_str_off != out_cl.name_str_off && abs_d >= 25.0) {
        routing_extra += 2.0f;
    }

    if (out_real_turn_sec) *out_real_turn_sec = real_turn;
    return real_turn + routing_extra;
}

// Bug #29 + Bug #92 Fix: Real exit-node-filtered lane connectivity lane-connectivity & per-lane arrow query!
// Only emits lane guidance when the road ACTUALLY splits into distinct approach lane directions
// (recommended_mask != all_lanes) and strictly respects Taiwan scooter inner-lane prohibitions.
struct StepLaneGuidance {
    uint8_t lane_count = 0;
    uint8_t recommended_mask = 0;
    std::vector<uint16_t> arrow_masks;
};

inline StepLaneGuidance computeStepLaneGuidance(
    const SnetRoadGraph& net,
    const std::vector<uint32_t>& state_seq,
    size_t step_idx,
    ManeuverType mtype,
    bool is_hook,
    bool has_fork,
    bool has_junction_img,
    std::string_view vcode,
    VehicleType vt,
    bool allow_straight_trap = false,
    double turn_delta_deg = 0.0) {
    if (step_idx == 0 || step_idx >= state_seq.size()) return {};
    if (mtype == ManeuverType::Depart || mtype == ManeuverType::Arrive) return {};
    // Suppress on generic straight continuation unless there is a multi-branch fork, junction diagram,
    // or explicit straight-road turn-only trap-lane evaluation (Bug #94, v1.0.30).
    if (mtype == ManeuverType::Continue && !has_fork && !has_junction_img && !allow_straight_trap && vcode == voice::kGoStraight) {
        return {};
    }

    uint32_t next_gls[6]{};
    size_t next_cnt = 0;
    for (size_t k = step_idx; k < state_seq.size() && next_cnt < 6u; ++k) {
        next_gls[next_cnt++] = state_seq[k] >> 1;
    }

    const uint32_t prev_gl = state_seq[step_idx - 1] >> 1;
    const int8_t prev_fwd = ((state_seq[step_idx - 1] & 1u) == 0u) ? 1 : 0;
    const auto& prev_cl = net.link(prev_gl);
    LaneGuidanceResult lg = net.queryLaneGuidance(prev_gl, next_gls, next_cnt, prev_fwd, 1u);

    // If prev_cl is a short intersection box / stub without its own LaneCon entry, walk back up to 2 short stubs
    // (<= 32m cumulative) to the real approach, REQUIRING `min_match_len = walk_hops + 1` so a 1-hop straight entry
    // ending inside the intersection box NEVER leaks into a downstream right/left turn or ramp!
    if (lg.lane_count < 2u && step_idx >= 2u &&
        (prev_cl.length_m <= 28u || prev_cl.isJunctionInternal())) {
        uint32_t prev_next[6]{};
        size_t pcnt = 0;
        for (size_t k = step_idx - 1; k < state_seq.size() && pcnt < 6u; ++k) {
            prev_next[pcnt++] = state_seq[k] >> 1;
        }
        const uint32_t prev2_gl = state_seq[step_idx - 2] >> 1;
        const int8_t prev2_fwd = ((state_seq[step_idx - 2] & 1u) == 0u) ? 1 : 0;
        lg = net.queryLaneGuidance(prev2_gl, prev_next, pcnt, prev2_fwd, 2u);

        if (lg.lane_count < 2u && step_idx >= 3u) {
            const auto& prev2_cl = net.link(prev2_gl);
            if ((prev2_cl.length_m <= 24u || prev2_cl.isJunctionInternal()) &&
                static_cast<uint32_t>(prev_cl.length_m) + static_cast<uint32_t>(prev2_cl.length_m) <= 32u) {
                uint32_t prev2_next[6]{};
                size_t p2cnt = 0;
                for (size_t k = step_idx - 2; k < state_seq.size() && p2cnt < 6u; ++k) {
                    prev2_next[p2cnt++] = state_seq[k] >> 1;
                }
                const uint32_t prev3_gl = state_seq[step_idx - 3] >> 1;
                const int8_t prev3_fwd = ((state_seq[step_idx - 3] & 1u) == 0u) ? 1 : 0;
                lg = net.queryLaneGuidance(prev3_gl, prev2_next, p2cnt, prev3_fwd, 3u);
            }
        }
    }

    if (lg.lane_count < 2u || lg.recommended_mask == 0u) {
        return {};
    }

    const uint8_t full_mask = static_cast<uint8_t>((1u << lg.lane_count) - 1u);
    uint8_t mask = lg.recommended_mask & full_mask;
    if (mask == 0u || mask == full_mask) {
        // When all lanes lead to the same route, hide lane bar (no lane choice required)
        return {};
    }

    // Reject gapped / incomplete approaches where any lane has zero arrow bits (instead of fabricating fake straight arrows)
    std::vector<uint16_t> arrows(lg.lane_count);
    for (uint8_t idx = 0; idx < lg.lane_count; ++idx) {
        if (lg.lane_arrows[idx] == 0u) {
            return {};
        }
        arrows[idx] = lg.lane_arrows[idx];
    }

    // Direction-vs-arrow consistency guard: NEVER display contradictory lane guidance on genuine right/left turns
    // (e.g., recommending a straight-only or left-turn leftmost lane for a >= 45 deg right turn when right lanes exist).
    const bool is_right_turn_dir = (mtype == ManeuverType::TurnRight || mtype == ManeuverType::SharpRight ||
                                    (mtype == ManeuverType::EnterRamp && turn_delta_deg >= 45.0));
    const bool is_left_turn_dir = (mtype == ManeuverType::TurnLeft || mtype == ManeuverType::SharpLeft ||
                                   (mtype == ManeuverType::EnterRampLeft && turn_delta_deg <= -45.0));
    if (!is_hook && (is_right_turn_dir || is_left_turn_dir)) {
        uint16_t rec_arrows = 0u;
        uint16_t excl_arrows = 0u;
        for (uint8_t idx = 0; idx < lg.lane_count; ++idx) {
            if ((mask & static_cast<uint8_t>(1u << idx)) != 0u) rec_arrows |= arrows[idx];
            else excl_arrows |= arrows[idx];
        }
        if (is_right_turn_dir) {
            if (((rec_arrows & kLaneMaskRight) == 0u && (excl_arrows & kLaneMaskRight) != 0u) ||
                ((rec_arrows & kLaneMaskLeft) != 0u && (rec_arrows & kLaneMaskRight) == 0u) ||
                (mask == 0x01u && (rec_arrows & kLaneMaskRight) == 0u && (excl_arrows & (kLaneMaskStraight | kLaneMaskRight)) != 0u)) {
                return {};
            }
        } else if (is_left_turn_dir) {
            const uint8_t rightmost_bit = static_cast<uint8_t>(1u << (lg.lane_count - 1u));
            if (((rec_arrows & kLaneMaskLeft) == 0u && (excl_arrows & kLaneMaskLeft) != 0u) ||
                ((rec_arrows & kLaneMaskRight) != 0u && (rec_arrows & kLaneMaskLeft) == 0u) ||
                (mask == rightmost_bit && (rec_arrows & kLaneMaskLeft) == 0u && (excl_arrows & (kLaneMaskStraight | kLaneMaskLeft)) != 0u)) {
                return {};
            }
        }
    }

    // Bug #92 (v1.0.27) Fix: On Taiwan surface boulevards (e.g. 新店復興路->建國路, 中山路, 重新路, 三民路),
    // lane connectivity sometimes encodes an outer scooter/curb lane as straight-only (m=0x11) on the exact same through-link
    // and places the right-turn arrow (m=0x22) on lane (N-2), causing nonsensical "[↑][↱][↑] 行駛中間車道" on a 90-deg right turn!
    // When turning right on a surface road and the rightmost lane only goes straight to the same through-link,
    // normalize the right-turn guidance cleanly to the rightmost lane (N-1)!
    if ((mtype == ManeuverType::TurnRight || mtype == ManeuverType::SharpRight) &&
        prev_cl.frc >= 2u &&
        lg.lane_count >= 3u &&
        lg.rightmost_lane_only_same_through) {
        const uint8_t penult = static_cast<uint8_t>(lg.lane_count - 2u);
        const uint8_t last = static_cast<uint8_t>(lg.lane_count - 1u);
        if (mask == static_cast<uint8_t>(1u << penult)) {
            mask = static_cast<uint8_t>(1u << last);
            arrows[penult] = static_cast<uint16_t>(arrows[penult] & ~uint16_t(0x08u));
            if (arrows[penult] == 0u) arrows[penult] = 0x02u;
            arrows[last] = static_cast<uint16_t>(arrows[last] | 0x08u);
        }
    }

    if (vt == VehicleType::Scooter) {
        const uint8_t rightmost_bit = static_cast<uint8_t>(1u << (lg.lane_count - 1u));
        if (is_hook || mtype == ManeuverType::TwoStageLeftTurn) {
            return {lg.lane_count, rightmost_bit, std::move(arrows)};
        }
        // On 3+ lane urban arterials (frc >= 2), strip illegal innermost fast lane bit (bit 0) for white-plate scooters
        if (lg.lane_count >= 3u && prev_cl.frc >= 2u && (mask & 0x01u) != 0u) {
            const uint8_t safe_mask = static_cast<uint8_t>(mask & ~uint8_t(0x01u));
            if (safe_mask == 0u) return {};
            mask = safe_mask;
        }
    }

    return {lg.lane_count, mask, std::move(arrows)};
}

// Bug #94 (v1.0.30): Returns true iff `lg` represents a genuine straight-road turn-only trap lane
// (at least one recommended lane goes straight AND at least one excluded non-prohibited lane is strictly
// left-turn-only / right-turn-only / U-turn-only with no straight arrow).
inline bool isGenuineStraightLaneTrap(
    const StepLaneGuidance& lg,
    const SnetLink& prev_cl,
    VehicleType vt) {
    if (lg.lane_count < 2u || lg.recommended_mask == 0u) return false;
    const uint8_t full_mask = static_cast<uint8_t>((1u << lg.lane_count) - 1u);
    if ((lg.recommended_mask & full_mask) == full_mask) return false;

    bool has_rec_straight = false;
    bool has_trap_turn_only = false;
    for (uint8_t k = 0; k < lg.lane_count; ++k) {
        const uint16_t arrow = (k < lg.arrow_masks.size()) ? lg.arrow_masks[k] : uint16_t(0x02u);
        const bool rec = ((lg.recommended_mask & static_cast<uint8_t>(1u << k)) != 0u);
        if (rec) {
            if ((arrow & 0x02u) != 0u) {
                has_rec_straight = true;
            }
        } else {
            // Reject inverted lateral traps (Right-only on lane 0 or Left-only on rightmost lane N-1)
            if ((k == 0u && (arrow & kLaneMaskRight) != 0u && (arrow & kLaneMaskLeft) == 0u) ||
                (k == lg.lane_count - 1u && (arrow & kLaneMaskLeft) != 0u && (arrow & kLaneMaskRight) == 0u)) {
                return false;
            }
            // On 3+ lane urban roads, lane 0 is already prohibited for white-plate scooters;
            // only treat lane 0 as a fresh trap on 2-lane roads or for cars/heavy motorcycles.
            if (vt == VehicleType::Scooter && lg.lane_count >= 3u && prev_cl.frc >= 2u && k == 0u) {
                continue;
            }
            if ((arrow & 0x02u) == 0u && (arrow & (0x20u | 0x08u | 0x80u)) != 0u) {
                has_trap_turn_only = true;
            }
        }
    }
    return has_rec_straight && has_trap_turn_only;
}

} // namespace

double ShioriRouter::edgeCostSeconds(uint32_t global_link_id, const SnetLink& cl, bool forward_se,
                               const RouteOptions& opts,
                               uint16_t eval_mmdd, uint16_t eval_hhmm, uint8_t eval_wday_bit) const noexcept {
    // Market-mainstream ETA-primary cost model (Valhalla / OSRM / Google Maps):
    // realisticEdgeTravelSeconds() already accounts for road-class speed, signal wait, and offline traffic
    // speed + queue delay. Keep hierarchy factors >= 1.00 so ALT lower bounds remain 100% admissible.
    double cost = realisticEdgeTravelSeconds(
        net_, global_link_id, cl, forward_se, opts, eval_mmdd, eval_hhmm, eval_wday_bit);

    double frc_weight = 1.00;
    if (cl.frc <= 2) {
        frc_weight = 1.00; // Freeway / Expressway / Highway: pure ETA
    } else if (cl.frc <= 4) {
        frc_weight = 1.03; // Arterial / County Road
    } else if (cl.frc <= 6) {
        frc_weight = 1.08; // Urban Main / Collector
    } else if (cl.frc == 7) {
        frc_weight = 1.28; // Local Street
    } else if (cl.frc == 8) {
        frc_weight = 1.75; // Narrow Alley (Valhalla standard alley_factor)
    } else if (cl.frc == 9) {
        frc_weight = 2.25; // Service Lane / Campus Driveway
    } else {
        frc_weight = 2.65; // Rural / Unpaved Track
    }
    cost *= frc_weight;

    if (cl.isRestrictedLane()) {
        // Valhalla destination-only / private-access deterrence: allows origin/destination inside
        // campuses, industrial compounds, and unverified service tracks without peak rat-running.
        cost *= 2.50;
    }
    if (opts.avoid_tolls && cl.frc == 0) {
        cost *= 4.0;
    }
    if (opts.avoid_narrow_alleys && (cl.width_dm <= 1 || cl.frc >= 7)) {
        cost *= 1.6;
    }

    const bool has_tl = forward_se ? cl.hasTrafficLightSE() : cl.hasTrafficLightES();
    if (has_tl && opts.fewer_traffic_lights && cl.frc >= 2 && !cl.isJunctionInternal() && cl.length_m >= 24u) {
        cost += 15.0;
    }
    return cost;
}

RouteResult ShioriRouter::computeRoute(Wgs84Coord origin, Wgs84Coord destination, const RouteOptions& opts) const {
    const auto t0 = std::chrono::steady_clock::now();
    RouteResult res;
    res.vehicle = opts.vehicle;
    if (!net_.isOpen()) {
        res.failure_reason = RouteFailureReason::NetworkNotOpen;
        return res;
    }

    const auto orig_twd = GeoProjection::wgs84ToTwd97(origin.lon, origin.lat);
    const auto dest_twd = GeoProjection::wgs84ToTwd97(destination.lon, destination.lat);

    const std::optional<double> hdg_opt = opts.has_origin_heading
                                              ? std::optional<double>(opts.origin_heading_deg)
                                              : std::nullopt;
    std::optional<RoadSnapResult> s_snap;
    if (opts.has_pinned_origin_link && opts.pinned_origin_link_id < net_.linkCount()) {
        const uint32_t pin_gl = opts.pinned_origin_link_id;
        const auto& pin_cl = net_.link(pin_gl);
        if ((pin_cl.allowSE() || pin_cl.allowES()) &&
            SnetRoadGraph::isVehicleAllowed(pin_cl, opts.vehicle, opts.unlock_bigbike_freeway)) {
            const auto poly = net_.linkPolyline(pin_gl);
            if (poly.size() >= 2) {
                double total_len = 0.0;
                for (size_t k = 0; k + 1 < poly.size(); ++k) {
                    total_len += GeoProjection::planarDistance(poly[k].x, poly[k].y, poly[k + 1].x, poly[k + 1].y);
                }
                double min_d2 = 1e18, best_arc = 0.0, best_brg_se = 0.0, accum = 0.0;
                Twd97Coord best_pt{};
                for (size_t k = 0; k + 1 < poly.size(); ++k) {
                    const double ax = poly[k].x, ay = poly[k].y, bx = poly[k + 1].x, by = poly[k + 1].y;
                    const double vx = bx - ax, vy = by - ay;
                    const double len2 = vx * vx + vy * vy;
                    const double slen = std::sqrt(len2);
                    const double t = (len2 > 1e-6) ? std::clamp(((orig_twd.x - ax) * vx + (orig_twd.y - ay) * vy) / len2, 0.0, 1.0) : 0.0;
                    const double px = ax + t * vx, py = ay + t * vy;
                    const double d2 = (orig_twd.x - px) * (orig_twd.x - px) + (orig_twd.y - py) * (orig_twd.y - py);
                    if (d2 < min_d2) {
                        min_d2 = d2;
                        best_pt = {px, py};
                        best_arc = accum + t * slen;
                        best_brg_se = (slen > 1e-3) ? GeoProjection::planarBearingDeg(ax, ay, bx, by) : 0.0;
                    }
                    accum += slen;
                }
                const double dist = std::sqrt(min_d2);
                if (dist <= 55.0) {
                    const double brg_es = std::fmod(best_brg_se + 180.0, 360.0);
                    bool chosen_se = pin_cl.allowSE();
                    double chosen_hdg = chosen_se ? best_brg_se : brg_es;
                    if (hdg_opt.has_value()) {
                        const double e_se = pin_cl.allowSE() ? angleDiffDeg(*hdg_opt, best_brg_se) : 999.0;
                        const double e_es = pin_cl.allowES() ? angleDiffDeg(*hdg_opt, brg_es) : 999.0;
                        if (e_es < e_se) {
                            chosen_se = false;
                            chosen_hdg = brg_es;
                        } else {
                            chosen_se = true;
                            chosen_hdg = best_brg_se;
                        }
                    }
                    RoadSnapResult pinned{};
                    pinned.global_link_id = pin_gl;
                    pinned.link_length_m = pin_cl.length_m;
                    pinned.projected_pt = best_pt;
                    pinned.distance_m = dist;
                    pinned.match_score = dist;
                    pinned.fraction_along_link = (total_len > 1e-3) ? std::clamp(best_arc / total_len, 0.0, 1.0) : 0.0;
                    pinned.snapped_forward_se = chosen_se;
                    pinned.road_heading_deg = chosen_hdg;
                    pinned.road_frc = pin_cl.frc;
                    pinned.is_elevated = pin_cl.isElevated();
                    pinned.is_ramp = pin_cl.isRamp();
                    pinned.is_tunnel = pin_cl.isTunnel();
                    s_snap = pinned;
                }
            }
        }
    }
    if (!s_snap.has_value()) {
        s_snap = net_.snapToRoad(
            orig_twd.x, orig_twd.y, opts.vehicle, opts.start_layer, 500.0, hdg_opt, opts.unlock_bigbike_freeway);
    }
    if (!s_snap) {
        res.failure_reason = RouteFailureReason::OriginSnapFailed;
        res.compute_time_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
        return res;
    }

    uint16_t eval_mmdd = 101, eval_hhmm = 1200;
    uint8_t eval_wday_bit = 0x7Fu;
    resolveEvalTime(opts, eval_mmdd, eval_hhmm, eval_wday_bit);
    res.used_offline_traffic = opts.use_offline_traffic && (net_.trafficCorridorCount() > 0);
    res.raw_destination = destination;

    const auto evalEdgeCost = [&](uint32_t gl_id, const SnetLink& cl, bool fwd_se) noexcept -> double {
        return edgeCostSeconds(gl_id, cl, fwd_se, opts, eval_mmdd, eval_hhmm, eval_wday_bit);
    };

    const uint32_t s_gl = s_snap->global_link_id;
    const auto& s_link = net_.link(s_gl);
    const DestRoadHint dest_hint = buildDestRoadHint(opts);

    // Destination snapping ALWAYS uses RoadLayerFilter::Auto so origin's ElevatedOnly / FastLaneOnly
    // NEVER leaks onto a surface address (< 800m under a viaduct)!
    auto dest_cands = collectDestinationCandidates(
        net_, dest_twd, opts, dest_hint, 110.0, evalEdgeCost);

    // Stacked double-deck freeway guard (e.g. 汐五高架 above 國道1號): ONLY when starting on an elevated
    // deck within < 800m, destination lies <= 12m along s_snap->global_link_id, destination road name
    // does NOT conflict with s_link, AND either destination matches s_link's name or the top candidate
    // is itself elevated/freeway (never hijack surface streets directly underneath a viaduct!).
    const bool short_hop = GeoProjection::planarDistance(orig_twd.x, orig_twd.y, dest_twd.x, dest_twd.y) < 800.0;
    if (short_hop && s_link.isElevated() && !dest_cands.empty()) {
        const std::string s_rname = net_.roadName(s_link.name_str_off);
        const auto s_match = classifyDestRoadMatch(dest_hint, s_rname);
        const bool name_conflicts = dest_hint.has_hint && (s_match > DestRoadMatchKind::SameBaseRoad);
        const bool name_explicitly_matches = dest_hint.has_hint && (s_match <= DestRoadMatchKind::SameBaseRoad);
        const auto& top_dc = dest_cands.front();
        const auto& top_cl = net_.link(top_dc.global_link_id);
        const bool top_is_elev_or_fwy = (top_cl.isElevated() || top_cl.frc == 0u);
        if (!name_conflicts && (name_explicitly_matches || top_is_elev_or_fwy) && top_dc.global_link_id != s_gl) {
            const auto spoly = net_.linkPolyline(s_gl);
            Twd97Coord guard_proj{};
            double guard_dist = 0.0, guard_frac = 0.0, guard_arc = 0.0, guard_tot = 0.0;
            if (projectPointOntoPolyline(spoly, dest_twd, guard_proj, guard_dist, guard_frac, guard_arc, guard_tot) &&
                guard_dist <= 12.0 && guard_tot > 1e-3) {
                RoadSnapResult guard_snap{};
                guard_snap.global_link_id = s_gl;
                guard_snap.link_length_m = s_link.length_m;
                guard_snap.projected_pt = guard_proj; // Synchronized with global_link_id & fraction_along_link!
                guard_snap.snapped_wgs84 = GeoProjection::twd97ToWgs84(guard_proj.x, guard_proj.y);
                guard_snap.distance_m = guard_dist;
                guard_snap.fraction_along_link = guard_frac;
                guard_snap.road_frc = s_link.frc;
                guard_snap.is_elevated = s_link.isElevated();
                guard_snap.is_ramp = s_link.isRamp();
                guard_snap.is_tunnel = s_link.isTunnel();
                dest_cands = collectDestinationCandidates(
                    net_, dest_twd, opts, dest_hint, 110.0, evalEdgeCost, &guard_snap);
            }
        }
    }
    if (dest_cands.empty()) {
        res.failure_reason = (opts.has_pinned_dest_link && opts.strict_pinned_dest)
            ? RouteFailureReason::PinnedDestinationUnreachable
            : RouteFailureReason::DestinationSnapFailed;
        res.compute_time_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
        return res;
    }

    // Exact local tangent heading along s_link at s_snap (used for origin heading bias)
    const auto s_poly = net_.linkPolyline(s_gl);
    const double s_brg_se = (s_poly.size() >= 2)
        ? (s_snap->snapped_forward_se
               ? s_snap->road_heading_deg
               : std::fmod(s_snap->road_heading_deg + 180.0, 360.0))
        : 0.0;
    const float reverse_start_pen = opts.is_reroute ? 150.0f : 135.0f;

    // Check direct same-link candidate(s) on s_gl before deciding whether to short-circuit or let A* compare.
    // B-08: in opt-in strict_pinned_dest mode, when the caller pinned a different destination link
    // (`pinned_dest_link_id != s_gl`) that is a valid candidate, do NOT let a same-origin-link stub on `s_gl`
    // act as `best_direct_idx`: otherwise its penalty caps `best_total`, blocking legal detours to the pinned
    // destination. In default App mode (`strict_pinned_dest == false`), `best_direct_idx` stays enabled for
    // soft degradation and converges immediately via `best_total < kInf && lb_now >= best_total`.
    bool pinned_dest_distinct_candidate = false;
    if (opts.has_pinned_dest_link && opts.strict_pinned_dest && opts.pinned_dest_link_id != s_gl) {
        for (const auto& dc : dest_cands) {
            if (dc.global_link_id == opts.pinned_dest_link_id) {
                pinned_dest_distinct_candidate = true;
                break;
            }
        }
    }
    size_t best_direct_idx = SIZE_MAX;
    float best_direct_cost = kInf;
    float min_other_dest_pen = kInf;
    for (size_t ci = 0; ci < dest_cands.size(); ++ci) {
        const auto& dc = dest_cands[ci];
        if (dc.global_link_id != s_gl) {
            min_other_dest_pen = std::min(min_other_dest_pen, dc.dest_state_penalty_sec);
            continue;
        }
        if (pinned_dest_distinct_candidate) {
            continue;
        }
        const double sf = s_snap->fraction_along_link;
        const double ef = dc.fraction_along_link;
        const bool can_dir = dc.forward_se ? (s_link.allowSE() && sf <= ef + 1e-4)
                                           : (s_link.allowES() && sf >= ef - 1e-4);
        if (can_dir) {
            const double frac_span = std::abs(ef - sf);
            const double brg_dir = dc.forward_se ? s_brg_se : std::fmod(s_brg_se + 180.0, 360.0);
            float c = dc.dest_state_penalty_sec + static_cast<float>(frac_span * evalEdgeCost(s_gl, s_link, dc.forward_se));
            if (opts.has_origin_heading && angleDiffDeg(opts.origin_heading_deg, brg_dir) > 95.0) {
                c += reverse_start_pen;
            }
            if (c < best_direct_cost) {
                best_direct_cost = c;
                best_direct_idx = ci;
            }
        }
    }

    auto emitDirectSameLinkResult = [&](const DestCandidate& dc) -> RouteResult {
        const double sf = s_snap->fraction_along_link;
        const double ef = dc.fraction_along_link;
        const bool go_se = dc.forward_se;
        auto poly = net_.linkPolyline(s_gl);
        std::vector<Twd97Coord> sub;
        if (go_se) {
            sub = slicePolylineSubrange(poly, sf, std::max(sf, ef));
        } else {
            std::reverse(poly.begin(), poly.end());
            sub = slicePolylineSubrange(poly, 1.0 - sf, std::max(1.0 - sf, 1.0 - ef));
        }
        if (!sub.empty()) {
            sub.front() = s_snap->projected_pt;
            sub.back() = dc.projected_pt;
        }
        const double frac_span = std::abs(ef - sf);
        res.link_ids.push_back(s_gl);
        for (const auto& p : sub) {
            res.geometry.push_back(GeoProjection::twd97ToWgs84(p.x, p.y));
        }
        res.total_distance_m = static_cast<double>(s_link.length_m) * frac_span;
        double ff_sec = 0.0;
        uint8_t los = 0u;
        res.total_duration_sec = realisticEdgeTravelSeconds(
            net_, s_gl, s_link, go_se, opts, eval_mmdd, eval_hhmm, eval_wday_bit, &ff_sec, &los) * frac_span;
        res.traffic_delay_sec = std::max(0.0, res.total_duration_sec - ff_sec * frac_span);
        if (los >= 4u) res.traffic_congested_m = res.total_distance_m;
        else if (los == 3u) res.traffic_moderate_m = res.total_distance_m;
        const std::string rname = net_.roadName(s_link.name_str_off);
        RouteStep dep_st{};
        dep_st.maneuver = ManeuverType::Depart;
        dep_st.road_name = rname;
        dep_st.distance_m = res.total_distance_m;
        dep_st.duration_sec = res.total_duration_sec;
        dep_st.location = res.geometry.front();
        dep_st.polyline_vertex_index = 0u;
        dep_st.voice_key = voice::kGoStraight;
        dep_st.is_elevated = s_link.isElevated();
        dep_st.is_tunnel = s_link.isTunnel();
        res.steps.push_back(std::move(dep_st));

        RouteStep arr_st{};
        arr_st.maneuver = ManeuverType::Arrive;
        arr_st.road_name = rname;
        arr_st.location = res.geometry.back();
        arr_st.polyline_vertex_index = static_cast<uint32_t>(res.geometry.size() - 1);
        arr_st.voice_key = voice::kArrived;
        arr_st.road_frc = s_link.frc;
        arr_st.is_elevated = s_link.isElevated();
        res.steps.push_back(std::move(arr_st));
        populateArrivalInfo(res, destination, dest_twd, dc, net_);
        res.success = true;
        const auto t1 = std::chrono::steady_clock::now();
        res.compute_time_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
        return res;
    };

    // Fast-path only when the direct same-link candidate already matches the lowest destination penalty
    // across all candidates (and opposite direction on the same two-way link does not beat it).
    if (best_direct_idx != SIZE_MAX) {
        const auto& direct_dc = dest_cands[best_direct_idx];
        float min_any_pen = direct_dc.dest_state_penalty_sec;
        for (const auto& dc : dest_cands) {
            min_any_pen = std::min(min_any_pen, dc.dest_state_penalty_sec);
        }
        const double brg_dir = direct_dc.forward_se ? s_brg_se : std::fmod(s_brg_se + 180.0, 360.0);
        const bool opposes_hdg = opts.has_origin_heading && angleDiffDeg(opts.origin_heading_deg, brg_dir) > 95.0;
        if (!opposes_hdg && direct_dc.dest_state_penalty_sec <= min_any_pen + 1e-3f &&
            direct_dc.dest_state_penalty_sec <= min_other_dest_pen + 1e-3f) {
            return emitDirectSameLinkResult(direct_dc);
        }
    }

    // ------------------------------------------------------------------------
    // DEF-02 Fix Part 2: Multi-Candidate Directed-Edge State Bidirectional A*
    // Resolves all No-Left-Turn P-Turn / Jug-Handle loops, reverse-start bugs,
    // back-alley snapping & divided-road right-side arrival!
    // ------------------------------------------------------------------------
    const size_t num_links = net_.linkCount();
    const size_t num_states = num_links * 2;
    static thread_local EdgeAStarWorkspace ws;
    ws.prepare(num_states);

    const double max_mps = (opts.vehicle == VehicleType::Scooter) ? (80.0 / 3.6) : (115.0 / 3.6);
    const uint32_t alt_orig_node = s_link.allowSE() ? s_link.v_node : s_link.u_node;

    struct AltNodeTarget {
        uint32_t node_id = 0;
        float min_pen_sec = 0.0f;
    };
    std::vector<AltNodeTarget> active_dest_alt_nodes;
    double active_dest_radius_m = 112.0;
    float active_min_dest_pen = 0.0f;
    double active_orig_radius_m = 0.0;
    bool orig_use_single_alt = true;

    auto rebuildDestHeuristicTargets = [&](const std::vector<DestCandidate>& cands) {
        active_dest_alt_nodes.clear();
        active_dest_radius_m = 0.0;
        active_min_dest_pen = cands.empty() ? 0.0f : kInf;
        std::unordered_map<uint32_t, float> node_min_pen;
        node_min_pen.reserve(cands.size());
        for (const auto& dc : cands) {
            active_dest_radius_m = std::max(active_dest_radius_m, dc.distance_m);
            active_min_dest_pen = std::min(active_min_dest_pen, dc.dest_state_penalty_sec);
            auto it = node_min_pen.find(dc.entry_node);
            if (it == node_min_pen.end()) {
                node_min_pen.emplace(dc.entry_node, dc.dest_state_penalty_sec);
            } else if (dc.dest_state_penalty_sec < it->second) {
                it->second = dc.dest_state_penalty_sec;
            }
        }
        active_dest_radius_m += 2.0;
        if (!std::isfinite(active_min_dest_pen)) active_min_dest_pen = 0.0f;
        if (node_min_pen.size() <= 16u) {
            active_dest_alt_nodes.reserve(node_min_pen.size());
            for (const auto& [nid, mpen] : node_min_pen) {
                active_dest_alt_nodes.push_back({nid, mpen});
            }
        }
    };
    rebuildDestHeuristicTargets(dest_cands);

    // Goldberg-Harrelson (2005) consistent average-potential Bidirectional ALT:
    // Multi-candidate admissible lower bound across all seeded destination candidates!
    auto raw_h_fwd = [&](uint32_t node_id) -> float {
        const auto& nd = net_.node(node_id);
        if (!active_dest_alt_nodes.empty()) {
            float best_lb = kInf;
            for (const auto& tgt : active_dest_alt_nodes) {
                const auto& tn = net_.node(tgt.node_id);
                const float euclid = static_cast<float>(std::hypot(nd.x - tn.x, nd.y - tn.y) / max_mps);
                const float alt = net_.altLowerBoundSec(node_id, tgt.node_id) * 0.98f;
                const float lb = std::max(euclid, alt) + tgt.min_pen_sec;
                if (lb < best_lb) best_lb = lb;
            }
            return std::isfinite(best_lb) ? best_lb : 0.0f;
        }
        const float euclid_floor = static_cast<float>(
            std::max(0.0, std::hypot(nd.x - dest_twd.x, nd.y - dest_twd.y) - active_dest_radius_m) / max_mps);
        return euclid_floor + active_min_dest_pen;
    };
    auto raw_h_bwd = [&](uint32_t node_id) -> float {
        const auto& nd = net_.node(node_id);
        const float euclid = static_cast<float>(
            std::max(0.0, std::hypot(nd.x - orig_twd.x, nd.y - orig_twd.y) - active_orig_radius_m) / max_mps);
        if (orig_use_single_alt) {
            const float alt = net_.altLowerBoundSec(alt_orig_node, node_id) * 0.98f;
            return std::max(euclid, alt);
        }
        return euclid;
    };
    auto h_fwd = [&](uint32_t node_id) -> float {
        return 0.5f * (raw_h_fwd(node_id) - raw_h_bwd(node_id));
    };
    auto h_bwd = [&](uint32_t node_id) -> float {
        return 0.5f * (raw_h_bwd(node_id) - raw_h_fwd(node_id));
    };

    auto fullStateCost = [&](uint32_t state) noexcept -> float {
        const uint32_t gl = state >> 1;
        const bool se = ((state & 1u) == 0);
        const auto& cl = net_.link(gl);
        return static_cast<float>(edgeCostSeconds(gl, cl, se, opts, eval_mmdd, eval_hhmm, eval_wday_bit));
    };

    using PQItem = std::pair<float, uint32_t>;
    std::priority_queue<PQItem, std::vector<PQItem>, std::greater<PQItem>> pq_f, pq_b;

    if (s_link.allowSE()) {
        const uint32_t st_se = (s_gl << 1) | 0u;
        const float rem_se_m = static_cast<float>((1.0 - s_snap->fraction_along_link) * static_cast<double>(s_link.length_m));
        float init_cost = static_cast<float>((1.0 - s_snap->fraction_along_link) *
                                             edgeCostSeconds(s_gl, s_link, true, opts, eval_mmdd, eval_hhmm, eval_wday_bit));
        if (opts.has_origin_heading && angleDiffDeg(opts.origin_heading_deg, s_brg_se) > 95.0) {
            init_cost += reverse_start_pen;
        }
        ws.setF(st_se, init_cost, UINT32_MAX, rem_se_m);
        pq_f.push({init_cost + h_fwd(s_link.v_node), st_se});
    }
    if (s_link.allowES()) {
        const uint32_t st_es = (s_gl << 1) | 1u;
        const double s_brg_es = std::fmod(s_brg_se + 180.0, 360.0);
        const float rem_es_m = static_cast<float>(s_snap->fraction_along_link * static_cast<double>(s_link.length_m));
        float init_cost = static_cast<float>(s_snap->fraction_along_link *
                                             edgeCostSeconds(s_gl, s_link, false, opts, eval_mmdd, eval_hhmm, eval_wday_bit));
        if (opts.has_origin_heading && angleDiffDeg(opts.origin_heading_deg, s_brg_es) > 95.0) {
            init_cost += reverse_start_pen;
        }
        ws.setF(st_es, init_cost, UINT32_MAX, rem_es_m);
        pq_f.push({init_cost + h_fwd(s_link.u_node), st_es});
    }

    // Seed backward directed edges for ALL scored destination candidates (multi-candidate seeding!).
    // For candidates on s_gl that cannot be reached directly along s_gl (one-way wraparound or opposite
    // carriageway loop-around), expand one hop backward from entry_node so A* genuinely loops the block.
    const auto& adj = net_.adjEdges();
    auto seedBackwardEdge = [&](uint32_t st, float cost_to_dest, uint32_t tail_node, uint32_t cand_idx) {
        if (cost_to_dest < ws.getGb(st)) {
            ws.setB(st, cost_to_dest, UINT32_MAX, cand_idx);
            pq_b.push({cost_to_dest + h_bwd(tail_node), st});
        }
    };

    for (size_t ci = 0; ci < dest_cands.size(); ++ci) {
        const auto& dc = dest_cands[ci];
        if (dc.global_link_id != s_gl) {
            const uint32_t et = (dc.global_link_id << 1) | (dc.forward_se ? 0u : 1u);
            seedBackwardEdge(et, dc.total_seed_cost_sec, dc.entry_node, static_cast<uint32_t>(ci));
        } else {
            const uint32_t entry_node = dc.entry_node;
            const auto& nd = net_.node(entry_node);
            for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                const auto& ed = adj[ei];
                if (ed.link_id == dc.global_link_id) continue;
                const auto& pcl = net_.link(ed.link_id);
                const bool real_se = !ed.forward_se;
                if (!(real_se ? pcl.allowSE() : pcl.allowES())) continue;
                if (!SnetRoadGraph::isVehicleAllowed(pcl, opts.vehicle, opts.unlock_bigbike_freeway)) continue;
                if (net_.isTurnProhibited(ed.link_id, dc.global_link_id)) continue;
                const uint32_t pst = (ed.link_id << 1) | (real_se ? 0u : 1u);
                seedBackwardEdge(pst, fullStateCost(pst) + dc.total_seed_cost_sec, ed.to_node, static_cast<uint32_t>(ci));
            }
        }
    }

    float best_total = (best_direct_idx != SIZE_MAX) ? best_direct_cost : kInf;
    uint32_t meet_state = UINT32_MAX;

    auto hasStraightContinuationAt = [&](uint32_t in_gl, uint32_t head_node, double in_brg) noexcept -> bool {
        const auto& nd = net_.node(head_node);
        for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
            const auto& ed = adj[ei];
            if (ed.link_id == in_gl) continue;
            const auto& cand_cl = net_.link(ed.link_id);
            if (!(ed.forward_se ? cand_cl.allowSE() : cand_cl.allowES())) continue;
            if (!SnetRoadGraph::isVehicleAllowed(cand_cl, opts.vehicle, opts.unlock_bigbike_freeway)) continue;
            if (net_.isTurnProhibited(in_gl, ed.link_id)) continue;
            const double out_brg = linkChordBearingDeg(net_, cand_cl, ed.forward_se);
            if (std::abs(signedAngleDeltaDeg(in_brg, out_brg)) < 35.0) {
                return true;
            }
        }
        return false;
    };

    // Hard-block degree-2 dead-end T-junction triangle hairpin spikes (e.g. two <=35m one-way stubs
    // forming a 100..180 deg V-spike at a degree-2 node whose base endpoints are directly connected).
    auto isDeadEndTriangleHairpin = [&](const SnetNode& jnd,
                                        const SnetLink& in_cl, bool in_se,
                                        const SnetLink& out_cl, bool out_se) noexcept -> bool {
        if ((jnd.adj_end - jnd.adj_begin) != 2u) return false;
        if (in_cl.length_m > 35u || out_cl.length_m > 35u) return false;
        const double b_in = linkChordBearingDeg(net_, in_cl, in_se);
        const double b_out = linkChordBearingDeg(net_, out_cl, out_se);
        if (angleDiffDeg(b_in, b_out) < 100.0) return false;
        const uint32_t u_base = in_se ? in_cl.u_node : in_cl.v_node;
        const uint32_t v_base = out_se ? out_cl.v_node : out_cl.u_node;
        if (u_base == v_base) return true;
        const auto& u_nd = net_.node(u_base);
        for (uint32_t k = u_nd.adj_begin; k < u_nd.adj_end; ++k) {
            if (adj[k].to_node == v_base && net_.link(adj[k].link_id).length_m <= 45u) {
                return true;
            }
        }
        return false;
    };

    // Hard-block closed intersection-box self-loops (e.g. 270 deg counter-clockwise square box loop
    // inside a divided 4-way intersection revisiting an already-traversed junction node within <=160m
    // across short <=50m internal edges to bypass a no-right-turn / no-left-turn restriction).
    auto formsForwardBoxLoop = [&](uint32_t next_head_node, uint16_t out_len_m,
                                   const uint32_t* rev_prev, size_t prev_cnt) noexcept -> bool {
        if (out_len_m > 50u) return false;
        uint32_t cyc_len = out_len_m;
        for (size_t k = 0; k < prev_cnt; ++k) {
            const uint32_t ast = rev_prev[k];
            const auto& acl = net_.link(ast >> 1);
            if (acl.length_m > 50u) return false;
            cyc_len += acl.length_m;
            if (cyc_len > 160u) return false;
            const bool ase = ((ast & 1u) == 0);
            const uint32_t anc_tail = ase ? acl.u_node : acl.v_node;
            if (anc_tail == next_head_node) return true;
        }
        return false;
    };

    auto formsBackwardBoxLoop = [&](uint32_t prev_tail_node, uint16_t in_len_m,
                                    const uint32_t* fwd_next, size_t next_cnt) noexcept -> bool {
        if (in_len_m > 50u) return false;
        uint32_t cyc_len = in_len_m;
        for (size_t k = 0; k < next_cnt; ++k) {
            const uint32_t nst = fwd_next[k];
            const auto& ncl = net_.link(nst >> 1);
            if (ncl.length_m > 50u) return false;
            cyc_len += ncl.length_m;
            if (cyc_len > 160u) return false;
            const bool nse = ((nst & 1u) == 0);
            const uint32_t next_head = nse ? ncl.v_node : ncl.u_node;
            if (next_head == prev_tail_node) return true;
        }
        return false;
    };

    auto windowHasBoxLoop = [&](const uint32_t* win, size_t wlen) noexcept -> bool {
        for (size_t i = 0; i < wlen; ++i) {
            const auto& ci = net_.link(win[i] >> 1);
            if (ci.length_m > 50u) continue;
            const bool sei = ((win[i] & 1u) == 0);
            const uint32_t start_node = sei ? ci.u_node : ci.v_node;
            uint32_t cyc_len = ci.length_m;
            for (size_t j = i + 1; j < wlen && (j - i) <= 7u; ++j) {
                const auto& cj = net_.link(win[j] >> 1);
                if (cj.length_m > 50u) break;
                cyc_len += cj.length_m;
                if (cyc_len > 160u) break;
                const bool sej = ((win[j] & 1u) == 0);
                const uint32_t end_node = sej ? cj.v_node : cj.u_node;
                if (end_node == start_node) return true;
            }
        }
        return false;
    };

    auto tryUpdateMeet = [&](uint32_t st) noexcept {
        const float gf = ws.getGf(st);
        const float gb = ws.getGb(st);
        if (gf < kInf && gb < kInf) {
            // Bug #134 (v1.0.60): Enforce reroute forward-runway U-turn & early-turn deterrence across
            // the meet boundary too so backward A* can NEVER bypass `reroute_buffer_m`!
            float runway_pen = 0.0f;
            if (opts.is_reroute && opts.has_origin_heading && opts.reroute_buffer_m > 1.0) {
                float acc_d = ws.getDistF(st);
                uint32_t cur = st;
                for (int hop = 0; hop < 6 && acc_d < static_cast<float>(opts.reroute_buffer_m); ++hop) {
                    const uint32_t nxt = ws.parent_b[cur];
                    if (nxt == UINT32_MAX) break;
                    const uint32_t cur_gl = cur >> 1;
                    const bool cur_se = ((cur & 1u) == 0);
                    const auto& cur_cl = net_.link(cur_gl);
                    const uint32_t nxt_gl = nxt >> 1;
                    const bool nxt_se = ((nxt & 1u) == 0);
                    const auto& nxt_cl = net_.link(nxt_gl);
                    const double cur_brg = linkChordBearingDeg(net_, cur_cl, cur_se);
                    const double nxt_brg = linkChordBearingDeg(net_, nxt_cl, nxt_se);
                    const double vs_origin = angleDiffDeg(opts.origin_heading_deg, nxt_brg);
                    const double turn_abs = std::abs(signedAngleDeltaDeg(cur_brg, nxt_brg));
                    if (vs_origin >= 120.0) {
                        runway_pen += 65.0f;
                        break;
                    }
                    const uint32_t cur_head = cur_se ? cur_cl.v_node : cur_cl.u_node;
                    if (turn_abs >= 40.0 && hasStraightContinuationAt(cur_gl, cur_head, cur_brg)) {
                        runway_pen += 22.0f;
                    }
                    acc_d += static_cast<float>(nxt_cl.length_m);
                    cur = nxt;
                }
            }
            // Both gf and gb include traversing directed state `st` once -> subtract fullStateCost(st)
            const float total = std::max(0.0f, gf + gb - fullStateCost(st)) + runway_pen;
            if (total < best_total) {
                // Bug #4 Fix: Verify no 2..8-link multi-link turn restriction sequence straddles the forward/backward meet state!
                uint32_t window[15]{};
                uint32_t fwd_rev[7]{};
                size_t nf = 0;
                for (uint32_t cur = ws.parent_f[st]; cur != UINT32_MAX && nf < 7; cur = ws.parent_f[cur]) {
                    fwd_rev[nf++] = cur;
                }
                size_t wlen = 0;
                for (size_t k = 0; k < nf; ++k) {
                    window[wlen++] = fwd_rev[nf - 1 - k];
                }
                window[wlen++] = st;
                for (uint32_t cur = ws.parent_b[st]; cur != UINT32_MAX && wlen < 15; cur = ws.parent_b[cur]) {
                    window[wlen++] = cur;
                }
                if (net_.hasProhibitedSubsequence(window, wlen, opts.vehicle, eval_mmdd, eval_hhmm, eval_wday_bit) ||
                    windowHasBoxLoop(window, wlen)) {
                    return;
                }
                best_total = total;
                meet_state = st;
            }
        }
    };

    // B-08 (T-20270101-17): Bounded bidirectional search.
    // 1. Optimal convergence: `best_total < kInf && lb_now >= best_total` (also catches `best_direct_cost`
    //    when no multi-link route can beat the direct same-link candidate).
    // 2. Admissible lower-bound cost cap (while `meet_state == UINT32_MAX`): generous sanity bound
    //    `max(12.0 * LB0, LB0 + 5400s)` so severe Friday-peak traffic (up to ~8x free-flow on expressways)
    //    and cross-island Scooter routes (~4-5x free-flow ALT) are NEVER falsely truncated.
    // 3. Deterministic distance-scaled pop cap (`max_search_pops`) + wall-clock safety net (`kMaxSearchWallMs`):
    //    primary fast-fail cap — bounds short/urban unreachable pairs at 350k pops (< 1s) while giving
    //    500km cross-island Car/Scooter routes 2-5x headroom over their observed peak pop counts.
    constexpr float kSearchBoundFactor = 12.0f;
    constexpr float kSearchBoundSlackSec = 5400.0f;
    const double od_euclid_km = GeoProjection::planarDistance(orig_twd.x, orig_twd.y, dest_twd.x, dest_twd.y) / 1000.0;
    const double pops_per_km = (opts.vehicle == VehicleType::Scooter) ? 22000.0 : 15000.0;
    const uint32_t max_search_pops = static_cast<uint32_t>(
        std::clamp(350000.0 + od_euclid_km * pops_per_km, 350000.0, 5000000.0));
    constexpr double kMaxSearchWallMs = 10000.0;
    enum class SearchStop : uint8_t { Exhausted, Converged, CostBound, Budget };
    uint32_t search_pops = 0;
    uint32_t search_iter = 0;
    auto searchElapsedMs = [&]() -> double {
        return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    };
    auto computeCostBudget = [&]() -> float {
        if (pq_f.empty() || pq_b.empty()) return kInf;
        const float lb0 = std::max(0.0f, pq_f.top().first + pq_b.top().first);
        return std::max(lb0 * kSearchBoundFactor, lb0 + kSearchBoundSlackSec);
    };
    // Returns true (and sets `stop`) when the search loop must terminate before expanding the next pair.
    auto searchShouldStop = [&](float cost_budget, SearchStop& stop) -> bool {
        const float lb_now = pq_f.top().first + pq_b.top().first;
        if (best_total < kInf && lb_now >= best_total) {
            stop = SearchStop::Converged;
            return true;
        }
        if (meet_state == UINT32_MAX && lb_now > cost_budget) {
            stop = SearchStop::CostBound;
            return true;
        }
        if (search_pops >= max_search_pops ||
            ((++search_iter & 0x3FFu) == 0u && searchElapsedMs() > kMaxSearchWallMs)) {
            stop = SearchStop::Budget;
            return true;
        }
        return false;
    };

    SearchStop stop1 = SearchStop::Exhausted;
    const float cost_budget1 = computeCostBudget();
    while (!pq_f.empty() && !pq_b.empty()) {
        if (searchShouldStop(cost_budget1, stop1)) {
            break;
        }

        // 1. Expand Forward Directed Edge `st_u`
        {
            const auto [f_est, st_u] = pq_f.top();
            pq_f.pop();
            ++search_pops;
            if (!ws.isClosedF(st_u)) {
                ws.closed_f[st_u] = 1;
                tryUpdateMeet(st_u);

                const uint32_t in_gl = st_u >> 1;
                const bool in_se = ((st_u & 1u) == 0);
                const auto& in_cl = net_.link(in_gl);
                const uint32_t head_node = in_se ? in_cl.v_node : in_cl.u_node;
                const float base_g = ws.getGf(st_u);
                const float cur_dist_f = ws.getDistF(st_u);
                const auto& nd = net_.node(head_node);

                // Collect up to 7 ancestor states [st_u, parent_f[st_u], ...] for 2..8-link multi-link turn restriction validation
                uint32_t rev_prev[7]{};
                size_t prev_cnt = 0;
                for (uint32_t cur = st_u; cur != UINT32_MAX && prev_cnt < 7; cur = ws.parent_f[cur]) {
                    rev_prev[prev_cnt++] = cur;
                }

                // Bug #23 + Req #85 + Bug #134 (v1.0.60): Full cumulative-distance forward-runway protection
                // across ALL links within `reroute_buffer_m` (not just hop 1!) so rerouting ALWAYS drives forward
                // a safe distance before executing any U-turn or sharp turnaround!
                const bool in_reroute_runway =
                    (opts.is_reroute && opts.has_origin_heading && opts.reroute_buffer_m > 1.0 &&
                     cur_dist_f < static_cast<float>(opts.reroute_buffer_m));
                const bool in_initial_departure_zone =
                    in_reroute_runway || (opts.has_origin_heading && prev_cnt <= 3 && base_g <= 28.0f);
                const double start_in_brg = in_initial_departure_zone ? linkChordBearingDeg(net_, in_cl, in_se) : 0.0;
                const bool has_straight_continuation =
                    in_initial_departure_zone && hasStraightContinuationAt(in_gl, head_node, start_in_brg);

                for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                    const auto& ed = adj[ei];
                    const uint32_t out_gl = ed.link_id;
                    if (out_gl == in_gl) continue; // Disallow immediate mid-node U-turn bounce
                    const auto& out_cl = net_.link(out_gl);
                    if (!(ed.forward_se ? out_cl.allowSE() : out_cl.allowES())) continue;
                    if (!SnetRoadGraph::isVehicleAllowed(out_cl, opts.vehicle, opts.unlock_bigbike_freeway)) continue;
                    if (net_.isTurnProhibited(in_gl, out_gl)) continue;
                    // Bug #125 (v1.0.54): Hard-block impossible >=150° acute hairpin V-reversals at ramp gores
                    if ((in_cl.isRamp() || out_cl.isRamp()) && (nd.adj_end - nd.adj_begin) >= 3u) {
                        const double b_in_h = linkChordBearingDeg(net_, in_cl, in_se);
                        const double b_out_h = linkChordBearingDeg(net_, out_cl, ed.forward_se);
                        if (angleDiffDeg(b_in_h, b_out_h) >= 150.0) continue;
                    }
                    if (isDeadEndTriangleHairpin(nd, in_cl, in_se, out_cl, ed.forward_se)) continue;
                    if (formsForwardBoxLoop(ed.to_node, out_cl.length_m, rev_prev, prev_cnt)) continue;

                    const uint32_t st_next = (out_gl << 1) | (ed.forward_se ? 0u : 1u);
                    if (net_.isForwardSequenceProhibited(
                            st_next, rev_prev, prev_cnt, opts.vehicle, eval_mmdd, eval_hhmm, eval_wday_bit)) {
                        continue;
                    }
                    float turn_pen = turnTransitionPenaltySec(net_, in_gl, in_cl, in_se, out_cl, ed.forward_se, opts);
                    if (in_reroute_runway) {
                        const double out_brg = linkChordBearingDeg(net_, out_cl, ed.forward_se);
                        const double turn_abs = std::abs(signedAngleDeltaDeg(start_in_brg, out_brg));
                        const double vs_origin = angleDiffDeg(opts.origin_heading_deg, out_brg);
                        if (vs_origin >= 120.0) {
                            turn_pen += 65.0f;
                        } else if (has_straight_continuation && turn_abs >= 40.0) {
                            turn_pen += 22.0f;
                        }
                    }
                    const float cand = base_g + turn_pen + fullStateCost(st_next);
                    if (cand < ws.getGf(st_next)) {
                        ws.setF(st_next, cand, st_u, cur_dist_f + static_cast<float>(out_cl.length_m));
                        pq_f.push({cand + h_fwd(ed.to_node), st_next});
                        tryUpdateMeet(st_next);
                    }
                }
            }
        }

        // 2. Expand Backward Directed Edge `st_v`
        if (!pq_b.empty()) {
            const auto [b_est, st_v] = pq_b.top();
            pq_b.pop();
            ++search_pops;
            if (!ws.isClosedB(st_v)) {
                ws.closed_b[st_v] = 1;
                tryUpdateMeet(st_v);

                const uint32_t out_gl = st_v >> 1;
                const bool out_se = ((st_v & 1u) == 0);
                const auto& out_cl = net_.link(out_gl);
                const uint32_t tail_node = out_se ? out_cl.u_node : out_cl.v_node;
                const float base_gb = ws.getGb(st_v);
                const auto& nd = net_.node(tail_node);

                // Collect up to 7 successor states [st_v, parent_b[st_v], ...] for 2..8-link multi-link turn restriction validation
                uint32_t fwd_next[7]{};
                size_t next_cnt = 0;
                for (uint32_t cur = st_v; cur != UINT32_MAX && next_cnt < 7; cur = ws.parent_b[cur]) {
                    fwd_next[next_cnt++] = cur;
                }

                for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                    const auto& ed = adj[ei];
                    const uint32_t in_gl = ed.link_id;
                    if (in_gl == out_gl) continue;
                    const auto& in_cl = net_.link(in_gl);
                    const bool real_in_se = !ed.forward_se; // Incoming edge traverses ed.to_node -> tail_node
                    if (!(real_in_se ? in_cl.allowSE() : in_cl.allowES())) continue;
                    if (!SnetRoadGraph::isVehicleAllowed(in_cl, opts.vehicle, opts.unlock_bigbike_freeway)) continue;
                    if (net_.isTurnProhibited(in_gl, out_gl)) continue;
                    // Bug #125 (v1.0.54): Hard-block impossible >=150° acute hairpin V-reversals at ramp gores
                    if ((in_cl.isRamp() || out_cl.isRamp()) && (nd.adj_end - nd.adj_begin) >= 3u) {
                        const double b_in_h = linkChordBearingDeg(net_, in_cl, real_in_se);
                        const double b_out_h = linkChordBearingDeg(net_, out_cl, out_se);
                        if (angleDiffDeg(b_in_h, b_out_h) >= 150.0) continue;
                    }
                    if (isDeadEndTriangleHairpin(nd, in_cl, real_in_se, out_cl, out_se)) continue;
                    if (formsBackwardBoxLoop(ed.to_node, in_cl.length_m, fwd_next, next_cnt)) continue;

                    const uint32_t st_prev = (in_gl << 1) | (real_in_se ? 0u : 1u);
                    if (net_.isBackwardSequenceProhibited(
                            st_prev, fwd_next, next_cnt, opts.vehicle, eval_mmdd, eval_hhmm, eval_wday_bit)) {
                        continue;
                    }
                    const float turn_pen = turnTransitionPenaltySec(net_, in_gl, in_cl, real_in_se, out_cl, out_se, opts);
                    const float cand = base_gb + turn_pen + fullStateCost(st_prev);
                    if (cand < ws.getGb(st_prev)) {
                        ws.setB(st_prev, cand, st_v, ws.getDestIdxB(st_v));
                        pq_b.push({cand + h_bwd(ed.to_node), st_prev});
                        tryUpdateMeet(st_prev);
                    }
                }
            }
        }
    }

    if (meet_state == UINT32_MAX && best_direct_idx != SIZE_MAX) {
        res.search_pops = search_pops;
        return emitDirectSameLinkResult(dest_cands[best_direct_idx]);
    }

    const std::vector<DestCandidate>* active_dest_cands_ptr = &dest_cands;
    std::vector<DestCandidate> fb_dest_cands;
    SearchStop final_stop = stop1;

    // Run broadened fallback when Pass 1 exhausted a local snap-trap (e.g. Taipei Main Station daytime
    // scooter-banned link), including App routes with GPS pinned origin or soft search pinned destination.
    // Skip only after CostBound/Budget (already explored a large connected subgraph) or in strict_pinned_dest mode.
    if (meet_state == UINT32_MAX && stop1 == SearchStop::Exhausted &&
        !(opts.has_pinned_dest_link && opts.strict_pinned_dest)) {
        // Fallback for pins dropped on a one-way / time-restricted trap (e.g. Taipei Main Station
        // daytime scooter-banned 忠孝西路一段): re-run Bidirectional A* seeded with top nearby candidate links!
        ws.prepare(num_states);
        pq_f = {};
        pq_b = {};
        const auto start_cands = net_.collectCandidateSnaps(
            orig_twd.x, orig_twd.y, opts.vehicle, opts.start_layer, 180.0, opts.unlock_bigbike_freeway, 12);
        fb_dest_cands = collectDestinationCandidates(
            net_, dest_twd, opts, dest_hint, 180.0, evalEdgeCost);
        if (!fb_dest_cands.empty()) {
            active_dest_cands_ptr = &fb_dest_cands;
            rebuildDestHeuristicTargets(fb_dest_cands);
        }
        orig_use_single_alt = false;
        active_orig_radius_m = 182.0;

        for (const auto& sc : start_cands) {
            const auto& cl = net_.link(sc.global_link_id);
            const float walk_pen = static_cast<float>(sc.distance_m * 0.4);
            if (cl.allowSE()) {
                const uint32_t st = (sc.global_link_id << 1) | 0u;
                const float c = walk_pen + static_cast<float>(
                    (1.0 - sc.fraction_along_link) *
                    edgeCostSeconds(sc.global_link_id, cl, true, opts, eval_mmdd, eval_hhmm, eval_wday_bit));
                if (c < ws.getGf(st)) {
                    const float rem_m = static_cast<float>((1.0 - sc.fraction_along_link) * static_cast<double>(cl.length_m));
                    ws.setF(st, c, UINT32_MAX, rem_m);
                    pq_f.push({c + h_fwd(cl.v_node), st});
                }
            }
            if (cl.allowES()) {
                const uint32_t st = (sc.global_link_id << 1) | 1u;
                const float c = walk_pen + static_cast<float>(
                    sc.fraction_along_link *
                    edgeCostSeconds(sc.global_link_id, cl, false, opts, eval_mmdd, eval_hhmm, eval_wday_bit));
                if (c < ws.getGf(st)) {
                    const float rem_m = static_cast<float>(sc.fraction_along_link * static_cast<double>(cl.length_m));
                    ws.setF(st, c, UINT32_MAX, rem_m);
                    pq_f.push({c + h_fwd(cl.u_node), st});
                }
            }
        }
        for (size_t ci = 0; ci < active_dest_cands_ptr->size(); ++ci) {
            const auto& dc = (*active_dest_cands_ptr)[ci];
            const uint32_t st = (dc.global_link_id << 1) | (dc.forward_se ? 0u : 1u);
            if (dc.total_seed_cost_sec < ws.getGb(st)) {
                ws.setB(st, dc.total_seed_cost_sec, UINT32_MAX, static_cast<uint32_t>(ci));
                pq_b.push({dc.total_seed_cost_sec + h_bwd(dc.entry_node), st});
            }
        }

        best_total = kInf;
        SearchStop stop2 = SearchStop::Exhausted;
        const float cost_budget2 = computeCostBudget();
        while (!pq_f.empty() && !pq_b.empty()) {
            if (searchShouldStop(cost_budget2, stop2)) {
                break;
            }
            {
                const auto [f_est, st_u] = pq_f.top();
                pq_f.pop();
                ++search_pops;
                if (!ws.isClosedF(st_u)) {
                    ws.closed_f[st_u] = 1;
                    tryUpdateMeet(st_u);
                    const uint32_t in_gl = st_u >> 1;
                    const bool in_se = ((st_u & 1u) == 0);
                    const auto& in_cl = net_.link(in_gl);
                    const uint32_t head_node = in_se ? in_cl.v_node : in_cl.u_node;
                    const float base_g = ws.getGf(st_u);
                    const auto& nd = net_.node(head_node);
                    uint32_t rev_prev[7]{};
                    size_t prev_cnt = 0;
                    for (uint32_t cur = st_u; cur != UINT32_MAX && prev_cnt < 7; cur = ws.parent_f[cur]) {
                        rev_prev[prev_cnt++] = cur;
                    }
                    for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                        const auto& ed = adj[ei];
                        const uint32_t out_gl = ed.link_id;
                        if (out_gl == in_gl) continue;
                        const auto& out_cl = net_.link(out_gl);
                        if (!(ed.forward_se ? out_cl.allowSE() : out_cl.allowES())) continue;
                        if (!SnetRoadGraph::isVehicleAllowed(out_cl, opts.vehicle, opts.unlock_bigbike_freeway)) continue;
                        if (net_.isTurnProhibited(in_gl, out_gl)) continue;
                    // Bug #125 (v1.0.54): Hard-block impossible >=150° acute hairpin V-reversals at ramp gores
                    if ((in_cl.isRamp() || out_cl.isRamp()) && (nd.adj_end - nd.adj_begin) >= 3u) {
                        const double b_in_h = linkChordBearingDeg(net_, in_cl, in_se);
                        const double b_out_h = linkChordBearingDeg(net_, out_cl, ed.forward_se);
                        if (angleDiffDeg(b_in_h, b_out_h) >= 150.0) continue;
                    }
                    if (isDeadEndTriangleHairpin(nd, in_cl, in_se, out_cl, ed.forward_se)) continue;
                    if (formsForwardBoxLoop(ed.to_node, out_cl.length_m, rev_prev, prev_cnt)) continue;
                        const uint32_t st_next = (out_gl << 1) | (ed.forward_se ? 0u : 1u);
                        if (net_.isForwardSequenceProhibited(
                                st_next, rev_prev, prev_cnt, opts.vehicle, eval_mmdd, eval_hhmm, eval_wday_bit)) {
                            continue;
                        }
                        const float turn_pen = turnTransitionPenaltySec(net_, in_gl, in_cl, in_se, out_cl, ed.forward_se, opts);
                        const float cand = base_g + turn_pen + fullStateCost(st_next);
                        if (cand < ws.getGf(st_next)) {
                            ws.setF(st_next, cand, st_u, ws.getDistF(st_u) + static_cast<float>(out_cl.length_m));
                            pq_f.push({cand + h_fwd(ed.to_node), st_next});
                            tryUpdateMeet(st_next);
                        }
                    }
                }
            }
            if (!pq_b.empty()) {
                const auto [b_est, st_v] = pq_b.top();
                pq_b.pop();
                ++search_pops;
                if (!ws.isClosedB(st_v)) {
                    ws.closed_b[st_v] = 1;
                    tryUpdateMeet(st_v);
                    const uint32_t out_gl = st_v >> 1;
                    const bool out_se = ((st_v & 1u) == 0);
                    const auto& out_cl = net_.link(out_gl);
                    const uint32_t tail_node = out_se ? out_cl.u_node : out_cl.v_node;
                    const float base_gb = ws.getGb(st_v);
                    const auto& nd = net_.node(tail_node);
                    uint32_t fwd_next[7]{};
                    size_t next_cnt = 0;
                    for (uint32_t cur = st_v; cur != UINT32_MAX && next_cnt < 7; cur = ws.parent_b[cur]) {
                        fwd_next[next_cnt++] = cur;
                    }
                    for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                        const auto& ed = adj[ei];
                        const uint32_t in_gl = ed.link_id;
                        if (in_gl == out_gl) continue;
                        const auto& in_cl = net_.link(in_gl);
                        const bool real_in_se = !ed.forward_se;
                        if (!(real_in_se ? in_cl.allowSE() : in_cl.allowES())) continue;
                        if (!SnetRoadGraph::isVehicleAllowed(in_cl, opts.vehicle, opts.unlock_bigbike_freeway)) continue;
                        if (net_.isTurnProhibited(in_gl, out_gl)) continue;
                    // Bug #125 (v1.0.54): Hard-block impossible >=150° acute hairpin V-reversals at ramp gores
                    if ((in_cl.isRamp() || out_cl.isRamp()) && (nd.adj_end - nd.adj_begin) >= 3u) {
                        const double b_in_h = linkChordBearingDeg(net_, in_cl, real_in_se);
                        const double b_out_h = linkChordBearingDeg(net_, out_cl, out_se);
                        if (angleDiffDeg(b_in_h, b_out_h) >= 150.0) continue;
                    }
                    if (isDeadEndTriangleHairpin(nd, in_cl, real_in_se, out_cl, out_se)) continue;
                    if (formsBackwardBoxLoop(ed.to_node, in_cl.length_m, fwd_next, next_cnt)) continue;
                        const uint32_t st_prev = (in_gl << 1) | (real_in_se ? 0u : 1u);
                        if (net_.isBackwardSequenceProhibited(
                                st_prev, fwd_next, next_cnt, opts.vehicle, eval_mmdd, eval_hhmm, eval_wday_bit)) {
                            continue;
                        }
                        const float turn_pen = turnTransitionPenaltySec(net_, in_gl, in_cl, real_in_se, out_cl, out_se, opts);
                        const float cand = base_gb + turn_pen + fullStateCost(st_prev);
                        if (cand < ws.getGb(st_prev)) {
                            ws.setB(st_prev, cand, st_v, ws.getDestIdxB(st_v));
                            pq_b.push({cand + h_bwd(ed.to_node), st_prev});
                            tryUpdateMeet(st_prev);
                        }
                    }
                }
            }
        }
        final_stop = stop2;
    }

    res.search_pops = search_pops;
    if (meet_state == UINT32_MAX) {
        switch (final_stop) {
            case SearchStop::CostBound: res.failure_reason = RouteFailureReason::NoRouteWithinCostBound; break;
            case SearchStop::Budget: res.failure_reason = RouteFailureReason::SearchBudgetExceeded; break;
            default:
                res.failure_reason = (opts.has_pinned_dest_link && opts.strict_pinned_dest)
                    ? RouteFailureReason::PinnedDestinationUnreachable
                    : RouteFailureReason::NoRouteExhausted;
                break;
        }
        const auto t1 = std::chrono::steady_clock::now();
        res.compute_time_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
        return res;
    }

    const uint32_t win_cand_idx = ws.getDestIdxB(meet_state);
    const DestCandidate& win_cand = (win_cand_idx < active_dest_cands_ptr->size())
        ? (*active_dest_cands_ptr)[win_cand_idx]
        : active_dest_cands_ptr->front();
    const uint32_t win_dest_gl = win_cand.global_link_id;
    const auto& win_dest_link = net_.link(win_dest_gl);
    const uint32_t win_dest_state = (win_dest_gl << 1) | (win_cand.forward_se ? 0u : 1u);

    // Reconstruct ordered sequence of directed states from Origin -> meet_state -> Destination
    std::vector<uint32_t> state_seq;
    for (uint32_t cur = meet_state; cur != UINT32_MAX; cur = ws.parent_f[cur]) {
        state_seq.push_back(cur);
    }
    std::reverse(state_seq.begin(), state_seq.end());
    for (uint32_t cur = ws.parent_b[meet_state]; cur != UINT32_MAX; cur = ws.parent_b[cur]) {
        state_seq.push_back(cur);
    }
    if (state_seq.empty() || state_seq.back() != win_dest_state) {
        state_seq.push_back(win_dest_state);
    }

    // Pre-extract full ordered link_id sequence and match all junction view table junction views (Bug #2 Fix)
    res.link_ids.reserve(state_seq.size());
    for (uint32_t st : state_seq) {
        res.link_ids.push_back(st >> 1);
    }

    // Pass 1: Assemble complete TWD97 & WGS84 route geometry, per-link vertex ranges, ETA, and deduplicated traffic-light vertices!
    const size_t n_links = state_seq.size();
    std::vector<std::vector<Twd97Coord>> link_polys(n_links);
    std::vector<uint32_t> link_start_vtx(n_links, 0);
    std::vector<uint32_t> link_end_vtx(n_links, 0);
    std::vector<double> link_seg_dist(n_links, 0.0);
    std::vector<double> link_seg_dur(n_links, 0.0);
    std::vector<Twd97Coord> route_twd97;
    route_twd97.reserve(n_links * 3);
    res.geometry.reserve(n_links * 3);

    double last_tl_cum_dist = -1000.0;
    double cum_dist_for_tl = 0.0;

    for (size_t i = 0; i < n_links; ++i) {
        const uint32_t st = state_seq[i];
        const uint32_t gl_id = st >> 1;
        const bool forward_se = ((st & 1u) == 0);
        const auto& cl = net_.link(gl_id);

        auto poly = net_.linkPolyline(gl_id);
        if (!forward_se) std::reverse(poly.begin(), poly.end());

        // Trim origin fractional start and destination fractional end for exact pin-to-pin polyline!
        double seg_frac = 1.0;
        std::vector<Twd97Coord> full_dir_poly;
        if (i == 0) {
            full_dir_poly = poly;
            double origin_start_f = 0.0;
            Twd97Coord origin_proj_pt = poly.empty() ? Twd97Coord{} : poly.front();
            bool have_origin_proj = false;
            if (gl_id == s_gl) {
                origin_start_f = forward_se ? s_snap->fraction_along_link : (1.0 - s_snap->fraction_along_link);
                origin_proj_pt = s_snap->projected_pt;
                have_origin_proj = true;
            } else if (poly.size() >= 2) {
                // Multi-candidate fallback started on a nearby link != s_gl: project orig_twd cleanly onto poly
                double dist_o = 0.0, arc_o = 0.0, total_l = 0.0;
                if (projectPointOntoPolyline(poly, orig_twd, origin_proj_pt, dist_o, origin_start_f, arc_o, total_l) &&
                    total_l > 1e-3) {
                    have_origin_proj = true;
                }
            }
            if (i + 1 == n_links) {
                // Single-link route: trim both origin and destination ends cleanly!
                const double end_f = forward_se ? win_cand.fraction_along_link : (1.0 - win_cand.fraction_along_link);
                const double lo_f = have_origin_proj ? origin_start_f : 0.0;
                const double hi_f = std::max(lo_f, end_f);
                poly = slicePolylineSubrange(full_dir_poly, lo_f, hi_f);
                if (!poly.empty()) {
                    if (have_origin_proj) poly.front() = origin_proj_pt;
                    poly.back() = win_cand.projected_pt;
                }
                seg_frac = hi_f - lo_f;
            } else if (have_origin_proj) {
                poly = slicePolylineSubrange(poly, origin_start_f, 1.0);
                if (!poly.empty()) {
                    poly.front() = origin_proj_pt;
                }
                seg_frac = 1.0 - origin_start_f;
            }
        } else if (i + 1 == n_links) {
            // Unified destination trim across BOTH normal and fallback winning links (never skips gl_id != e_gl!)
            const double end_f = forward_se ? win_cand.fraction_along_link : (1.0 - win_cand.fraction_along_link);
            poly = slicePolylineSubrange(poly, 0.0, end_f);
            if (!poly.empty()) {
                poly.back() = win_cand.projected_pt;
            }
            seg_frac = end_f;
        }

        const uint32_t start_vtx = static_cast<uint32_t>(res.geometry.empty() ? 0 : (res.geometry.size() - 1));
        for (size_t pi = (res.geometry.empty() ? 0 : 1); pi < poly.size(); ++pi) {
            // Avoid emitting an exact duplicate vertex when start_f ~= 1.0 (car stopped at junction line)
            if (!route_twd97.empty() &&
                GeoProjection::planarDistance(route_twd97.back().x, route_twd97.back().y, poly[pi].x, poly[pi].y) < 0.01) {
                continue;
            }
            route_twd97.push_back(poly[pi]);
            res.geometry.push_back(GeoProjection::twd97ToWgs84(poly[pi].x, poly[pi].y));
        }
        const uint32_t end_vtx = static_cast<uint32_t>(res.geometry.empty() ? 0 : (res.geometry.size() - 1));

        const double clamped_frac = std::clamp(seg_frac, 0.05, 1.0);
        const double seg_dist = static_cast<double>(cl.length_m) * clamped_frac;
        double seg_ff_sec = 0.0;
        uint8_t seg_los = 0u;
        double seg_dur = realisticEdgeTravelSeconds(
            net_, gl_id, cl, forward_se, opts, eval_mmdd, eval_hhmm, eval_wday_bit, &seg_ff_sec, &seg_los) * clamped_frac;
        res.traffic_delay_sec += std::max(0.0, seg_dur - seg_ff_sec * clamped_frac);
        if (seg_los >= 4u) {
            res.traffic_congested_m += seg_dist;
        } else if (seg_los == 3u) {
            res.traffic_moderate_m += seg_dist;
        }
        if (i > 0) {
            const uint32_t prev_st = state_seq[i - 1];
            const uint32_t prev_gl_cost = prev_st >> 1;
            const auto& prev_cl = net_.link(prev_gl_cost);
            float real_turn_sec = 0.0f;
            (void)turnTransitionPenaltySec(net_, prev_gl_cost, prev_cl, (prev_st & 1u) == 0, cl, forward_se, opts, &real_turn_sec);
            seg_dur += static_cast<double>(real_turn_sec);
        }

        res.total_distance_m += seg_dist;
        res.total_duration_sec += seg_dur;
        cum_dist_for_tl += seg_dist;

        if ((forward_se ? cl.hasTrafficLightSE() : cl.hasTrafficLightES()) && !cl.isJunctionInternal()) {
            // New Req #10 + Bug #133 + Junction Groups: Deduplicate wide divided-intersection double traffic-light markers & counts within 38m
            if (cum_dist_for_tl - last_tl_cum_dist >= 38.0) {
                res.traffic_light_count++;
                res.traffic_light_vertex_indices.push_back(end_vtx);
                last_tl_cum_dist = cum_dist_for_tl;
            }
        }

        // Preserve full unsliced approach bearing for link_polys[0] when remaining sliced stub < 5m
        // (car stopped right at stop line) so Pass 2's turn-angle classifier at junction 1 never sees a 0m stub!
        if (i == 0 && !full_dir_poly.empty() && static_cast<double>(cl.length_m) * seg_frac < 5.0) {
            link_polys[i] = std::move(full_dir_poly);
        } else {
            link_polys[i] = std::move(poly);
        }
        link_start_vtx[i] = start_vtx;
        link_end_vtx[i] = end_vtx;
        link_seg_dist[i] = seg_dist;
        link_seg_dur[i] = seg_dur;
    }

    // Bug #2B Fix (aligned with junction matcher::makeEntryInfo @ 0x4d4aa8 & GUIDE_GetCurrEntryInfo @ 0x5d6ce0):
    // Attach each junction view table match at its FIRST divergence link (start_link_idx + 1) so the popup triggers
    // 400m before the first fork, and record end_vtx = link_start_vtx[end_link_idx] so compound interchanges
    // stay displayed until clearing the final exit branch!
    struct JunctionAttachment {
        std::string image_name;
        uint32_t end_vtx_idx = 0;
        size_t span_links = 0;
    };
    std::unordered_map<size_t, JunctionAttachment> junction_img_at_idx;
    const auto junc_matches = net_.findAllJunctionMatchesForRoute(res.link_ids);
    for (const auto& jm : junc_matches) {
        size_t first_div = jm.start_link_idx + 1;
        // Skip OSM attribute-split non-fork straight intermediate links (e.g. Xi-Wu Viaduct
        // L#867238 -> L#1298987 -> L#88533 where N#735046 has out_deg == 1) so junction diagrams
        // and 3D views anchor directly at the real divergence fork instead of emitting a phantom
        // straight step 100-200m before the exit!
        const auto& all_edges = net_.adjEdges();
        while (first_div < jm.end_link_idx && first_div < n_links) {
            const uint32_t cur_st = state_seq[first_div];
            const uint32_t cur_gl = cur_st >> 1;
            const bool cur_fwd = ((cur_st & 1u) == 0u);
            const auto& cur_cl = net_.link(cur_gl);
            const uint32_t prev_gl_j = state_seq[first_div - 1] >> 1;
            const auto& prev_cl_j = net_.link(prev_gl_j);
            const uint32_t node_j = cur_fwd ? cur_cl.u_node : cur_cl.v_node;
            int legal_out = 0;
            if (node_j < net_.nodeCount()) {
                const auto& nd = net_.node(node_j);
                for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                    const auto& e = all_edges[ei];
                    if (e.link_id == prev_gl_j) continue;
                    const auto& ecl = net_.link(e.link_id);
                    if (!SnetRoadGraph::isVehicleAllowed(ecl, opts.vehicle, opts.unlock_bigbike_freeway)) continue;
                    ++legal_out;
                    if (legal_out >= 2) break;
                }
            }
            const bool structural_change =
                (cur_cl.isRamp() != prev_cl_j.isRamp()) ||
                (cur_cl.isRoundabout() != prev_cl_j.isRoundabout()) ||
                (cur_cl.isTunnel() != prev_cl_j.isTunnel());
            if (legal_out >= 2 || structural_change) {
                break;
            }
            ++first_div;
        }
        if (first_div > 0 && first_div < n_links && jm.end_link_idx < n_links) {
            const size_t span = (jm.end_link_idx >= jm.start_link_idx) ? (jm.end_link_idx - jm.start_link_idx + 1) : 0;
            auto it = junction_img_at_idx.find(first_div);
            if (it == junction_img_at_idx.end() || span >= it->second.span_links) {
                junction_img_at_idx[first_div] = {jm.image_name, link_start_vtx[jm.end_link_idx], span};
            }
        }
    }

    // Pass 2: Build clean turn-by-turn steps with 22m chord bearings, fork checks, & traffic-light flags
    std::string cur_rname;
    size_t last_turn_vtx_idx = 0;
    size_t consumed_until_idx = 0;
    double suppressed_flare_pre_brg = -1.0;
    // Voice Spec S3: Track distance and unsignalized intersections passed since the most recent traffic light
    double dist_since_last_tl = 1e9;
    int unsig_intersections_since_tl = 0;
    double last_counted_unsig_dist = -1e9;
    // Req #99 (v1.0.54 — Option A): Deduplicated distances for turnable unsignalized left/right side streets
    double last_unsig_left_dist = -1e9;
    double last_unsig_right_dist = -1e9;
    // Bug #94 (v1.0.30): Cumulative distance & anti-spam cooldown for straight-road turn-only trap lanes
    double route_cum_dist = 0.0;
    double last_straight_trap_dist = -1e9;
    uint16_t last_straight_trap_sig = 0u;
    // Bug #133 (v1.0.60): Track most recent emitted signalized maneuver so a chained ramp/box exit <42m later
    // across the same intersection never inherits a duplicate `has_traffic_light = true`!
    double last_signalized_step_dist = -1e9;

    for (size_t i = 0; i < n_links; ++i) {
        const uint32_t st = state_seq[i];
        const uint32_t gl_id = st >> 1;
        const bool forward_se = ((st & 1u) == 0);
        const auto& cl = net_.link(gl_id);
        const auto& poly = link_polys[i];
        const uint32_t step_vtx_idx = link_start_vtx[i];
        const double seg_dist = link_seg_dist[i];
        const double seg_dur = link_seg_dur[i];
        const double cur_link_start_dist = route_cum_dist;
        route_cum_dist += seg_dist;

        std::string junc_img;
        uint32_t junc_end_vtx = step_vtx_idx;
        if (auto jit = junction_img_at_idx.find(i); jit != junction_img_at_idx.end()) {
            junc_img = jit->second.image_name;
            junc_end_vtx = jit->second.end_vtx_idx;
        }

        const std::string rname = net_.roadName(cl.name_str_off);
        const bool prev_exists = (i > 0);
        const uint32_t prev_st = prev_exists ? state_seq[i - 1] : st;
        const uint32_t prev_gl = prev_st >> 1;
        const bool prev_forward_se = ((prev_st & 1u) == 0);
        const auto& prev_cl = prev_exists ? net_.link(prev_gl) : cl;

        // Check whether the APPROACH link entering this intersection (`prev_gl`, NOT outgoing `gl_id`!)
        // is flagged for scooter two-stage left turns (tolerating a <= 32m straight intersection-box/crosswalk stub).
        // Actual promotion to `TwoStageLeftTurn` happens ONLY below when the maneuver is a genuine LEFT turn!
        bool approach_has_hook = false;
        if (prev_exists && opts.vehicle == VehicleType::Scooter && !prev_cl.isElevated() && prev_cl.frc >= 2u) {
            approach_has_hook = net_.hasHookTurn(prev_gl, prev_forward_se);
            if (!approach_has_hook && i >= 2 && (prev_cl.isJunctionInternal() || prev_cl.length_m <= 32u)) {
                // B-10 Gate 1 Guard #4a: Scan back across one or more zero-displacement slivers so a 0m sliver
                // immediately preceding a left turn NEVER suppresses scooter TwoStageLeftTurn.
                size_t back_k = i - 1;
                while (back_k > 0 && polylineChordBearing(link_polys[back_k], true, 22.0) < 0.0) {
                    --back_k;
                }
                const size_t cand_k = (back_k == i - 1) ? (i - 2) : back_k;
                const uint32_t prev2_st = state_seq[cand_k];
                const uint32_t prev2_gl = prev2_st >> 1;
                const bool prev2_se = ((prev2_st & 1u) == 0);
                if (net_.hasHookTurn(prev2_gl, prev2_se)) {
                    const double b2 = polylineChordBearing(link_polys[cand_k], false, 22.0);
                    const double b1 = polylineChordBearing(link_polys[i - 1], true, 22.0);
                    if (b1 < 0.0 || (b2 >= 0.0 && std::abs(signedAngleDeltaDeg(b2, b1)) <= 30.0)) {
                        approach_has_hook = true;
                    }
                }
            }
        }

        // Bug #20, #28, #31 & #32 Fix: Compute 22m lookback/lookahead chord bearings along route_twd97,
        // peeking through up to 2 wide-boulevard intersection connectors (<= 55m, sum <= 65m) so turn
        // icons reflect the real outgoing corridor instead of an internal intersection box angle!
        double delta = 0.0;
        double prev_bearing = -1.0;
        double cur_bearing = -1.0;
        size_t lookthrough_end_idx = i;
        const double cur_own_brg = polylineChordBearing(poly, true, 22.0);
        if (prev_exists) {
            if (suppressed_flare_pre_brg >= 0.0) {
                prev_bearing = suppressed_flare_pre_brg;
            } else {
                prev_bearing = walkRouteChordBearing(route_twd97, step_vtx_idx, last_turn_vtx_idx, step_vtx_idx, false, 22.0);
                for (int k = static_cast<int>(i) - 1; k >= 0 && prev_bearing < 0.0; --k) {
                    prev_bearing = polylineChordBearing(link_polys[static_cast<size_t>(k)], false, 22.0);
                }
            }
            // Bug #132 (v1.0.60): Only peek through genuine intersection-box links (`fac == 11`) or tiny `<= 20m` stubs
            // that continue roughly along the SAME direction (`< 55°` for `fac == 11`, `< 42°` otherwise) — NEVER peek
            // across a real `> 20m` road link (e.g. 安興路 41m unnamed connector) or an orthogonal turn (swallowing right/left turns)!
            size_t forward_limit = link_end_vtx[i];
            const double cl_own_brg = cur_own_brg;
            const bool cl_is_box = (cl.isJunctionInternal() && cl.length_m <= 55u);
            const bool cl_is_tiny_stub = (cl.length_m <= 20u &&
                                          (rname.empty() ||
                                           normalizeRoadBaseName(rname) == normalizeRoadBaseName(cur_rname) ||
                                           prev_cl.isRoundabout()));
            if ((cl_is_box || cl_is_tiny_stub) && !cl.isRamp() && !cl.isRoundabout() && i + 1 < n_links) {
                const auto& next_cl = net_.link(state_seq[i + 1] >> 1);
                const double next_brg = polylineChordBearing(link_polys[i + 1], true, 22.0);
                const double max_peek_bend = cl_is_box ? 55.0 : 42.0;
                const bool next_continues_smoothly =
                    (cl_own_brg < 0.0 || next_brg < 0.0 || angleDiffDeg(cl_own_brg, next_brg) < max_peek_bend);
                if (next_continues_smoothly) {
                    lookthrough_end_idx = i + 1;
                    forward_limit = link_end_vtx[i + 1];
                    const std::string next_rname = net_.roadName(next_cl.name_str_off);
                    const bool next_is_box = (next_cl.isJunctionInternal());
                    const bool next_is_tiny = (next_cl.length_m <= 18u && next_rname.empty());
                    if (cl.length_m + next_cl.length_m <= 55u && !next_cl.isRamp() && !next_cl.isRoundabout() &&
                        i + 2 < n_links && (next_is_box || next_is_tiny)) {
                        const auto& next2_cl = net_.link(state_seq[i + 2] >> 1);
                        const double next2_brg = polylineChordBearing(link_polys[i + 2], true, 22.0);
                        const double max_peek_bend2 = next_is_box ? 55.0 : 42.0;
                        const bool next2_is_tiny_box = (next2_cl.isJunctionInternal() && next2_cl.length_m <= 15u);
                        if (next2_is_tiny_box || next_brg < 0.0 || next2_brg < 0.0 || angleDiffDeg(next_brg, next2_brg) < max_peek_bend2) {
                            lookthrough_end_idx = i + 2;
                            forward_limit = link_end_vtx[i + 2];
                        }
                    }
                }
            }
            cur_bearing = walkRouteChordBearing(route_twd97, step_vtx_idx, step_vtx_idx, forward_limit, true, 22.0);
            if (cur_bearing < 0.0) {
                cur_bearing = polylineChordBearing(poly, true, 22.0);
            }
            if (prev_bearing >= 0.0 && cur_bearing >= 0.0) {
                delta = signedAngleDeltaDeg(prev_bearing, cur_bearing);
            }
        }

        const uint32_t transition_node = forward_se ? cl.u_node : cl.v_node;
        const bool base_name_changed = (!rname.empty() && !cur_rname.empty() &&
                                        normalizeRoadBaseName(rname) != normalizeRoadBaseName(cur_rname));
        const bool has_fork = prev_exists && hasCompetingStraightBranch(
            net_, transition_node, prev_gl, gl_id, prev_bearing, std::abs(delta),
            opts.vehicle, opts.unlock_bigbike_freeway);

        // Suppress duplicate turn on the immediate exit link already accounted for via short connector lookthrough
        const bool skip_dup_turn = (i <= consumed_until_idx);

        // Bug #32 + Bug #113 (v1.0.42) Fix: Strict Taiwan divided-median cutout U-turn detection!
        // In right-hand traffic, a divided-median U-turn MUST:
        //  1. Enter LEFTWARD (`delta <= -55.0`, NEVER Right+Right around a city block!),
        //  2. Cross a genuine short median cutout (`cutout_len <= 40m`, NEVER a 50–70m city block!),
        //  3. Turn LEFTWARD again (`second_turn <= -35.0`) onto the opposing carriageway (`net_delta >= 145 deg`),
        //  4. Return to the EXACT SAME base road name (`same_base == true`) — or unnamed-to-unnamed <= 22m —
        //     so Left+Left between two distinct streets ALWAYS announces "左轉，然後左轉" instead of "迴轉"!
        bool is_divided_uturn = false;
        if (prev_exists && !skip_dup_turn && prev_bearing >= 0.0 && !cl.isRamp() && !cl.isRoundabout() &&
            delta <= -55.0) {
            double cutout_len = static_cast<double>(cl.length_m);
            double prev_cut_brg = walkRouteChordBearing(
                route_twd97, link_start_vtx[i], link_start_vtx[i], link_end_vtx[i], true, 18.0);
            for (size_t k = i + 1; k < n_links && k <= i + 2 && cutout_len <= 40.0; ++k) {
                const auto& kcl = net_.link(state_seq[k] >> 1);
                if (kcl.isRamp() || kcl.isRoundabout()) break;
                const double k_brg = walkRouteChordBearing(
                    route_twd97, link_start_vtx[k], link_start_vtx[k], link_end_vtx[k], true, 22.0);
                if (k_brg >= 0.0) {
                    const double net_delta_k = std::abs(signedAngleDeltaDeg(prev_bearing, k_brg));
                    const double second_turn = (prev_cut_brg >= 0.0)
                        ? signedAngleDeltaDeg(prev_cut_brg, k_brg)
                        : -90.0;
                    const std::string k_rname = net_.roadName(kcl.name_str_off);
                    const bool same_base = (!k_rname.empty() && !cur_rname.empty() &&
                                            normalizeRoadBaseName(k_rname) == normalizeRoadBaseName(cur_rname));
                    const bool both_unnamed_short = (k_rname.empty() && cur_rname.empty() && cutout_len <= 22.0);
                    if (net_delta_k >= 145.0 && second_turn <= -35.0 && (same_base || both_unnamed_short)) {
                        is_divided_uturn = true;
                        lookthrough_end_idx = k;
                        break;
                    }
                    prev_cut_brg = k_brg;
                }
                cutout_len += static_cast<double>(kcl.length_m);
            }
        }

        // Item #6 (v1.0.20) + Bug #90 (v1.0.26) Fix: Detect single-link OR multi-link parallel fast<->slow lane shifts:
        // 1. Departing FastLane -> SlowLane (or SlowLane -> FastLane), OR
        // 2. Entering an explicit LaneConnector (`road_form == LaneConnector`, e.g. 思源路 UnderpassSurface -> LaneConnector -> SlowLane), OR
        // 3. Same-road shift from a non-slow main carriageway (Normal / DividedRoad / UnderpassSurface / UnderViaduct / JunctionConnector)
        //    directly or via a short cutout (<= 45m) into SlowLane of the EXACT SAME road name continuing parallel (<= 40 deg)!
        // Emits ONE clean `enter_slow_lane` / `enter_fast_lane` instead of a spurious "右轉" + "左轉進入慢車道"!
        int parallel_lane_switch_dir = 0; // -1 = ->Fast (靠左進入快車道), +1 = ->Slow (靠右進入慢車道)
        size_t lane_switch_end_idx = i;
        const bool departed_fast_or_slow_lane =
            (prev_cl.isSlowLane() && !cl.isSlowLane()) ||
            (prev_cl.isFastLane() && !cl.isFastLane());
        const bool entered_lane_connector =
            cl.isLaneConnector() && !prev_cl.isLaneConnector();
        const bool same_road_cutout_or_direct_to_slow =
            !prev_cl.isSlowLane() && !prev_cl.isRamp() && !prev_cl.isRoundabout() &&
            !cur_rname.empty() &&
            (cl.isSlowLane() || cl.length_m <= 45u);
        if (prev_exists && !skip_dup_turn && prev_bearing >= 0.0 && !cl.isRamp() && !cl.isRoundabout() &&
            !is_divided_uturn && (departed_fast_or_slow_lane || entered_lane_connector || same_road_cutout_or_direct_to_slow)) {
            const std::string prev_base_nm = normalizeRoadBaseName(cur_rname);
            double cutout_acc = 0.0;
            for (size_t k = i; k < n_links && k <= i + 3 && cutout_acc <= 110.0; ++k) {
                const auto& kcl = net_.link(state_seq[k] >> 1);
                if (kcl.isRamp() || kcl.isRoundabout()) break;
                const bool can_switch_to_fast = (prev_cl.isSlowLane() || (entered_lane_connector && !prev_cl.isFastLane()));
                const bool can_switch_to_slow = (!prev_cl.isSlowLane());
                const bool hit_fast = can_switch_to_fast && kcl.isFastLane();
                const bool hit_slow = can_switch_to_slow && kcl.isSlowLane();
                if (hit_fast || hit_slow) {
                    const std::string k_base = normalizeRoadBaseName(net_.roadName(kcl.name_str_off));
                    const bool strict_same = (!prev_base_nm.empty() && !k_base.empty() && k_base == prev_base_nm);
                    const bool loose_same = (prev_base_nm.empty() || k_base.empty() || k_base == prev_base_nm);
                    const bool same_road = (departed_fast_or_slow_lane || entered_lane_connector) ? loose_same : strict_same;
                    const double k_brg = walkRouteChordBearing(
                        route_twd97, link_start_vtx[k], link_start_vtx[k], link_end_vtx[k], true, 22.0);
                    if (same_road && k_brg >= 0.0 && std::abs(signedAngleDeltaDeg(prev_bearing, k_brg)) <= 40.0) {
                        // Guard against direct straight slow_lane continuation without a real split/cutout
                        if (!departed_fast_or_slow_lane && !entered_lane_connector && k == i && std::abs(delta) < 18.0) {
                            break;
                        }
                        parallel_lane_switch_dir = hit_fast ? -1 : +1;
                        lane_switch_end_idx = k;
                        break;
                    }
                }
                cutout_acc += static_cast<double>(kcl.length_m);
            }
        }

        // Bug #46 Fix: Also detect shallow-fork channelized right-turn lanes (`>= 20 deg` with fork onto a different road)
        const bool is_channelized_turn_lane = (std::abs(delta) >= 20.0 && has_fork && base_name_changed &&
                                               (cl.isJunctionInternal() || cl.length_m <= 85u));
        const bool significant_turn = !skip_dup_turn &&
            (is_divided_uturn || parallel_lane_switch_dir != 0 || std::abs(delta) >= 45.0 ||
             (std::abs(delta) > 30.0 && (has_fork || base_name_changed)) ||
             is_channelized_turn_lane);
        const bool entered_tunnel = cl.isTunnel() && !prev_cl.isTunnel();
        const bool entered_ramp = cl.isRamp() && !prev_cl.isRamp();
        const bool entered_roundabout = cl.isRoundabout() && !prev_cl.isRoundabout();
        const bool exited_roundabout = !cl.isRoundabout() && prev_cl.isRoundabout();
        const bool inside_roundabout = cl.isRoundabout() && prev_cl.isRoundabout();
        // Scan ahead through consecutive ramp links (up to 3.5 km) to find the destination road FRC & elevation beyond the ramp.
        // - Freeway->ramp->freeway interchange (e.g. 國3->國5) is NEVER "離開高速公路".
        // - Expressway->ramp->expressway/freeway interchange (e.g. 環河路->國3, 台65->台64) is NEVER "離開快速道路".
        // - Elevated viaduct/bridge->ramp->surface road (frc>=2, !elv, e.g. 新港社大道 / 台北大橋 / 高屏大橋) is ALWAYS "下匝道".
        // - Flat surface->surface_ramp->surface channelized slip lane (frc>=2, !elv) is a normal surface turn, NEVER "上匝道".
        struct RampDestInfo {
            uint8_t frc = 255u;
            bool is_elevated = false;
            bool any_ramp_elevated = false;
            double total_ramp_len_m = 0.0;
            size_t dest_idx = SIZE_MAX;
        };
        auto rampDestinationInfo = [&](size_t start_idx) -> RampDestInfo {
            RampDestInfo info{};
            double dist_acc = 0.0;
            for (size_t k = start_idx; k < n_links && dist_acc < 3500.0; ++k) {
                const auto& kcl = net_.link(state_seq[k] >> 1);
                if (!kcl.isRamp()) {
                    info.frc = kcl.frc;
                    info.is_elevated = kcl.isElevated();
                    info.dest_idx = k;
                    return info;
                }
                if (kcl.isElevated()) info.any_ramp_elevated = true;
                info.total_ramp_len_m += link_seg_dist[k];
                dist_acc += link_seg_dist[k];
            }
            return info;
        };
        const RampDestInfo entered_ramp_dest = entered_ramp ? rampDestinationInfo(i) : RampDestInfo{};
        const bool ramp_stays_freeway = (entered_ramp && prev_cl.frc == 0 && entered_ramp_dest.frc == 0);
        const bool ramp_stays_expressway_or_freeway = (entered_ramp && prev_cl.frc == 1 && entered_ramp_dest.frc <= 1);
        const bool entered_freeway = (cl.frc == 0 && prev_cl.frc != 0);
        const bool exited_freeway = (prev_cl.frc == 0 && !prev_cl.isRamp() && !ramp_stays_freeway && (cl.frc != 0 || cl.isRamp()));
        const bool entered_expressway = (cl.frc == 1 && prev_cl.frc > 1);
        const bool exited_expressway = (prev_cl.frc == 1 && !prev_cl.isRamp() && !ramp_stays_expressway_or_freeway && (cl.frc > 1 || cl.isRamp()));
        // Req #100 (v1.0.54): Also detect same-road split from an undivided surface segment directly into a
        // dedicated Fast Lane or Slow Lane when a competing parallel lane of the opposite class exists at the split!
        bool same_road_split_into_fast_slow = false;
        if (prev_exists && !skip_dup_turn && !base_name_changed && !cl.isRamp() && !prev_cl.isRamp() &&
            !cl.isRoundabout() && !prev_cl.isRoundabout() && cl.frc > 1u && std::abs(delta) < 45.0 &&
            transition_node < net_.nodeCount()) {
            const bool newly_fast = (cl.isFastLane() && !prev_cl.isFastLane());
            const bool newly_slow = (cl.isSlowLane() && !prev_cl.isSlowLane());
            if (newly_fast || newly_slow) {
                const auto& tnd = net_.node(transition_node);
                const auto& tedges = net_.adjEdges();
                for (uint32_t ei = tnd.adj_begin; ei < tnd.adj_end; ++ei) {
                    const auto& te = tedges[ei];
                    if (te.link_id == prev_gl || te.link_id == gl_id) continue;
                    const auto& acl = net_.link(te.link_id);
                    if (!(te.forward_se ? acl.allowSE() : acl.allowES())) continue;
                    if ((newly_fast && acl.isSlowLane()) || (newly_slow && acl.isFastLane())) {
                        same_road_split_into_fast_slow = true;
                        break;
                    }
                }
            }
        }
        const bool switched_fast_slow = !skip_dup_turn &&
                                        ((parallel_lane_switch_dir != 0) ||
                                         (cl.isFastLane() && prev_cl.isSlowLane()) ||
                                         (cl.isSlowLane() && prev_cl.isFastLane()) ||
                                         same_road_split_into_fast_slow);
        const bool name_changed = !skip_dup_turn && base_name_changed &&
                                  (std::abs(delta) > 30.0 ||
                                   (cl.frc != prev_cl.frc && (cl.frc <= 1 || prev_cl.frc <= 1)));
        const int fork_side = (prev_exists && !skip_dup_turn && !inside_roundabout && !entered_roundabout && !exited_roundabout &&
                               !entered_tunnel && !switched_fast_slow)
            ? detectDivergingForkSide(net_, transition_node, prev_gl, gl_id, prev_bearing, cur_bearing,
                                      opts.vehicle, opts.unlock_bigbike_freeway)
            : 0;

        // Bug #56 + Item #7 (v1.0.20) + Bug #89 (v1.0.24) Fix: Determine whether this maneuver intersection is signalized.
        // Include elevated off-ramps (`prev_cl.isRamp()`) descending directly onto a surface road (`!cl.isElevated() && cl.frc >= 2`),
        // e.g. 台64板橋交流道下萬板路迴轉 (`tlSE=1`), so ramp-end traffic lights ALWAYS announce "在紅綠燈" instead of "前方路口"!
        bool approach_has_tl = false;
        const bool is_surface_intersection =
            (!prev_cl.isElevated() && prev_cl.frc >= 2) ||
            (prev_cl.isRamp() && !cl.isElevated() && cl.frc >= 2);
        if (prev_exists && is_surface_intersection) {
            approach_has_tl = prev_forward_se ? prev_cl.hasTrafficLightSE() : prev_cl.hasTrafficLightES();
            if (!approach_has_tl && prev_cl.length_m <= 65 && i >= 2) {
                const uint32_t prev2_st = state_seq[i - 2];
                const auto& prev2_cl = net_.link(prev2_st >> 1);
                approach_has_tl = ((prev2_st & 1u) == 0) ? prev2_cl.hasTrafficLightSE() : prev2_cl.hasTrafficLightES();
            }
            if (!approach_has_tl && transition_node < net_.nodeCount()) {
                const auto& tnd = net_.node(transition_node);
                const auto& tedges = net_.adjEdges();
                for (uint32_t ei = tnd.adj_begin; ei < tnd.adj_end; ++ei) {
                    const auto& te = tedges[ei];
                    const auto& tcl = net_.link(te.link_id);
                    if (te.forward_se ? tcl.hasTrafficLightES() : tcl.hasTrafficLightSE()) {
                        approach_has_tl = true;
                        break;
                    }
                }
            }
            if (!approach_has_tl) {
                for (size_t li = i; li <= lookthrough_end_idx && li < n_links; ++li) {
                    const uint32_t lst = state_seq[li];
                    const auto& lcl = net_.link(lst >> 1);
                    // Bug #132 (v1.0.60): Only inherit TL from genuine intersection-box or tiny <=20m stubs,
                    // never stealing a traffic light 40m down an outgoing road link!
                    if (lcl.isJunctionInternal() || lcl.length_m <= 20u) {
                        if (((lst & 1u) == 0) ? lcl.hasTrafficLightSE() : lcl.hasTrafficLightES()) {
                            approach_has_tl = true;
                            break;
                        }
                    }
                }
            }
            if (!approach_has_tl && step_vtx_idx < route_twd97.size()) {
                const auto& sv = route_twd97[step_vtx_idx];
                for (uint32_t tl_vtx : res.traffic_light_vertex_indices) {
                    if (tl_vtx < route_twd97.size()) {
                        const double d = GeoProjection::planarDistance(sv.x, sv.y, route_twd97[tl_vtx].x, route_twd97[tl_vtx].y);
                        if (d <= 32.0) {
                            approach_has_tl = true;
                            break;
                        }
                    }
                }
            }
            // Bug #133 (v1.0.60): Never double-stamp `has_traffic_light` onto a ramp entry or exit box
            // located within <42m of an already-emitted signalized turn at the exact same intersection
            // (e.g. 師大路 × 水源路 Left Turn -> 26m across box -> 師大路入口匝道)!
            const bool direct_prev_has_tl = (prev_forward_se ? prev_cl.hasTrafficLightSE() : prev_cl.hasTrafficLightES());
            if (approach_has_tl &&
                ((cl.isRamp() && (cur_link_start_dist - last_signalized_step_dist) < 42.0) ||
                 (!direct_prev_has_tl && (cur_link_start_dist - last_signalized_step_dist) < 38.0))) {
                approach_has_tl = false;
            }
        }

        // Voice Spec S3 + Req #99 (v1.0.54 — Option A):
        // Inspect non-signalized surface nodes for both S3 counting AND same-side turnable unsignalized cross-streets!
        bool is_real_unsig_intersection_node = false;
        if (prev_exists && !approach_has_tl && transition_node < net_.nodeCount()) {
            const auto& tnd = net_.node(transition_node);
            const auto& tedges = net_.adjEdges();
            bool has_unsig_left = false;
            bool has_unsig_right = false;
            const bool check_turnable_side_streets = (!prev_cl.isElevated() && prev_cl.frc >= 2u && prev_bearing >= 0.0);
            for (uint32_t ei = tnd.adj_begin; ei < tnd.adj_end; ++ei) {
                const auto& te = tedges[ei];
                const uint32_t egl = te.link_id;
                if (egl == prev_gl || egl == gl_id) continue;
                const auto& ecl = net_.link(egl);
                if (!SnetRoadGraph::isVehicleAllowed(ecl, opts.vehicle, opts.unlock_bigbike_freeway)) continue;
                is_real_unsig_intersection_node = true;
                if (check_turnable_side_streets &&
                    (te.forward_se ? ecl.allowSE() : ecl.allowES()) &&
                    !ecl.isRamp() && !ecl.isRoundabout() && !ecl.isElevated() &&
                    !net_.isTurnProhibited(prev_gl, egl)) {
                    auto alt_poly = net_.linkPolyline(egl);
                    if (!te.forward_se) std::reverse(alt_poly.begin(), alt_poly.end());
                    const double alt_brg = polylineChordBearing(alt_poly, true, 18.0);
                    if (alt_brg >= 0.0) {
                        const double alt_d = signedAngleDeltaDeg(prev_bearing, alt_brg);
                        if (alt_d <= -35.0 && alt_d >= -135.0) {
                            has_unsig_left = true;
                        } else if (alt_d >= 35.0 && alt_d <= 135.0) {
                            has_unsig_right = true;
                        }
                    }
                }
            }
            if (has_unsig_left && (cur_link_start_dist - last_unsig_left_dist) >= 18.0) {
                res.unsignalized_left_turn_vertex_indices.push_back(step_vtx_idx);
                last_unsig_left_dist = cur_link_start_dist;
            }
            if (has_unsig_right && (cur_link_start_dist - last_unsig_right_dist) >= 18.0) {
                res.unsignalized_right_turn_vertex_indices.push_back(step_vtx_idx);
                last_unsig_right_dist = cur_link_start_dist;
            }
        }
        const bool step_is_first_after_signal = prev_exists && !approach_has_tl &&
            !cl.isRamp() && cl.frc >= 2 &&
            dist_since_last_tl >= 15.0 && dist_since_last_tl <= 220.0 &&
            unsig_intersections_since_tl == 0;

        auto advanceSignalTracking = [&]() {
            if (prev_exists && approach_has_tl) {
                dist_since_last_tl = seg_dist;
                unsig_intersections_since_tl = 0;
                last_counted_unsig_dist = -1e9;
            } else {
                if (is_real_unsig_intersection_node &&
                    dist_since_last_tl >= 18.0 &&
                    (dist_since_last_tl - last_counted_unsig_dist) >= 18.0) {
                    unsig_intersections_since_tl += 1;
                    last_counted_unsig_dist = dist_since_last_tl;
                }
                if (dist_since_last_tl < 1e8) {
                    dist_since_last_tl += seg_dist;
                }
            }
        };

        // Bug #94 (v1.0.30): Detect straight-road intersections where lane connectivity turns an inner/outer lane
        // into a pure left-turn-only or right-turn-only trap lane so drivers receive timely lane guidance!
        bool straight_lane_trap = false;
        StepLaneGuidance precomputed_trap_lg{};
        if (i > 0 && !inside_roundabout && !skip_dup_turn &&
            !significant_turn && !entered_tunnel && !entered_ramp &&
            !entered_roundabout && !exited_roundabout && !entered_freeway && !exited_freeway &&
            !entered_expressway && !exited_expressway && !switched_fast_slow &&
            fork_side == 0 && junc_img.empty() &&
            cur_link_start_dist >= 35.0 &&
            prev_cl.frc >= 1u && prev_cl.frc <= 6u && !prev_cl.isRamp() && !cl.isRamp() &&
            std::abs(delta) < 30.0) {
            auto cand_lg = computeStepLaneGuidance(
                net_, state_seq, i, ManeuverType::Continue, false, false, false, voice::kGoStraight, opts.vehicle, true);
            if (isGenuineStraightLaneTrap(cand_lg, prev_cl, opts.vehicle)) {
                const uint16_t sig = static_cast<uint16_t>(
                    (static_cast<uint16_t>(cand_lg.lane_count) << 8) | cand_lg.recommended_mask);
                const double since_last = cur_link_start_dist - last_straight_trap_dist;
                if ((sig != last_straight_trap_sig && since_last >= 120.0) ||
                    (sig == last_straight_trap_sig && since_last >= 420.0)) {
                    straight_lane_trap = true;
                    precomputed_trap_lg = std::move(cand_lg);
                }
            }
        }

        // B-10 Fix + Gate 1 Guard #4b: Transparently skip quantized zero-displacement sliver links (< 0.2m chord)
        // when no structural transition occurs (roundabout/ramp/tunnel), forwarding any junction view image to i+1
        // and preserving cur_rname, last_turn_vtx_idx, and suppressed_flare_pre_brg while advancing signal tracking.
        if (cur_own_brg < 0.0 && i > 0 && !res.steps.empty() &&
            !cl.isRoundabout() && cl.isRamp() == prev_cl.isRamp() && cl.isTunnel() == prev_cl.isTunnel()) {
            if (!junc_img.empty() && i + 1 < n_links) {
                if (auto jit = junction_img_at_idx.find(i);
                    jit != junction_img_at_idx.end() && junction_img_at_idx.find(i + 1) == junction_img_at_idx.end()) {
                    junction_img_at_idx[i + 1] = jit->second;
                }
            }
            res.steps.back().distance_m += seg_dist;
            res.steps.back().duration_sec += seg_dur;
            advanceSignalTracking();
            continue;
        }

        if (i == 0) {
            cur_rname = rname;
            RouteStep dep_step{};
            dep_step.maneuver = ManeuverType::Depart;
            dep_step.road_name = rname;
            dep_step.distance_m = seg_dist;
            dep_step.duration_sec = seg_dur;
            dep_step.location = GeoProjection::twd97ToWgs84(poly.front().x, poly.front().y);
            dep_step.polyline_vertex_index = step_vtx_idx;
            dep_step.voice_key = voice::kGoStraight;
            dep_step.is_elevated = cl.isElevated();
            dep_step.is_tunnel = cl.isTunnel();
            dep_step.junction_end_vertex_index = step_vtx_idx;
            dep_step.road_frc = cl.frc;
            res.steps.push_back(std::move(dep_step));
            advanceSignalTracking();
        } else if (!inside_roundabout &&
                   (significant_turn || entered_tunnel || entered_ramp ||
                    entered_roundabout || exited_roundabout || entered_freeway || exited_freeway ||
                    entered_expressway || exited_expressway || switched_fast_slow ||
                    fork_side != 0 || !junc_img.empty() || name_changed || straight_lane_trap)) {
            ManeuverType mtype = ManeuverType::Continue;
            std::string_view vcode = voice::kGoStraight; // 請直行 (silent continuation)
            uint8_t rb_exit_num = 0;
            bool is_rb_exit = false;
            bool rb_exit_enters_fast = false;
            bool rb_exit_enters_slow = false;
            size_t slip_dest_idx = i;

            // Helper: measure ramp curvature ahead up to max_dist_m for smooth left/right ramp side disambiguation
            // Samples BOTH interior vertices of a long curved ramp link (e.g. 敦化南路入口匝道 413m curving +52 deg right)
            // AND subsequent ramp links up to max_dist_m!
            auto measureRampCurvature = [&](double max_dist_m) -> double {
                double net_d = delta;
                if (prev_bearing >= 0.0) {
                    const size_t s_vtx = link_start_vtx[i];
                    const size_t e_vtx = link_end_vtx[i];
                    if (e_vtx > s_vtx && e_vtx < route_twd97.size()) {
                        double walk = 0.0;
                        double next_sample = 40.0;
                        for (size_t v = s_vtx; v < e_vtx && walk <= max_dist_m; ++v) {
                            walk += GeoProjection::planarDistance(
                                route_twd97[v].x, route_twd97[v].y,
                                route_twd97[v + 1].x, route_twd97[v + 1].y);
                            if (walk >= next_sample) {
                                const double seg_brg = walkRouteChordBearing(
                                    route_twd97, v, s_vtx, e_vtx, true, 24.0);
                                if (seg_brg >= 0.0) {
                                    const double nd = signedAngleDeltaDeg(prev_bearing, seg_brg);
                                    if (std::abs(nd) > std::abs(net_d)) net_d = nd;
                                }
                                next_sample += 45.0;
                            }
                        }
                    }
                    double acc = seg_dist;
                    for (size_t k = i + 1; k < n_links && acc <= max_dist_m; ++k) {
                        const auto& kcl = net_.link(state_seq[k] >> 1);
                        const double k_brg = walkRouteChordBearing(
                            route_twd97, link_start_vtx[k], link_start_vtx[k], link_end_vtx[k], true, 22.0);
                        if (k_brg >= 0.0) {
                            const double nd = signedAngleDeltaDeg(prev_bearing, k_brg);
                            if (std::abs(nd) > std::abs(net_d)) net_d = nd;
                        }
                        if (!kcl.isRamp()) break;
                        acc += link_seg_dist[k];
                    }
                }
                return net_d;
            };

            if (is_divided_uturn) {
                mtype = ManeuverType::UTurn;
                vcode = voice::kTurnU; // 請迴轉
                // Bug #66 Fix: Consume all intermediate cutout links AND any immediate <=35m merge link
                // so a divided-median U-turn NEVER emits a spurious follow-up "然後向左轉"!
                consumed_until_idx = std::max(consumed_until_idx, lookthrough_end_idx);
                if (consumed_until_idx + 1 < n_links && link_seg_dist[consumed_until_idx + 1] <= 35.0) {
                    consumed_until_idx += 1;
                }
            } else if (entered_tunnel) {
                mtype = ManeuverType::EnterTunnel;
                vcode = cl.isUnderpass() ? voice::kEnterUnderpass : voice::kEnterTunnel; // 請進入地下道 / 請進入隧道
            } else if (entered_roundabout) {
                // Bug #69 + Item #4 (v1.0.20) Fix: Count ONLY drivable outgoing exit spokes in travel order around the circle,
                // merging ONLY adjacent parallel lanes of the SAME exit spoke (arc <= 45m & bearing diff <= 42 deg),
                // NEVER collapsing opposite-direction spokes of the same road (e.g. Renai Circle: Dunhua N = #1, Renai W = #2, Dunhua S = #3)!
                mtype = ManeuverType::EnterRoundabout;
                vcode = voice::kRoundaboutEnter; // 請進入圓環
                struct SeenExitSpoke {
                    std::string base_name;
                    double bearing_deg = -1.0;
                    double arc_dist_m = 0.0;
                };
                std::vector<SeenExitSpoke> seen_spokes;
                auto recordSpokeIfNew = [&](const std::string& base_nm, double brg, double arc_m) {
                    if (!seen_spokes.empty()) {
                        const auto& last = seen_spokes.back();
                        const double d_arc = arc_m - last.arc_dist_m;
                        const double d_ang = (brg >= 0.0 && last.bearing_deg >= 0.0)
                                                 ? std::abs(signedAngleDeltaDeg(last.bearing_deg, brg))
                                                 : 180.0;
                        if (d_arc <= 48.0 && (d_ang <= 42.0 || (!base_nm.empty() && base_nm == last.base_name && d_ang <= 65.0))) {
                            return; // Parallel fast/slow lane of the exact same exit spoke!
                        }
                    }
                    seen_spokes.push_back({base_nm, brg, arc_m});
                };

                double rb_arc = 0.0;
                size_t rb_k = i;
                while (rb_k < n_links) {
                    const uint32_t kst = state_seq[rb_k];
                    const uint32_t kgl = kst >> 1;
                    const bool kse = ((kst & 1u) == 0);
                    const auto& kcl = net_.link(kgl);
                    if (!kcl.isRoundabout()) {
                        // Reached the route's actual exit link!
                        const std::string ex_base = normalizeRoadBaseName(net_.roadName(kcl.name_str_off));
                        const double ex_brg = polylineChordBearing(link_polys[rb_k], true, 22.0);
                        recordSpokeIfNew(ex_base, ex_brg, rb_arc);
                        rb_exit_enters_fast = kcl.isFastLane();
                        rb_exit_enters_slow = kcl.isSlowLane();
                        // Peek 1 link past short exit throat (<= 65m) for fast/slow lane flag
                        if (!rb_exit_enters_fast && !rb_exit_enters_slow && kcl.length_m <= 65u && rb_k + 1 < n_links) {
                            const auto& after_ex = net_.link(state_seq[rb_k + 1] >> 1);
                            rb_exit_enters_fast = after_ex.isFastLane();
                            rb_exit_enters_slow = after_ex.isSlowLane();
                        }
                        break;
                    }
                    rb_arc += link_seg_dist[rb_k];
                    const uint32_t end_nd_id = kse ? kcl.v_node : kcl.u_node;
                    const uint32_t next_route_gl = (rb_k + 1 < n_links) ? (state_seq[rb_k + 1] >> 1) : UINT32_MAX;
                    if (end_nd_id < net_.nodeCount()) {
                        const auto& end_nd = net_.node(end_nd_id);
                        const auto& edges_arr = net_.adjEdges();
                        for (uint32_t ei = end_nd.adj_begin; ei < end_nd.adj_end; ++ei) {
                            const auto& oe = edges_arr[ei];
                            if (oe.link_id == kgl || oe.link_id == next_route_gl) continue;
                            const auto& ocl = net_.link(oe.link_id);
                            if (ocl.isRoundabout()) continue;
                            // CRITICAL: Must be DRIVABLE OUT of the roundabout (ignore incoming one-way spokes!)
                            if (!(oe.forward_se ? ocl.allowSE() : ocl.allowES())) continue;
                            if (!SnetRoadGraph::isVehicleAllowed(ocl, opts.vehicle, opts.unlock_bigbike_freeway)) continue;
                            auto opoly = net_.linkPolyline(oe.link_id);
                            if (!oe.forward_se) std::reverse(opoly.begin(), opoly.end());
                            const double obrg = polylineChordBearing(opoly, true, 22.0);
                            const std::string base = normalizeRoadBaseName(net_.roadName(ocl.name_str_off));
                            recordSpokeIfNew(base, obrg, rb_arc);
                        }
                    }
                    ++rb_k;
                }
                rb_exit_num = static_cast<uint8_t>(std::clamp<size_t>(seen_spokes.size(), 1, 9));
            } else if (exited_roundabout) {
                // Bug #69 Fix: Explicit roundabout exit prompt ("請離開圓環，進入快/慢車道")
                mtype = ManeuverType::SlightRight;
                vcode = voice::kRoundaboutExit; // 離開圓環
                is_rb_exit = true;
            } else if (exited_freeway) {
                const double ramp_net_delta = measureRampCurvature(140.0);
                if (delta < -8.0 || ramp_net_delta < -16.0 || fork_side < 0) {
                    vcode = voice::kExitFreewayLeft; // 靠左離開高速公路
                    mtype = ManeuverType::EnterRampLeft;
                } else if (delta > 8.0 || ramp_net_delta > 16.0 || cl.isRamp() || has_fork || fork_side > 0) {
                    vcode = voice::kExitFreewayRight; // 靠右離開高速公路
                    mtype = ManeuverType::EnterRamp;
                } else {
                    vcode = voice::kExitFreeway; // 離開高速公路
                    mtype = ManeuverType::EnterRamp;
                }
                // Item #3 Fix: Absorb immediate short ramp-connector link (<= 45m) so highway exit is ONE single maneuver!
                if (i + 1 < n_links && link_seg_dist[i + 1] <= 45.0 &&
                    net_.link(state_seq[i + 1] >> 1).isRamp() && !cl.isRamp()) {
                    consumed_until_idx = std::max(consumed_until_idx, i + 1);
                }
            } else if (exited_expressway) {
                // Bug #57 + Item #3 + Bug #88 Fix:
                // If an expressway deck directly continues straight onto an elevated bridge (e.g. 基隆路高架道路 -> 福和橋)
                // with no ramp, no fork, and <15 deg bend, do NOT emit a spurious "靠左離開快速道路" right after "靠右行駛"!
                const double ramp_net_delta = measureRampCurvature(140.0);
                if (!cl.isRamp() && cl.isElevated() && !has_fork && fork_side == 0 &&
                    std::abs(delta) < 15.0 && std::abs(ramp_net_delta) < 18.0) {
                    mtype = ManeuverType::Continue;
                    vcode = voice::kGoStraight;
                } else if (delta < -8.0 || ramp_net_delta < -16.0 || fork_side < 0) {
                    vcode = voice::kExitExpresswayLeft; // 靠左離開快速道路
                    mtype = ManeuverType::EnterRampLeft;
                } else if (delta > 8.0 || ramp_net_delta > 16.0 || cl.isRamp() || has_fork || fork_side > 0) {
                    vcode = voice::kExitExpresswayRight; // 靠右離開快速道路
                    mtype = ManeuverType::EnterRamp;
                } else {
                    vcode = voice::kExitExpressway; // 離開快速道路
                    mtype = ManeuverType::EnterRamp;
                }
                if (vcode != voice::kGoStraight && i + 1 < n_links && link_seg_dist[i + 1] <= 45.0 &&
                    net_.link(state_seq[i + 1] >> 1).isRamp() && !cl.isRamp()) {
                    consumed_until_idx = std::max(consumed_until_idx, i + 1);
                }
            } else if (entered_ramp) {
                const double ramp_net_delta = measureRampCurvature(160.0);
                // 1) Elevated viaduct/bridge (frc >= 2, elv=1) descending via an off-ramp onto a surface road
                //    (frc >= 2, elv=0, e.g. 新港社大道 / 台北大橋 / 高屏大橋 / 華翠大橋) -> ALWAYS "下匝道" (`ramp_exit_right` / `ramp_exit_left`)!
                const bool is_viaduct_off_ramp =
                    prev_cl.isElevated() && prev_cl.frc >= 2u &&
                    entered_ramp_dest.frc >= 2u && entered_ramp_dest.frc < 255u &&
                    !entered_ramp_dest.is_elevated;
                // 2) Flat surface-to-surface channelized slip lane (`primary_link`/`secondary_link`/`tertiary_link` with elv=0 throughout
                //    connecting two surface non-highway roads, e.g. 新港社大道平面 -> 民生路) -> normal surface turn, NEVER "上匝道"!
                const bool is_surface_slip_lane =
                    !prev_cl.isElevated() && !entered_ramp_dest.any_ramp_elevated &&
                    !entered_ramp_dest.is_elevated &&
                    entered_ramp_dest.frc >= 2u && entered_ramp_dest.frc < 255u;

                if (is_surface_slip_lane) {
                    if (delta >= 130.0) {
                        mtype = ManeuverType::SharpRight;
                        vcode = voice::kTurnSharpRight;
                    } else if (delta <= -130.0) {
                        mtype = ManeuverType::SharpLeft;
                        vcode = voice::kTurnSharpLeft;
                    } else if (delta > 45.0 || (ramp_net_delta >= 55.0 && delta > 8.0)) {
                        mtype = ManeuverType::TurnRight;
                        vcode = voice::kTurnRight;
                    } else if (delta < -45.0 || (ramp_net_delta <= -55.0 && delta < -8.0)) {
                        mtype = ManeuverType::TurnLeft;
                        vcode = voice::kTurnLeft;
                    } else if (delta > 15.0 || (ramp_net_delta >= 22.0 && delta > 3.0) || fork_side > 0) {
                        mtype = ManeuverType::SlightRight;
                        vcode = voice::kTurnSlightRight;
                    } else if (delta < -15.0 || (ramp_net_delta <= -22.0 && delta < -3.0) || fork_side < 0) {
                        mtype = ManeuverType::SlightLeft;
                        vcode = voice::kTurnSlightLeft;
                    } else {
                        mtype = ManeuverType::Continue;
                        vcode = voice::kGoStraight;
                    }
                    if (vcode != voice::kGoStraight &&
                        entered_ramp_dest.dest_idx > i && entered_ramp_dest.dest_idx < n_links &&
                        entered_ramp_dest.total_ramp_len_m <= 120.0) {
                        slip_dest_idx = entered_ramp_dest.dest_idx;
                    }
                } else {
                    // Bug #51 + Item #1 (v1.0.20) + v3.1.29 Fix:
                    // Genuine orthogonal turns onto ramps (`delta > 52` right turn / `delta < -52` left turn) ALWAYS take
                    // precedence over shallow lane-side heuristics so a +90 deg right turn (e.g. 長安東路二段 -> 長安東路入口匝道)
                    // NEVER gets misclassified as `靠左上匝道`!
                    // On shallow inner/fast-lane viaduct up-ramps (`-52 <= delta <= 35`, e.g. 建國平面 -> 建國高架 / 信義路入口匝道),
                    // `ramp_lane_left_only` still classifies cleanly as `靠左上匝道` (`ramp_keep_left`).
                    const ManeuverType prelim_ramp_mtype =
                        is_viaduct_off_ramp ? ManeuverType::EnterRamp
                                            : ((delta > 52.0) ? ManeuverType::TurnRight
                                                              : ((delta < -52.0) ? ManeuverType::TurnLeft : ManeuverType::EnterRamp));
                    const auto r_lg = computeStepLaneGuidance(
                        net_, state_seq, i, prelim_ramp_mtype, false, has_fork, !junc_img.empty(),
                        is_viaduct_off_ramp ? voice::kRampExitRight : voice::kRampKeepRight,
                        opts.vehicle, false, delta);
                    const uint8_t r_lanes = r_lg.lane_count;
                    const uint8_t r_mask = r_lg.recommended_mask;
                    const bool ramp_lane_left_only = (r_lanes >= 2u && r_mask != 0u &&
                                                      (r_mask & 0x01u) != 0u &&
                                                      (r_mask & static_cast<uint8_t>(1u << (r_lanes - 1u))) == 0u);
                    const bool ramp_lane_right_only = (r_lanes >= 2u && r_mask != 0u &&
                                                       (r_mask & static_cast<uint8_t>(1u << (r_lanes - 1u))) != 0u &&
                                                       (r_mask & 0x01u) == 0u);
                    // Also inspect direct lane_connections arrow mask (works for 1-lane dedicated ramp approaches
                    // like 敦化南路快車道 -> 敦化南路入口匝道 where lane_connections explicitly marks 'R'!)
                    const uint16_t trans_arrow = net_.queryTransitionArrowMask(prev_gl, gl_id, prev_forward_se ? 1 : 0);
                    const bool lane_conn_pure_right = ((trans_arrow & kLaneMaskRight) != 0u &&
                                                       (trans_arrow & (kLaneMaskLeft | kLaneMaskStraight)) == 0u);
                    const bool lane_conn_pure_left = ((trans_arrow & kLaneMaskLeft) != 0u &&
                                                      (trans_arrow & (kLaneMaskRight | kLaneMaskStraight)) == 0u);
                    if (is_viaduct_off_ramp) {
                        if ((ramp_lane_left_only && delta <= 35.0 && !lane_conn_pure_right) ||
                            (!(ramp_lane_right_only && delta >= -35.0) && !lane_conn_pure_right &&
                             (delta < -8.0 || ramp_net_delta < -16.0 || fork_side < 0 || (has_fork && delta < -2.5)))) {
                            mtype = ManeuverType::EnterRampLeft;
                            vcode = voice::kRampExitLeft; // 靠左下匝道
                        } else {
                            mtype = ManeuverType::EnterRamp;
                            vcode = voice::kRampExitRight; // 靠右下匝道
                        }
                    } else if (delta > 52.0) {
                        mtype = ManeuverType::TurnRight;
                        vcode = voice::kRampTurnRight; // 右轉上匝道
                    } else if (delta < -52.0) {
                        mtype = ManeuverType::TurnLeft;
                        vcode = voice::kRampTurnLeft; // 左轉上匝道
                    } else if (ramp_lane_left_only && delta <= 35.0 && !lane_conn_pure_right) {
                        mtype = ManeuverType::EnterRampLeft;
                        vcode = voice::kRampKeepLeft; // 靠左上匝道
                    } else if (lane_conn_pure_right && (delta > 3.0 || ramp_net_delta >= 22.0)) {
                        if (delta >= 32.0 || ramp_net_delta >= 32.0) {
                            mtype = ManeuverType::TurnRight;
                            vcode = voice::kRampTurnRight; // 右轉上匝道
                        } else {
                            mtype = ManeuverType::SlightRight;
                            vcode = voice::kTurnSlightRight; // 往右前方行駛
                        }
                    } else if (lane_conn_pure_left && delta < -25.0) {
                        mtype = ManeuverType::TurnLeft;
                        vcode = voice::kRampTurnLeft; // 左轉上匝道
                    } else if (!(ramp_lane_right_only && delta >= -35.0) && !lane_conn_pure_right &&
                               (delta < -8.0 || ramp_net_delta < -16.0 || fork_side < 0 || (has_fork && delta < -2.5))) {
                        mtype = ManeuverType::EnterRampLeft;
                        vcode = voice::kRampKeepLeft; // 靠左上匝道
                    } else {
                        mtype = ManeuverType::EnterRamp;
                        vcode = voice::kRampKeepRight; // 靠右上匝道
                    }
                }
            } else if (entered_freeway) {
                // Item #3 Fix: If merging naturally from an on-ramp (prev_cl.isRamp()) with no fork or turn,
                // do NOT emit a duplicate "進入高速公路" announcement right after "靠右上匝道"!
                if (prev_cl.isRamp() && !has_fork && fork_side == 0 && !significant_turn) {
                    mtype = ManeuverType::Continue;
                    vcode = voice::kGoStraight;
                } else {
                    vcode = (delta < -35.0) ? voice::kEnterFreewayLeft : ((delta > 35.0) ? voice::kEnterFreewayRight : voice::kEnterFreeway); // 請進入高速公路
                    mtype = (delta < -15.0) ? ManeuverType::EnterRampLeft : ManeuverType::EnterRamp;
                }
            } else if (entered_expressway) {
                // Item #3 Fix: Suppress redundant "進入快速道路" right after on-ramp merge when there is no fork!
                if (prev_cl.isRamp() && !has_fork && fork_side == 0 && !significant_turn) {
                    mtype = ManeuverType::Continue;
                    vcode = voice::kGoStraight;
                } else {
                    vcode = (delta < -35.0) ? voice::kEnterExpresswayLeft : ((delta > 35.0) ? voice::kEnterExpresswayRight : voice::kEnterExpressway); // 請進入快速道路
                    mtype = (delta < -15.0) ? ManeuverType::EnterRampLeft : ManeuverType::EnterRamp;
                }
            } else if (switched_fast_slow) {
                // Item #6 (v1.0.20) Fix: Slow<->Fast parallel lane shifts ALWAYS emit ONE clean 靠左進入快車道 / 靠右進入慢車道
                // and consume the cutout connector links so it NEVER speaks "左轉再右轉" or "右轉再左轉"!
                if (parallel_lane_switch_dir < 0 || (parallel_lane_switch_dir == 0 && cl.isFastLane())) {
                    mtype = ManeuverType::SlightLeft;
                    vcode = voice::kEnterFastLane; // 靠左進入快車道
                } else {
                    mtype = ManeuverType::SlightRight;
                    vcode = voice::kEnterSlowLane; // 靠右進入慢車道
                }
                if (parallel_lane_switch_dir != 0) {
                    lookthrough_end_idx = std::max(lookthrough_end_idx, lane_switch_end_idx);
                    consumed_until_idx = std::max(consumed_until_idx, lane_switch_end_idx);
                }
            } else if (!skip_dup_turn &&
                       (delta <= -145.0 ||
                        (delta <= -128.0 && !has_fork && !cl.isRamp() &&
                         !rname.empty() && !cur_rname.empty() &&
                         normalizeRoadBaseName(rname) == normalizeRoadBaseName(cur_rname)) ||
                        (delta >= 158.0 && !has_fork && !cl.isRamp() &&
                         !rname.empty() && !cur_rname.empty() &&
                         normalizeRoadBaseName(rname) == normalizeRoadBaseName(cur_rname)))) {
                // Bug #32 + #67 Fix: U-turns in Taiwan right-hand traffic are leftward (<= -140 deg) or return to the
                // exact same base road name; a sharp right (> +120 deg) onto a DIFFERENT road is SharpRight (轉右後方行駛)!
                mtype = ManeuverType::UTurn;
                vcode = voice::kTurnU; // 請迴轉
            } else if (!skip_dup_turn && delta > 120.0) {
                mtype = ManeuverType::SharpRight;
                vcode = voice::kTurnSharpRight; // 請轉右後方行駛
            } else if (!skip_dup_turn && (delta > 52.0 || (delta > 40.0 && base_name_changed && !cl.isRamp()))) {
                mtype = ManeuverType::TurnRight;
                vcode = voice::kTurnRight; // 請右轉
            } else if (!skip_dup_turn && delta > 30.0 && (has_fork || base_name_changed)) {
                mtype = ManeuverType::SlightRight;
                vcode = voice::kTurnSlightRight; // 請往右前方行駛
            } else if (!skip_dup_turn && delta >= 20.0 && is_channelized_turn_lane) {
                mtype = ManeuverType::SlightRight;
                vcode = voice::kTurnSlightRight; // 右轉專用道／靠右分流
            } else if (!skip_dup_turn && delta < -120.0) {
                mtype = ManeuverType::SharpLeft;
                vcode = voice::kTurnSharpLeft; // 請轉左後方行駛
            } else if (!skip_dup_turn && (delta < -52.0 || (delta < -40.0 && base_name_changed && !cl.isRamp()))) {
                mtype = ManeuverType::TurnLeft;
                vcode = voice::kTurnLeft; // 請左轉
            } else if (!skip_dup_turn && delta < -30.0 && (has_fork || base_name_changed)) {
                mtype = ManeuverType::SlightLeft;
                vcode = voice::kTurnSlightLeft; // 請往左前方行駛
            } else if (!skip_dup_turn && fork_side != 0) {
                // Bug #72 Fix: Shallow diverging Y-fork (e.g. ZhongAn Bridge) announces Keep Left / Keep Right!
                if (fork_side < 0) {
                    mtype = ManeuverType::SlightLeft;
                    vcode = voice::kKeepLeft; // 靠左行駛
                } else {
                    mtype = ManeuverType::SlightRight;
                    vcode = voice::kKeepRight; // 靠右行駛
                }
            }

            // Promote ONLY genuine surface left turns (TurnLeft / SharpLeft — NEVER straight, right turn, U-turn,
            // ramp, tunnel, roundabout, or fast/slow lane shift!) to TwoStageLeftTurn when approach link is flagged.
            const bool is_hook = approach_has_hook &&
                                 (mtype == ManeuverType::TurnLeft || mtype == ManeuverType::SharpLeft) &&
                                 !cl.isRamp() && !cl.isRoundabout() && !cl.isElevated();
            if (is_hook) {
                mtype = ManeuverType::TwoStageLeftTurn;
                vcode = voice::kTurnTwoStageLeft; // 請兩段式左轉
                res.hook_turn_count++;
            }

            // Bug #31 Fix: Suppress pre-turn road-modeling flare/kink ("往右前方行駛" right before turning left)
            // when a sharp turn (>=48 deg) or counter-bend follows within <= 75m! Preserve pre-flare bearing!
            bool suppress_flare_kink = false;
            if ((mtype == ManeuverType::SlightRight || mtype == ManeuverType::SlightLeft) &&
                junc_img.empty() && !switched_fast_slow && !entered_ramp && !entered_tunnel &&
                !entered_roundabout && prev_bearing >= 0.0 && cur_bearing >= 0.0) {
                double fwd_acc = seg_dist;
                for (size_t k = i + 1; k < n_links && fwd_acc <= 75.0; ++k) {
                    const double k_brg = walkRouteChordBearing(
                        route_twd97, link_start_vtx[k], link_start_vtx[k], link_end_vtx[k], true, 22.0);
                    if (k_brg >= 0.0) {
                        const double step_turn_k = signedAngleDeltaDeg(cur_bearing, k_brg);
                        const double total_from_pre = signedAngleDeltaDeg(prev_bearing, k_brg);
                        if (std::abs(step_turn_k) >= 48.0 ||
                            ((delta > 0.0 && step_turn_k < -25.0) && std::abs(total_from_pre) < 35.0) ||
                            ((delta < 0.0 && step_turn_k > 25.0) && std::abs(total_from_pre) < 35.0)) {
                            suppress_flare_kink = true;
                            break;
                        }
                    }
                    fwd_acc += link_seg_dist[k];
                }
            }

            if (suppress_flare_kink) {
                if (suppressed_flare_pre_brg < 0.0) suppressed_flare_pre_brg = prev_bearing;
                if (!rname.empty()) cur_rname = rname;
                res.steps.back().distance_m += seg_dist;
                res.steps.back().duration_sec += seg_dur;
                advanceSignalTracking();
                continue;
            }
            suppressed_flare_pre_brg = -1.0;

            // If we peeked through short intersection connector(s) or a short surface slip lane to emit this turn,
            // display the destination road name and suppress duplicate turn creation at the merge exit!
            std::string display_rname = rname;
            uint8_t display_frc = cl.frc;
            const size_t effective_lookthrough_idx =
                (lookthrough_end_idx > i && lookthrough_end_idx < n_links) ? lookthrough_end_idx :
                (slip_dest_idx > i && slip_dest_idx < n_links) ? slip_dest_idx : i;
            if (effective_lookthrough_idx > i && vcode != voice::kGoStraight) {
                const auto& next_cl = net_.link(state_seq[effective_lookthrough_idx] >> 1);
                const std::string next_rname = net_.roadName(next_cl.name_str_off);
                if (!next_rname.empty()) display_rname = next_rname;
                display_frc = next_cl.frc;
                consumed_until_idx = std::max(consumed_until_idx, effective_lookthrough_idx);
            }

            // Req #17: Detect turning/merging onto a boulevard fast lane (fast_lane) or slow lane (slow_lane)
            const auto& dest_cl = (effective_lookthrough_idx > i && effective_lookthrough_idx < n_links)
                                      ? net_.link(state_seq[effective_lookthrough_idx] >> 1)
                                      : cl;
            const bool is_real_turn_for_lane = (vcode != voice::kGoStraight && vcode != voice::kEnterFastLane && vcode != voice::kEnterSlowLane && !entered_tunnel);
            const bool enters_fast = rb_exit_enters_fast || (is_real_turn_for_lane && dest_cl.frc > 1 && dest_cl.isFastLane() && !prev_cl.isFastLane());
            const bool enters_slow = rb_exit_enters_slow || (is_real_turn_for_lane && dest_cl.frc > 1 && dest_cl.isSlowLane() && !prev_cl.isSlowLane());

            if (vcode != voice::kGoStraight) {
                // Bug #86 Fix: When a multi-link U-turn / cutout consumed intermediate links up to `consumed_until_idx`,
                // advance `last_turn_vtx_idx` to the start of `consumed_until_idx` so the link right after it NEVER
                // walks backward across the perpendicular cutout (e.g. 萬板路) and invents a phantom follow-up TurnLeft!
                last_turn_vtx_idx = (consumed_until_idx > i && consumed_until_idx < link_start_vtx.size())
                                        ? link_start_vtx[consumed_until_idx]
                                        : step_vtx_idx;
                if (approach_has_tl) {
                    last_signalized_step_dist = cur_link_start_dist;
                }
            }
            if (!display_rname.empty()) cur_rname = display_rname;
            StepLaneGuidance step_lg{};
            if (straight_lane_trap && mtype == ManeuverType::Continue && vcode == voice::kGoStraight) {
                step_lg = std::move(precomputed_trap_lg);
            } else {
                const bool check_name_change_trap = (mtype == ManeuverType::Continue && vcode == voice::kGoStraight &&
                                                     !has_fork && junc_img.empty() &&
                                                     cur_link_start_dist >= 35.0 &&
                                                     prev_cl.frc >= 1u && prev_cl.frc <= 6u &&
                                                     !prev_cl.isRamp() && !cl.isRamp() && std::abs(delta) < 30.0);
                step_lg = computeStepLaneGuidance(
                    net_, state_seq, i, mtype, is_hook, has_fork, !junc_img.empty(), vcode, opts.vehicle,
                    check_name_change_trap, delta);
                if (check_name_change_trap) {
                    if (isGenuineStraightLaneTrap(step_lg, prev_cl, opts.vehicle)) {
                        const uint16_t sig = static_cast<uint16_t>(
                            (static_cast<uint16_t>(step_lg.lane_count) << 8) | step_lg.recommended_mask);
                        const double since_last = cur_link_start_dist - last_straight_trap_dist;
                        if (!((sig != last_straight_trap_sig && since_last >= 120.0) ||
                              (sig == last_straight_trap_sig && since_last >= 420.0))) {
                            step_lg = {};
                        }
                    } else {
                        step_lg = {};
                    }
                }
            }
            if (mtype == ManeuverType::Continue && vcode == voice::kGoStraight &&
                junc_img.empty() && !has_fork &&
                step_lg.lane_count >= 2u && step_lg.recommended_mask != 0u) {
                last_straight_trap_dist = cur_link_start_dist;
                last_straight_trap_sig = static_cast<uint16_t>(
                    (static_cast<uint16_t>(step_lg.lane_count) << 8) | step_lg.recommended_mask);
            }
            const uint8_t step_lanes = step_lg.lane_count;
            const uint8_t step_lane_mask = step_lg.recommended_mask;
            // Bug #88 (v1.0.24) + Bug #90 (v1.0.26) Fix: Promote silent `Continue (go_straight)` at official junction view table
            // junction splits (`!junc_img.empty()`) with one-sided lane connectivity lane restriction (`left_only` / `right_only`)
            // to Keep Left (keep_left) / Keep Right (keep_right) when:
            //   (a) on elevated/expressway/freeway decks (e.g. 基隆路高架往南 -> 水源快 / 福和橋, ~1.7 deg gore), OR
            //   (b) on surface arterial splits that genuinely bend or fork in the recommended direction (|delta| >= 12 deg
            //       or has_fork, e.g. 中正路 under 中和交流道 -> left 2 lanes -28 deg toward 秀朗橋 雙和醫院)!
            // Flat straight underpass portals (|delta| < 12 deg, !has_fork, surface) stay silent (0 bogus turns on Zhongxiao E Rd).
            if (vcode == voice::kGoStraight && !junc_img.empty() && step_lanes >= 2u && step_lane_mask != 0u) {
                const bool is_elevated_or_hwy = (cl.frc <= 1 || prev_cl.frc <= 1 || cl.isElevated() || prev_cl.isElevated());
                const uint8_t left_bit = 0x01u;
                const uint8_t right_bit = static_cast<uint8_t>(1u << (step_lanes - 1u));
                const bool left_only = (step_lane_mask & left_bit) != 0u && (step_lane_mask & right_bit) == 0u;
                const bool right_only = (step_lane_mask & right_bit) != 0u && (step_lane_mask & left_bit) == 0u;
                if (left_only && (is_elevated_or_hwy || delta <= -15.0)) {
                    mtype = ManeuverType::SlightLeft;
                    vcode = voice::kKeepLeft; // 靠左行駛
                    last_turn_vtx_idx = step_vtx_idx;
                } else if (right_only && (is_elevated_or_hwy || delta >= 15.0)) {
                    mtype = ManeuverType::SlightRight;
                    vcode = voice::kKeepRight; // 靠右行駛
                    last_turn_vtx_idx = step_vtx_idx;
                }
            }
            // v1.0.22: Attach NET/signpost table overhead direction signpost, NET/junction image table Day/Night photo,
            // and NET/lane templates per-lane directional arrow bitmasks to every route step!
            std::string sp_text;
            uint8_t sp_style = 0;
            if (const auto sp = net_.findSignpostForRouteStep(state_seq, i)) {
                sp_text = sp->combined_text;
                sp_style = sp->board_style;
            }
            std::string ri_day, ri_night;
            if (const auto ri = net_.findRealImage(prev_gl, gl_id)) {
                ri_day = ri->day_name;
                ri_night = ri->night_name;
            }
            auto lane_arrows = !step_lg.arrow_masks.empty()
                                   ? std::move(step_lg.arrow_masks)
                                   : net_.resolveLaneArrowMasks(step_lanes, step_lane_mask, static_cast<uint8_t>(mtype));
            uint8_t phys_lanes = step_lanes;
            if (i >= 1u) {
                const bool p1_fwd = ((state_seq[i - 1] & 1u) == 0u);
                uint8_t q_lanes = net_.queryDirectionalLaneCount(prev_gl, p1_fwd);
                if (q_lanes < 2u && i >= 2u && (prev_cl.length_m <= 28u || prev_cl.isJunctionInternal())) {
                    const uint32_t p2_gl = state_seq[i - 2] >> 1;
                    const bool p2_fwd = ((state_seq[i - 2] & 1u) == 0u);
                    q_lanes = net_.queryDirectionalLaneCount(p2_gl, p2_fwd);
                    if (q_lanes < 2u && i >= 3u) {
                        const auto& p2_cl = net_.link(p2_gl);
                        if ((p2_cl.length_m <= 24u || p2_cl.isJunctionInternal()) &&
                            static_cast<uint32_t>(prev_cl.length_m) + static_cast<uint32_t>(p2_cl.length_m) <= 32u) {
                            const uint32_t p3_gl = state_seq[i - 3] >> 1;
                            const bool p3_fwd = ((state_seq[i - 3] & 1u) == 0u);
                            q_lanes = net_.queryDirectionalLaneCount(p3_gl, p3_fwd);
                        }
                    }
                }
                if (step_lanes > 0u) {
                    phys_lanes = std::max(step_lanes, q_lanes);
                } else if (q_lanes >= 2u) {
                    phys_lanes = q_lanes;
                }
            }
            res.steps.push_back({mtype, display_rname.empty() ? cur_rname : display_rname, junc_img, seg_dist, seg_dur,
                                 GeoProjection::twd97ToWgs84(poly.front().x, poly.front().y),
                                 step_vtx_idx, std::string(vcode), cl.isElevated(), cl.isTunnel(),
                                 junc_end_vtx, approach_has_tl, display_frc,
                                 step_lanes, step_lane_mask, enters_fast, enters_slow,
                                 step_is_first_after_signal, rb_exit_num, is_rb_exit,
                                 std::move(sp_text), sp_style, std::move(ri_day), std::move(ri_night),
                                 std::move(lane_arrows), phys_lanes});
            advanceSignalTracking();
        } else {
            if (!rname.empty()) cur_rname = rname;
            res.steps.back().distance_m += seg_dist;
            res.steps.back().duration_sec += seg_dur;
            advanceSignalTracking();
        }
    }

    // Bug #94 (v1.0.30) Post-Pass Cleanup: Suppress any straight-road trap-lane Continue step that lies
    // < 110m before the next actionable maneuver (or destination), since the upcoming turn already has its own lane guidance!
    if (res.steps.size() >= 2u) {
        size_t k = 1u;
        while (k < res.steps.size()) {
            const auto& s = res.steps[k];
            const bool is_straight_trap_step = (s.maneuver == ManeuverType::Continue &&
                                                s.voice_key == voice::kGoStraight &&
                                                s.junction_image_name.empty() &&
                                                s.lane_count >= 2u &&
                                                s.recommended_lane_mask != 0u);
            if (is_straight_trap_step) {
                double dist_to_next_action = s.distance_m;
                for (size_t j = k + 1u; j < res.steps.size(); ++j) {
                    const auto& sj = res.steps[j];
                    const bool is_silent_cont = (sj.maneuver == ManeuverType::Continue &&
                                                 sj.voice_key == voice::kGoStraight &&
                                                 sj.lane_count < 2u);
                    if (!is_silent_cont) break;
                    dist_to_next_action += sj.distance_m;
                }
                if (dist_to_next_action < 110.0) {
                    res.steps[k - 1u].distance_m += s.distance_m;
                    res.steps[k - 1u].duration_sec += s.duration_sec;
                    res.steps.erase(res.steps.begin() + static_cast<std::ptrdiff_t>(k));
                    continue;
                }
            }
            ++k;
        }
    }

    // Anti-Premature Same-Side Pull Guard (Nationwide):
    // Keep normal highway/expressway mainline quiet past routine exits, EXCEPT when an upcoming step S
    // within voice preview lookahead (<= 850m on frc<=1, <= 350m on surface) pulls toward the SAME side
    // as an untaken off-ramp fork along the approach. Without an opposite-side KeepRight/KeepLeft guard step
    // at that earlier fork, premature voice preview for S would pull the driver into the earlier trap exit!
    if (res.steps.size() >= 2u && n_links >= 2u) {
        auto stepPullSide = [](const RouteStep& s) -> int {
            if (s.maneuver == ManeuverType::SlightLeft || s.maneuver == ManeuverType::TurnLeft ||
                s.maneuver == ManeuverType::SharpLeft || s.maneuver == ManeuverType::EnterRampLeft ||
                s.maneuver == ManeuverType::TwoStageLeftTurn ||
                s.voice_key.find("left") != std::string::npos) {
                return -1;
            }
            if (s.maneuver == ManeuverType::SlightRight || s.maneuver == ManeuverType::TurnRight ||
                s.maneuver == ManeuverType::SharpRight ||
                s.voice_key.find("right") != std::string::npos) {
                return +1;
            }
            if (s.maneuver == ManeuverType::Continue && s.lane_count >= 2u && s.recommended_lane_mask != 0u) {
                const bool left_on = (s.recommended_lane_mask & 1u) != 0u;
                const bool right_on = (s.recommended_lane_mask & (1u << (s.lane_count - 1u))) != 0u;
                if (left_on && !right_on) return -1;
                if (right_on && !left_on) return +1;
            }
            return 0;
        };

        auto findLinkIdxForVtx = [&](uint32_t vtx) -> size_t {
            for (size_t li = 0; li < n_links; ++li) {
                if (link_start_vtx[li] >= vtx) return li;
            }
            return n_links;
        };

        size_t s_idx = 1u;
        while (s_idx < res.steps.size()) {
            const int pull = stepPullSide(res.steps[s_idx]);
            if (pull != 0) {
                const size_t li_s = findLinkIdxForVtx(res.steps[s_idx].polyline_vertex_index);
                const size_t li_p = findLinkIdxForVtx(res.steps[s_idx - 1u].polyline_vertex_index);
                if (li_s < n_links && li_s > li_p + 1u) {
                    const double lookahead_m = (res.steps[s_idx].road_frc <= 1u) ? 850.0 : 350.0;
                    double dist_to_s = 0.0;
                    size_t hit_li = n_links;
                    double hit_dist_to_s = 0.0;
                    for (size_t li = li_s; li > li_p + 1u; --li) {
                        const size_t cand = li - 1u;
                        dist_to_s += link_seg_dist[cand];
                        if (dist_to_s > lookahead_m) break;
                        if (dist_to_s < 25.0) continue;

                        const uint32_t cur_st = state_seq[cand];
                        const uint32_t prev_st = state_seq[cand - 1u];
                        const uint32_t cur_gl = cur_st >> 1;
                        const uint32_t prev_gl = prev_st >> 1;
                        const bool prev_fwd = (prev_st & 1u) == 0u;
                        const auto& cur_cl = net_.link(cur_gl);
                        const auto& prev_cl = net_.link(prev_gl);
                        if (cur_cl.isRamp() || cur_cl.isRoundabout()) continue;
                        if (cur_cl.frc > 4u && !cur_cl.isElevated()) continue;

                        const uint32_t tnode = prev_fwd ? prev_cl.v_node : prev_cl.u_node;
                        if (tnode >= net_.nodeCount()) continue;
                        const auto& nd = net_.node(tnode);
                        const auto& edges = net_.adjEdges();
                        const double cur_brg = walkRouteChordBearing(
                            route_twd97, link_start_vtx[cand], link_start_vtx[cand], link_end_vtx[cand], true, 22.0);
                        if (cur_brg < 0.0) continue;

                        bool has_same_side_trap_ramp = false;
                        for (uint32_t ei = nd.adj_begin; ei < nd.adj_end; ++ei) {
                            const auto& e = edges[ei];
                            if (e.link_id == prev_gl || e.link_id == cur_gl) continue;
                            const auto& alt = net_.link(e.link_id);
                            if (!alt.isRamp() || alt.isRoundabout()) continue;
                            if (!(e.forward_se ? alt.allowSE() : alt.allowES())) continue;
                            if (!SnetRoadGraph::isVehicleAllowed(alt, opts.vehicle, opts.unlock_bigbike_freeway)) continue;
                            if (net_.isTurnProhibited(prev_gl, e.link_id)) continue;

                            auto alt_poly = net_.linkPolyline(e.link_id);
                            if (!e.forward_se) std::reverse(alt_poly.begin(), alt_poly.end());
                            const double alt_brg15 = polylineChordBearing(alt_poly, true, 15.0);
                            const double alt_brg30 = polylineChordBearing(alt_poly, true, 30.0);
                            const double alt_brg = (alt_brg15 >= 0.0) ? alt_brg15 : alt_brg30;
                            if (alt_brg < 0.0) continue;
                            const double sep = signedAngleDeltaDeg(cur_brg, alt_brg);
                            if (pull < 0 && sep <= -3.5 && sep >= -65.0) {
                                has_same_side_trap_ramp = true;
                                break;
                            }
                            if (pull > 0 && sep >= 3.5 && sep <= 65.0) {
                                has_same_side_trap_ramp = true;
                                break;
                            }
                        }
                        if (has_same_side_trap_ramp) {
                            hit_li = cand;
                            hit_dist_to_s = dist_to_s;
                            break;
                        }
                    }

                    if (hit_li < n_links) {
                        const uint32_t hit_gl = state_seq[hit_li] >> 1;
                        const auto& hit_cl = net_.link(hit_gl);
                        const uint32_t hit_vtx = link_start_vtx[hit_li];
                        auto& prev_step = res.steps[s_idx - 1u];
                        const double orig_dist = std::max(1.0, prev_step.distance_m);
                        const double guard_dist = std::min(hit_dist_to_s, std::max(0.0, orig_dist - 1.0));
                        const double guard_dur = prev_step.duration_sec * (guard_dist / orig_dist);
                        prev_step.distance_m = std::max(0.0, prev_step.distance_m - guard_dist);
                        prev_step.duration_sec = std::max(0.0, prev_step.duration_sec - guard_dur);

                        RouteStep guard_step{};
                        guard_step.maneuver = (pull < 0) ? ManeuverType::SlightRight : ManeuverType::SlightLeft;
                        guard_step.road_name = (hit_cl.name_str_off != 0) ? net_.roadName(hit_cl.name_str_off) : prev_step.road_name;
                        guard_step.distance_m = guard_dist;
                        guard_step.duration_sec = guard_dur;
                        guard_step.location = (hit_vtx < res.geometry.size()) ? res.geometry[hit_vtx] : prev_step.location;
                        guard_step.polyline_vertex_index = hit_vtx;
                        guard_step.voice_key = (pull < 0) ? voice::kKeepRight : voice::kKeepLeft;
                        guard_step.is_elevated = hit_cl.isElevated();
                        guard_step.is_tunnel = hit_cl.isTunnel();
                        guard_step.junction_end_vertex_index = hit_vtx;
                        guard_step.road_frc = hit_cl.frc;

                        res.steps.insert(res.steps.begin() + static_cast<std::ptrdiff_t>(s_idx), std::move(guard_step));
                        s_idx += 2u;
                        continue;
                    }
                }
            }
            ++s_idx;
        }
    }

    if (!res.geometry.empty()) {
        if (n_links >= 2) {
            route_twd97.back() = win_cand.projected_pt;
            res.geometry.back() = GeoProjection::twd97ToWgs84(win_cand.projected_pt.x, win_cand.projected_pt.y);
        }
        const uint32_t last_vtx = static_cast<uint32_t>(res.geometry.size() - 1);
        RouteStep arr_step{};
        arr_step.maneuver = ManeuverType::Arrive;
        arr_step.road_name = cur_rname.empty() ? net_.roadName(win_dest_link.name_str_off) : cur_rname;
        arr_step.location = res.geometry.back();
        arr_step.polyline_vertex_index = last_vtx;
        arr_step.voice_key = voice::kArrived;
        arr_step.junction_end_vertex_index = last_vtx;
        arr_step.road_frc = win_dest_link.frc;
        arr_step.is_elevated = win_dest_link.isElevated();
        res.steps.push_back(std::move(arr_step));
    }
    populateArrivalInfo(res, destination, dest_twd, win_cand, net_);

    // Pass 3: Independent Junction Real-View Event Track (`res.junction_events`),
    // strictly decoupled from TBT step index progression and driven by monotonic route mileage.
    if (!route_twd97.empty() && !res.steps.empty()) {
        std::vector<double> vtx_cum_m(route_twd97.size(), 0.0);
        for (size_t k = 1; k < route_twd97.size(); ++k) {
            const double dx = route_twd97[k].x - route_twd97[k - 1].x;
            const double dy = route_twd97[k].y - route_twd97[k - 1].y;
            vtx_cum_m[k] = vtx_cum_m[k - 1] + std::hypot(dx, dy);
        }
        auto computeApproachHeadingDeg = [&](uint32_t vtx_idx) -> double {
            if (route_twd97.size() < 2) return 0.0;
            const size_t idx = std::min<size_t>(vtx_idx, route_twd97.size() - 1);
            if (idx >= 1) {
                size_t back = idx - 1;
                double acc = std::hypot(route_twd97[idx].x - route_twd97[back].x,
                                        route_twd97[idx].y - route_twd97[back].y);
                while (back > 0 && acc < 22.0) {
                    const size_t prev_b = back - 1;
                    acc += std::hypot(route_twd97[back].x - route_twd97[prev_b].x,
                                      route_twd97[back].y - route_twd97[prev_b].y);
                    back = prev_b;
                }
                const double dx = route_twd97[idx].x - route_twd97[back].x;
                const double dy = route_twd97[idx].y - route_twd97[back].y;
                if (std::hypot(dx, dy) > 0.5) {
                    double brg = std::atan2(dx, dy) * 180.0 / 3.14159265358979323846;
                    if (brg < 0.0) brg += 360.0;
                    return brg;
                }
            }
            if (idx + 1 < route_twd97.size()) {
                const double dx = route_twd97[idx + 1].x - route_twd97[idx].x;
                const double dy = route_twd97[idx + 1].y - route_twd97[idx].y;
                if (std::hypot(dx, dy) > 0.5) {
                    double brg = std::atan2(dx, dy) * 180.0 / 3.14159265358979323846;
                    if (brg < 0.0) brg += 360.0;
                    return brg;
                }
            }
            return 0.0;
        };
        auto findLinkIdxForVertex = [&](uint32_t vtx_idx) -> uint32_t {
            if (link_start_vtx.empty()) return 0u;
            auto it = std::upper_bound(link_start_vtx.begin(), link_start_vtx.end(), vtx_idx);
            if (it == link_start_vtx.begin()) return 0u;
            return static_cast<uint32_t>((it - link_start_vtx.begin()) - 1);
        };

        uint32_t next_event_id = 1u;
        for (size_t sIdx = 0; sIdx < res.steps.size(); ++sIdx) {
            const auto& s = res.steps[sIdx];
            if (s.maneuver == ManeuverType::Depart || s.maneuver == ManeuverType::Arrive) continue;

            const bool has_static_asset = !s.junction_image_name.empty() ||
                                          !s.real_image_day.empty() || !s.real_image_night.empty();
            const bool is_ramp_maneuver = (s.maneuver == ManeuverType::EnterRamp ||
                                           s.maneuver == ManeuverType::EnterRampLeft);
            const bool is_roundabout = (s.maneuver == ManeuverType::EnterRoundabout);
            const bool is_slight = (s.maneuver == ManeuverType::SlightLeft ||
                                    s.maneuver == ManeuverType::SlightRight);
            const bool is_major_turn = (s.maneuver == ManeuverType::TurnLeft ||
                                        s.maneuver == ManeuverType::TurnRight ||
                                        s.maneuver == ManeuverType::SharpLeft ||
                                        s.maneuver == ManeuverType::SharpRight ||
                                        s.maneuver == ManeuverType::UTurn ||
                                        s.maneuver == ManeuverType::TwoStageLeftTurn);
            const bool is_complex_slight = is_slight &&
                                           (s.lane_count >= 2u || !s.signpost_text.empty() || s.road_frc <= 2u);
            const bool is_hwy_action = (s.road_frc <= 1u && s.maneuver != ManeuverType::Continue);

            if (!has_static_asset && !is_ramp_maneuver && !is_roundabout &&
                !is_complex_slight && !is_hwy_action && !is_major_turn) {
                continue;
            }

            // Merge ultra-short approach straight (<=55m) or slight cut-in (<=22m) into an immediate major turn
            // so the 3D scene centers directly on the real turn and carries the cut-in point cleanly.
            size_t chosen_idx = sIdx;
            std::string carried_sp = s.signpost_text;
            uint8_t carried_sp_style = s.signpost_board_style;
            uint8_t carried_phys = std::max(s.lane_count, s.physical_lane_count);
            std::string carried_static = s.junction_image_name;
            std::string carried_ri_day = s.real_image_day;
            std::string carried_ri_night = s.real_image_night;
            bool has_cut_in = false;
            Wgs84Coord cut_in_loc{};

            if ((s.maneuver == ManeuverType::Continue || is_slight) && sIdx + 1 < res.steps.size()) {
                const auto& nxt = res.steps[sIdx + 1];
                const bool nxt_major_turn = (nxt.maneuver == ManeuverType::TurnLeft ||
                                             nxt.maneuver == ManeuverType::TurnRight ||
                                             nxt.maneuver == ManeuverType::SharpLeft ||
                                             nxt.maneuver == ManeuverType::SharpRight ||
                                             nxt.maneuver == ManeuverType::UTurn);
                const bool allow_merge =
                    (s.maneuver == ManeuverType::Continue && nxt.maneuver != ManeuverType::Continue &&
                     nxt.maneuver != ManeuverType::Arrive && nxt.maneuver != ManeuverType::Depart) ||
                    (is_slight && nxt_major_turn);
                if (allow_merge) {
                    const size_t s_v = std::min<size_t>(s.polyline_vertex_index, vtx_cum_m.size() - 1);
                    const size_t n_v = std::min<size_t>(nxt.polyline_vertex_index, vtx_cum_m.size() - 1);
                    const double gap_m = std::abs(vtx_cum_m[n_v] - vtx_cum_m[s_v]);
                    const double merge_cap = (s.maneuver == ManeuverType::Continue) ? 55.0 : 22.0;
                    if (gap_m <= merge_cap) {
                        chosen_idx = sIdx + 1;
                        carried_phys = std::max(carried_phys, std::max(nxt.lane_count, nxt.physical_lane_count));
                        if (gap_m >= 6.0) {
                            has_cut_in = true;
                            cut_in_loc = s.location;
                        }
                        if (!nxt.signpost_text.empty()) {
                            carried_sp = nxt.signpost_text;
                            carried_sp_style = nxt.signpost_board_style;
                        }
                        if (!nxt.junction_image_name.empty()) carried_static = nxt.junction_image_name;
                        if (!nxt.real_image_day.empty()) carried_ri_day = nxt.real_image_day;
                        if (!nxt.real_image_night.empty()) carried_ri_night = nxt.real_image_night;
                        sIdx = chosen_idx; // Consume merged next step so we never emit duplicate events
                    }
                }
            }

            const auto& tgt = res.steps[chosen_idx];
            const uint32_t anchor_vtx = std::min<uint32_t>(
                tgt.polyline_vertex_index, static_cast<uint32_t>(vtx_cum_m.size() - 1));
            const uint32_t exit_vtx = std::min<uint32_t>(
                std::max(tgt.polyline_vertex_index, tgt.junction_end_vertex_index),
                static_cast<uint32_t>(vtx_cum_m.size() - 1));
            const double anchor_m = vtx_cum_m[anchor_vtx];
            const double exit_m = std::max(anchor_m, vtx_cum_m[exit_vtx]);

            // Deduplicate if an earlier event already anchored at the same vertex (< 4m apart)
            if (!res.junction_events.empty() &&
                std::abs(anchor_m - res.junction_events.back().anchor_route_m) < 4.0) {
                continue;
            }

            const bool tgt_has_asset = !carried_static.empty() || !carried_ri_day.empty() || !carried_ri_night.empty();
            const bool tgt_is_ramp = (tgt.maneuver == ManeuverType::EnterRamp ||
                                      tgt.maneuver == ManeuverType::EnterRampLeft);
            const bool tgt_is_slight = (tgt.maneuver == ManeuverType::SlightLeft ||
                                        tgt.maneuver == ManeuverType::SlightRight);

            JunctionEventTriggerKind kind = JunctionEventTriggerKind::ComplexSurface;
            uint8_t priority = 1u;
            if (tgt.maneuver == ManeuverType::EnterRoundabout) {
                kind = JunctionEventTriggerKind::Roundabout;
                priority = 3u;
            } else if (tgt.road_frc <= 1u || (tgt_is_ramp && (tgt.is_elevated || tgt.road_frc <= 2u))) {
                kind = JunctionEventTriggerKind::FreewayExitOrSplit;
                priority = 4u;
            } else if (tgt_is_ramp || tgt.is_elevated || tgt.enters_fast_lane || tgt.enters_slow_lane) {
                kind = JunctionEventTriggerKind::ComplexRampOrMerge;
                priority = 3u;
            } else if (tgt_has_asset || (tgt_is_slight && (tgt.lane_count >= 2u || !carried_sp.empty() || tgt.road_frc <= 2u))) {
                kind = JunctionEventTriggerKind::ComplexSurface;
                priority = 2u;
            } else {
                // Ordinary major urban turn (TurnLeft/TurnRight/UTurn etc.): available when user selects "allMajorJunctions"
                kind = JunctionEventTriggerKind::ComplexSurface;
                priority = 1u;
            }

            RouteJunctionEvent ev{};
            ev.event_id = next_event_id++;
            ev.kind = kind;
            ev.anchor_link_idx = findLinkIdxForVertex(anchor_vtx);
            ev.anchor_vertex_idx = anchor_vtx;
            ev.exit_vertex_idx = exit_vtx;
            ev.anchor_route_m = anchor_m;
            ev.exit_route_m = exit_m;
            ev.anchor_location = tgt.location;
            ev.approach_heading_deg = computeApproachHeadingDeg(anchor_vtx);
            ev.maneuver = tgt.maneuver;
            ev.road_frc = tgt.road_frc;
            ev.lane_count = tgt.lane_count;
            ev.physical_lane_count = std::max(carried_phys, std::max(tgt.lane_count, tgt.physical_lane_count));
            ev.recommended_lane_mask = tgt.recommended_lane_mask;
            ev.lane_arrow_masks = tgt.lane_arrow_masks;
            ev.road_name = tgt.road_name;
            ev.signpost_text = std::move(carried_sp);
            ev.signpost_board_style = carried_sp_style;
            ev.static_image_key = std::move(carried_static);
            ev.real_image_day = std::move(carried_ri_day);
            ev.real_image_night = std::move(carried_ri_night);
            ev.has_pre_merge_cut_in = has_cut_in;
            ev.pre_merge_cut_in_location = cut_in_loc;
            ev.priority = priority;
            res.junction_events.push_back(std::move(ev));
        }
    }

    res.success = true;
    const auto t1 = std::chrono::steady_clock::now();
    res.compute_time_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
    return res;
}

} // namespace shiori
