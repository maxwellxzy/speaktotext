package com.speaktotext.android.transport

import java.net.InetSocketAddress
import java.net.Socket

/**
 * Low-latency Wi-Fi TCP connector with TCP_NODELAY and IPTOS_LOWDELAY.
 */
object WiFiTcpConnector {
    const val DEFAULT_PORT = 19876
    const val USB_LOCALHOST = "127.0.0.1"
    private const val CONNECT_TIMEOUT_MS = 5_000
    private const val SO_TIMEOUT_MS = 15_000 // > 5s heartbeat so dead links surface cleanly
    private const val IPTOS_LOWDELAY = 0x10

    fun open(target: ConnectionTarget.Wifi): UnifiedTransportClient.StreamConnection {
        val socket = Socket()
        try {
            socket.tcpNoDelay = true
            socket.trafficClass = IPTOS_LOWDELAY
            socket.keepAlive = true
            socket.soTimeout = SO_TIMEOUT_MS
            socket.connect(InetSocketAddress(target.host, target.port), CONNECT_TIMEOUT_MS)
            // Re-assert socket options post-connect on devices that reset options on connect
            socket.tcpNoDelay = true
            socket.trafficClass = IPTOS_LOWDELAY
            return UnifiedTransportClient.StreamConnection(
                input = socket.getInputStream(),
                output = socket.getOutputStream(),
                resource = socket
            )
        } catch (t: Throwable) {
            try {
                socket.close()
            } catch (_: Throwable) {
            }
            throw t
        }
    }
}
