package com.shijie.player

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class AndroidNetworkMonitor(context: Context, messenger: BinaryMessenger) {
    private data class NetworkState(
        val network: Network?,
        val link: LinkProperties?,
        val validated: Boolean,
        val transports: List<Int>,
    )

    private val manager = context.getSystemService(ConnectivityManager::class.java)
    private val channel = MethodChannel(messenger, "duanju/network")
    private val handler = Handler(Looper.getMainLooper())
    private var lastState: NetworkState? = null
    private var registered = false

    private val dispatch = Runnable {
        if (!registered) return@Runnable
        val state = runCatching { snapshot() }.getOrNull() ?: return@Runnable
        if (state != lastState) {
            lastState = state
            channel.invokeMethod("changed", null)
        }
    }

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = schedule()
        override fun onLost(network: Network) = schedule()
        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) = schedule()
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = schedule()
    }

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "start") {
                result.notImplemented()
            } else {
                if (!registered && manager != null) {
                    try {
                        lastState = snapshot()
                        manager.registerDefaultNetworkCallback(callback)
                        registered = true
                    } catch (_: RuntimeException) {
                        // The activity can still play media without network change notifications.
                    }
                }
                result.success(null)
            }
        }
    }

    private fun snapshot(): NetworkState {
        val network = manager?.activeNetwork
        val capabilities = network?.let { manager.getNetworkCapabilities(it) }
        val transports = listOf(
            NetworkCapabilities.TRANSPORT_WIFI,
            NetworkCapabilities.TRANSPORT_CELLULAR,
            NetworkCapabilities.TRANSPORT_ETHERNET,
            NetworkCapabilities.TRANSPORT_VPN,
        )
        return NetworkState(
            network,
            network?.let { manager.getLinkProperties(it) },
            capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true,
            transports.filter { capabilities?.hasTransport(it) == true },
        )
    }

    private fun schedule() {
        handler.removeCallbacks(dispatch)
        handler.post(dispatch)
    }

    fun dispose() {
        if (registered) runCatching { manager?.unregisterNetworkCallback(callback) }
        registered = false
        handler.removeCallbacks(dispatch)
        channel.setMethodCallHandler(null)
    }
}
