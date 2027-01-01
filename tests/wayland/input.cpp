// The way of a key from the kernel to the compositor: a keyboard and a mouse
// made with uinput come through evdev, libudev and libinput, as real ones do.
// Also when they are plugged in and pulled out while the compositor runs.
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <unistd.h>

#include <cerrno>
#include <chrono>
#include <cstring>
#include <functional>
#include <string>

#include <libevdev/libevdev-uinput.h>
#include <libevdev/libevdev.h>
#include <libinput.h>
#include <libudev.h>

#include "../check.hpp"

namespace {

// A device that the kernel shows like any other, until this object ends.
class Device {
public:
	Device(const char *name, bool mouse) {
		libevdev *wanted = libevdev_new();
		libevdev_set_name(wanted, name);
		libevdev_set_id_bustype(wanted, BUS_USB);
		libevdev_set_id_vendor(wanted, 0x6e78);
		libevdev_set_id_product(wanted, mouse ? 2 : 1);
		if (mouse) {
			for (int code : {REL_X, REL_Y}) libevdev_enable_event_code(wanted, EV_REL, code, nullptr);
			for (int code : {BTN_LEFT, BTN_RIGHT}) libevdev_enable_event_code(wanted, EV_KEY, code, nullptr);
		} else {
			for (int code = KEY_ESC; code <= KEY_F10; ++code) libevdev_enable_event_code(wanted, EV_KEY, code, nullptr);
		}
		const int error = libevdev_uinput_create_from_device(wanted, LIBEVDEV_UINPUT_OPEN_MANAGED, &device_);
		libevdev_free(wanted);
		const char *node = error ? nullptr : libevdev_uinput_get_devnode(device_);
		check::that(!error, "the kernel makes '{}' ({})", name, error ? std::strerror(-error) : node ? node : "no name");
		if (error) device_ = nullptr;
	}
	~Device() { if (device_) libevdev_uinput_destroy(device_); }
	Device(const Device &) = delete;
	void send(unsigned type, unsigned code, int value) {
		if (!device_) return;
		libevdev_uinput_write_event(device_, type, code, value);
		libevdev_uinput_write_event(device_, EV_SYN, SYN_REPORT, 0);
	}

private:
	libevdev_uinput *device_ = nullptr;
};

const libinput_interface files{
	.open_restricted = [](const char *path, int flags, void *) {
		const int fd = open(path, flags);
		return fd < 0 ? -errno : fd;
	},
	.close_restricted = [](int fd, void *) { close(fd); },
};

// Reads events until one is what is looked for.
bool wait_for(libinput *input, const std::function<bool(libinput_event *)> &wanted, int seconds = 15) {
	const auto end = std::chrono::steady_clock::now() + std::chrono::seconds(seconds);
	while (std::chrono::steady_clock::now() < end) {
		libinput_dispatch(input);
		while (libinput_event *event = libinput_get_event(input)) {
			const bool found = wanted(event);
			libinput_event_destroy(event);
			if (found) return true;
		}
		pollfd fd{libinput_get_fd(input), POLLIN, 0};
		poll(&fd, 1, 200);
	}
	return false;
}

auto device_event(libinput_event_type type, std::string name) {
	return [=](libinput_event *event) {
		return libinput_event_get_type(event) == type &&
			name == libinput_device_get_name(libinput_event_get_device(event));
	};
}

} // namespace

int main() {
	Device keyboard("nexit test keyboard", false), mouse("nexit test mouse", true);
	if (check::failures) return 1;

	udev *names = udev_new();
	libinput *input = libinput_udev_create_context(&files, nullptr, names);
	if (!check::that(input && libinput_udev_assign_seat(input, "seat0") == 0, "libinput opens the seat")) return 1;

	int others = 0;
	bool has_keyboard = false, has_mouse = false;
	wait_for(input, [&](libinput_event *event) {
		if (libinput_event_get_type(event) != LIBINPUT_EVENT_DEVICE_ADDED) return false;
		libinput_device *device = libinput_event_get_device(event);
		const std::string name = libinput_device_get_name(device);
		std::printf("# %s: %s\n", libinput_device_get_sysname(device), name.c_str());
		if (name == "nexit test keyboard") has_keyboard = libinput_device_has_capability(device, LIBINPUT_DEVICE_CAP_KEYBOARD);
		else if (name == "nexit test mouse") has_mouse = libinput_device_has_capability(device, LIBINPUT_DEVICE_CAP_POINTER);
		else ++others;
		return has_keyboard && has_mouse && others > 0;
	});
	check::that(has_keyboard, "the keyboard is found, as a keyboard");
	check::that(has_mouse, "the mouse is found, as a mouse");
	check::that(others > 0, "the machine's own devices are found too");

	for (const int pressed : {1, 0}) {
		keyboard.send(EV_KEY, KEY_N, pressed);
		check::that(wait_for(input, [&](libinput_event *event) {
			if (libinput_event_get_type(event) != LIBINPUT_EVENT_KEYBOARD_KEY) return false;
			libinput_event_keyboard *key = libinput_event_get_keyboard_event(event);
			return libinput_event_keyboard_get_key(key) == KEY_N && libinput_event_keyboard_get_key_state(key) ==
				(pressed ? LIBINPUT_KEY_STATE_PRESSED : LIBINPUT_KEY_STATE_RELEASED);
		}), "a key that is {} arrives", pressed ? "pressed" : "let go");
	}
	mouse.send(EV_REL, REL_X, 10);
	check::that(wait_for(input, [](libinput_event *event) {
		return libinput_event_get_type(event) == LIBINPUT_EVENT_POINTER_MOTION &&
			libinput_event_pointer_get_dx_unaccelerated(libinput_event_get_pointer_event(event)) > 0;
	}), "a movement of the mouse arrives");

	// In FreeBSD devd tells libudev about these, in nexit deviced (nexit-core/services).
	{
		Device late("nexit test late keyboard", false);
		check::that(wait_for(input, device_event(LIBINPUT_EVENT_DEVICE_ADDED, "nexit test late keyboard")),
			"a keyboard plugged in later is found");
	}
	check::that(wait_for(input, device_event(LIBINPUT_EVENT_DEVICE_REMOVED, "nexit test late keyboard")), "and is gone when it is pulled out");

	libinput_unref(input);
	udev_unref(names);
	return check::result();
}
