#include "builder_common.hpp"
#include <array>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

namespace {

// Zero-dependency FIPS 180-4 SHA-256 implementation for manifest integrity verification
class Sha256 {
public:
    Sha256() { reset(); }

    void reset() {
        h_ = {0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
              0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u};
        total_len_ = 0;
        buf_len_ = 0;
    }

    void update(const uint8_t* data, size_t len) {
        total_len_ += len;
        size_t i = 0;
        if (buf_len_ > 0) {
            while (i < len && buf_len_ < 64) buf_[buf_len_++] = data[i++];
            if (buf_len_ == 64) { transform(buf_); buf_len_ = 0; }
        }
        while (i + 64 <= len) { transform(data + i); i += 64; }
        while (i < len) buf_[buf_len_++] = data[i++];
    }

    std::string hexDigest() {
        const uint64_t total_bits = total_len_ * 8ULL;
        buf_[buf_len_++] = 0x80u;
        if (buf_len_ > 56) {
            while (buf_len_ < 64) buf_[buf_len_++] = 0;
            transform(buf_);
            buf_len_ = 0;
        }
        while (buf_len_ < 56) buf_[buf_len_++] = 0;
        for (int i = 7; i >= 0; --i) {
            buf_[buf_len_++] = static_cast<uint8_t>((total_bits >> (i * 8)) & 0xFFu);
        }
        transform(buf_);
        static const char kHex[] = "0123456789abcdef";
        std::string out(64, '0');
        for (int i = 0; i < 8; ++i) {
            for (int j = 0; j < 8; ++j) {
                out[static_cast<size_t>(i * 8 + j)] = kHex[(h_[static_cast<size_t>(i)] >> ((7 - j) * 4)) & 0xFu];
            }
        }
        return out;
    }

private:
    static inline uint32_t rotr(uint32_t x, uint32_t n) noexcept { return (x >> n) | (x << (32 - n)); }

    void transform(const uint8_t block[64]) {
        static constexpr uint32_t K[64] = {
            0x428a2f98u,0x71374491u,0xb5c0fbcfu,0xe9b5dba5u,0x3956c25bu,0x59f111f1u,0x923f82a4u,0xab1c5ed5u,
            0xd807aa98u,0x12835b01u,0x243185beu,0x550c7dc3u,0x72be5d74u,0x80deb1feu,0x9bdc06a7u,0xc19bf174u,
            0xe49b69c1u,0xefbe4786u,0x0fc19dc6u,0x240ca1ccu,0x2de92c6fu,0x4a7484aau,0x5cb0a9dcu,0x76f988dau,
            0x983e5152u,0xa831c66du,0xb00327c8u,0xbf597fc7u,0xc6e00bf3u,0xd5a79147u,0x06ca6351u,0x14292967u,
            0x27b70a85u,0x2e1b2138u,0x4d2c6dfcu,0x53380d13u,0x650a7354u,0x766a0abbu,0x81c2c92eu,0x92722c85u,
            0xa2bfe8a1u,0xa81a664bu,0xc24b8b70u,0xc76c51a3u,0xd192e819u,0xd6990624u,0xf40e3585u,0x106aa070u,
            0x19a4c116u,0x1e376c08u,0x2748774cu,0x34b0bcb5u,0x391c0cb3u,0x4ed8aa4au,0x5b9cca4fu,0x682e6ff3u,
            0x748f82eeu,0x78a5636fu,0x84c87814u,0x8cc70208u,0x90befffau,0xa4506cebu,0xbef9a3f7u,0xc67178f2u
        };
        uint32_t w[64];
        for (int i = 0; i < 16; ++i) {
            w[i] = (static_cast<uint32_t>(block[i * 4]) << 24) |
                   (static_cast<uint32_t>(block[i * 4 + 1]) << 16) |
                   (static_cast<uint32_t>(block[i * 4 + 2]) << 8) |
                   static_cast<uint32_t>(block[i * 4 + 3]);
        }
        for (int i = 16; i < 64; ++i) {
            const uint32_t s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
            const uint32_t s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }
        uint32_t a = h_[0], b = h_[1], c = h_[2], d = h_[3];
        uint32_t e = h_[4], f = h_[5], g = h_[6], h = h_[7];
        for (int i = 0; i < 64; ++i) {
            const uint32_t S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
            const uint32_t ch = (e & f) ^ ((~e) & g);
            const uint32_t t1 = h + S1 + ch + K[i] + w[i];
            const uint32_t S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
            const uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            const uint32_t t2 = S0 + maj;
            h = g; g = f; f = e; e = d + t1;
            d = c; c = b; b = a; a = t1 + t2;
        }
        h_[0] += a; h_[1] += b; h_[2] += c; h_[3] += d;
        h_[4] += e; h_[5] += f; h_[6] += g; h_[7] += h;
    }

    std::array<uint32_t, 8> h_{};
    uint64_t total_len_ = 0;
    uint8_t buf_[64]{};
    size_t buf_len_ = 0;
};

std::string sha256File(const std::filesystem::path& p) {
    std::ifstream ifs(p, std::ios::binary);
    if (!ifs) return "";
    Sha256 sha;
    std::vector<uint8_t> buf(1024 * 1024);
    while (ifs) {
        ifs.read(reinterpret_cast<char*>(buf.data()), static_cast<std::streamsize>(buf.size()));
        const auto got = ifs.gcount();
        if (got > 0) sha.update(buf.data(), static_cast<size_t>(got));
    }
    return sha.hexDigest();
}

std::string iso8601UtcNow() {
    const std::time_t now = std::time(nullptr);
    std::tm gmt{};
#ifdef _WIN32
    gmtime_s(&gmt, &now);
#else
    gmtime_r(&now, &gmt);
#endif
    char buf[32];
    std::strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", &gmt);
    return buf;
}

} // namespace

int main(int argc, char** argv) {
    if (argc < 3) {
        std::fprintf(stderr,
            "Usage: shiori_map_builder <ShioriMaster.gpkg> <output_dir> "
            "[--version 2026.12.17] [--only snet,search,alerts,pmtiles]\n");
        return 1;
    }

    const std::filesystem::path master_path = argv[1];
    const std::filesystem::path out_dir = argv[2];
    std::string pack_version = "2026.12.17-initial";
    bool do_snet = true, do_search = true, do_alerts = true, do_pmtiles = true;

    for (int i = 3; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "--version" && i + 1 < argc) {
            pack_version = argv[++i];
        } else if (arg == "--only" && i + 1 < argc) {
            const std::string only = argv[++i];
            do_snet = (only.find("snet") != std::string::npos);
            do_search = (only.find("search") != std::string::npos || only.find("sqlite") != std::string::npos);
            do_alerts = (only.find("alerts") != std::string::npos || only.find("sqlite") != std::string::npos);
            do_pmtiles = (only.find("pmtiles") != std::string::npos);
        }
    }

    std::error_code ec;
    std::filesystem::create_directories(out_dir, ec);

    sqlite3* db = nullptr;
    if (sqlite3_open_v2(master_path.string().c_str(), &db, SQLITE_OPEN_READONLY, nullptr) != SQLITE_OK) {
        std::fprintf(stderr, "[ShioriMapBuilder] Cannot open %s: %s\n",
                     master_path.string().c_str(), db ? sqlite3_errmsg(db) : "OOM");
        return 2;
    }
    sqlite3_exec(db, "PRAGMA mmap_size = 2147483648; PRAGMA cache_size = -131072; PRAGMA temp_store = MEMORY;",
                 nullptr, nullptr, nullptr);

    shiori_builder::BuildStats stats{};
    stats.network_epoch = pack_version;
    const auto t_start = std::chrono::steady_clock::now();

    if (do_snet) {
        if (!shiori_builder::buildRoutingSnet(db, out_dir / "routing.snet", stats)) {
            sqlite3_close(db);
            return 3;
        }
    }
    if (do_search || do_alerts) {
        if (!shiori_builder::buildSearchAndAlertsSqlite(db, out_dir / "search.sqlite", out_dir / "alerts.sqlite",
                                                        do_search, do_alerts, stats)) {
            sqlite3_close(db);
            return 4;
        }
    }
    if (do_pmtiles) {
        if (!shiori_builder::buildBasemapPMTiles(db, out_dir / "basemap.pmtiles", stats)) {
            sqlite3_close(db);
            return 5;
        }
    }

    sqlite3_close(db);

    // Compute SHA-256 checksums for all present pack modules and write manifest.json
    const std::vector<std::string> module_names = {
        "basemap.pmtiles", "routing.snet", "search.sqlite", "alerts.sqlite", "junctions.spack"
    };
    std::ostringstream js;
    js << "{\n"
       << "  \"format_version\": 2,\n"
       << "  \"pack_version\": \"" << pack_version << "\",\n"
       << "  \"network_epoch\": \"" << stats.network_epoch << "\",\n"
       << "  \"built_at\": \"" << iso8601UtcNow() << "\",\n"
       << "  \"region\": \"TW\",\n"
       << "  \"bbox\": [118.0, 21.8, 122.2, 26.4],\n"
       << "  \"stats\": {\n"
       << "    \"nodes\": " << stats.nodes << ",\n"
       << "    \"links\": " << stats.links << ",\n"
       << "    \"doorplates\": " << stats.doorplates << ",\n"
       << "    \"pois\": " << stats.pois << ",\n"
       << "    \"cameras\": " << stats.cameras << ",\n"
       << "    \"cctv\": " << stats.cctv << ",\n"
       << "    \"tiles\": " << stats.tiles << "\n"
       << "  },\n"
       << "  \"files\": {\n";

    bool first_file = true;
    for (const auto& fname : module_names) {
        const auto fp = out_dir / fname;
        if (!std::filesystem::exists(fp)) continue;
        const uint64_t fsz = std::filesystem::file_size(fp);
        const std::string sha = sha256File(fp);
        if (!first_file) js << ",\n";
        first_file = false;
        js << "    \"" << fname << "\": { \"size\": " << fsz << ", \"sha256\": \"" << sha << "\" }";
    }
    js << "\n  }\n}\n";

    {
        std::ofstream mfs(out_dir / "manifest.json", std::ios::binary | std::ios::trunc);
        mfs << js.str();
    }

    const double elapsed = std::chrono::duration<double>(std::chrono::steady_clock::now() - t_start).count();
    std::printf("[ShioriMapBuilder] Completed release pack '%s' in %.2fs -> %s\n",
                pack_version.c_str(), elapsed, out_dir.string().c_str());
    return 0;
}
