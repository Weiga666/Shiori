#include "ShioriMapCore/GeoProjection.hpp"
#include <algorithm>
#include <cmath>

namespace shiori {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kDegToRad = kPi / 180.0;
constexpr double kRadToDeg = 180.0 / kPi;

// GRS80 / WGS84 ellipsoid constants for Taiwan TWD97 TM2 (121E central meridian)
constexpr double kA = 6378137.0;
constexpr double kF = 1.0 / 298.257222101;
constexpr double kB = kA * (1.0 - kF);
constexpr double kE2 = (kA * kA - kB * kB) / (kA * kA);
constexpr double kEp2 = (kA * kA - kB * kB) / (kB * kB);
constexpr double kK0 = 0.9999;
constexpr double kDx = 250000.0;
constexpr double kLon0 = 121.0 * kDegToRad;
} // namespace

Twd97Coord GeoProjection::wgs84ToTwd97(double lon_deg, double lat_deg) noexcept {
    const double lat = lat_deg * kDegToRad;
    const double lon = lon_deg * kDegToRad;
    const double sin_lat = std::sin(lat);
    const double cos_lat = std::cos(lat);
    const double tan_lat = std::tan(lat);

    const double n = kA / std::sqrt(1.0 - kE2 * sin_lat * sin_lat);
    const double t = tan_lat * tan_lat;
    const double c = kEp2 * cos_lat * cos_lat;
    const double A = (lon - kLon0) * cos_lat;

    const double e4 = kE2 * kE2;
    const double e6 = e4 * kE2;
    const double M = kA * ((1.0 - kE2 / 4.0 - 3.0 * e4 / 64.0 - 5.0 * e6 / 256.0) * lat
                         - (3.0 * kE2 / 8.0 + 3.0 * e4 / 32.0 + 45.0 * e6 / 1024.0) * std::sin(2.0 * lat)
                         + (15.0 * e4 / 256.0 + 45.0 * e6 / 1024.0) * std::sin(4.0 * lat)
                         - (35.0 * e6 / 3072.0) * std::sin(6.0 * lat));

    const double A2 = A * A;
    const double A3 = A2 * A;
    const double A4 = A3 * A;
    const double A5 = A4 * A;
    const double A6 = A5 * A;

    const double x = kDx + kK0 * n * (A + (1.0 - t + c) * A3 / 6.0
                    + (5.0 - 18.0 * t + t * t + 72.0 * c - 58.0 * kEp2) * A5 / 120.0);
    const double y = kK0 * (M + n * tan_lat * (A2 / 2.0
                    + (5.0 - t + 9.0 * c + 4.0 * c * c) * A4 / 24.0
                    + (61.0 - 58.0 * t + t * t + 600.0 * c - 330.0 * kEp2) * A6 / 720.0));
    return {x, y};
}

Wgs84Coord GeoProjection::twd97ToWgs84(double x_m, double y_m) noexcept {
    const double x = x_m - kDx;
    const double M = y_m / kK0;

    const double e4 = kE2 * kE2;
    const double e6 = e4 * kE2;
    const double mu = M / (kA * (1.0 - kE2 / 4.0 - 3.0 * e4 / 64.0 - 5.0 * e6 / 256.0));
    const double e1 = (1.0 - std::sqrt(1.0 - kE2)) / (1.0 + std::sqrt(1.0 - kE2));
    const double e1_2 = e1 * e1;
    const double e1_3 = e1_2 * e1;
    const double e1_4 = e1_3 * e1;

    const double fp = mu
                    + (3.0 * e1 / 2.0 - 27.0 * e1_3 / 32.0) * std::sin(2.0 * mu)
                    + (21.0 * e1_2 / 16.0 - 55.0 * e1_4 / 32.0) * std::sin(4.0 * mu)
                    + (151.0 * e1_3 / 96.0) * std::sin(6.0 * mu)
                    + (1097.0 * e1_4 / 512.0) * std::sin(8.0 * mu);

    const double sin_fp = std::sin(fp);
    const double cos_fp = std::cos(fp);
    const double tan_fp = std::tan(fp);

    const double C1 = kEp2 * cos_fp * cos_fp;
    const double T1 = tan_fp * tan_fp;
    const double denom = 1.0 - kE2 * sin_fp * sin_fp;
    const double R1 = kA * (1.0 - kE2) / std::pow(denom, 1.5);
    const double N1 = kA / std::sqrt(denom);
    const double D = x / (N1 * kK0);
    const double D2 = D * D;
    const double D3 = D2 * D;
    const double D4 = D3 * D;
    const double D5 = D4 * D;
    const double D6 = D5 * D;

    const double lat = fp - (N1 * tan_fp / R1) * (D2 / 2.0
                      - (5.0 + 3.0 * T1 + 10.0 * C1 - 4.0 * C1 * C1 - 9.0 * kEp2) * D4 / 24.0
                      + (61.0 + 90.0 * T1 + 298.0 * C1 + 45.0 * T1 * T1 - 252.0 * kEp2 - 3.0 * C1 * C1) * D6 / 720.0);
    const double lon = kLon0 + (D - (1.0 + 2.0 * T1 + C1) * D3 / 6.0
                      + (5.0 - 2.0 * C1 + 28.0 * T1 - 3.0 * C1 * C1 + 8.0 * kEp2 + 24.0 * T1 * T1) * D5 / 120.0) / cos_fp;
    return {lon * kRadToDeg, lat * kRadToDeg};
}

Wgs84Coord GeoProjection::tileCornerToWgs84(int z, int tile_x, int tile_y) noexcept {
    const double n = std::ldexp(1.0, z);
    const double lon = static_cast<double>(tile_x) / n * 360.0 - 180.0;
    const double lat_rad = std::atan(std::sinh(kPi * (1.0 - 2.0 * static_cast<double>(tile_y) / n)));
    return {lon, lat_rad * kRadToDeg};
}

Twd97Box GeoProjection::webMercatorTileToTwd97Box(int z, int tile_x, int tile_y) noexcept {
    const Wgs84Coord nw = tileCornerToWgs84(z, tile_x, tile_y);
    const Wgs84Coord se = tileCornerToWgs84(z, tile_x + 1, tile_y + 1);
    const Wgs84Coord ne = {se.lon, nw.lat};
    const Wgs84Coord sw = {nw.lon, se.lat};
    const Twd97Coord c0 = wgs84ToTwd97(nw.lon, nw.lat);
    const Twd97Coord c1 = wgs84ToTwd97(ne.lon, ne.lat);
    const Twd97Coord c2 = wgs84ToTwd97(sw.lon, sw.lat);
    const Twd97Coord c3 = wgs84ToTwd97(se.lon, se.lat);
    return {
        std::min({c0.x, c1.x, c2.x, c3.x}),
        std::min({c0.y, c1.y, c2.y, c3.y}),
        std::max({c0.x, c1.x, c2.x, c3.x}),
        std::max({c0.y, c1.y, c2.y, c3.y})
    };
}

void GeoProjection::wgs84ToTileLocal(double lon_deg, double lat_deg, int z, int tile_x, int tile_y,
                                     uint32_t extent, int32_t& out_px, int32_t& out_py) noexcept {
    const double n = std::ldexp(1.0, z);
    const double fx = (lon_deg + 180.0) / 360.0 * n - static_cast<double>(tile_x);
    const double clamped_lat = std::clamp(lat_deg, -85.05112878, 85.05112878);
    const double lat_rad = clamped_lat * kDegToRad;
    const double fy = (1.0 - std::log(std::tan(lat_rad) + 1.0 / std::cos(lat_rad)) / kPi) * 0.5 * n - static_cast<double>(tile_y);
    out_px = static_cast<int32_t>(std::llround(fx * static_cast<double>(extent)));
    out_py = static_cast<int32_t>(std::llround(fy * static_cast<double>(extent)));
}

double GeoProjection::planarDistance(double x1, double y1, double x2, double y2) noexcept {
    return std::hypot(x2 - x1, y2 - y1);
}

double GeoProjection::planarBearingDeg(double x1, double y1, double x2, double y2) noexcept {
    const double dx = x2 - x1;
    const double dy = y2 - y1;
    double deg = std::atan2(dx, dy) * kRadToDeg;
    if (deg < 0.0) deg += 360.0;
    return deg;
}

} // namespace shiori
