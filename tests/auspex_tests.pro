QT += core gui quick quickcontrols2 sql testlib
CONFIG += c++17 testcase
TARGET = auspex_tests
TEMPLATE = app

INCLUDEPATH += ../src

HEADERS += ../src/backend.h ../src/historystore.h ../src/hostconnection.h ../src/throttle.h ../src/theme.h ../src/translator.h
SOURCES += auspex_tests.cpp ../src/backend.cpp ../src/historystore.cpp ../src/hostconnection.cpp ../src/theme.cpp ../src/translator.cpp
RESOURCES += ../src/resources.qrc
