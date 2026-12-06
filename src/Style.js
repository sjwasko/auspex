.pragma library

// Colours live on the theme context property (theme.cpu, theme.panel...);
// these are the few rules built on them. A library script can't see the
// theme, so it is passed in.

// c (a colour or "#rrggbb") at the given opacity, for tints and washes.
function tint(c, alpha) {
    var k = Qt.lighter(c, 1)
    return Qt.rgba(k.r, k.g, k.b, alpha)
}

// Blue when cool, through amber to red when hot.
function heat(v, theme) {
    if (v === null || v === undefined) return theme.faint
    if (v < 60) return theme.cpu
    if (v < 85) return theme.warn
    return theme.bad
}

// TMOG's LED meters run green through amber to red along their length.
// t is the segment's position (0..1); unlit segments keep a faint tint.
// The light palette's stops are darker so they hold 3:1 on white.
function led(t, lit, dark) {
    var stops = dark ? [[0, [0.18, 0.80, 0.44]], [0.6, [0.96, 0.77, 0.26]], [1, [0.94, 0.33, 0.33]]]
                     : [[0, [0.10, 0.56, 0.30]], [0.6, [0.80, 0.55, 0.0]], [1, [0.84, 0.24, 0.24]]]
    var a = stops[0], b = stops[1]
    if (t > stops[1][0]) { a = stops[1]; b = stops[2] }
    var f = (t - a[0]) / (b[0] - a[0])
    var c = [0, 1, 2].map(function (i) { return a[1][i] + (b[1][i] - a[1][i]) * f })
    return Qt.rgba(c[0], c[1], c[2], lit ? 1 : dark ? 0.15 : 0.12)
}

// A thermal reason (or PROCHOT) is red; a power cap is amber.
function thermal(reason) { return reason.indexOf("Thermal") >= 0 || reason === "PROCHOT" }
function anyThermal(list) {
    for (var i = 0; i < (list || []).length; i++) if (thermal(list[i])) return true
    return false
}
