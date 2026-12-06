// stubs.h: just enough of MAME's framework for its PowerVR2 header and renderer functions to compile on their own.
// Nothing here is MAME's code. The one piece with behaviour is rgbaint_t::bilinear_filter, written here to do what
// MAME's does (an 8-bit weight per axis, each step rounding down).
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <utility>
#include <vector>

typedef uint32_t offs_t;
typedef uint64_t u64;
typedef uint32_t u32;
typedef uint16_t u16;
typedef uint8_t u8;
#define ATTR_COLD
#define TIMER_CALLBACK_MEMBER(name) void name(int32_t param)
#define DECLARE_DEVICE_TYPE(a, b)
#define WORD_XOR_LE(a) (a)
#define BYTE_XOR_LE(a) (a)
#define LOGWARN(...) do { } while (0)
#define LOGTACMD(...) do { } while (0)
#define LOGTAFIFO(...) do { } while (0)
#define LOGTATILE(...) do { } while (0)
#define LOGPVRDMA(...) do { } while (0)
#define LOGIRQ(...) do { } while (0)

static inline float u2f(uint32_t v) { float f; memcpy(&f, &v, 4); return f; }

struct machine_config { };
struct address_map { };
struct address_space { };
struct screen_device { };
struct device_execute_interface { };
struct osd_work_queue;
struct osd_work_item;
typedef void *ioport_constructor;
struct feature { enum type { GRAPHICS = 1 }; };
typedef feature::type feature_type;

struct rectangle {
    int l = 0, r = 0, t = 0, b = 0;
    rectangle() { }
    rectangle(int minx, int maxx, int miny, int maxy) : l(minx), r(maxx), t(miny), b(maxy) { }
    void set(int minx, int maxx, int miny, int maxy) { l = minx; r = maxx; t = miny; b = maxy; }
    int left() const { return l; }
    int right() const { return r; }
    int top() const { return t; }
    int bottom() const { return b; }
};
struct bitmap_rgb32 {
    int w, h;
    std::vector<uint32_t> d;
    bitmap_rgb32(int width, int height) : w(width), h(height), d((size_t)width * height) { }
    uint32_t &pix(int y, int x) { return d[(size_t)y * w + x]; }
    void fill(uint32_t c, const rectangle &) { std::fill(d.begin(), d.end(), c); }
};
struct device_t {
    virtual ~device_t() { }
    virtual void device_start() { }
    virtual void device_reset() { }
    virtual void device_stop() { }
    virtual void device_pre_save() { }
    virtual void device_post_load() { }
    virtual ioport_constructor device_input_ports() const { return nullptr; }
    template <typename... A> void logerror(A &&...) { }
};
struct device_video_interface { };
struct emu_timer { template <typename... A> void adjust(A &&...) { } };
struct attotime { static attotime from_usec(int) { return attotime(); } };
struct devcb_write_line { int bind() { return 0; } };
struct devcb_write8 { int bind() { return 0; } };
template <typename T> struct required_device {
    template <typename U> void set_tag(U &&) { }
    T *operator->() { return nullptr; }
};
template <typename T> struct required_shared_ptr {
    T *p = nullptr;
    template <typename U> void set_tag(U &&) { }
    T &operator[](size_t i) { return p[i]; }
    size_t bytes() const { return 0; }
};
struct required_address_space { template <typename U> void set_tag(U &&, int) { } };
struct required_ioport { };

struct rgbaint_t {
    static uint32_t bilinear_filter(uint32_t rgb00, uint32_t rgb01, uint32_t rgb10, uint32_t rgb11, uint8_t u, uint8_t v)
    {
        auto lerp = [](uint32_t a, uint32_t b, uint32_t f) {    // per channel, in 0x00ff00ff pairs
            return (a + ((((b - a) * f) >> 8) & 0x00ff00ff)) & 0x00ff00ff;
        };
        const uint32_t m = 0x00ff00ff;
        const uint32_t rb0 = lerp(rgb00 & m, rgb01 & m, u), rb1 = lerp(rgb10 & m, rgb11 & m, u);
        const uint32_t ag0 = lerp((rgb00 >> 8) & m, (rgb01 >> 8) & m, u), ag1 = lerp((rgb10 >> 8) & m, (rgb11 >> 8) & m, u);
        return (lerp(ag0, ag1, v) << 8) | lerp(rb0, rb1, v);
    }
};
