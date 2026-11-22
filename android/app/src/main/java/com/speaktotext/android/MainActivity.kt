package com.speaktotext.android

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import com.speaktotext.android.ui.MainViewModel
import com.speaktotext.android.ui.SpeakToTextApp
import com.speaktotext.android.ui.theme.SpeakToTextTheme

class MainActivity : ComponentActivity() {
    private val viewModel: MainViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            SpeakToTextTheme {
                SpeakToTextApp(viewModel = viewModel)
            }
        }
    }
}
