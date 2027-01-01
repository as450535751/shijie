package com.shijie.player

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class LiveNetworkInfo(private val context: Context, messenger: BinaryMessenger) {
    private val manager = context.getSystemService(ConnectivityManager::class.java)
    private val power = context.getSystemService(PowerManager::class.java)
    private val channel = MethodChannel(messenger, "duanju/live_network")
    private val handler = Handler(Looper.getMainLooper())
    private var registered = false
    private var screenReceiverRegistered = false
    private var lastState: Map<String, Any?>? = null

    private val dispatch = Runnable {
        if (!registered && !screenReceiverRegistered) return@Runnable
        val state = snapshot()
        if (state != lastState) {
            lastState = state
            channel.invokeMethod("changed", state)
        }
    }

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = schedule()
        override fun onLost(network: Network) = schedule()
        override fun onCapabilitiesChanged(
            network: Network,
            capabilities: NetworkCapabilities,
        ) = schedule()
    }

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = schedule()
    }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "current" -> result.success(snapshot())
                "start" -> {
                    register()
                    val state = snapshot()
                    lastState = state
                    result.success(state)
                }
                "stop" -> {
                    stopMonitoring()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun register() {
        registerScreenReceiver()
        if (registered) return
        val connectivity = manager ?: return
        runCatching {
            connectivity.registerDefaultNetworkCallback(callback)
            registered = true
        }
    }

    private fun snapshot(): Map<String, Any?> {
        val network = manager?.let { connectivity ->
            runCatching {
                val active = connectivity.activeNetwork
                active to active?.let { connectivity.getNetworkCapabilities(it) }
            }.getOrNull()
        }
        val capabilities = network?.second
        val kind = when {
            network == null -> "unknown"
            network.first == null -> "offline"
            capabilities == null -> "unknown"
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "other"
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "other"
        }
        return mapOf(
            "kind" to kind,
            "connected" to (capabilities?.hasCapability(
                NetworkCapabilities.NET_CAPABILITY_INTERNET,
            ) == true),
            "metered" to capabilities?.let {
                !it.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
            },
            "source" to "android",
            "screenOff" to runCatching { power?.isInteractive?.not() }.getOrNull(),
            "monitorsNetwork" to registered,
        )
    }

    private fun registerScreenReceiver() {
        if (screenReceiverRegistered) return
        runCatching {
            val filter = IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_SCREEN_ON)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(
                    screenReceiver,
                    filter,
                    Context.RECEIVER_NOT_EXPORTED,
                )
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                context.registerReceiver(screenReceiver, filter)
            }
            screenReceiverRegistered = true
        }
    }

    private fun schedule() {
        handler.removeCallbacks(dispatch)
        handler.post(dispatch)
    }

    private fun stopMonitoring() {
        if (registered) runCatching { manager?.unregisterNetworkCallback(callback) }
        registered = false
        if (screenReceiverRegistered) {
            runCatching { context.unregisterReceiver(screenReceiver) }
        }
        screenReceiverRegistered = false
        lastState = null
        handler.removeCallbacks(dispatch)
    }

    fun dispose() {
        stopMonitoring()
        channel.setMethodCallHandler(null)
    }
}
