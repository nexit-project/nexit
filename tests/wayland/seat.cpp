// Asks seatd for the seat and for an input device, as the compositor does:
//
//   seat /dev/input/event0
#include <sys/stat.h>
#include <unistd.h>

#include <cerrno>
#include <chrono>
#include <cstring>

extern "C" { // the header does not say so itself
#include <libseat.h>
}

#include "../check.hpp"

int main(int argc, char **argv) {
	if (argc != 2) return 2;
	bool enabled = false;
	const libseat_seat_listener listener{
		.enable_seat = [](libseat *, void *data) { *static_cast<bool *>(data) = true; },
		.disable_seat = [](libseat *seat, void *) { libseat_disable_seat(seat); },
	};
	libseat *seat = libseat_open_seat(&listener, &enabled);
	if (!check::that(seat, "seatd answers ({})", seat ? "connected" : std::strerror(errno))) return 1;
	const auto end = std::chrono::steady_clock::now() + std::chrono::seconds(10);
	while (!enabled && std::chrono::steady_clock::now() < end && libseat_dispatch(seat, 200) >= 0) {}
	check::that(enabled, "it gives the seat '{}'", libseat_seat_name(seat));

	int fd = -1;
	const int device = libseat_open_device(seat, argv[1], &fd);
	check::that(device >= 0 && fd >= 0, "it opens {} for us ({})", argv[1], device >= 0 ? "ok" : std::strerror(errno));
	struct stat info {};
	check::that(fd >= 0 && fstat(fd, &info) == 0 && S_ISCHR(info.st_mode), "what it passed is a device");
	if (device >= 0) libseat_close_device(seat, device), close(fd);
	errno = 0;
	check::that(libseat_open_device(seat, "/etc/master.passwd", &fd) < 0, "it refuses what is not a device of the seat");
	check::that(libseat_close_seat(seat) == 0, "the seat is given back");
	return check::result();
}
