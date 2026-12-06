package com.shijie.player

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class AndroidNetworkMonitor(context: Context, messenger: BinaryMessenger) {
    private val manager = context.getSystemService(ConnectivityManager::class.java)
    private val channel = MethodChannel(messenger, "duanju/network")
    private val handler = Handler(Looper.getMainLooper())
    private var lastNetwork: Network? = null
    private var lastWifi = false
    private var registered = false

    private val dispatch = Runnable {
        if (registered) {
            val network = manager?.activeNetwork
            val wifi = isWifi(network)
            if (network != lastNetwork || wifi != lastWifi) {
                lastNetwork = network
                lastWifi = wifi
                channel.invokeMethod("changed", null)
            }
        }
    }

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = schedule()
        override fun onLost(network: Network) = schedule()
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = schedule()
    }

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "start") {
                result.notImplemented()
            } else {
                if (!registered && manager != null) {
                    try {
                        lastNetwork = manager.activeNetwork
                        lastWifi = isWifi(lastNetwork)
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

    private fun isWifi(network: Network?): Boolean =
        manager?.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true

    private fun schedule() {
        handler.removeCallbacks(dispatch)
        handler.postDelayed(dispatch, 250L)
    }

    fun dispose() {
        if (registered) manager?.unregisterNetworkCallback(callback)
        registered = false
        handler.removeCallbacks(dispatch)
        channel.setMethodCallHandler(null)
    }
}
