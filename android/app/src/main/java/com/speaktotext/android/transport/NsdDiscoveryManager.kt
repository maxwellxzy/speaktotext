package com.speaktotext.android.transport

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.net.Inet4Address
import java.net.InetAddress
import java.util.ArrayDeque

data class DiscoveredMac(
    val serviceName: String,
    val host: String,
    val port: Int
)

/**
 * mDNS / Bonjour discovery using NsdManager.discoverServices + serialized resolveService
 * for full backward compatibility from Android 7.0 (API 24) through Android 15 (API 35).
 */
class NsdDiscoveryManager(context: Context) {

    private val appContext = context.applicationContext
    private val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager
    private val wifiManager = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager

    private val _discoveredMacs = MutableStateFlow<List<DiscoveredMac>>(emptyList())
    val discoveredMacs: StateFlow<List<DiscoveredMac>> = _discoveredMacs.asStateFlow()

    private val _isScanning = MutableStateFlow(false)
    val isScanning: StateFlow<Boolean> = _isScanning.asStateFlow()

    private val _errorMessage = MutableStateFlow<String?>(null)
    val errorMessage: StateFlow<String?> = _errorMessage.asStateFlow()

    private val lock = Any()
    private val resolveQueue = ArrayDeque<NsdServiceInfo>()
    private var isResolving = false
    private var activeDiscoveryListener: NsdManager.DiscoveryListener? = null
    private var multicastLock: WifiManager.MulticastLock? = null

    fun startDiscovery() {
        val manager = nsdManager
        if (manager == null) {
            _errorMessage.value = "系统不支持 NSD 网络服务发现"
            return
        }
        stopDiscovery()

        _errorMessage.value = null
        _discoveredMacs.value = emptyList()

        acquireMulticastLock()

        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {
                _isScanning.value = true
            }

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (!serviceInfo.serviceType.contains("_speaktotext._tcp")) return
                enqueueResolve(serviceInfo)
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                val lostName = serviceInfo.serviceName ?: return
                synchronized(lock) {
                    _discoveredMacs.value = _discoveredMacs.value.filterNot { it.serviceName == lostName }
                }
            }

            override fun onDiscoveryStopped(serviceType: String) {
                _isScanning.value = false
            }

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                _isScanning.value = false
                _errorMessage.value = "mDNS 扫描启动失败 (code=$errorCode)"
                releaseMulticastLock()
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                _isScanning.value = false
                releaseMulticastLock()
            }
        }

        synchronized(lock) {
            activeDiscoveryListener = listener
        }
        try {
            manager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (t: Throwable) {
            _isScanning.value = false
            _errorMessage.value = "mDNS 扫描异常: ${t.message}"
            releaseMulticastLock()
        }
    }

    fun stopDiscovery() {
        val listenerToStop: NsdManager.DiscoveryListener?
        synchronized(lock) {
            listenerToStop = activeDiscoveryListener
            activeDiscoveryListener = null
            resolveQueue.clear()
            isResolving = false
        }
        if (listenerToStop != null) {
            try {
                nsdManager?.stopServiceDiscovery(listenerToStop)
            } catch (_: Throwable) {
            }
        }
        _isScanning.value = false
        releaseMulticastLock()
    }

    private fun enqueueResolve(serviceInfo: NsdServiceInfo) {
        synchronized(lock) {
            resolveQueue.addLast(serviceInfo)
            if (!isResolving) {
                resolveNextLocked()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun resolveNextLocked() {
        val manager = nsdManager ?: run {
            isResolving = false
            return
        }
        if (activeDiscoveryListener == null) {
            resolveQueue.clear()
            isResolving = false
            return
        }
        val next = resolveQueue.pollFirst()
        if (next == null) {
            isResolving = false
            return
        }
        isResolving = true

        try {
            manager.resolveService(next, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                    synchronized(lock) {
                        resolveNextLocked()
                    }
                }

                override fun onServiceResolved(resolved: NsdServiceInfo) {
                    val hostAddr = pickBestHostAddress(resolved)
                    val port = resolved.port
                    val name = resolved.serviceName ?: hostAddr ?: "Mac"
                    if (!hostAddr.isNullOrBlank() && port > 0) {
                        val item = DiscoveredMac(
                            serviceName = name,
                            host = hostAddr,
                            port = port
                        )
                        synchronized(lock) {
                            val current = _discoveredMacs.value.toMutableList()
                            val idx = current.indexOfFirst { it.serviceName == item.serviceName }
                            if (idx >= 0) {
                                current[idx] = item
                            } else {
                                current.add(item)
                            }
                            _discoveredMacs.value = current
                        }
                    }
                    synchronized(lock) {
                        resolveNextLocked()
                    }
                }
            })
        } catch (_: Throwable) {
            synchronized(lock) {
                resolveNextLocked()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun pickBestHostAddress(info: NsdServiceInfo): String? {
        val candidates: List<InetAddress> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            info.hostAddresses.ifEmpty { listOfNotNull(info.host) }
        } else {
            listOfNotNull(info.host)
        }
        val nonLoopback = candidates.filterNot { it.isLoopbackAddress }
        val chosen = nonLoopback.firstOrNull { it is Inet4Address }
            ?: nonLoopback.firstOrNull { !it.isLinkLocalAddress }
            ?: nonLoopback.firstOrNull()
            ?: candidates.firstOrNull()
            ?: return null

        // Preserve full hostAddress (including %scope for link-local IPv6) so Socket.connect() works
        return chosen.hostAddress
    }

    private fun acquireMulticastLock() {
        try {
            if (multicastLock == null) {
                multicastLock = wifiManager?.createMulticastLock("SpeakToTextNsd")?.apply {
                    setReferenceCounted(false)
                }
            }
            multicastLock?.takeIf { !it.isHeld }?.acquire()
        } catch (_: Throwable) {
        }
    }

    private fun releaseMulticastLock() {
        try {
            multicastLock?.takeIf { it.isHeld }?.release()
        } catch (_: Throwable) {
        }
    }

    companion object {
        const val SERVICE_TYPE = "_speaktotext._tcp."
    }
}
