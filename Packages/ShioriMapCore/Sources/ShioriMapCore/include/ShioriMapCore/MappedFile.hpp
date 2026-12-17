#pragma once
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <span>

namespace shiori {

// Cross-platform read-only zero-copy memory-mapped file (POSIX mmap on iOS/macOS, MapViewOfFile on Windows)
class MappedFile {
public:
    MappedFile() noexcept = default;
    ~MappedFile() noexcept { close(); }

    MappedFile(const MappedFile&) = delete;
    MappedFile& operator=(const MappedFile&) = delete;

    MappedFile(MappedFile&& other) noexcept;
    MappedFile& operator=(MappedFile&& other) noexcept;

    bool open(const std::filesystem::path& path);
    void close() noexcept;

    bool isOpen() const noexcept { return data_ != nullptr && size_ > 0; }
    const uint8_t* data() const noexcept { return data_; }
    size_t size() const noexcept { return size_; }

    std::span<const uint8_t> bytes() const noexcept {
        return {data_, size_};
    }

private:
    const uint8_t* data_ = nullptr;
    size_t size_ = 0;
#ifdef _WIN32
    void* file_handle_ = nullptr;
    void* mapping_handle_ = nullptr;
#else
    int fd_ = -1;
#endif
};

} // namespace shiori
