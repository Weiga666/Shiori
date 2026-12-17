#pragma once
#include "ShioriMapCore/MappedFile.hpp"
#include <cstdint>
#include <filesystem>
#include <span>
#include <string>
#include <string_view>

namespace shiori {

inline constexpr char kSpackMagic[8] = {'S', 'P', 'A', 'C', 'K', '0', '0', '1'};

struct SpackHeader {
    char magic[8]{};
    uint32_t version = 1;
    uint32_t entry_count = 0;
    uint64_t index_offset = 0;
    uint64_t string_pool_offset = 0;
    uint64_t data_offset = 0;
    char pack_tag[24]{};
};
static_assert(sizeof(SpackHeader) == 64);

struct SpackIndexEntry {
    uint64_t key_hash = 0;
    uint32_t key_offset = 0;
    uint32_t key_length = 0;
    uint64_t data_offset = 0;
    uint32_t data_size = 0;
    uint8_t format = 1; // 1=WebP, 2=PNG, 3=JPEG
    uint8_t pad[3]{};
};
static_assert(sizeof(SpackIndexEntry) == 32);

// Zero-copy mmap reader for Shiori junction asset bundles (.spack) storing WebP/PNG images.
// Supports partial/incremental packs: missing keys return empty span so UI triggers tactical top-down fallback.
class SpackAssetReader {
public:
    bool open(const std::filesystem::path& spack_path);
    void close() noexcept;

    bool isOpen() const noexcept { return file_.isOpen(); }
    uint32_t count() const noexcept { return header_.entry_count; }
    std::string packTag() const;

    // Lookup image bytes by case-insensitive asset key (with or without .png/.webp suffix)
    std::span<const uint8_t> getAsset(std::string_view key) const noexcept;
    bool hasAsset(std::string_view key) const noexcept;

    static uint64_t hashNormalizedKey(std::string_view key) noexcept;
    static std::string normalizeKey(std::string_view key);

private:
    MappedFile file_;
    SpackHeader header_{};
    const SpackIndexEntry* index_ = nullptr;
    const char* strings_ = nullptr;
    size_t strings_size_ = 0;
};

} // namespace shiori
