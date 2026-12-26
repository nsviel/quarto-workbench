#include <QtCore/QCoreApplication>
#include <QtCore/QJsonDocument>
#include <QtCore/QJsonObject>
#include <QtCore/QMutex>
#include <QtCore/QPointer>
#include <QtCore/QList>
#include <QtQml/QQmlExtensionPlugin>
#include <QtQuick/QQuickWindow>
#include <QtQuick/QQuickItem>
#include <QtGui/QWheelEvent>
#include <atomic>
#include <cstdio>
#include <sys/syscall.h>
#include <unistd.h>
#include <time.h>

namespace {
QMutex qtLogMutex;
FILE *qtLog = nullptr;
QtMessageHandler previousHandler = nullptr;

qint64 monotonicNs() {
    timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return qint64(time.tv_sec) * 1000000000 + time.tv_nsec;
}

void sceneGraphLog(QtMsgType type, const QMessageLogContext &context, const QString &message) {
    const auto timestamp = monotonicNs();
    const QByteArrayView category(context.category);
    if (category.startsWith("qt.scenegraph.time.")) {
        const QJsonObject entry{{"ns", timestamp}, {"tid", qint64(syscall(SYS_gettid))},
                                {"category", QString::fromUtf8(category)}, {"message", message}};
        const auto line = QJsonDocument(entry).toJson(QJsonDocument::Compact);
        QMutexLocker lock(&qtLogMutex);
        if (qtLog)
            fprintf(qtLog, "%s\n", line.constData());
    }
    if (previousHandler)
        previousHandler(type, context, message);
    else
        fprintf(stderr, "%s\n", qPrintable(qFormatLogMessage(type, context, message)));
}
}

class Probe : public QObject {
    Q_OBJECT
    QMutex mutex;
    FILE *stream = nullptr;
    std::atomic<int> sequence{0};
    std::atomic<int> frameInput{0};
    bool detailed = qEnvironmentVariableIntValue("QWB_ZOOM_DETAIL");
    QQuickWindow *window = nullptr;

    struct Region {
        QByteArray event;
        QPointer<QQuickItem> item;
    };
    QList<Region> regions;

    bool manual = qEnvironmentVariableIntValue("QWB_ZOOM_MANUAL");

    void record(const char *event, int id, double a = 0, double b = 0) {
        const auto timestamp = monotonicNs();
        timespec cpu{};
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &cpu);
        QMutexLocker lock(&mutex);
        if (stream)
            fprintf(stream, "%lld,%ld,%d,%s,%s,%s,%lld\n", static_cast<long long>(timestamp),
                    syscall(SYS_gettid), id, event, QByteArray::number(a, 'g', 17).constData(),
                    QByteArray::number(b, 'g', 17).constData(),
                    static_cast<long long>(cpu.tv_sec) * 1000000000 + cpu.tv_nsec);
    }
public:
    using QObject::QObject;
    Q_INVOKABLE double milliseconds() const { return monotonicNs() / 1000000.0; }
    Q_INVOKABLE void attach(QQuickWindow *target) {
        if (window || !target)
            return;
        stream = fopen(qgetenv("QWB_ZOOM_RAW").constData(), "w");
        if (!stream)
            qFatal("Could not open zoom trace");
        fputs("ns,tid,input,event,a,b,cpu_ns\n", stream);
        window = target;
        if (detailed)
            target->installEventFilter(this);
        auto hook = [&](auto signal, const char *name) {
            connect(target, signal, this, [this, name] {
                record(name, frameInput.load());
            }, Qt::DirectConnection);
        };
        connect(target, &QQuickWindow::beforeSynchronizing, this, [this] {
            frameInput.store(sequence.load());
            if (detailed)
                record("sync_begin", frameInput.load());
        }, Qt::DirectConnection);
        if (detailed) {
            hook(&QQuickWindow::afterSynchronizing, "sync_end");
            hook(&QQuickWindow::beforeRendering, "render_begin");
            hook(&QQuickWindow::afterRendering, "render_end");
            hook(&QQuickWindow::afterFrameEnd, "frame_end");
        }
        hook(&QQuickWindow::frameSwapped, "swap");
        record("attached", 0);
        if (manual) {
            qtLog = fopen((qgetenv("QWB_ZOOM_RAW") + ".qt.jsonl").constData(), "w");
            if (qtLog)
                previousHandler = qInstallMessageHandler(sceneGraphLog);
            record("pass_begin", 0);
            connect(QCoreApplication::instance(), &QCoreApplication::aboutToQuit, this, [this] {
                record("end", sequence.load());
                flush();
            });
        }
    }
    Q_INVOKABLE void watchRegion(const QString &name, QQuickItem *item) {
        if (manual && item) {
            regions.removeIf([](const Region &region) { return region.item.isNull(); });
            regions.append({QByteArray("wheel_region_") + name.toLatin1(), item});
        }
    }
    Q_INVOKABLE void begin(double due, double delta, int kind) {
        record("dispatch", ++sequence, due, delta);
        if (detailed)
            record("input_kind", sequence.load(), kind);
    }
    Q_INVOKABLE void mark(const QString &name, double a = 0, double b = 0) {
        record(name.toLatin1().constData(), sequence.load(), a, b);
    }
    Q_INVOKABLE void flush() {
        QMutexLocker lock(&mutex);
        if (stream)
            fflush(stream);
        if (manual) {
            QMutexLocker logLock(&qtLogMutex);
            if (qtLog)
                fflush(qtLog);
        }
    }
    bool eventFilter(QObject *, QEvent *event) override {
        if (event->type() == QEvent::Wheel) {
            auto *wheel = static_cast<QWheelEvent *>(event);
            if (manual)
                ++sequence;
            const auto id = sequence.load();
            record("wheel_arrive", id, wheel->angleDelta().y(), wheel->modifiers().toInt());
            if (manual) {
                record("wheel_position", id, wheel->position().x(), wheel->position().y());
                record("wheel_platform", id, wheel->timestamp(), wheel->phase());
                record("wheel_horizontal", id, wheel->angleDelta().x(), wheel->source());
                record("wheel_pixels", id, wheel->pixelDelta().x(), wheel->pixelDelta().y());
                for (const auto &region : regions) {
                    const auto *item = region.item.data();
                    if (!item || item->window() != window || !item->isVisible())
                        continue;
                    const auto point = item->mapFromScene(wheel->position());
                    if (item->contains(point))
                        record(region.event.constData(), id, point.x(), point.y());
                }
            }
        } else if (event->type() == QEvent::MouseMove) {
            auto *mouse = static_cast<QMouseEvent *>(event);
            if (manual && !(mouse->buttons() & Qt::LeftButton))
                return false;
            if (manual)
                ++sequence;
            record("pointer_arrive", sequence.load(), mouse->position().x(), mouse->position().y());
        } else if (manual && (event->type() == QEvent::KeyPress || event->type() == QEvent::KeyRelease)) {
            auto *key = static_cast<QKeyEvent *>(event);
            if (key->key() == Qt::Key_Control)
                record(event->type() == QEvent::KeyPress ? "ctrl_press" : "ctrl_release",
                       sequence.load(), key->timestamp(), key->modifiers().toInt());
        }
        return false;
    }
};

class ZoomPlugin : public QQmlExtensionPlugin {
    Q_OBJECT
    Q_PLUGIN_METADATA(IID "org.qt-project.Qt.QQmlExtensionInterface")
public:
    void registerTypes(const char *uri) override {
        qmlRegisterSingletonType<Probe>(uri, 1, 0, "Probe",
            [](QQmlEngine *, QJSEngine *) -> QObject * { return new Probe; });
    }
};
#include "probe.moc"
