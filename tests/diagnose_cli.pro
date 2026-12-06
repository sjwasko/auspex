# Bake-off helper; not built by bin/build or bin/test.
QT += core gui network
CONFIG += c++17 console
CONFIG -= app_bundle
TARGET = diagnose_cli
TEMPLATE = app

INCLUDEPATH += ../src

HEADERS += ../src/diagnoser.h
SOURCES += diagnose_cli.cpp ../src/diagnoser.cpp
