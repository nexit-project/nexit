// Qt Core and Network on nexit: the event loop, threads, processes, files and
// sockets, each of which stands on the kernel.
#include <QtCore>
#include <QtNetwork>

#include "../check.hpp"

using namespace std::chrono_literals;

// Runs the event loop until `done` holds, for at most `limit`.
static bool wait_until(auto done, std::chrono::milliseconds limit = 20s) {
	QDeadlineTimer deadline(limit);
	while (!done() && !deadline.hasExpired())
		QCoreApplication::processEvents(QEventLoop::AllEvents | QEventLoop::WaitForMoreEvents, 50);
	return done();
}

int main(int argc, char **argv) {
	QCoreApplication app(argc, argv);
	check::that(true, "Qt {} on {} {}", qVersion(), QSysInfo::kernelType().toStdString(),
		QSysInfo::kernelVersion().toStdString());

	// Qt looks for its plugins and for QML where it was told when it was compiled.
	for (const auto &[what, path, expected] : {
			std::tuple{"plugins", QLibraryInfo::PluginsPath, "/usr/local/lib/qt6/plugins"},
			std::tuple{"QML modules", QLibraryInfo::QmlImportsPath, "/usr/local/lib/qt6/qml"},
			std::tuple{"libraries", QLibraryInfo::LibrariesPath, "/usr/local/lib"}}) {
		const QString place = QLibraryInfo::path(path);
		check::that(place == expected && QDir(place).exists(), "Qt has its {} in {}", what, place.toStdString());
	}

	QTimer tick;
	int ticks = 0;
	QObject::connect(&tick, &QTimer::timeout, [&] { ++ticks; });
	tick.start(10ms);
	check::that(wait_until([&] { return ticks >= 5; }), "a timer fires ({} times)", ticks);
	tick.stop();

	QThread thread;
	QObject worker;
	Qt::HANDLE ran_in = nullptr;
	std::atomic<bool> ran = false;
	worker.moveToThread(&thread);
	thread.start();
	QMetaObject::invokeMethod(&worker, [&] { ran_in = QThread::currentThreadId(); ran = true; });
	check::that(wait_until([&] { return ran.load(); }) && ran_in != QThread::currentThreadId(),
		"a call to an object runs in its thread");
	thread.quit();
	check::that(thread.wait(20s), "the thread ends");

	QProcess process;
	process.start("/bin/sh", {"-c", "read line; echo \"got $line\"; exit 3"});
	process.write("nexit\n");
	const bool finished = process.waitForFinished(20000);
	check::that(finished && process.exitCode() == 3 && process.readAllStandardOutput() == "got nexit\n",
		"a child process reads, writes and exits (status {})", process.exitCode());

	QTemporaryDir dir;
	const QString path = dir.filePath("файл.txt");
	QSaveFile file(path);
	check::that(file.open(QIODevice::WriteOnly) && file.write("nexit") == 5 && file.commit(),
		"a file with a Bulgarian name is written");
	check::that(QDir(dir.path()).entryList(QDir::Files) == QStringList{"файл.txt"}, "the directory lists it");

	QFileSystemWatcher watcher({path});
	bool changed = false;
	QObject::connect(&watcher, &QFileSystemWatcher::fileChanged, [&] { changed = true; });
	QFile append(path);
	if (append.open(QIODevice::Append)) append.write("!");
	append.close();
	check::that(wait_until([&] { return changed; }), "a change to it is noticed (kqueue)");

	QTcpServer server;
	QTcpSocket client;
	QByteArray received;
	QObject::connect(&server, &QTcpServer::newConnection, [&] {
		QTcpSocket *peer = server.nextPendingConnection();
		QObject::connect(peer, &QTcpSocket::readyRead, [&, peer] { received += peer->readAll(); });
	});
	check::that(server.listen(QHostAddress::LocalHost), "a server listens on the loopback interface");
	client.connectToHost(QHostAddress::LocalHost, server.serverPort());
	client.write("hello");
	check::that(wait_until([&] { return received == "hello"; }), "it receives what a client sends");

	return check::result();
}
