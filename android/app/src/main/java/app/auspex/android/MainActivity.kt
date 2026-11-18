package app.auspex.android

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewmodel.compose.viewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.roundToInt

// The desktop app's palette: a dark window with the Omarchy default accent.
private val Window = Color(0xFF0E0E10)
private val Panel = Color(0xFF18181B)
private val Frame = Color(0xFF2A2A30)
private val TextMain = Color(0xFFE8E8EC)
private val Dim = Color(0xFF8A8A94)
private val Accent = Color(0xFFFFD60A)
private val CpuBlue = Color(0xFF4FB3FF)
private val GpuOrange = Color(0xFFFF8A3D)
private val Good = Color(0xFF4CD787)
private val Bad = Color(0xFFFF5A5F)
private val Warn = Color(0xFFFFB020)

class AuspexModel(app: Application) : AndroidViewModel(app) {
    private val prefs = app.getSharedPreferences("auspex", Context.MODE_PRIVATE)
    val keys = Keys(app)
    private val agent = app.assets.open("auspex-agent.py").use { it.readBytes() }
    private val _hosts = MutableStateFlow<List<HostConnection>>(emptyList())
    val hosts: StateFlow<List<HostConnection>> = _hosts

    init {
        _hosts.value = (prefs.getString("hosts", "") ?: "").split("\n").filter { it.isNotBlank() }
            .map { HostConnection(it, keys, agent) }
    }

    private fun save() = prefs.edit().putString("hosts", _hosts.value.joinToString("\n") { it.name }).apply()

    // user@host, with an optional :port; host is a Tailscale name, a
    // hostname or an address. Anything else is refused, as on the desktop.
    fun add(raw: String): String? {
        val name = raw.trim()
        if (!Regex("^[A-Za-z0-9_][A-Za-z0-9._-]*@[A-Za-z0-9_][A-Za-z0-9._:%-]*$").matches(name))
            return "Enter it as user@host, for example you@sw-nimo."
        if (_hosts.value.any { it.name == name }) return "$name is already here."
        _hosts.value = _hosts.value + HostConnection(name, keys, agent)
        save()
        return null
    }

    fun remove(host: HostConnection) {
        host.stop()
        _hosts.value = _hosts.value - host
        save()
    }

    fun forgetKey(host: HostConnection) {
        keys.forget(host.name.substringAfter("@").substringBefore(":"))
        val fresh = HostConnection(host.name, keys, agent)
        host.stop()
        _hosts.value = _hosts.value.map { if (it === host) fresh else it }
    }

    override fun onCleared() = _hosts.value.forEach { it.stop() }
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(primary = Accent, onPrimary = Window, background = Window,
                surface = Panel, onSurface = TextMain, onBackground = TextMain)) {
                Surface(Modifier.fillMaxSize(), color = Window) { App() }
            }
        }
    }
}

@Composable
private fun App(model: AuspexModel = viewModel()) {
    val hosts by model.hosts.collectAsState()
    var open by remember { mutableStateOf<HostConnection?>(null) }
    var adding by remember { mutableStateOf(false) }
    var showingKey by remember { mutableStateOf(false) }

    val current = open?.takeIf { it in hosts }
    if (current != null) {
        BackHandler { open = null }
        HostScreen(current, onBack = { open = null }, onRemove = { model.remove(current); open = null },
            onForgetKey = { model.forgetKey(current); open = null }, onShowKey = { showingKey = true })
    } else {
        HostList(hosts, onOpen = { open = it }, onAdd = { adding = true }, onShowKey = { showingKey = true })
    }
    if (adding) AddDialog(onAdd = model::add, onDismiss = { adding = false })
    if (showingKey) KeyDialog(model.keys.publicKey, onDismiss = { showingKey = false })
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun HostList(hosts: List<HostConnection>, onOpen: (HostConnection) -> Unit, onAdd: () -> Unit, onShowKey: () -> Unit) {
    Scaffold(
        containerColor = Window,
        topBar = {
            TopAppBar(
                title = { Text("auspex", fontWeight = FontWeight.Bold) },
                actions = { IconButton(onClick = onShowKey) { Icon(Icons.Default.Lock, "This phone's SSH key") } },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = Window, titleContentColor = TextMain, actionIconContentColor = Dim),
            )
        },
        floatingActionButton = {
            FloatingActionButton(onClick = onAdd, containerColor = Accent, contentColor = Window) { Icon(Icons.Default.Add, "Add a host") }
        },
    ) { padding ->
        if (hosts.isEmpty()) {
            Column(Modifier.padding(padding).padding(24.dp).fillMaxSize(), verticalArrangement = Arrangement.Center) {
                Text("No hosts yet", color = TextMain, fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(8.dp))
                Text("1. Tap the key above and add it to ~/.ssh/authorized_keys on each machine you want to watch.\n\n" +
                    "2. With Tailscale on, tap + and enter you@machine (its Tailscale name works).\n\n" +
                    "Nothing is installed on the machine: auspex runs a small Python agent over SSH.",
                    color = Dim, fontSize = 14.sp, lineHeight = 20.sp)
            }
        } else {
            LazyColumn(Modifier.padding(padding), contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                items(hosts, key = { it.name }) { host -> HostCard(host) { onOpen(host) } }
            }
        }
    }
}

@Composable
private fun HostCard(host: HostConnection, onClick: () -> Unit) {
    val s by host.state.collectAsState()
    val cpu = s.sample?.optJSONObject("cpu")
    val gpu = s.sample?.optJSONObject("gpu")
    val mem = s.sample?.optJSONObject("memory")
    Card(Modifier.fillMaxWidth().clickable(onClick = onClick), colors = CardDefaults.cardColors(containerColor = Panel), shape = RoundedCornerShape(10.dp)) {
        Column(Modifier.padding(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                StatusDot(s.status)
                Spacer(Modifier.width(8.dp))
                Column(Modifier.weight(1f)) {
                    Text(s.hello?.optString("host")?.takeIf { it.isNotBlank() } ?: host.name, color = TextMain, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                    Text(statusLine(s), color = Dim, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (s.status == "live") {
                    Text(pct(cpu, "util"), color = CpuBlue, fontWeight = FontWeight.Bold, fontSize = 18.sp)
                    Spacer(Modifier.width(10.dp))
                    Text(pct(gpu, "busy"), color = GpuOrange, fontWeight = FontWeight.Bold, fontSize = 18.sp)
                }
            }
            if (s.status == "live") {
                Spacer(Modifier.height(10.dp))
                Sparkline(s.cpuHistory, s.gpuHistory, Modifier.fillMaxWidth().height(44.dp))
                Spacer(Modifier.height(8.dp))
                MemoryBar(mem)
            }
        }
    }
}

private fun statusLine(s: HostState): String = when (s.status) {
    "live" -> listOfNotNull(s.hello?.optString("cpu_model"), s.hello?.optString("gpu_name")).filter { it.isNotBlank() && it != "null" }.joinToString(" · ")
    "connecting" -> "Connecting…"
    "trust" -> "New host: check its key"
    "changed" -> "Host key changed"
    else -> s.error ?: "Error"
}

@Composable
private fun StatusDot(status: String) {
    val color = when (status) { "live" -> Good; "connecting" -> Warn; else -> Bad }
    Box(Modifier.size(9.dp).clip(CircleShape).background(color))
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun HostScreen(host: HostConnection, onBack: () -> Unit, onRemove: () -> Unit, onForgetKey: () -> Unit, onShowKey: () -> Unit) {
    val s by host.state.collectAsState()
    val sample = s.sample
    val cpu = sample?.optJSONObject("cpu")
    val gpu = sample?.optJSONObject("gpu")
    val mem = sample?.optJSONObject("memory")
    Scaffold(
        containerColor = Window,
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text(s.hello?.optString("host")?.takeIf { it.isNotBlank() } ?: host.name, fontWeight = FontWeight.Bold)
                        Text(s.hello?.optString("cpu_model") ?: host.name, color = Dim, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } },
                actions = { IconButton(onClick = onRemove) { Icon(Icons.Default.Delete, "Remove host") } },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = Window, titleContentColor = TextMain,
                    navigationIconContentColor = TextMain, actionIconContentColor = Dim),
            )
        },
    ) { padding ->
        LazyColumn(Modifier.padding(padding), contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (s.status == "trust") item {
                Section("Trust this host?") {
                    Text("auspex hasn't connected to ${host.name} before. Check that this fingerprint matches the host's (ssh-keygen -lf /etc/ssh/ssh_host_*_key.pub there):",
                        color = Dim, fontSize = 13.sp)
                    Spacer(Modifier.height(8.dp))
                    SelectionContainer { Text(s.fingerprint ?: "?", color = TextMain, fontFamily = FontFamily.Monospace, fontSize = 12.sp) }
                    Spacer(Modifier.height(10.dp))
                    Button(onClick = { host.trustPendingKey() }) { Text("Trust and connect") }
                }
            }
            if (s.status == "changed") item {
                Section("Host key changed") {
                    Text(s.error ?: "", color = Bad, fontSize = 13.sp)
                    Spacer(Modifier.height(10.dp))
                    OutlinedButton(onClick = onForgetKey) { Text("Forget the old key") }
                }
            }
            if (s.status == "error") item {
                Section("Can't connect") {
                    Text(s.error ?: "", color = Bad, fontSize = 13.sp)
                    if ("authorized_keys" in (s.error ?: "")) {
                        Spacer(Modifier.height(10.dp))
                        OutlinedButton(onClick = onShowKey) { Text("Show this phone's key") }
                    }
                    Text("Retrying on its own.", color = Dim, fontSize = 12.sp, modifier = Modifier.padding(top = 8.dp))
                }
            }
            if (sample != null) {
                item {
                    Section("CPU", pct(cpu, "util"), CpuBlue) {
                        Sparkline(s.cpuHistory, emptyList(), Modifier.fillMaxWidth().height(70.dp), CpuBlue)
                        Spacer(Modifier.height(10.dp))
                        ThreadBars(cpu?.optJSONArray("threads"))
                        Spacer(Modifier.height(8.dp))
                        Stats(listOf(
                            "Temperature" to temp(cpu?.optDouble("temp_c")),
                            "Load" to (cpu?.optJSONArray("load")?.let { (0 until it.length()).joinToString(" ") { i -> "%.2f".format(it.optDouble(i)) } } ?: "—"),
                            "Threads" to (s.hello?.optInt("threads")?.toString() ?: "—"),
                        ))
                    }
                }
                item {
                    Section("GPU · ${s.hello?.optString("gpu_name") ?: ""}", pct(gpu, "busy"), GpuOrange) {
                        Sparkline(s.gpuHistory, emptyList(), Modifier.fillMaxWidth().height(70.dp), GpuOrange)
                        Spacer(Modifier.height(8.dp))
                        Stats(listOf(
                            "Clock" to num(gpu, "mhz", " MHz"),
                            "Temperature" to temp(gpu?.optDouble("temp_c")),
                            "Power" to num(gpu, "power_w", " W", 1),
                            "Graphics power" to num(gpu, "gfx_w", " W", 1),
                            "Memory traffic" to num(gpu, "dram_pct", "% of peak"),
                            "Renderer · tiler" to (if (gpu?.has("renderer") == true) "${pct(gpu, "renderer")} · ${pct(gpu, "tiler")}" else null),
                        ).filter { it.second != null && it.second != "—" }.map { it.first to it.second!! })
                        val throttling = sample.optJSONArray("throttling")
                        if (throttling != null && throttling.length() > 0) {
                            Spacer(Modifier.height(6.dp))
                            Text("Throttling: " + (0 until throttling.length()).joinToString(", ") { throttling.optString(it) }, color = Warn, fontSize = 13.sp)
                        }
                    }
                }
                item {
                    Section("Memory", mem?.let { "%.1f / %.1f GiB".format(used(it) / GIB, it.optDouble("total") / GIB) } ?: "") {
                        MemoryBar(mem)
                        Spacer(Modifier.height(8.dp))
                        Stats(listOf(
                            "Available" to bytes(mem?.optDouble("available")),
                            "GPU memory" to bytes(gpuMemory(mem)),
                            "Swap" to bytes(mem?.optDouble("swap_used")),
                        ))
                    }
                }
                item { Processes(sample.optJSONArray("processes"), sample.optInt("process_count")) }
                item { NetAndDisk(sample) }
            }
        }
    }
}

@Composable
private fun Section(title: String, value: String = "", valueColor: Color = TextMain, content: @Composable ColumnScope.() -> Unit) {
    Card(colors = CardDefaults.cardColors(containerColor = Panel), shape = RoundedCornerShape(10.dp)) {
        Column(Modifier.fillMaxWidth().padding(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(title, color = TextMain, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(value, color = valueColor, fontWeight = FontWeight.Bold, fontSize = 18.sp)
            }
            Spacer(Modifier.height(10.dp))
            content()
        }
    }
}

@Composable
private fun Stats(rows: List<Pair<String, String>>) {
    rows.forEach { (label, value) ->
        Row(Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
            Text(label, color = Dim, fontSize = 13.sp, modifier = Modifier.weight(1f))
            Text(value, color = TextMain, fontSize = 13.sp)
        }
    }
}

@Composable
private fun Sparkline(a: List<Float>, b: List<Float>, modifier: Modifier, colorA: Color = CpuBlue, colorB: Color = GpuOrange) {
    Canvas(modifier.clip(RoundedCornerShape(4.dp)).background(Color(0xFF111116))) {
        for (i in 1..3) drawLine(Frame, Offset(0f, size.height * i / 4), Offset(size.width, size.height * i / 4), 1f)
        fun line(values: List<Float>, color: Color) {
            if (values.size < 2) return
            val path = Path()
            val step = size.width / (CAPACITY - 1)
            val start = CAPACITY - values.size
            var moved = false
            values.forEachIndexed { i, v ->
                if (v.isNaN()) { moved = false; return@forEachIndexed }
                val x = (start + i) * step
                val y = size.height * (1f - v.coerceIn(0f, 100f) / 100f)
                if (moved) path.lineTo(x, y) else { path.moveTo(x, y); moved = true }
            }
            drawPath(path, color, style = Stroke(width = 2.5f))
        }
        line(a, colorA)
        line(b, colorB)
    }
}

private const val CAPACITY = 120
private const val GIB = 1073741824.0

@Composable
private fun ThreadBars(threads: JSONArray?) {
    if (threads == null || threads.length() == 0) return
    val n = threads.length().coerceAtMost(256)
    Row(Modifier.fillMaxWidth().height(36.dp), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.Bottom) {
        for (i in 0 until n) {
            val v = threads.optDouble(i, 0.0).toFloat().coerceIn(0f, 100f)
            Box(Modifier.weight(1f).fillMaxHeight().background(Color(0xFF1F1F25))) {
                Box(Modifier.fillMaxWidth().fillMaxHeight(maxOf(0.03f, v / 100f)).align(Alignment.BottomCenter)
                    .background(if (v > 85) Bad else if (v > 60) Warn else Good))
            }
        }
    }
}

private fun used(mem: JSONObject): Double = mem.optDouble("total", 0.0) - mem.optDouble("available", 0.0)
private fun gpuMemory(mem: JSONObject?): Double? {
    if (mem == null) return null
    val g = mem.optDouble("gtt_used", 0.0).let { if (it.isNaN()) 0.0 else it } + mem.optDouble("vram_used", 0.0).let { if (it.isNaN()) 0.0 else it }
    return if (g > 0) g else null
}

@Composable
private fun MemoryBar(mem: JSONObject?) {
    if (mem == null) return
    val total = mem.optDouble("total", 0.0)
    if (total <= 0) return
    val usedFraction = (used(mem) / total).toFloat().coerceIn(0f, 1f)
    val gpuFraction = ((gpuMemory(mem) ?: 0.0) / total).toFloat().coerceIn(0f, usedFraction)
    Row(Modifier.fillMaxWidth().height(10.dp).clip(RoundedCornerShape(3.dp)).background(Color(0xFF26262C))) {
        if (usedFraction - gpuFraction > 0) Box(Modifier.weight(usedFraction - gpuFraction).fillMaxHeight().background(CpuBlue))
        if (gpuFraction > 0) Box(Modifier.weight(gpuFraction).fillMaxHeight().background(GpuOrange))
        if (usedFraction < 1f) Spacer(Modifier.weight(1f - usedFraction))
    }
}

@Composable
private fun Processes(list: JSONArray?, count: Int) {
    Section("Top processes", if (count > 0) "$count" else "", Dim) {
        Row {
            Text("Name", color = Dim, fontSize = 12.sp, modifier = Modifier.weight(1f))
            Text("CPU", color = Dim, fontSize = 12.sp, modifier = Modifier.width(56.dp))
            Text("GPU", color = Dim, fontSize = 12.sp, modifier = Modifier.width(48.dp))
            Text("Memory", color = Dim, fontSize = 12.sp, modifier = Modifier.width(72.dp))
        }
        if (list != null) for (i in 0 until list.length().coerceAtMost(12)) {
            val p = list.optJSONObject(i) ?: continue
            Row(Modifier.padding(vertical = 3.dp)) {
                Text(p.optString("name").take(64), color = TextMain, fontSize = 13.sp, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(pct(p, "cpu"), color = CpuBlue, fontSize = 13.sp, modifier = Modifier.width(56.dp))
                Text(pct(p, "gpu"), color = GpuOrange, fontSize = 13.sp, modifier = Modifier.width(48.dp))
                Text(bytes(p.optDouble("rss")), color = TextMain, fontSize = 13.sp, modifier = Modifier.width(72.dp))
            }
        }
    }
}

@Composable
private fun NetAndDisk(sample: JSONObject) {
    Section("Network and disk") {
        val net = sample.optJSONArray("net")
        if (net != null) for (i in 0 until net.length().coerceAtMost(3)) {
            val n = net.optJSONObject(i) ?: continue
            Stats(listOf(n.optString("name").take(32) to "↓ ${rate(n.optDouble("rx_bps"))}  ↑ ${rate(n.optDouble("tx_bps"))}"))
        }
        val disks = sample.optJSONArray("disks")
        val d = disks?.optJSONObject(0)
        if (d != null) Stats(listOf(d.optString("name").take(32) to "R ${rate(d.optDouble("read_bps"))}  W ${rate(d.optDouble("write_bps"))}"))
        val fs = sample.optJSONObject("root_fs")
        if (fs != null) Stats(listOf("Space used" to "${bytes(fs.optDouble("used"))} / ${bytes(fs.optDouble("total"))}"))
    }
}

@Composable
private fun AddDialog(onAdd: (String) -> String?, onDismiss: () -> Unit) {
    var text by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Panel,
        title = { Text("Add a host") },
        text = {
            Column {
                OutlinedTextField(text, { text = it; error = null }, singleLine = true, label = { Text("user@host") },
                    placeholder = { Text("you@sw-nimo") })
                if (error != null) Text(error!!, color = Bad, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
                Text("With Tailscale on, a machine's Tailscale name works. The host needs Python 3 and this phone's key in ~/.ssh/authorized_keys.",
                    color = Dim, fontSize = 12.sp, modifier = Modifier.padding(top = 8.dp))
            }
        },
        confirmButton = { TextButton(onClick = { error = onAdd(text); if (error == null) onDismiss() }) { Text("Add") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
private fun KeyDialog(key: String, onDismiss: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Panel,
        title = { Text("This phone's SSH key") },
        text = {
            Column {
                Text("Add this line to ~/.ssh/authorized_keys on each machine you want to watch:", color = Dim, fontSize = 13.sp)
                Spacer(Modifier.height(8.dp))
                SelectionContainer { Text(key, color = TextMain, fontFamily = FontFamily.Monospace, fontSize = 11.sp) }
            }
        },
        confirmButton = {
            TextButton(onClick = {
                (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                    .setPrimaryClip(ClipData.newPlainText("auspex public key", key))
            }) { Text("Copy") }
        },
        dismissButton = {
            TextButton(onClick = {
                context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain")
                    .putExtra(Intent.EXTRA_TEXT, key), "Share the key"))
            }) { Text("Share") }
        },
    )
}

private fun pct(obj: JSONObject?, key: String): String {
    if (obj == null || obj.isNull(key)) return "—"
    val v = obj.optDouble(key)
    return if (v.isNaN()) "—" else "${v.roundToInt()}%"
}

private fun num(obj: JSONObject?, key: String, unit: String, digits: Int = 0): String {
    if (obj == null || obj.isNull(key)) return "—"
    val v = obj.optDouble(key)
    return if (v.isNaN()) "—" else "%.${digits}f%s".format(v, unit)
}

private fun temp(v: Double?): String = if (v == null || v.isNaN()) "—" else "${v.roundToInt()} °C"

private fun bytes(v: Double?): String {
    if (v == null || v.isNaN()) return "—"
    val units = listOf("B", "KiB", "MiB", "GiB", "TiB")
    var x = v
    var u = 0
    while (x >= 1024 && u < units.size - 1) { x /= 1024; u++ }
    return if (u == 0) "${x.roundToInt()} B" else "%.1f %s".format(x, units[u])
}

private fun rate(v: Double?): String = if (v == null || v.isNaN()) "—" else bytes(v) + "/s"
