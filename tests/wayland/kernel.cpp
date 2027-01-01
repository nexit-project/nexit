// What libwayland needs of the kernel, between two processes: waiting for
// timers and signals, who is at the other end of the socket, memory that both
// see, and that the compositor survives a program that misbehaves or dies.
//
// The program is the compositor's side; it starts itself as the other side.
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

#include <chrono>
#include <csignal>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <string>
#include <string_view>

#include <wayland-client.h>
#include <wayland-server-core.h>

#include "../check.hpp"

namespace {

constexpr int side = 32, stride = side * 4, size = stride * side;
constexpr uint32_t color = 0xff336699;

// The program: shares memory, says "r", does what it is told, says "d" and reads on.
int program() {
	wl_display *display = wl_display_connect(nullptr);
	if (!display) return 1;
	wl_shm *shm = nullptr;
	const wl_registry_listener listener{
		.global = [](void *data, wl_registry *registry, uint32_t name, const char *interface, uint32_t) {
			if (std::string_view(interface) == wl_shm_interface.name)
				*static_cast<wl_shm **>(data) =
					static_cast<wl_shm *>(wl_registry_bind(registry, name, &wl_shm_interface, 1));
		},
		.global_remove = [](void *, wl_registry *, uint32_t) {},
	};
	wl_registry_add_listener(wl_display_get_registry(display), &listener, &shm);
	wl_display_roundtrip(display);
	const int fd = memfd_create("shared", MFD_CLOEXEC);
	if (!shm || fd < 0 || ftruncate(fd, size) != 0) return 1;
	void *memory = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	if (memory == MAP_FAILED) return 1;
	for (int i = 0; i < size / 4; ++i) static_cast<uint32_t *>(memory)[i] = color;
	wl_shm_pool *pool = wl_shm_create_pool(shm, fd, size);
	wl_shm_pool_create_buffer(pool, 0, side, side, stride, WL_SHM_FORMAT_ARGB8888);
	wl_display_roundtrip(display);
	if (write(STDOUT_FILENO, "r", 1) != 1) return 1;
	char order;
	if (read(STDIN_FILENO, &order, 1) != 1) return 0;
	if (ftruncate(fd, 0) != 0) return 1;
	if (write(STDOUT_FILENO, "d", 1) != 1) return 1;
	// The compositor answers with an error, which ends the connection.
	while (wl_display_dispatch(display) >= 0) {}
	return 0;
}

// The compositor's side.
struct Compositor {
	wl_display *display = wl_display_create();
	wl_event_loop *loop = wl_display_get_event_loop(display);
	wl_client *client = nullptr;
	bool client_gone = false;
	wl_listener created{}, destroyed{};

	// Handles events until the condition holds, for at most some seconds.
	bool until(auto condition, int seconds = 20) {
		const auto end = std::chrono::steady_clock::now() + std::chrono::seconds(seconds);
		while (!condition()) {
			if (std::chrono::steady_clock::now() > end) return false;
			wl_display_flush_clients(display);
			if (wl_event_loop_dispatch(loop, 100) < 0) return false;
		}
		return true;
	}
};
Compositor *compositor;

struct Program {
	pid_t pid = -1;
	int orders = -1, answers = -1;
	char answer = 0;
	wl_event_source *source = nullptr;

	explicit Program(const char *self) {
		int in[2], out[2];
		if (pipe(in) != 0 || pipe(out) != 0) return;
		pid = fork();
		if (pid == 0) {
			dup2(in[0], STDIN_FILENO), dup2(out[1], STDOUT_FILENO);
			for (int fd : {in[0], in[1], out[0], out[1]}) close(fd);
			execl(self, self, "program", nullptr);
			_exit(127);
		}
		close(in[0]), close(out[1]);
		orders = in[1], answers = out[0];
		source = wl_event_loop_add_fd(compositor->loop, answers, WL_EVENT_READABLE, [](int fd, uint32_t, void *data) {
			auto *p = static_cast<Program *>(data);
			if (read(fd, &p->answer, 1) != 1) p->answer = 'x', wl_event_source_fd_update(p->source, 0);
			return 0;
		}, this);
	}
	~Program() {
		wl_event_source_remove(source);
		close(orders), close(answers);
		if (pid > 0) kill(pid, SIGKILL), waitpid(pid, nullptr, 0);
	}
};

wl_shm_buffer *buffer_of(wl_client *client) {
	wl_shm_buffer *found = nullptr;
	wl_client_for_each_resource(client, [](wl_resource *resource, void *data) {
		if (std::string_view(wl_resource_get_class(resource)) != "wl_buffer") return WL_ITERATOR_CONTINUE;
		*static_cast<wl_shm_buffer **>(data) = wl_shm_buffer_get(resource);
		return WL_ITERATOR_STOP;
	}, &found);
	return found;
}

} // namespace

int main(int argc, char **argv) {
	if (argc > 1) return program();

	char directory[] = "/tmp/nexit-wayland.XXXXXX";
	if (!mkdtemp(directory)) return 1;
	setenv("XDG_RUNTIME_DIR", directory, 1);
	Compositor c;
	compositor = &c;
	if (!check::that(c.display && wl_display_init_shm(c.display) == 0, "an event loop (epoll over kqueue)")) return 1;

	bool fired = false;
	const auto start = std::chrono::steady_clock::now();
	const auto set = [](auto, void *data) { return *static_cast<bool *>(data) = true, 0; };
	wl_event_source *timer = wl_event_loop_add_timer(c.loop, [](void *data) { return *static_cast<bool *>(data) = true, 0; }, &fired);
	wl_event_source_timer_update(timer, 200);
	c.until([&] { return fired; });
	const auto took = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - start).count();
	check::that(fired && took >= 199, "a timer of 200 ms comes, and not early (after {} ms)", took);
	wl_event_source_remove(timer);

	fired = false;
	wl_event_source *signal = wl_event_loop_add_signal(c.loop, SIGUSR1, set, &fired);
	kill(getpid(), SIGUSR1);
	check::that(c.until([&] { return fired; }), "a signal comes as an event");
	wl_event_source_remove(signal);

	const char *socket = wl_display_add_socket_auto(c.display);
	if (!check::that(socket, "a socket for programs")) return 1;
	setenv("WAYLAND_DISPLAY", socket, 1);
	c.destroyed.notify = [](wl_listener *, void *) { compositor->client_gone = true, compositor->client = nullptr; };
	c.created.notify = [](wl_listener *, void *data) {
		compositor->client = static_cast<wl_client *>(data), compositor->client_gone = false;
		wl_client_add_destroy_listener(compositor->client, &compositor->destroyed);
	};
	wl_display_add_client_created_listener(c.display, &c.created);

	{
		Program p(argv[0]);
		if (!check::that(c.until([&] { return p.answer; }) && p.answer == 'r' && c.client, "a program connects and shares memory")) return 1;
		pid_t pid = 0;
		uid_t uid = -1;
		wl_client_get_credentials(c.client, &pid, &uid, nullptr);
		check::that(pid == p.pid, "the kernel tells which process it is ({}, it is {})", p.pid, pid);
		check::that(uid == geteuid(), "and whose it is");

		wl_shm_buffer *buffer = buffer_of(c.client);
		if (!check::that(buffer, "its picture arrives")) return 1;
		wl_shm_buffer_begin_access(buffer);
		const auto *pixels = static_cast<const uint32_t *>(wl_shm_buffer_get_data(buffer));
		check::that(pixels[0] == color && pixels[side * side - 1] == color, "and has the right colors");
		wl_shm_buffer_end_access(buffer);

		// A program may take the memory away while the compositor draws from it.
		p.answer = 0;
		check::that(write(p.orders, "t", 1) == 1 && c.until([&] { return p.answer; }) && p.answer == 'd', "the program takes its memory away");
		wl_shm_buffer_begin_access(buffer);
		const uint32_t gone = static_cast<const volatile uint32_t *>(wl_shm_buffer_get_data(buffer))[0];
		wl_shm_buffer_end_access(buffer);
		check::that(gone == 0, "the compositor survives that (SIGBUS)");
		check::that(c.until([&] { return c.client_gone; }), "and throws the program out");
	}
	{
		Program p(argv[0]);
		if (!check::that(c.until([&] { return p.answer; }) && p.answer == 'r' && c.client, "another program connects")) return 1;
		kill(p.pid, SIGKILL);
		check::that(c.until([&] { return c.client_gone; }), "the compositor learns that it was killed");
	}
	wl_display_destroy(c.display);
	check::that(rmdir(directory) == 0, "nothing is left of the socket");
	return check::result();
}
