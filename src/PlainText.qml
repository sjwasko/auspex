import QtQuick

// Every label in the window. Text's default (AutoText) renders anything
// that looks like HTML, and much of what's shown (host, process, GPU and
// disk names) comes from the watched machine: an <img src=...> in a
// process name would have the window fetch that URL. Plain text shows it
// as written.
Text {
    textFormat: Text.PlainText
}
