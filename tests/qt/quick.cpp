// Qt Quick without a screen: QML is compiled, laid out and drawn, with text.
#include <QtGui>
#include <QtQml>
#include <QtQuick>

#include "../check.hpp"

int main(int argc, char **argv) {
	qputenv("QT_QPA_PLATFORM", "offscreen");
	QQuickWindow::setGraphicsApi(QSGRendererInterface::Software);
	QGuiApplication app(argc, argv);

	QQmlEngine engine;
	QQmlComponent component(&engine);
	// A local address: with any other one Qt would load it in the background.
	component.setData(R"(
		import QtQuick
		Rectangle {
			width: 320; height: 200; color: "#204080"
			property int sum: [1, 2, 3].reduce((a, b) => a + b, 0)
			Rectangle { width: 100; height: 100; color: "#ff8000" }
			Text { x: 120; y: 20; color: "white"; font.pixelSize: 40; text: "Здравей" }
		})", QUrl("qrc:/main.qml"));
	std::unique_ptr<QObject> object(component.create());
	auto *item = qobject_cast<QQuickItem *>(object.get());
	if (!check::that(item, "QML is compiled {}", component.errorString().toStdString())) return 1;
	check::that(item->property("sum").toInt() == 6, "its JavaScript runs");

	QQuickWindow window;
	item->setParentItem(window.contentItem());
	window.resize(320, 200);
	window.show();
	const QImage image = window.grabWindow();
	check::that(image.size() == QSize(320, 200), "the window is drawn ({} by {})", image.width(), image.height());
	check::that(image.pixelColor(50, 50) == QColor("#ff8000"), "the inner rectangle has its color");
	check::that(image.pixelColor(10, 190) == QColor("#204080"), "the background has its color");

	int bright = 0;
	for (int y = 20; y < 80; ++y)
		for (int x = 120; x < 320; ++x) bright += image.pixelColor(x, y).lightness() > 200;
	check::that(bright > 200, "the text is drawn ({} bright pixels, font {})", bright,
		QFontInfo(QFont()).family().toStdString());
	image.save("/tmp/nexit-results/quick.png");
	item->setParentItem(nullptr);
	return check::result();
}
