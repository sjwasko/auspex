package app.auspex.android

import android.content.Context
import com.jcraft.jsch.ChannelExec
import com.jcraft.jsch.HostKey
import com.jcraft.jsch.JSch
import com.jcraft.jsch.JSchChangedHostKeyException
import com.jcraft.jsch.JSchUnknownHostKeyException
import com.jcraft.jsch.KeyPair
import com.jcraft.jsch.Session
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File

// The phone's own SSH key, made once and kept in the app's private storage.
// Its public half goes into ~/.ssh/authorized_keys on each host, the same as
// for any other machine that watches it.
class Keys(context: Context) {
    private val dir = File(context.filesDir, "ssh").apply { mkdirs() }
    val privateFile = File(dir, "id_ecdsa")
    val publicFile = File(dir, "id_ecdsa.pub")
    val knownHosts = File(dir, "known_hosts").apply { if (!exists()) createNewFile() }

    init {
        if (!privateFile.exists() || !publicFile.exists()) {
            val pair = KeyPair.genKeyPair(JSch(), KeyPair.ECDSA, 256)
            ByteArrayOutputStream().also { pair.writePrivateKey(it); privateFile.writeBytes(it.toByteArray()) }
            ByteArrayOutputStream().also { pair.writePublicKey(it, "auspex@android"); publicFile.writeBytes(it.toByteArray()) }
            pair.dispose()
        }
    }

    val publicKey: String get() = publicFile.readText().trim()

    fun jsch(): JSch = JSch().apply {
        setKnownHosts(knownHosts.absolutePath)
        addIdentity("auspex", privateFile.readBytes(), publicFile.readBytes(), null)
    }

    // Trust a host's key after the user has compared its fingerprint.
    fun trust(key: HostKey) {
        jsch().hostKeyRepository.add(key, null)
    }

    // Forget a host's key, so a changed one can be trusted again.
    fun forget(host: String) {
        jsch().hostKeyRepository.remove(host, null)
    }
}

data class HostState(
    val name: String,
    val status: String = "connecting",   // connecting, live, error, trust, changed
    val error: String? = null,
    val fingerprint: String? = null,
    val hello: JSONObject? = null,
    val sample: JSONObject? = null,
    val cpuHistory: List<Float> = emptyList(),
    val gpuHistory: List<Float> = emptyList(),
)

// One watched host: connects over SSH (a Tailscale name works like any
// other), sends the agent to python3 on stdin, and reads its JSON lines.
// Reconnects on its own with a growing delay, like the desktop app.
class HostConnection(val name: String, private val keys: Keys, private val agent: ByteArray) {
    private val _state = MutableStateFlow(HostState(name))
    val state: StateFlow<HostState> = _state

    @Volatile private var running = true
    @Volatile private var session: Session? = null
    private var pendingKey: HostKey? = null
    private val thread = Thread({ loop() }, "auspex-$name").apply { isDaemon = true; start() }

    private val user: String get() = if ("@" in name) name.substringBefore("@") else "root"
    private val host: String get() = name.substringAfter("@").substringBefore(":")
    private val port: Int get() = name.substringAfter("@").substringAfter(":", "22").toIntOrNull() ?: 22

    fun stop() {
        running = false
        session?.disconnect()
        thread.interrupt()
    }

    fun trustPendingKey() {
        pendingKey?.let { keys.trust(it) }
        pendingKey = null
        thread.interrupt()
    }

    private fun update(change: (HostState) -> HostState) {
        _state.value = change(_state.value)
    }

    private fun loop() {
        var delay = 2000L
        while (running) {
            try {
                run()
                delay = 2000L
            } catch (e: JSchUnknownHostKeyException) {
                pendingKey = session?.hostKey
                update { it.copy(status = "trust", error = null, fingerprint = pendingKey?.getFingerPrint(keys.jsch())) }
                // Wait for the user to trust the key (or remove the host).
                try { Thread.sleep(Long.MAX_VALUE) } catch (_: InterruptedException) {}
                continue
            } catch (e: JSchChangedHostKeyException) {
                update { it.copy(status = "changed", error = "This host's key has changed since you trusted it. If you didn't reinstall it, someone may be in the way.") }
                try { Thread.sleep(Long.MAX_VALUE) } catch (_: InterruptedException) {}
                continue
            } catch (e: Exception) {
                if (!running) break
                update { it.copy(status = "error", error = explain(e)) }
            } finally {
                session?.disconnect()
            }
            try { Thread.sleep(delay) } catch (_: InterruptedException) {}
            delay = (delay * 2).coerceAtMost(30_000L)
        }
    }

    private fun explain(e: Exception): String {
        val message = e.message ?: e.javaClass.simpleName
        return when {
            "Auth fail" in message || "auth" in message.lowercase() ->
                "The host didn't accept this phone's key. Add it to ~/.ssh/authorized_keys for $user there (Key, top right)."
            // JSch wraps the lookup failure, so look at the whole chain.
            generateSequence<Throwable>(e) { it.cause }.any { it is java.net.UnknownHostException } ||
                "unknownhost" in message.lowercase() ->
                "Can't find $host. Is Tailscale on, on this phone?"
            "timeout" in message.lowercase() -> "No answer from $host."
            else -> message.take(200)
        }
    }

    private fun run() {
        update { it.copy(status = "connecting") }
        val s = keys.jsch().getSession(user, host, port)
        session = s
        s.setConfig("StrictHostKeyChecking", "yes")
        s.setConfig("PreferredAuthentications", "publickey")
        s.serverAliveInterval = 10_000
        s.serverAliveCountMax = 3
        s.connect(10_000)
        val channel = s.openChannel("exec") as ChannelExec
        channel.setCommand("exec python3 -I -u -")
        val errors = ByteArrayOutputStream()
        channel.setErrStream(errors)
        val input = channel.inputStream
        val output = channel.outputStream
        channel.connect(10_000)
        output.write(agent)
        output.close()

        val buffer = ByteArrayOutputStream()
        val chunk = ByteArray(16384)
        while (running) {
            val n = input.read(chunk)
            if (n < 0) break
            for (i in 0 until n) {
                val b = chunk[i]
                if (b == '\n'.code.toByte()) {
                    handle(buffer.toString(Charsets.UTF_8.name()))
                    buffer.reset()
                } else if (buffer.size() < MAX_LINE) {
                    buffer.write(b.toInt())
                }
            }
        }
        val last = errors.toString(Charsets.UTF_8.name()).trim().lines().lastOrNull()?.take(200)
        throw RuntimeException(if (last.isNullOrBlank()) "The connection closed." else last)
    }

    private fun handle(line: String) {
        val obj = try { JSONObject(line) } catch (_: Exception) { return }
        when (obj.optString("type")) {
            "hello" -> update { it.copy(hello = obj, error = null) }
            "sample" -> update {
                val cpu = obj.optJSONObject("cpu")?.optDouble("util", Double.NaN)?.toFloat() ?: Float.NaN
                val gpu = obj.optJSONObject("gpu")?.optDouble("busy", Double.NaN)?.toFloat() ?: Float.NaN
                it.copy(status = "live", error = null, sample = obj,
                    cpuHistory = (it.cpuHistory + cpu).takeLast(HISTORY),
                    gpuHistory = (it.gpuHistory + gpu).takeLast(HISTORY))
            }
        }
    }

    companion object {
        const val MAX_LINE = 1 shl 20
        const val HISTORY = 120
    }
}
