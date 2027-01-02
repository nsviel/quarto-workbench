#include <QtCore/QCoreApplication>
#include <QtGui/QWheelEvent>
#include <QtQml/QQmlExtensionPlugin>
#include <QtQuick/QQuickItem>
#include <QtQuick/QQuickWindow>

class WheelInput : public QObject {
    Q_OBJECT

    QPointingDevice device{QStringLiteral("Test touchpad"), 42, QInputDevice::DeviceType::TouchPad,
                           QPointingDevice::PointerType::Finger,
                           QInputDevice::Capability::Position | QInputDevice::Capability::Scroll
                               | QInputDevice::Capability::PixelScroll,
                           2, 0};

public:
    using QObject::QObject;

    Q_INVOKABLE void send(QQuickItem *item, const QPointF &position, QPoint pixel, QPoint angle,
                          int phase, int modifiers) {
        auto *window = item->window();
        const auto scene = item->mapToScene(position);
        QWheelEvent event(scene, window->mapToGlobal(scene), pixel, angle, Qt::NoButton,
                          Qt::KeyboardModifiers::fromInt(modifiers), Qt::ScrollPhase(phase),
                          false, Qt::MouseEventNotSynthesized, &device);
        QCoreApplication::sendEvent(window, &event);
    }
};

class WheelPlugin : public QQmlExtensionPlugin {
    Q_OBJECT
    Q_PLUGIN_METADATA(IID "org.qt-project.Qt.QQmlExtensionInterface")

public:
    void registerTypes(const char *uri) override {
        qmlRegisterType<WheelInput>(uri, 1, 0, "WheelInput");
    }
};

#include "wheel_input.moc"
