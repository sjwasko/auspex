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
