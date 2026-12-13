#include "theme.h"
#include "overlay-chrome.hpp"
#include <QApplication>
#include <QFileInfo>

Theme::Theme(QObject *parent)
    : QObject(parent), root(omarchyCurrentDirectory()), watcher(chromeMode(), omarchyThemeDirectory()) {
    const auto apply = [this] {
        // Choosers are Qt widget dialogs; style them as Omasnap styles its file chooser.
        if (auto app = qobject_cast<QApplication *>(QCoreApplication::instance())) {
            app->setStyleSheet(chrome().tooltipStyleSheet() + chrome().fileDialogStyleSheet());
        }
        emit changed();
    };
    connect(&watcher, &ChromeThemeWatcher::changed, this, apply);
    apply();
}

QString Theme::wallpaper() const {
    return QFileInfo(root + "/background").canonicalFilePath();
}

QFont Theme::font(int pixelSize, bool bold) const {
    return chromeFont(pixelSize, bold);
}

QFont Theme::mono(int pixelSize, bool bold) const {
    return chromeMonoFont(pixelSize, bold);
}

QColor Theme::alpha(const QColor &color, int alpha) const {
    return chromeAlpha(color, alpha);
}
