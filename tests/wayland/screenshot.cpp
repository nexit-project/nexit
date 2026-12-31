// Takes a picture of the compositor's screen and checks colors in it:
//
//   screenshot <file.ppm> [<x>,<y>=<rrggbb>]...
//
// Without colors it only checks that the compositor offers what programs need.
#include <sys/mman.h>
#include <unistd.h>

#include <array>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <span>
#include <string>
#include <string_view>

#include <wayland-client.h>

#include "wlr-screencopy-unstable-v1-client-protocol.h"

#include "../check.hpp"

namespace {

struct State {
	std::map<std::string, uint32_t> globals;
	wl_shm *shm = nullptr;
	wl_output *output = nullptr;
	zwlr_screencopy_manager_v1 *manager = nullptr;

	uint32_t format = 0, width = 0, height = 0, stride = 0;
	bool described = false, ready = false, failed = false, upside_down = false;
};

State &state(void *data) { return *static_cast<State *>(data); }

const wl_registry_listener registry_listener{
	.global = [](void *data, wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
		State &s = state(data);
		s.globals[interface] = version;
		const std::string_view i = interface;
		if (i == wl_shm_interface.name)
			s.shm = static_cast<wl_shm *>(wl_registry_bind(registry, name, &wl_shm_interface, 1));
		else if (i == wl_output_interface.name && !s.output)
			s.output = static_cast<wl_output *>(wl_registry_bind(registry, name, &wl_output_interface, 1));
		else if (i == zwlr_screencopy_manager_v1_interface.name)
			s.manager = static_cast<zwlr_screencopy_manager_v1 *>(
				wl_registry_bind(registry, name, &zwlr_screencopy_manager_v1_interface, 3));
	},
	.global_remove = [](void *, wl_registry *, uint32_t) {},
};

const zwlr_screencopy_frame_v1_listener frame_listener{
	.buffer = [](void *data, zwlr_screencopy_frame_v1 *, uint32_t format, uint32_t width, uint32_t height, uint32_t stride) {
		State &s = state(data);
		s.format = format, s.width = width, s.height = height, s.stride = stride;
	},
	.flags = [](void *data, zwlr_screencopy_frame_v1 *, uint32_t flags) {
		state(data).upside_down = flags & ZWLR_SCREENCOPY_FRAME_V1_FLAGS_Y_INVERT;
	},
	.ready = [](void *data, zwlr_screencopy_frame_v1 *, uint32_t, uint32_t, uint32_t) { state(data).ready = true; },
	.failed = [](void *data, zwlr_screencopy_frame_v1 *) { state(data).failed = true; },
	.damage = [](void *, zwlr_screencopy_frame_v1 *, uint32_t, uint32_t, uint32_t, uint32_t) {},
	.linux_dmabuf = [](void *, zwlr_screencopy_frame_v1 *, uint32_t, uint32_t, uint32_t) {},
	.buffer_done = [](void *data, zwlr_screencopy_frame_v1 *) { state(data).described = true; },
};

} // namespace

int main(int argc, char **argv) {
	wl_display *display = wl_display_connect(nullptr);
	if (!check::that(display, "a program connects to the compositor")) return 1;
	State s;
	wl_registry *registry = wl_display_get_registry(display);
	wl_registry_add_listener(registry, &registry_listener, &s);
	wl_display_roundtrip(display);
	for (const char *name : {"wl_compositor", "wl_subcompositor", "wl_shm", "wl_output", "xdg_wm_base", "zwlr_screencopy_manager_v1"})
		check::that(s.globals.contains(name), "the compositor offers {}", name);
	if (argc < 2 || check::failures) return check::result();

	zwlr_screencopy_frame_v1 *frame = zwlr_screencopy_manager_v1_capture_output(s.manager, 0, s.output);
	zwlr_screencopy_frame_v1_add_listener(frame, &frame_listener, &s);
	while (!s.described && !s.failed && wl_display_dispatch(display) >= 0) {}
	if (!check::that(s.described && s.width && s.height, "the screen is {} by {}", s.width, s.height)) return 1;

	const size_t size = size_t{s.stride} * s.height;
	const int fd = memfd_create("screenshot", MFD_CLOEXEC);
	if (!check::that(fd >= 0 && ftruncate(fd, size) == 0, "memory is shared with the compositor")) return 1;
	void *memory = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	if (!check::that(memory != MAP_FAILED, "and mapped")) return 1;
	wl_shm_pool *pool = wl_shm_create_pool(s.shm, fd, size);
	wl_buffer *buffer = wl_shm_pool_create_buffer(pool, 0, s.width, s.height, s.stride, s.format);
	zwlr_screencopy_frame_v1_copy(frame, buffer);
	while (!s.ready && !s.failed && wl_display_dispatch(display) >= 0) {}
	if (!check::that(s.ready, "the picture is taken")) return 1;

	// Red is the lowest byte in the formats named BGR, the third in those named RGB.
	const bool bgr = s.format == WL_SHM_FORMAT_XBGR8888 || s.format == WL_SHM_FORMAT_ABGR8888;
	const bool rgb = s.format == WL_SHM_FORMAT_XRGB8888 || s.format == WL_SHM_FORMAT_ARGB8888;
	if (!check::that(bgr || rgb, "its format is known ({:#x})", s.format)) return 1;
	const std::span bytes(static_cast<const uint8_t *>(memory), size);
	const auto pixel = [&](uint32_t x, uint32_t y) {
		const uint8_t *p = &bytes[size_t{s.upside_down ? s.height - 1 - y : y} * s.stride + x * 4];
		return bgr ? std::array{p[0], p[1], p[2]} : std::array{p[2], p[1], p[0]};
	};

	std::ofstream file(argv[1], std::ios::binary);
	file << std::format("P6\n{} {}\n255\n", s.width, s.height);
	for (uint32_t y = 0; y < s.height; ++y)
		for (uint32_t x = 0; x < s.width; ++x) file.write(reinterpret_cast<const char *>(pixel(x, y).data()), 3);
	check::that(file.good(), "it is saved to {}", argv[1]);

	for (const char *wanted : std::span(argv, argc).subspan(2)) {
		uint32_t x, y;
		unsigned color;
		if (std::sscanf(wanted, "%u,%u=%x", &x, &y, &color) != 3 || x >= s.width || y >= s.height) {
			check::that(false, "'{}' is a point of the screen and a color", wanted);
			continue;
		}
		const auto got = pixel(x, y);
		bool close = true;
		for (int i = 0; i < 3; ++i) close &= std::abs(int(got[i]) - int(color >> (16 - 8 * i) & 255)) <= 2;
		check::that(close, "the color at {},{} is {:06x} (it is {:02x}{:02x}{:02x})", x, y, color, got[0], got[1], got[2]);
	}
	return check::result();
}
