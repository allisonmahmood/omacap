/** @fileoverview The microphones and cameras record mode offers, from Qt
 *  Multimedia: the only part of the screenshot side that links it. */
#include "record-picker.hpp"

#include <QAudioDevice>
#include <QCameraDevice>
#include <QMediaDevices>

#include <algorithm>

RecordDevices listRecordDevices() {
  RecordDevices devices;
  for (const QAudioDevice &device : QMediaDevices::audioInputs()) {
    const QString id = QString::fromUtf8(device.id());
    if (!id.contains(QStringLiteral("monitor")))
      devices.mics.push_back({id, device.description()});
  }
  for (const QCameraDevice &device : QMediaDevices::videoInputs())
    devices.cameras.push_back(
        {QString::fromUtf8(device.id()), device.description()});
  const QString fallback = QString::fromUtf8(QMediaDevices::defaultAudioInput().id());
  if (std::ranges::any_of(devices.mics, [&](const RecordDevice &mic) {
        return mic.id == fallback;
      }))
    devices.defaultMic = fallback;
  return devices;
}
