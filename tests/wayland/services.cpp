// A Wayland program that waits for the compositor and for Apple's notifyd with
// the same libdispatch queue: kqueue brings both the socket and the Mach port.
#include <unistd.h>

#include <cstdlib>
#include <string>

#include <dispatch/dispatch.h>
#include <notify.h>
#include <wayland-client.h>

#include "../check.hpp"

namespace {
int answers = 0;
int token = -1;
wl_display *display;
std::string name;

void ask() {
	static const wl_callback_listener listener{.done = [](void *, wl_callback *callback, uint32_t) {
		wl_callback_destroy(callback);
		++answers;
		if (answers == 1) {
			check::that(true, "the compositor answers through libdispatch");
			check::that(notify_post(name.c_str()) == NOTIFY_STATUS_OK, "notifyd takes a message");
		} else {
			check::that(true, "the compositor answers after notifyd's message");
			notify_cancel(token);
			std::exit(check::result());
		}
	}};
	wl_callback_add_listener(wl_display_sync(display), &listener, nullptr);
	wl_display_flush(display);
}
} // namespace

int main() {
	display = wl_display_connect(nullptr);
	if (!check::that(display, "a program connects to the compositor")) return 1;
	name = "org.nexit.test.wayland." + std::to_string(getpid());

	dispatch_source_t socket = dispatch_source_create(
		DISPATCH_SOURCE_TYPE_READ, wl_display_get_fd(display), 0, dispatch_get_main_queue());
	dispatch_source_set_event_handler(socket, ^{
		if (wl_display_dispatch(display) < 0) check::that(false, "the connection stays"), std::exit(1);
	});
	dispatch_resume(socket);

	const uint32_t status = notify_register_dispatch(name.c_str(), &token, dispatch_get_main_queue(), ^(int) {
		check::that(answers == 1, "the message of notifyd arrives");
		ask();
	});
	if (!check::that(status == NOTIFY_STATUS_OK, "notifyd registers the program (status {})", status)) return 1;

	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		check::that(false, "everything arrives within 30 seconds ({} answers of the compositor)", answers);
		std::exit(1);
	});
	ask();
	dispatch_main();
}
