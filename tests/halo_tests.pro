QT += core gui quick quickcontrols2 testlib
CONFIG += c++17 testcase
TARGET = halo_tests
TEMPLATE = app

INCLUDEPATH += ../src

HEADERS += ../src/backend.h ../src/hostconnection.h ../src/theme.h ../src/translator.h
SOURCES += halo_tests.cpp ../src/backend.cpp ../src/hostconnection.cpp ../src/theme.cpp ../src/translator.cpp
RESOURCES += ../src/resources.qrc
