.pragma library

// Fixed colors for each kind of data, so CPU is always blue and GPU always
// orange whatever the theme; the theme accent is for focus and selection.
var window = "#0e0e10"
var panel = "#16161a"
var panelRaised = "#1c1c21"
var border = "#26262c"
var track = "#24242a"
var text = "#e6e6ea"
var dim = "#8b8b96"
var faint = "#5a5a64"

var cpu = "#56b6f7"
var gpu = "#ff8a4c"
var vram = "#c58af9"
var npu = "#5fd7a7"
var disk = "#e5c07b"
var net = "#5fd7a7"
var cache = "#3a3a46"
var warn = "#f5a524"
var bad = "#ef5d5d"
var good = "#5fd7a7"

function heat(v) {
    // Blue when idle through orange to red when pinned.
    if (v === null || v === undefined) return track
    if (v < 60) return cpu
    if (v < 85) return warn
    return bad
}

// TMOG's LED meters run green through amber to red along their length.
// t is the segment's position (0..1); unlit segments keep a faint tint.
function led(t, lit) {
    var stops = [[0, [0.18, 0.80, 0.44]], [0.6, [0.96, 0.77, 0.26]], [1, [0.94, 0.33, 0.33]]]
    var a = stops[0], b = stops[1]
    if (t > stops[1][0]) { a = stops[1]; b = stops[2] }
    var f = (t - a[0]) / (b[0] - a[0])
    var c = [0, 1, 2].map(function (i) { return a[1][i] + (b[1][i] - a[1][i]) * f })
    return lit ? Qt.rgba(c[0], c[1], c[2], 1) : Qt.rgba(c[0], c[1], c[2], 0.15)
}

var kernel = "#ef5d5d"
var temperature = "#f5a524"
var frame = Qt.rgba(86 / 255, 182 / 255, 247 / 255, 0.42)
var graphBack = "#11151a"
