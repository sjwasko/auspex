QT += core gui qml quick quickcontrols2 sql

CONFIG += c++17 release
TARGET = auspex
TEMPLATE = app

HEADERS += \
    src/backend.h \
    src/graphitem.h \
    src/historystore.h \
    src/hostconnection.h \
    src/theme.h \
    src/translator.h

SOURCES += \
    src/main.cpp \
    src/backend.cpp \
    src/graphitem.cpp \
    src/historystore.cpp \
    src/hostconnection.cpp \
    src/theme.cpp \
    src/translator.cpp

RESOURCES += src/resources.qrc
