package com.gp.myipo

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.IOException
import kotlin.concurrent.thread

/** Saves and opens one user-picked document through the Storage Access Framework. */
class FileTransfer(private val activity: ComponentActivity) {
    private class TooLargeException : IOException()

    private var pending: MethodChannel.Result? = null
    private var bytesToSave: ByteArray? = null
    private var maxBytes = 0

    private val saveLauncher = activity.registerForActivityResult(
        ActivityResultContracts.StartActivityForResult(), ::onSaveTarget,
    )
    private val openLauncher = activity.registerForActivityResult(
        ActivityResultContracts.StartActivityForResult(), ::onOpenTarget,
    )

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.gp.myipo/files").setMethodCallHandler(::onCall)
    }

    private fun onCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "save" && call.method != "open") {
            result.notImplemented()
            return
        }
        if (pending != null) {
            result.error("busy", null, null)
            return
        }
        pending = result
        try {
            if (call.method == "save") {
                bytesToSave = call.argument<ByteArray>("bytes")!!
                saveLauncher.launch(
                    Intent(Intent.ACTION_CREATE_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType(call.argument<String>("mimeType")!!)
                        .putExtra(Intent.EXTRA_TITLE, call.argument<String>("name")!!),
                )
            } else {
                maxBytes = call.argument<Int>("maxBytes")!!
                // File apps label CSV and JSON inconsistently, so allow any type.
                openLauncher.launch(
                    Intent(Intent.ACTION_OPEN_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("*/*"),
                )
            }
        } catch (_: ActivityNotFoundException) {
            finish { it.error("unavailable", null, null) }
        }
    }

    private fun onSaveTarget(activityResult: ActivityResult) {
        val uri = activityResult.pickedUri()
        val bytes = bytesToSave
        if (uri == null) {
            finish { it.success(false) }
            return
        }
        inBackground {
            try {
                // Null after the app was restarted behind the picker.
                if (bytes == null) throw IOException()
                val stream = activity.contentResolver.openOutputStream(uri, "wt")
                    ?: throw IOException()
                stream.use { it.write(bytes) }
                return@inBackground { it.success(true) }
            } catch (e: Exception) {
                // Do not leave a half-written backup that looks usable.
                runCatching { DocumentsContract.deleteDocument(activity.contentResolver, uri) }
                throw e
            }
        }
    }

    private fun onOpenTarget(activityResult: ActivityResult) {
        val uri = activityResult.pickedUri()
        if (uri == null) {
            finish { it.success(null) }
            return
        }
        inBackground {
            val bytes = read(uri)
            return@inBackground { it.success(bytes) }
        }
    }

    private fun read(uri: Uri): ByteArray {
        val stream = activity.contentResolver.openInputStream(uri) ?: throw IOException()
        return stream.use { input ->
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(16 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                output.write(buffer, 0, count)
                if (output.size() > maxBytes) throw TooLargeException()
            }
            output.toByteArray()
        }
    }

    private fun inBackground(work: () -> (MethodChannel.Result) -> Unit) {
        thread {
            val reply: (MethodChannel.Result) -> Unit = try {
                work()
            } catch (_: TooLargeException) {
                { it.error("too_large", null, null) }
            } catch (_: Exception) {
                { it.error("io", null, null) }
            }
            activity.runOnUiThread { finish(reply) }
        }
    }

    private fun finish(reply: (MethodChannel.Result) -> Unit) {
        val result = pending
        pending = null
        bytesToSave = null
        result?.let(reply)
    }

    private fun ActivityResult.pickedUri(): Uri? =
        if (resultCode == Activity.RESULT_OK) data?.data else null
}
