#include "ShioriMapCore/SpackAssetReader.hpp"
#include <algorithm>
#include <cctype>
#include <cstring>

namespace shiori {

std::string SpackAssetReader::normalizeKey(std::string_view key) {
    // Strip directory prefix if any and strip common image extensions (.png, .webp, .jpg, .jpeg)
    size_t slash = key.find_last_of("/\\");
    if (slash != std::string_view::npos) key.remove_prefix(slash + 1);
    std::string out;
    out.reserve(key.size());
    for (unsigned char c : key) {
        out.push_back(static_cast<char>(std::tolower(c)));
    }
    for (const std::string_view ext : {".webp", ".png", ".jpeg", ".jpg"}) {
        if (out.size() > ext.size() && out.compare(out.size() - ext.size(), ext.size(), ext) == 0) {
            out.resize(out.size() - ext.size());
            break;
        }
    }
    return out;
}

uint64_t SpackAssetReader::hashNormalizedKey(std::string_view key) noexcept {
    // Strip path & extension inline without heap allocation
    size_t slash = key.find_last_of("/\\");
    if (slash != std::string_view::npos) key.remove_prefix(slash + 1);

    auto lowerEq = [](std::string_view a, std::string_view b) noexcept {
        if (a.size() != b.size()) return false;
        for (size_t i = 0; i < a.size(); ++i) {
            if (static_cast<char>(std::tolower(static_cast<unsigned char>(a[i]))) != b[i]) return false;
        }
        return true;
    };
    for (const std::string_view ext : {".webp", ".png", ".jpeg", ".jpg"}) {
        if (key.size() > ext.size() && lowerEq(key.substr(key.size() - ext.size()), ext)) {
            key.remove_suffix(ext.size());
            break;
        }
    }

    uint64_t h = 14695981039346656037ULL;
    for (unsigned char c : key) {
        h ^= static_cast<uint64_t>(static_cast<unsigned char>(std::tolower(c)));
        h *= 1099511628211ULL;
    }
    return h;
}

bool SpackAssetReader::open(const std::filesystem::path& spack_path) {
    close();
    if (!file_.open(spack_path) || file_.size() < sizeof(SpackHeader)) {
        close();
        return false;
    }
    std::memcpy(&header_, file_.data(), sizeof(SpackHeader));
    if (std::memcmp(header_.magic, kSpackMagic, 8) != 0 || header_.version != 1) {
        close();
        return false;
    }
    const uint64_t index_bytes = static_cast<uint64_t>(header_.entry_count) * sizeof(SpackIndexEntry);
    if (header_.index_offset + index_bytes > file_.size() ||
        header_.string_pool_offset > file_.size() ||
        header_.data_offset > file_.size() ||
        header_.data_offset < header_.string_pool_offset) {
        close();
        return false;
    }
    index_ = reinterpret_cast<const SpackIndexEntry*>(file_.data() + header_.index_offset);
    strings_ = reinterpret_cast<const char*>(file_.data() + header_.string_pool_offset);
    strings_size_ = static_cast<size_t>(header_.data_offset - header_.string_pool_offset);
    return true;
}

void SpackAssetReader::close() noexcept {
    index_ = nullptr;
    strings_ = nullptr;
    strings_size_ = 0;
    header_ = SpackHeader{};
    file_.close();
}

std::string SpackAssetReader::packTag() const {
    if (!file_.isOpen()) return {};
    size_t n = 0;
    while (n < sizeof(header_.pack_tag) && header_.pack_tag[n] != '\0') ++n;
    return std::string(header_.pack_tag, n);
}

std::span<const uint8_t> SpackAssetReader::getAsset(std::string_view key) const noexcept {
    if (!file_.isOpen() || !index_ || header_.entry_count == 0 || key.empty()) return {};
    const uint64_t target_h = hashNormalizedKey(key);
    const std::string norm = normalizeKey(key);

    // Binary search for lower bound of target_h
    uint32_t lo = 0, hi = header_.entry_count;
    while (lo < hi) {
        const uint32_t mid = lo + ((hi - lo) >> 1);
        if (index_[mid].key_hash < target_h) lo = mid + 1;
        else hi = mid;
    }
    for (uint32_t i = lo; i < header_.entry_count && index_[i].key_hash == target_h; ++i) {
        const auto& e = index_[i];
        if (e.key_offset + e.key_length <= strings_size_ &&
            e.key_length == norm.size() &&
            std::memcmp(strings_ + e.key_offset, norm.data(), norm.size()) == 0) {
            const uint64_t abs_off = header_.data_offset + e.data_offset;
            if (abs_off + e.data_size <= file_.size()) {
                return {file_.data() + abs_off, e.data_size};
            }
        }
    }
    return {};
}

bool SpackAssetReader::hasAsset(std::string_view key) const noexcept {
    return !getAsset(key).empty();
}

} // namespace shiori
