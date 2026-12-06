QT += core gui qml quick quickcontrols2 sql network

CONFIG += c++17 release
TARGET = auspex
TEMPLATE = app

# One version, kept in the PKGBUILD; the .deb builder reads it there too.
VERSION = $$system(sed -n s/^pkgver=//p $$PWD/pkgbuild/PKGBUILD)
# bin/macos sets the oldest macOS the bundled Qt supports.
macx {
    # app.auspex, rather than whatever Xcode's preferences on the build Mac say.
    QMAKE_TARGET_BUNDLE_PREFIX = app
    MACOS_MIN = $$(AUSPEX_MACOS_MIN)
    !isEmpty(MACOS_MIN): QMAKE_MACOSX_DEPLOYMENT_TARGET = $$MACOS_MIN
}
DEFINES += AUSPEX_VERSION=\\\"$$VERSION\\\"

HEADERS += \
    src/backend.h \
    src/diagnoser.h \
    src/graphitem.h \
    src/historystore.h \
    src/hostconnection.h \
    src/throttle.h \
    src/theme.h \
    src/translator.h

SOURCES += \
    src/main.cpp \
    src/backend.cpp \
    src/diagnoser.cpp \
    src/graphitem.cpp \
    src/historystore.cpp \
    src/hostconnection.cpp \
    src/theme.cpp \
    src/translator.cpp

RESOURCES += src/resources.qrc
