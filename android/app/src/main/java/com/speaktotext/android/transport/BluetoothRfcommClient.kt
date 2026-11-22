package com.speaktotext.android.transport

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.Context
import com.speaktotext.android.util.PermissionHelper
import java.io.IOException
import java.util.UUID

data class PairedBluetoothDevice(
    val name: String,
    val address: String
)

/**
 * Classic Bluetooth RFCOMM (SPP) connector with secure-to-insecure fallback
 * for broad compatibility across Android 7–15 and OEM ROMs (e.g. Huawei EMUI/HarmonyOS).
 */
object BluetoothRfcommConnector {
    val SPP_UUID: UUID = UUID.fromString("9A7F3C20-5B4E-4D1A-8E2B-7C1D9E4F6A01")

    fun isBluetoothAvailable(context: Context): Boolean {
        return getAdapter(context) != null
    }

    fun isBluetoothEnabled(context: Context): Boolean {
        return try {
            getAdapter(context)?.isEnabled == true
        } catch (_: SecurityException) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    fun getPairedDevices(context: Context): List<PairedBluetoothDevice> {
        if (!PermissionHelper.hasBluetoothConnectPermission(context)) {
            return emptyList()
        }
        val adapter = getAdapter(context) ?: return emptyList()
        return try {
            adapter.bondedDevices.orEmpty()
                .map { device ->
                    val safeName = try {
                        device.name?.takeIf { it.isNotBlank() } ?: device.address
                    } catch (_: SecurityException) {
                        device.address
                    }
                    PairedBluetoothDevice(
                        name = safeName,
                        address = device.address
                    )
                }
                .sortedBy { it.name.lowercase() }
        } catch (_: SecurityException) {
            emptyList()
        }
    }

    @SuppressLint("MissingPermission")
    fun open(
        context: Context,
        target: ConnectionTarget.Bluetooth
    ): UnifiedTransportClient.StreamConnection {
        if (!PermissionHelper.hasBluetoothConnectPermission(context)) {
            throw SecurityException("缺少蓝牙连接权限，请先授权")
        }
        val adapter = getAdapter(context)
            ?: throw IOException("当前设备不支持经典蓝牙")
        if (!adapter.isEnabled) {
            throw IOException("请先开启手机蓝牙")
        }

        // Cancel discovery if permitted to avoid RFCOMM connection slowdown/failure
        if (PermissionHelper.hasBluetoothScanPermission(context)) {
            try {
                if (adapter.isDiscovering) {
                    adapter.cancelDiscovery()
                }
            } catch (_: SecurityException) {
            }
        }

        val device = adapter.getRemoteDevice(target.address)
        val socket = connectWithFallback(device)
        return UnifiedTransportClient.StreamConnection(
            input = socket.inputStream,
            output = socket.outputStream,
            resource = socket
        )
    }

    @SuppressLint("MissingPermission")
    private fun connectWithFallback(device: android.bluetooth.BluetoothDevice): BluetoothSocket {
        var secureSocket: BluetoothSocket? = null
        try {
            secureSocket = device.createRfcommSocketToServiceRecord(SPP_UUID)
            secureSocket.connect()
            return secureSocket
        } catch (primaryErr: IOException) {
            try {
                secureSocket?.close()
            } catch (_: Throwable) {
            }
            // Fallback to insecure RFCOMM for older Android / OEM compatibility
            var insecureSocket: BluetoothSocket? = null
            try {
                insecureSocket = device.createInsecureRfcommSocketToServiceRecord(SPP_UUID)
                insecureSocket.connect()
                return insecureSocket
            } catch (fallbackErr: IOException) {
                try {
                    insecureSocket?.close()
                } catch (_: Throwable) {
                }
                throw IOException(
                    "蓝牙 RFCOMM 连接失败，请确认 Mac 端已开启蓝牙服务 (${fallbackErr.message ?: primaryErr.message})",
                    fallbackErr
                )
            }
        }
    }

    private fun getAdapter(context: Context): BluetoothAdapter? {
        val manager = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        @Suppress("DEPRECATION")
        return manager?.adapter ?: BluetoothAdapter.getDefaultAdapter()
    }
}
