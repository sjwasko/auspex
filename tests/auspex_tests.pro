QT += core gui quick quickcontrols2 sql network testlib
CONFIG += c++17 testcase
TARGET = auspex_tests
TEMPLATE = app

INCLUDEPATH += ../src

HEADERS += ../src/diagnoser.h ../src/graphitem.h ../src/backend.h ../src/historystore.h ../src/hostconnection.h ../src/throttle.h ../src/theme.h ../src/translator.h
SOURCES += auspex_tests.cpp ../src/diagnoser.cpp ../src/graphitem.cpp ../src/backend.cpp ../src/historystore.cpp ../src/hostconnection.cpp ../src/theme.cpp ../src/translator.cpp
RESOURCES += ../src/resources.qrc
