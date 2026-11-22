package com.speaktotext.android.util

import android.content.Context
import com.speaktotext.android.transport.WiFiTcpConnector

data class RecentWifiConnection(
    val host: String,
    val port: Int,
    val name: String
)

class AppPreferences(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences("speaktotext_prefs", Context.MODE_PRIVATE)

    var lastWifiHost: String
        get() = prefs.getString(KEY_LAST_WIFI_HOST, "192.168.1.100") ?: "192.168.1.100"
        set(value) = prefs.edit().putString(KEY_LAST_WIFI_HOST, value).apply()

    var lastWifiPort: Int
        get() = prefs.getInt(KEY_LAST_WIFI_PORT, WiFiTcpConnector.DEFAULT_PORT)
        set(value) = prefs.edit().putInt(KEY_LAST_WIFI_PORT, value).apply()

    var lastWifiName: String
        get() = prefs.getString(KEY_LAST_WIFI_NAME, "") ?: ""
        set(value) = prefs.edit().putString(KEY_LAST_WIFI_NAME, value).apply()

    var authToken: String
        get() = prefs.getString(KEY_TOKEN, "") ?: ""
        set(value) = prefs.edit().putString(KEY_TOKEN, value).apply()

    var lastBtAddress: String
        get() = prefs.getString(KEY_LAST_BT_ADDR, "") ?: ""
        set(value) = prefs.edit().putString(KEY_LAST_BT_ADDR, value).apply()

    var lastBtName: String
        get() = prefs.getString(KEY_LAST_BT_NAME, "") ?: ""
        set(value) = prefs.edit().putString(KEY_LAST_BT_NAME, value).apply()

    var useTapToTalk: Boolean
        get() = prefs.getBoolean(KEY_TAP_MODE, false)
        set(value) = prefs.edit().putBoolean(KEY_TAP_MODE, value).apply()

    fun saveWifiConnection(host: String, port: Int, name: String) {
        lastWifiHost = host
        lastWifiPort = port
        lastWifiName = name
    }

    fun getRecentWifiConnection(): RecentWifiConnection? {
        val host = prefs.getString(KEY_LAST_WIFI_HOST, null) ?: return null
        if (host.isBlank()) return null
        val port = prefs.getInt(KEY_LAST_WIFI_PORT, WiFiTcpConnector.DEFAULT_PORT)
        val name = prefs.getString(KEY_LAST_WIFI_NAME, host)?.takeIf { it.isNotBlank() } ?: "$host:$port"
        return RecentWifiConnection(host = host, port = port, name = name)
    }

    fun saveBluetoothConnection(address: String, name: String) {
        lastBtAddress = address
        lastBtName = name
    }

    companion object {
        private const val KEY_LAST_WIFI_HOST = "last_wifi_host"
        private const val KEY_LAST_WIFI_PORT = "last_wifi_port"
        private const val KEY_LAST_WIFI_NAME = "last_wifi_name"
        private const val KEY_TOKEN = "auth_token"
        private const val KEY_LAST_BT_ADDR = "last_bt_addr"
        private const val KEY_LAST_BT_NAME = "last_bt_name"
        private const val KEY_TAP_MODE = "use_tap_mode"
    }
}
