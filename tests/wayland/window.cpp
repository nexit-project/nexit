// A Qt Quick window in the compositor. Prints "shown" once it is on the screen
// and stays there until it is stopped.
#include <QtGui>
#include <QtQml>
#include <QtQuick>

#include <cstdio>

int main(int argc, char **argv) {
	qputenv("QT_QPA_PLATFORM", "wayland");
	qputenv("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1");
	QQuickWindow::setGraphicsApi(QSGRendererInterface::Software);
	QGuiApplication app(argc, argv);

	QQmlEngine engine;
	QQmlComponent component(&engine);
	// A local address: with any other one Qt would load it in the background.
	component.setData(R"(
		import QtQuick
		Window {
			visible: true; width: 400; height: 300; color: "#c02040"; title: "nexit test"
			Text { anchors.centerIn: parent; color: "white"; font.pixelSize: 48; text: "nexit" }
		})", QUrl("qrc:/window.qml"));
	std::unique_ptr<QObject> object(component.create());
	auto *window = qobject_cast<QQuickWindow *>(object.get());
	if (!window) {
		std::fprintf(stderr, "%s\n", qPrintable(component.errorString()));
		return 1;
	}
	int frames = 0;
	QObject::connect(window, &QQuickWindow::frameSwapped, &app, [&] {
		// The second frame is only asked for after the compositor showed the first.
		if (++frames == 2) std::puts("shown"), std::fflush(stdout);
		else if (frames < 2) window->update();
	});
	return app.exec();
}
