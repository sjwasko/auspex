QT += core gui network testlib
CONFIG += c++17 testcase
TARGET = diagnoser_tests
TEMPLATE = app

INCLUDEPATH += ../src

HEADERS += ../src/diagnoser.h
SOURCES += diagnoser_tests.cpp ../src/diagnoser.cpp
