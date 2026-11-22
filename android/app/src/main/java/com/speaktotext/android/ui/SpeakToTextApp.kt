package com.speaktotext.android.ui

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.speaktotext.android.feedback.FeedbackCategory
import com.speaktotext.android.util.PermissionHelper

@Composable
fun SpeakToTextApp(viewModel: MainViewModel) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val snackbarHostState = remember { SnackbarHostState() }

    var hasMicPermission by remember {
        mutableStateOf(PermissionHelper.hasRecordAudioPermission(context))
    }

    val micPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { granted ->
        hasMicPermission = granted
        if (!granted) {
            viewModel.showSnackbar("未授予麦克风权限，无法进行语音输入")
        }
    }

    val btPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestMultiplePermissions()
    ) {
        viewModel.refreshBluetoothState(context)
    }

    val startupPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestMultiplePermissions()
    ) {
        hasMicPermission = PermissionHelper.hasRecordAudioPermission(context)
        viewModel.refreshBluetoothState(context)
    }

    LaunchedEffect(Unit) {
        val needed = PermissionHelper.startupPermissionsToRequest(context)
        if (needed.isNotEmpty()) {
            startupPermissionLauncher.launch(needed)
        }
    }

    LaunchedEffect(state.snackbarMessage) {
        val msg = state.snackbarMessage
        if (!msg.isNullOrBlank()) {
            snackbarHostState.showSnackbar(msg)
            viewModel.consumeSnackbar()
        }
    }

    val currentState by rememberUpdatedState(state)

    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> {
                    hasMicPermission = PermissionHelper.hasRecordAudioPermission(context)
                    viewModel.refreshBluetoothState(context)
                    viewModel.onAppLifecycleChanged(active = true)
                    if (currentState.currentPage == AppPage.CONNECT &&
                        currentState.connectChannelTab == ConnectChannelTab.WIFI
                    ) {
                        viewModel.startNsdDiscovery()
                    }
                }

                Lifecycle.Event.ON_PAUSE -> {
                    viewModel.onAppLifecycleChanged(active = false)
                    viewModel.stopNsdDiscovery()
                }

                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
        }
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.surface,
        snackbarHost = { SnackbarHost(hostState = snackbarHostState) },
        bottomBar = {
            NavigationBar(
                containerColor = MaterialTheme.colorScheme.surfaceContainer
            ) {
                NavigationBarItem(
                    selected = state.currentPage == AppPage.VOICE,
                    onClick = { viewModel.setCurrentPage(AppPage.VOICE) },
                    icon = { Icon(Icons.Rounded.Mic, contentDescription = "语音输入") },
                    label = { Text("语音输入") }
                )
                NavigationBarItem(
                    selected = state.currentPage == AppPage.CONNECT,
                    onClick = { viewModel.setCurrentPage(AppPage.CONNECT) },
                    icon = { Icon(Icons.Rounded.Wifi, contentDescription = "连接 Mac") },
                    label = { Text("连接 Mac") }
                )
            }
        }
    ) { innerPadding ->
        when (state.currentPage) {
            AppPage.VOICE -> VoiceScreen(
                state = state,
                hasMicPermission = hasMicPermission,
                onRequestMicPermission = {
                    micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                },
                onSwitchDevice = { viewModel.setCurrentPage(AppPage.CONNECT) },
                onReconnect = { viewModel.reconnect() },
                onSelectSpeechMode = { viewModel.selectSpeechMode(it) },
                onSelectNoiseMode = { viewModel.selectNoiseMode(it) },
                onToggleAi = { viewModel.toggleAiEnabled() },
                onSelectPreset = { viewModel.selectPreset(it) },
                onSelectTalkMode = { viewModel.setTalkMode(it) },
                onStartRecording = { viewModel.startRecording(context) },
                onSetCancelling = { viewModel.setCancelling(it) },
                onFinishRecording = { viewModel.finishRecording(it) },
                onCopyText = { viewModel.showSnackbar(it) },
                onOpenFeedback = { viewModel.openFeedback(FeedbackCategory.FEATURE) },
                onOpenBugFeedback = { err -> viewModel.openFeedback(FeedbackCategory.BUG, err) },
                onBlockedPtt = { tag -> viewModel.recordBlockedPtt(tag) },
                modifier = Modifier.padding(innerPadding)
            )

            AppPage.CONNECT -> ConnectScreen(
                state = state,
                onSelectChannelTab = { viewModel.setConnectChannelTab(it) },
                onRefreshNsd = { viewModel.startNsdDiscovery() },
                onConnectWifi = { host, port, name -> viewModel.connectWifi(host, port, name) },
                onConnectUsbDirect = { viewModel.connectUsbDirect() },
                onManualHostChange = { viewModel.updateManualHost(it) },
                onManualPortChange = { viewModel.updateManualPort(it) },
                onTokenChange = { viewModel.updateAuthToken(it) },
                onRequestBluetoothPermission = {
                    btPermissionLauncher.launch(PermissionHelper.bluetoothPermissionsToRequest())
                },
                onRefreshBluetooth = { viewModel.refreshBluetoothState(context) },
                onConnectBluetooth = { viewModel.connectBluetooth(it) },
                onDisconnect = { viewModel.disconnect() },
                onShowMessage = { viewModel.showSnackbar(it) },
                onOpenFeedback = { viewModel.openFeedback(FeedbackCategory.FEATURE) },
                onOpenBugFeedback = { err -> viewModel.openFeedback(FeedbackCategory.BUG, err) },
                modifier = Modifier.padding(innerPadding)
            )
        }

        if (state.showFeedbackSheet) {
            FeedbackSheet(
                initialCategory = state.feedbackInitialCategory,
                diagnostics = viewModel.buildDiagnostics(),
                onDismiss = { viewModel.closeFeedback() },
                onShowMessage = { viewModel.showSnackbar(it) }
            )
        }
    }
}
