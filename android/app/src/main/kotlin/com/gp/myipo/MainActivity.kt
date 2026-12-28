package com.gp.myipo

import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterFragmentActivity() {
    // Registers its activity result launchers, so it must be created with the activity.
    private val fileTransfer = FileTransfer(this)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        fileTransfer.attach(flutterEngine.dartExecutor.binaryMessenger)
    }
}
