// Qt together with Apple's layer in one process, which is what the shell will
// do: work on a libdispatch queue, a Mach message that wakes it, and the result
// back in Qt's event loop.
#include <QtCore>

#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include <mach/mach.h>

#include "../check.hpp"

int main(int argc, char **argv) {
	QCoreApplication app(argc, argv);
	const Qt::HANDLE main_thread = QThread::currentThreadId();
	QTimer::singleShot(30000, &app, [] {
		check::that(false, "everything answers within 30 seconds");
		QCoreApplication::exit(1);
	});

	const QString text = "nexit: Qt и CoreFoundation";
	CFStringRef string = CFStringCreateWithCharacters(nullptr, reinterpret_cast<const UniChar *>(text.utf16()), text.size());
	std::vector<UniChar> back(CFStringGetLength(string));
	CFStringGetCharacters(string, CFRangeMake(0, back.size()), back.data());
	check::that(QString::fromUtf16(reinterpret_cast<const char16_t *>(back.data()), back.size()) == text,
		"a QString goes through CFString and back");
	CFRelease(string);

	mach_port_t port = mach_reply_port();
	check::that(port != MACH_PORT_NULL, "a Mach port is made");
	dispatch_queue_t queue = dispatch_queue_create("org.nexit.test", DISPATCH_QUEUE_SERIAL);
	dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, port, 0, queue);
	if (!check::that(source != nullptr, "libdispatch watches it")) return 1;

	// A block copies the C++ objects it uses, and an application cannot be
	// copied: it gets a pointer. (clang 21 crashes here instead of saying so.)
	QCoreApplication *const qt = &app;
	dispatch_source_set_event_handler(source, ^{
		struct { mach_msg_header_t header; char room[256]; } message{};
		const auto status = mach_msg(&message.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof message, port, 1000, MACH_PORT_NULL);
		if (status != KERN_SUCCESS) return;
		const int id = message.header.msgh_id;
		const bool other_thread = QThread::currentThreadId() != main_thread;
		QMetaObject::invokeMethod(qt, [=] {
			check::that(id == 2027, "the queue receives the message (id {})", id);
			check::that(other_thread, "it does so outside Qt's main thread");
			check::that(QThread::currentThreadId() == main_thread, "the result arrives in Qt's event loop");
			QCoreApplication::exit(check::result());
		}, Qt::QueuedConnection);
	});
	dispatch_activate(source);

	QTimer::singleShot(0, &app, [&] {
		mach_msg_header_t message{};
		message.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MAKE_SEND_ONCE, 0);
		message.msgh_size = sizeof message;
		message.msgh_remote_port = port;
		message.msgh_id = 2027;
		const auto status = mach_msg(&message, MACH_SEND_MSG, sizeof message, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL);
		check::that(status == KERN_SUCCESS, "Qt sends it a Mach message");
	});
	return app.exec();
}
