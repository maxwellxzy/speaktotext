package com.speaktotext.android.ui

import android.content.Intent
import android.provider.Settings
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Bluetooth
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Usb
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.speaktotext.android.transport.ConnectionState
import com.speaktotext.android.transport.ConnectionTarget
import com.speaktotext.android.transport.PairedBluetoothDevice
import com.speaktotext.android.transport.WiFiTcpConnector
import com.speaktotext.android.ui.theme.LocalSemanticColors

@Composable
fun ConnectScreen(
    state: MainUiState,
    onSelectChannelTab: (ConnectChannelTab) -> Unit,
    onRefreshNsd: () -> Unit,
    onConnectWifi: (host: String, port: Int, displayName: String) -> Unit,
    onConnectUsbDirect: () -> Unit,
    onManualHostChange: (String) -> Unit,
    onManualPortChange: (String) -> Unit,
    onTokenChange: (String) -> Unit,
    onRequestBluetoothPermission: () -> Unit,
    onRefreshBluetooth: () -> Unit,
    onConnectBluetooth: (PairedBluetoothDevice) -> Unit,
    onDisconnect: () -> Unit,
    onShowMessage: (String) -> Unit,
    onOpenFeedback: () -> Unit,
    onOpenBugFeedback: (String?) -> Unit,
    modifier: Modifier = Modifier
) {
    val semantic = LocalSemanticColors.current

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.surface)
    ) {
        // Top Header
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = "连接 Mac",
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface
            )

            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (state.connectionState is ConnectionState.Connected) {
                    TextButton(
                        onClick = onDisconnect,
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                        modifier = Modifier.height(28.dp)
                    ) {
                        Text("断开当前连接", fontSize = 12.sp, color = semantic.redText)
                    }
                } else {
                    Text(
                        text = "双通道切换",
                        fontFamily = FontFamily.Monospace,
                        fontSize = 11.5.sp,
                        color = semantic.textSecondary
                    )
                }

                TextButton(
                    onClick = onOpenFeedback,
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                    modifier = Modifier.height(28.dp)
                ) {
                    Text(
                        text = "反馈",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.primary
                    )
                }
            }
        }
        HorizontalDivider(color = semantic.hairline, thickness = 1.dp)

        // Material 3 Tabs: Wi-Fi vs Classic Bluetooth
        val selectedIndex = if (state.connectChannelTab == ConnectChannelTab.WIFI) 0 else 1
        TabRow(
            selectedTabIndex = selectedIndex,
            containerColor = MaterialTheme.colorScheme.surface,
            contentColor = MaterialTheme.colorScheme.primary
        ) {
            Tab(
                selected = selectedIndex == 0,
                onClick = { onSelectChannelTab(ConnectChannelTab.WIFI) },
                text = {
                    Text(
                        text = "Wi-Fi 局域网（超低延迟）",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            )
            Tab(
                selected = selectedIndex == 1,
                onClick = { onSelectChannelTab(ConnectChannelTab.BLUETOOTH) },
                text = {
                    Text(
                        text = "经典蓝牙（无网可用）",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            )
        }

        if (state.connectChannelTab == ConnectChannelTab.WIFI) {
            WifiConnectTab(
                state = state,
                onRefreshNsd = onRefreshNsd,
                onConnectWifi = onConnectWifi,
                onConnectUsbDirect = onConnectUsbDirect,
                onManualHostChange = onManualHostChange,
                onManualPortChange = onManualPortChange,
                onTokenChange = onTokenChange,
                onShowMessage = onShowMessage,
                onOpenBugFeedback = onOpenBugFeedback
            )
        } else {
            BluetoothConnectTab(
                state = state,
                onRequestBluetoothPermission = onRequestBluetoothPermission,
                onRefreshBluetooth = onRefreshBluetooth,
                onConnectBluetooth = onConnectBluetooth,
                onOpenBugFeedback = onOpenBugFeedback
            )
        }
    }
}

@Composable
private fun WifiConnectTab(
    state: MainUiState,
    onRefreshNsd: () -> Unit,
    onConnectWifi: (host: String, port: Int, displayName: String) -> Unit,
    onConnectUsbDirect: () -> Unit,
    onManualHostChange: (String) -> Unit,
    onManualPortChange: (String) -> Unit,
    onTokenChange: (String) -> Unit,
    onShowMessage: (String) -> Unit,
    onOpenBugFeedback: (String?) -> Unit
) {
    val semantic = LocalSemanticColors.current
    val clipboard = LocalClipboardManager.current
    var manualExpanded by remember { mutableStateOf(false) }

    val activeWifi = (state.connectionState as? ConnectionState.Connected)?.target as? ConnectionTarget.Wifi
    val connectingWifi = (state.connectionState as? ConnectionState.Connecting)?.target as? ConnectionTarget.Wifi

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // NSD Discovery Header
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = "mDNS 自动发现的 Mac",
                fontSize = 12.5.sp,
                color = semantic.textSecondary
            )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text(
                    text = if (state.isNsdScanning) "扫描中…" else "未扫描",
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    color = if (state.isNsdScanning) semantic.wifiGreenText else semantic.textMuted
                )
                TextButton(
                    onClick = onRefreshNsd,
                    contentPadding = PaddingValues(horizontal = 6.dp, vertical = 2.dp),
                    modifier = Modifier.height(26.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Refresh,
                        contentDescription = "重新扫描",
                        modifier = Modifier.size(14.dp)
                    )
                    Spacer(Modifier.width(3.dp))
                    Text("刷新", fontSize = 12.sp)
                }
            }
        }

        val disconnectErr = (state.connectionState as? ConnectionState.Disconnected)?.reason
            ?.takeIf { it.isNotBlank() && it != MainViewModel.MANUAL_DISCONNECT_REASON }
        val activeWifiError = state.nsdError?.takeIf { it.isNotBlank() } ?: disconnectErr
        if (!activeWifiError.isNullOrBlank()) {
            Surface(
                color = semantic.redSoft,
                shape = RoundedCornerShape(10.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(
                        text = activeWifiError,
                        color = semantic.redText,
                        fontSize = 12.sp,
                        modifier = Modifier.weight(1f)
                    )
                    TextButton(
                        onClick = { onOpenBugFeedback(activeWifiError) },
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                        modifier = Modifier.height(26.dp)
                    ) {
                        Text(
                            text = "反馈此问题",
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = semantic.redText
                        )
                    }
                }
            }
        }

        if (state.discoveredMacs.isEmpty()) {
            Surface(
                color = MaterialTheme.colorScheme.surfaceContainer,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Text(
                        text = if (state.isNsdScanning) "正在局域网搜索 _speaktotext._tcp 服务…" else "暂未发现 Mac",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Medium,
                        color = MaterialTheme.colorScheme.onSurface
                    )
                    Text(
                        text = "请确保手机与 Mac 在同一 Wi-Fi 下，或直接使用下方 USB 直连 / 手动输入 IP。",
                        fontSize = 12.sp,
                        color = semantic.textSecondary
                    )
                }
            }
        } else {
            state.discoveredMacs.forEach { mac ->
                val isConnected = activeWifi?.host == mac.host && activeWifi.port == mac.port
                val isConnecting = connectingWifi?.host == mac.host && connectingWifi.port == mac.port
                DeviceCard(
                    title = mac.serviceName,
                    subtitle = "${mac.host}:${mac.port} · TCP_NODELAY",
                    icon = Icons.Rounded.Wifi,
                    isConnected = isConnected,
                    isConnecting = isConnecting,
                    connectedPillText = "已连接",
                    connectedPillBg = semantic.wifiGreenSoft,
                    connectedPillFg = semantic.wifiGreenText,
                    onClick = { onConnectWifi(mac.host, mac.port, mac.serviceName) }
                )
            }
        }

        // One-tap USB Direct (127.0.0.1:19876) Card
        val isUsbConnected = activeWifi?.host == WiFiTcpConnector.USB_LOCALHOST &&
            activeWifi.port == WiFiTcpConnector.DEFAULT_PORT
        Surface(
            color = MaterialTheme.colorScheme.surfaceContainer,
            shape = RoundedCornerShape(14.dp),
            border = if (isUsbConnected) BorderStroke(1.dp, MaterialTheme.colorScheme.primary) else null,
            modifier = Modifier.fillMaxWidth()
        ) {
            Column(
                modifier = Modifier.padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier.weight(1f)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Usb,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(18.dp)
                        )
                        Text(
                            text = "USB 有线极速通道 (<1ms)",
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                    }
                    Button(
                        onClick = onConnectUsbDirect,
                        shape = RoundedCornerShape(9.dp),
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp),
                        modifier = Modifier.height(32.dp)
                    ) {
                        Text(
                            text = if (isUsbConnected) "重连 USB" else "USB 直连",
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                }
                Text(
                    text = "插上 USB 调试线并在电脑执行下方命令后，点「USB 直连」即可连接 127.0.0.1:${WiFiTcpConnector.DEFAULT_PORT}：",
                    fontSize = 11.5.sp,
                    lineHeight = 17.sp,
                    color = semantic.textSecondary
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(
                        text = "adb reverse tcp:19876 tcp:19876",
                        fontFamily = FontFamily.Monospace,
                        fontSize = 11.5.sp,
                        color = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.weight(1f)
                    )
                    OutlinedButton(
                        onClick = {
                            clipboard.setText(AnnotatedString("adb reverse tcp:19876 tcp:19876"))
                            onShowMessage("已复制：adb reverse tcp:19876 tcp:19876")
                        },
                        shape = RoundedCornerShape(7.dp),
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                        border = BorderStroke(1.dp, semantic.hairline),
                        modifier = Modifier.height(26.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.ContentCopy,
                            contentDescription = "复制",
                            modifier = Modifier.size(12.dp)
                        )
                        Spacer(Modifier.width(4.dp))
                        Text("复制", fontSize = 11.sp)
                    }
                }
            }
        }

        // Recent Connection Quick-Connect
        val recent = state.recentWifi
        if (recent != null && recent.host != WiFiTcpConnector.USB_LOCALHOST) {
            val isRecentConnected = activeWifi?.host == recent.host && activeWifi.port == recent.port
            DeviceCard(
                title = "最近连接：${recent.name}",
                subtitle = "${recent.host}:${recent.port}",
                icon = Icons.Rounded.Wifi,
                isConnected = isRecentConnected,
                isConnecting = connectingWifi?.host == recent.host && connectingWifi.port == recent.port,
                connectedPillText = "已连接",
                connectedPillBg = semantic.wifiGreenSoft,
                connectedPillFg = semantic.wifiGreenText,
                onClick = { onConnectWifi(recent.host, recent.port, recent.name) }
            )
        }

        // Manual IP / Port / Token Form
        Surface(
            color = MaterialTheme.colorScheme.surfaceContainer,
            shape = RoundedCornerShape(14.dp),
            modifier = Modifier.fillMaxWidth()
        ) {
            Column(modifier = Modifier.padding(12.dp)) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(8.dp))
                        .clickable { manualExpanded = !manualExpanded }
                        .padding(vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(
                        text = "手动输入 IP / 端口与配对 Token",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface
                    )
                    Icon(
                        imageVector = if (manualExpanded) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                        contentDescription = null,
                        tint = semantic.textSecondary
                    )
                }

                if (manualExpanded) {
                    Spacer(Modifier.height(10.dp))
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        OutlinedTextField(
                            value = state.manualHost,
                            onValueChange = onManualHostChange,
                            label = { Text("Mac 局域网 IP", fontSize = 12.sp) },
                            singleLine = true,
                            modifier = Modifier.weight(2f)
                        )
                        OutlinedTextField(
                            value = state.manualPort,
                            onValueChange = onManualPortChange,
                            label = { Text("端口", fontSize = 12.sp) },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                            modifier = Modifier.weight(1f)
                        )
                    }
                    Spacer(Modifier.height(8.dp))
                    OutlinedTextField(
                        value = state.authToken,
                        onValueChange = onTokenChange,
                        label = { Text("配对 Token（若 Mac 未设置可留空）", fontSize = 12.sp) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    Spacer(Modifier.height(10.dp))
                    Button(
                        onClick = {
                            val port = state.manualPort.toIntOrNull() ?: WiFiTcpConnector.DEFAULT_PORT
                            onConnectWifi(state.manualHost, port, "Mac (${state.manualHost.trim()})")
                        },
                        shape = RoundedCornerShape(10.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text("通过 TCP_NODELAY 连接", fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }
}

@Composable
private fun BluetoothConnectTab(
    state: MainUiState,
    onRequestBluetoothPermission: () -> Unit,
    onRefreshBluetooth: () -> Unit,
    onConnectBluetooth: (PairedBluetoothDevice) -> Unit,
    onOpenBugFeedback: (String?) -> Unit
) {
    val semantic = LocalSemanticColors.current
    val context = LocalContext.current
    val activeBt = (state.connectionState as? ConnectionState.Connected)?.target as? ConnectionTarget.Bluetooth
    val connectingBt = (state.connectionState as? ConnectionState.Connecting)?.target as? ConnectionTarget.Bluetooth

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = "已配对 Mac（经典蓝牙 RFCOMM）",
                fontSize = 12.5.sp,
                color = semantic.textSecondary
            )
            TextButton(
                onClick = onRefreshBluetooth,
                contentPadding = PaddingValues(horizontal = 6.dp, vertical = 2.dp),
                modifier = Modifier.height(26.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Refresh,
                    contentDescription = "刷新",
                    modifier = Modifier.size(14.dp)
                )
                Spacer(Modifier.width(3.dp))
                Text("刷新", fontSize = 12.sp)
            }
        }

        val disconnectErr = (state.connectionState as? ConnectionState.Disconnected)?.reason
            ?.takeIf { it.isNotBlank() && it != MainViewModel.MANUAL_DISCONNECT_REASON }
        if (!disconnectErr.isNullOrBlank()) {
            Surface(
                color = semantic.redSoft,
                shape = RoundedCornerShape(10.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(
                        text = disconnectErr,
                        color = semantic.redText,
                        fontSize = 12.sp,
                        modifier = Modifier.weight(1f)
                    )
                    TextButton(
                        onClick = { onOpenBugFeedback(disconnectErr) },
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                        modifier = Modifier.height(26.dp)
                    ) {
                        Text(
                            text = "反馈此问题",
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = semantic.redText
                        )
                    }
                }
            }
        }

        if (!state.hasBluetoothPermission) {
            Surface(
                color = semantic.amberSoft,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = "需要授予「附近设备 / 蓝牙」权限才能读取已配对 Mac 列表并建立 RFCOMM 直连。",
                        fontSize = 12.5.sp,
                        color = semantic.amberText
                    )
                    Button(
                        onClick = onRequestBluetoothPermission,
                        shape = RoundedCornerShape(9.dp)
                    ) {
                        Text("授予蓝牙权限")
                    }
                }
            }
        } else if (!state.isBluetoothEnabled) {
            Surface(
                color = semantic.amberSoft,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(
                    text = "手机蓝牙当前未开启，请先在系统设置中打开蓝牙。",
                    fontSize = 12.5.sp,
                    color = semantic.amberText,
                    modifier = Modifier.padding(12.dp)
                )
            }
        } else if (state.pairedBluetoothDevices.isEmpty()) {
            Surface(
                color = MaterialTheme.colorScheme.surfaceContainer,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(
                    text = "未发现已配对蓝牙设备，请先在系统蓝牙设置中与 Mac 完成一次配对。",
                    fontSize = 12.5.sp,
                    color = semantic.textSecondary,
                    modifier = Modifier.padding(14.dp)
                )
            }
        } else {
            state.pairedBluetoothDevices.forEach { device ->
                val isConnected = activeBt?.address == device.address
                val isConnecting = connectingBt?.address == device.address
                DeviceCard(
                    title = device.name,
                    subtitle = "${device.address} · RFCOMM SPP (15~40ms)",
                    icon = Icons.Rounded.Bluetooth,
                    isConnected = isConnected,
                    isConnecting = isConnecting,
                    connectedPillText = "蓝牙直连",
                    connectedPillBg = semantic.btBlueSoft,
                    connectedPillFg = semantic.btBlueText,
                    onClick = { onConnectBluetooth(device) }
                )
            }
        }

        // System Bluetooth Pairing Guide
        Surface(
            color = MaterialTheme.colorScheme.surfaceContainer,
            shape = RoundedCornerShape(14.dp),
            modifier = Modifier.fillMaxWidth()
        ) {
            Column(
                modifier = Modifier.padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Text(
                    text = "系统蓝牙配对引导",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface
                )
                Text(
                    text = "1. 若列表为空，请先在手机与 Mac 的系统「蓝牙」设置中完成一次设备配对。\n" +
                        "2. 确认 Mac 端设置已开启「经典蓝牙 RFCOMM (SPP) 服务」。\n" +
                        "3. 点击上方已配对 Mac 即可无网直连，支持 32KB/s 实时 PCM 音频流。",
                    fontSize = 12.sp,
                    lineHeight = 18.sp,
                    color = semantic.textSecondary
                )
                Spacer(Modifier.height(2.dp))
                OutlinedButton(
                    onClick = {
                        runCatching {
                            context.startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                        }
                    },
                    shape = RoundedCornerShape(9.dp),
                    border = BorderStroke(1.dp, semantic.hairline)
                ) {
                    Text("打开系统蓝牙设置", fontSize = 12.5.sp)
                }
            }
        }
    }
}

@Composable
private fun DeviceCard(
    title: String,
    subtitle: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    isConnected: Boolean,
    isConnecting: Boolean,
    connectedPillText: String,
    connectedPillBg: Color,
    connectedPillFg: Color,
    onClick: () -> Unit
) {
    val semantic = LocalSemanticColors.current
    Surface(
        color = if (isConnected) {
            MaterialTheme.colorScheme.primaryContainer
        } else {
            MaterialTheme.colorScheme.surfaceContainer
        },
        shape = RoundedCornerShape(14.dp),
        border = if (isConnected) BorderStroke(1.dp, MaterialTheme.colorScheme.primary) else null,
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .clickable(enabled = !isConnecting, onClick = onClick)
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 11.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.weight(1f)
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = if (isConnected) MaterialTheme.colorScheme.primary else semantic.textSecondary,
                    modifier = Modifier.size(20.dp)
                )
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = title,
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    Text(
                        text = subtitle,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 11.sp,
                        color = semantic.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
            Spacer(Modifier.width(8.dp))
            when {
                isConnected -> {
                    Surface(
                        color = connectedPillBg,
                        shape = RoundedCornerShape(99.dp)
                    ) {
                        Text(
                            text = connectedPillText,
                            color = connectedPillFg,
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp)
                        )
                    }
                }

                isConnecting -> {
                    Text(
                        text = "连接中…",
                        fontSize = 11.5.sp,
                        fontWeight = FontWeight.Medium,
                        color = semantic.amberText
                    )
                }

                else -> {
                    FilledTonalButton(
                        onClick = onClick,
                        shape = RoundedCornerShape(99.dp),
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp),
                        modifier = Modifier.height(30.dp),
                        colors = ButtonDefaults.filledTonalButtonColors(
                            containerColor = semantic.containerHigh,
                            contentColor = MaterialTheme.colorScheme.onSurface
                        )
                    ) {
                        Text("连接", fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }
}
