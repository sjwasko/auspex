.pragma library

function missing(v) { return v === null || v === undefined || (typeof v === "number" && isNaN(v)) }

function num(v, digits) {
    if (missing(v)) return "—"
    return Number(v).toLocaleString(Qt.locale(), 'f', digits === undefined ? 0 : digits)
}

var units = ["B", "KiB", "MiB", "GiB", "TiB"]

function bytes(b, digits) {
    if (missing(b)) return "—"
    var i = 0
    while (Math.abs(b) >= 1024 && i < units.length - 1) { b /= 1024; i++ }
    return num(b, i < 2 ? 0 : (digits === undefined ? 1 : digits)) + " " + units[i]
}

function gib(b, digits) {
    if (missing(b)) return "—"
    return num(b / 1073741824, digits === undefined ? 1 : digits)
}

function rate(bps) { return missing(bps) ? "—" : bytes(bps) + "/s" }

// Tokens per second: a decimal only while it matters.
function tps(v) { return missing(v) ? "—" : num(v, v > 0 && v < 100 ? 1 : 0) }

// A count of tokens: 950, 12.3 k, 4.56 M.
function tokens(v) {
    if (missing(v)) return "—"
    return v >= 1e6 ? num(v / 1e6, 2) + " M" : v >= 1e4 ? num(v / 1e3, 1) + " k" : num(v)
}

function pct(v, digits) { return missing(v) ? "—" : num(v, digits || 0) + "%" }

function watts(v) { return missing(v) ? "—" : num(v, v < 10 ? 1 : 0) + " W" }

function mhz(v) {
    if (missing(v)) return "—"
    return v >= 1000 ? num(v / 1000, 2) + " GHz" : num(v) + " MHz"
}

function temp(v) { return missing(v) ? "—" : num(v) + " °C" }

function duration(s) {
    if (missing(s)) return "—"
    s = Math.max(0, Math.round(s))
    var d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60), sec = s % 60
    function two(n) { return n < 10 ? "0" + n : "" + n }
    if (d > 0) return d + "d " + two(h) + "h"
    if (h > 0) return h + "h " + two(m) + "m"
    return m + "m " + two(sec) + "s"
}

// TMOG's up-time style: d:hh:mm:ss.
function clock(s) {
    if (missing(s)) return "—"
    s = Math.floor(s)
    function two(n) { return n < 10 ? "0" + n : "" + n }
    return Math.floor(s / 86400) + ":" + two(Math.floor(s % 86400 / 3600)) + ":" + two(Math.floor(s % 3600 / 60)) + ":" + two(s % 60)
}

// Times shown to people: local, 12-hour. "3:04:05 PM" today, else
// "Dec 5, 3:04 PM". t is ms since the epoch (or a Date).
function when(t) {
    if (missing(t)) return "—"
    var d = new Date(t), now = new Date()
    return d.toDateString() === now.toDateString() ? Qt.formatTime(d, "h:mm:ss AP") : Qt.formatDateTime(d, "MMM d, h:mm AP")
}
