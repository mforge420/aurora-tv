package tv.aurora.player

import android.content.Context
import android.net.VpnService
import android.util.Log
import com.wireguard.android.backend.GoBackend
import com.wireguard.android.backend.Tunnel
import com.wireguard.config.BadConfigException
import com.wireguard.config.Config
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.StringReader
import java.net.InetAddress
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import javax.net.SocketFactory

/**
 * Built-in WireGuard VPN, used only by Lumora (never by other apps on the device) and only
 * for the playlists marked "Use VPN".
 *
 * How the split works: the tunnel carries this app's traffic (IncludedApplications = this app),
 * and requests for playlists without VPN use sockets protected from the tunnel (they go out
 * directly). A request belongs to a VPN playlist when its host is one of the playlist's hosts,
 * or a host such a request was redirected to (providers often hand streams to other servers).
 *
 * The WireGuard config (with its private key) stays in this app's private storage; it never
 * reaches the web UI.
 */
object Vpn {
    private const val TAG = "LumoraVpn"
    private lateinit var app: Context
    private val prefs by lazy { app.getSharedPreferences("vpn", Context.MODE_PRIVATE) }
    private val backend by lazy { GoBackend(app) }
    private val exec = Executors.newSingleThreadExecutor()

    private val tunnel = object : Tunnel {
        override fun getName() = "lumora"
        override fun onStateChange(newState: Tunnel.State) {
            up = newState == Tunnel.State.UP
            state = if (up) "on" else "off"
            changed()
        }
    }

    @Volatile var up = false; private set
    @Volatile private var state = "off"          // off | connecting | on | error
    @Volatile private var error = ""
    @Volatile private var since = 0L
    private val hosts = ConcurrentHashMap.newKeySet<String>()     // hosts of the VPN playlists
    private val learned = ConcurrentHashMap.newKeySet<String>()   // hosts their requests were sent on to

    /** Called on the main thread's behalf whenever the status changes (the activity forwards it to the page). */
    var onChange: (() -> Unit)? = null
    /** Asks the activity to show Android's one-time "allow VPN connection" prompt. */
    var askPermission: (() -> Unit)? = null

    fun init(ctx: Context) {
        if (::app.isInitialized) return
        app = ctx.applicationContext
        hosts.addAll(prefs.getStringSet("hosts", emptySet())!!)
        apply()
    }

    private fun changed() { onChange?.invoke() }

    // ------------------------------------------------------------------ config
    val configured get() = prefs.getString("conf", null) != null

    /** Validates and stores a WireGuard config; returns an error message, or null when it's fine. */
    fun setConfig(text: String, privateKey: String = ""): String? {
        var t = tidy(text)
        if (!t.contains("[Interface]", true) || !t.contains("[Peer]", true))
            return "This doesn't look like a WireGuard config (it needs [Interface] and [Peer] sections)"
        if (privateKey.isNotBlank()) t = withPrivateKey(t, privateKey)
        val cfg = try { parse(t) } catch (e: BadConfigException) { return explain(e) }
                  catch (e: Exception) { return "The config couldn't be read: ${e.message ?: e.javaClass.simpleName}" }
        if (cfg.peers.isEmpty() || cfg.peers.none { it.endpoint.isPresent }) return "The config has no server (Endpoint) in its [Peer] section"
        prefs.edit().putString("conf", t).putLong("at", System.currentTimeMillis()).apply()
        error = ""
        exec.execute { if (up) setUp(false); }
        apply()
        return null
    }

    fun clear() {
        prefs.edit().remove("conf").apply()
        error = ""
        exec.execute { setUp(false); changed() }
    }

    /** The playlist hosts that should use the VPN (from the page, whenever playlists change). */
    fun setHosts(json: String) {
        val list = try { JSONArray(json).let { a -> (0 until a.length()).map { a.getString(it).lowercase().trim() } } } catch (_: Exception) { return }
        val next = list.filter { it.isNotEmpty() }.toSet()
        if (next == hosts.toSet()) { apply(); return }
        hosts.clear(); hosts.addAll(next); learned.clear()
        prefs.edit().putStringSet("hosts", next).apply()
        apply()
    }

    // ------------------------------------------------------------------ config clean-up
    private val keyNames = setOf("privatekey", "publickey", "presharedkey")

    /** Fixes what copying often does to a config: invisible characters, spaces inside keys, URL-safe or hex keys, lost padding. */
    private fun tidy(text: String): String = text
        .replace('\u00A0', ' ').replace(Regex("[\u200B-\u200D\u2060\uFEFF]"), "")
        .lines().joinToString("\n") { l ->
            val name = l.substringBefore('=').trim()
            if (name.lowercase() in keyNames && l.contains('=')) "$name = ${tidyKey(l.substringAfter('='))}" else l.trimEnd()
        }.trim()

    private fun tidyKey(raw: String): String {
        var v = raw.replace(Regex("\\s"), "").removeSurrounding("\"").replace('-', '+').replace('_', '/')
        if (v.matches(Regex("[0-9a-fA-F]{64}")))
            v = android.util.Base64.encodeToString(v.chunked(2).map { it.toInt(16).toByte() }.toByteArray(), android.util.Base64.NO_WRAP)
        if (v.length == 43 && !v.endsWith("=")) v += "="
        return v
    }

    /** Puts the private key in [Interface], replacing an empty or placeholder one. */
    private fun withPrivateKey(text: String, key: String): String {
        val lines = text.lines().filterNot { it.substringBefore('=').trim().equals("PrivateKey", true) }.toMutableList()
        val i = lines.indexOfFirst { it.trim().equals("[Interface]", true) }
        lines.add(i + 1, "PrivateKey = ${tidyKey(key)}")
        return lines.joinToString("\n")
    }

    /** A clear message for a config the WireGuard library rejects (never including the key itself). */
    private fun explain(e: BadConfigException): String {
        val where = e.location.getName().ifEmpty { "a line" }
        val section = "[${e.section.getName()}]"
        return when (e.location) {
            BadConfigException.Location.PRIVATE_KEY ->
                "The PrivateKey in $section is missing or isn't a valid key. Some providers (Surfshark, for example) don't put it in the file: fill in the Private key box with the private key you saved when you generated your key pair."
            BadConfigException.Location.PUBLIC_KEY ->
                "The PublicKey in $section isn't a valid key (it should be 44 characters ending in =). Download the config again."
            BadConfigException.Location.PRE_SHARED_KEY ->
                "The PresharedKey in $section isn't a valid key. Download the config again."
            else -> "$where in $section isn't valid (${e.reason.name.lowercase().replace('_', ' ')}). Download the config again."
        }
    }

    /** Only this app goes through the tunnel, whatever the config says about applications. */
    private fun parse(text: String): Config {
        val lines = text.lines().filterNot { l ->
            val k = l.substringBefore('=').trim().lowercase()
            k == "includedapplications" || k == "excludedapplications"
        }.toMutableList()
        val i = lines.indexOfFirst { it.trim().equals("[Interface]", true) }
        lines.add(i + 1, "IncludedApplications = ${app.packageName}")
        return Config.parse(BufferedReader(StringReader(lines.joinToString("\n"))))
    }

    // ------------------------------------------------------------------ connection
    /** Permission to run a VPN, granted once by the user */
    fun permitted(): Boolean = try { VpnService.prepare(app) == null } catch (_: Exception) { false }
    private val wanted get() = configured && hosts.isNotEmpty()

    /** Connects when a config is set and some playlist uses the VPN; disconnects otherwise. */
    fun apply() {
        exec.execute {
            when {
                wanted && !up -> {
                    if (!permitted()) {
                        state = "permission"; changed()
                        askPermission?.invoke()
                    } else setUp(true)
                }
                !wanted && up -> setUp(false)
                else -> changed()
            }
        }
    }

    /** After the user answered Android's VPN prompt */
    fun permissionResult(ok: Boolean) {
        if (!ok) { state = "error"; error = "Allow the VPN connection when Android asks, or Lumora can't use the VPN"; changed(); return }
        apply()
    }

    fun reconnect() { exec.execute { if (up) setUp(false); }; apply() }

    private fun setUp(on: Boolean) {
        try {
            if (on) {
                val cfg = parse(prefs.getString("conf", null) ?: return)
                state = "connecting"; error = ""; changed()
                backend.setState(tunnel, Tunnel.State.UP, cfg)
                up = true; state = "on"; since = System.currentTimeMillis()
            } else {
                backend.setState(tunnel, Tunnel.State.DOWN, null)
                up = false; state = "off"
            }
        } catch (e: Exception) {
            Log.w(TAG, "VPN ${if (on) "up" else "down"} failed", e)
            up = false
            if (on) { state = "error"; error = e.message ?: e.javaClass.simpleName }
        }
        changed()
    }

    // ------------------------------------------------------------------ status for the page
    fun status(): String {
        val o = JSONObject()
            .put("configured", configured)
            .put("configuredAt", prefs.getLong("at", 0L))
            .put("state", if (!configured) "off" else state)
            .put("error", error)
            .put("playlists", hosts.size)
            .put("permitted", permitted())
        prefs.getString("conf", null)?.let { t ->
            runCatching { parse(t) }.getOrNull()?.let { cfg ->
                o.put("endpoint", cfg.peers.firstNotNullOfOrNull { p -> p.endpoint.orElse(null)?.host } ?: "")
                o.put("address", cfg.`interface`.addresses.joinToString(", ") { it.address.hostAddress ?: "" })
            }
        }
        if (up) runCatching { backend.getStatistics(tunnel) }.getOrNull()?.let { s ->
            o.put("rx", s.totalRx()).put("tx", s.totalTx()).put("since", since)
            val hs = s.peers().maxOfOrNull { s.peer(it)?.latestHandshakeEpochMillis ?: 0L } ?: 0L
            o.put("handshake", hs)
        }
        return o.toString()
    }

    // ------------------------------------------------------------------ routing requests
    /** Should a request to this host use the VPN? */
    fun wants(host: String?): Boolean {
        val h = host?.lowercase() ?: return false
        return h in hosts || h in learned
    }

    /** A host a VPN playlist's request was sent on to (redirect, or a stream listed in its HLS playlist) */
    fun learn(host: String?) { host?.lowercase()?.takeIf { it.isNotEmpty() && hosts.isNotEmpty() }?.let { learned.add(it) } }

    /** Whether a request to this url should bypass the tunnel (VPN running, but not for this playlist) */
    fun bypass(url: String): Boolean = up && !wants(runCatching { java.net.URI(url).host }.getOrNull())

    /** Sockets that don't go through the tunnel. */
    object DirectSockets : SocketFactory() {
        // protect() works from the app that owns the VPN: use the running WireGuard service,
        // or a bare VpnService object (protect() doesn't need a started service)
        private val spare by lazy { object : VpnService() {} }
        private val protector: VpnService get() = try {
            val f = GoBackend::class.java.getDeclaredField("vpnService").apply { isAccessible = true }
            (f.get(null) as? java.util.concurrent.CompletableFuture<*>)?.getNow(null) as? VpnService ?: spare
        } catch (_: Exception) { spare }
        private val plain: SocketFactory = getDefault()
        private fun prep(s: Socket): Socket {
            if (up) try {
                s.bind(null)    // creates the socket's file descriptor so it can be protected
                if (!protector.protect(s)) Log.w(TAG, "protect failed")
            } catch (e: Exception) { Log.w(TAG, "protect failed", e) }
            return s
        }
        override fun createSocket(): Socket = prep(Socket())
        override fun createSocket(host: String, port: Int): Socket = createSocket().apply { connect(java.net.InetSocketAddress(host, port)) }
        override fun createSocket(host: String, port: Int, localHost: InetAddress, localPort: Int): Socket = plain.createSocket(host, port, localHost, localPort)
        override fun createSocket(host: InetAddress, port: Int): Socket = createSocket().apply { connect(java.net.InetSocketAddress(host, port)) }
        override fun createSocket(address: InetAddress, port: Int, localAddress: InetAddress, localPort: Int): Socket = plain.createSocket(address, port, localAddress, localPort)
    }
}
