// Built when there is no libcamera (amd64 previews): no cameras, so the
// page uses Qt Multimedia. The empty types stand in for libcamera's so
// the members' destructors compile.
#include "libcamerasource.h"

namespace libcamera {
class Camera {};
class CameraManager {};
class FrameBuffer {};
class FrameBufferAllocator {};
class Request {};
class Stream {};
}

LibcameraSource::LibcameraSource(QObject *parent) : QObject(parent) {}
LibcameraSource::~LibcameraSource() = default;
void LibcameraSource::setIndex(int) {}
void LibcameraSource::rescan() {}
void LibcameraSource::setActive(bool) {}
void LibcameraSource::setVideoSink(QVideoSink *sink) { m_sink = sink; }
void LibcameraSource::capture(const QString &path) { emit failed(path); }
void LibcameraSource::start(bool) {}
void LibcameraSource::stop() {}
void LibcameraSource::requestCompleted(libcamera::Request *) {}
void LibcameraSource::deliver(const QImage &) {}
void LibcameraSource::writePhoto(std::vector<QImage>, const QString &, bool) {}
void LibcameraSource::setExposureValue(qreal) {}
void LibcameraSource::setNight(bool) {}
void LibcameraSource::setManualExposureUs(int) {}
void LibcameraSource::setManualIso(int) {}
void LibcameraSource::setZoom(qreal) {}
void LibcameraSource::setMirrorFront(bool) {}
void LibcameraSource::setFlash(const QString &) {}
void LibcameraSource::setTorch(bool) {}
qint64 LibcameraSource::recordedMs() const { return 0; }
QImage LibcameraSource::videoFrame(const QImage &) const { return {}; }
void LibcameraSource::record(const QImage &, qint64) {}
void LibcameraSource::startRecording(const QString &path, int, bool) { emit recordingFailed(path); }
void LibcameraSource::stopRecording() {}
void LibcameraSource::setPaused(bool) {}
void LibcameraSource::writerFinished(bool) {}
