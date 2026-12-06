.pragma library
.import "Format.js" as F

// How an alert episode (see HostConnection::episodeMap) reads to people.

function title(e) {
    if (!e) return ""
    switch (e.kind) {
    case "throttle": return qsTranslate("Episode", "Throttling: %1").arg(e.reason)
    case "temp": return qsTranslate("Episode", "%1 at %2").arg(e.reason).arg(F.temp(e.value))
    case "gpumem": return qsTranslate("Episode", "GPU memory over 90%")
    case "memory": return qsTranslate("Episode", "Memory almost full")
    case "swap": return qsTranslate("Episode", "Swapping %1").arg(F.bytes(e.value))
    case "warning": return qsTranslate("Warning", e.reason)
    case "link": return qsTranslate("Episode", "Connection lost")
    }
    return e.reason
}

// Seconds from start to end (or now, while active).
function seconds(e, now) {
    if (!e) return 0
    return Math.max(0, ((e.active || !e.end ? now : e.end) - e.start) / 1000)
}

// "for 2m 14s · 37 bursts" while active, "2m 14s · 37 bursts" after.
function span(e, now) {
    var parts = [(e.active ? qsTranslate("Episode", "for %1") : "%1").arg(F.duration(seconds(e, now)))]
    if (e.bursts > 1) parts.push(qsTranslate("Episode", "%1 bursts").arg(e.bursts))
    return parts.join(" · ")
}

// The peaks and the process behind it, as one quiet line.
function detail(e) {
    var parts = []
    if (!F.missing(e.peakCpuTemp)) parts.push(qsTranslate("Episode", "CPU %1").arg(F.temp(e.peakCpuTemp)))
    if (!F.missing(e.peakGpuTemp)) parts.push(qsTranslate("Episode", "GPU %1").arg(F.temp(e.peakGpuTemp)))
    if (!F.missing(e.peakWatts)) parts.push(F.watts(e.peakWatts))
    if (e.top) parts.push(e.top)
    return parts.join(" · ")
}

function tone(e, theme) {
    if (!e) return theme.faint
    if (e.severity === "critical") return theme.bad
    if (e.severity === "warn") return theme.warn
    return e.category === "power" ? theme.warn : theme.cpu
}

// Episodes from this session's hosts and from the history file, active
// first, then newest. The recorder service and the window each see the same
// episode with their own start time, so a stored one that overlaps a live one
// of the same host, kind and reason is the same episode.
function merge(live, stored) {
    var out = (live || []).slice()
    function end(e) { return e.active || !e.end ? Infinity : e.end }
    ;(stored || []).forEach(function (e) {
        for (var i = 0; i < out.length; i++) {
            var x = out[i]
            if (x.key === e.key || (x.host === e.host && x.kind === e.kind && x.reason === e.reason
                                    && x.start <= end(e) + 15000 && e.start <= end(x) + 15000)) return
        }
        out.push(e)
    })
    out.sort(function (a, b) { return (b.active - a.active) || (b.start - a.start) })
    return out
}
