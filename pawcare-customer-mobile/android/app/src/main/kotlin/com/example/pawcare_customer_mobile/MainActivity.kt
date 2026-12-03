package com.example.pawcare_customer_mobile

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "pawcare/dispute_files"
    private val pickRequestCode = 9412
    private val saveRequestCode = 9413
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingPickMax: Int = 3
    private var pendingSaveBytes: ByteArray? = null
    private var pendingSaveResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                val maxCount = ((call.argument<Int>("maxCount")) ?: 3).coerceIn(1, 3)
                when (call.method) {
                    "pickPhotos" -> launchPicker(
                        mimeTypes = arrayOf("image/png", "image/jpeg"),
                        maxCount = maxCount,
                        result = result
                    )
                    "pickDocuments" -> launchPicker(
                        mimeTypes = arrayOf("image/png", "image/jpeg", "application/pdf"),
                        maxCount = maxCount,
                        result = result
                    )
                    "openOrShareFile" -> {
                        val filename = call.argument<String>("filename") ?: "minh-chung.pdf"
                        val mediaType = call.argument<String>("mediaType") ?: "application/pdf"
                        val bytes = call.argument<ByteArray>("bytes")
                        if (bytes == null || pendingSaveResult != null) {
                            result.success(false)
                        } else {
                            pendingSaveBytes = bytes
                            pendingSaveResult = result
                            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = mediaType
                                putExtra(Intent.EXTRA_TITLE, filename)
                            }
                            startActivityForResult(intent, saveRequestCode)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun launchPicker(
        mimeTypes: Array<String>,
        maxCount: Int,
        result: MethodChannel.Result
    ) {
        if (pendingPickResult != null) {
            result.success(emptyList<Map<String, Any>>())
            return
        }
        pendingPickResult = result
        pendingPickMax = maxCount
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, maxCount > 1)
        }
        startActivityForResult(intent, pickRequestCode)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == pickRequestCode) {
            val callback = pendingPickResult
            pendingPickResult = null
            if (resultCode != Activity.RESULT_OK || data == null) {
                callback?.success(emptyList<Map<String, Any>>())
                return
            }
            val uris = mutableListOf<Uri>()
            val clip = data.clipData
            if (clip != null) {
                for (i in 0 until minOf(clip.itemCount, pendingPickMax)) {
                    uris.add(clip.getItemAt(i).uri)
                }
            } else {
                data.data?.let { uris.add(it) }
            }
            val files = mutableListOf<Map<String, Any>>()
            for (uri in uris.take(pendingPickMax)) {
                try {
                    val name = resolveDisplayName(uri) ?: "bang-chung"
                    val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    if (bytes != null) {
                        files.add(mapOf("filename" to name, "bytes" to bytes))
                    }
                } catch (_: Exception) {
                }
            }
            callback?.success(files)
            return
        }
        if (requestCode == saveRequestCode) {
            val callback = pendingSaveResult
            val bytes = pendingSaveBytes
            pendingSaveResult = null
            pendingSaveBytes = null
            if (resultCode == Activity.RESULT_OK && data?.data != null && bytes != null) {
                try {
                    contentResolver.openOutputStream(data.data!!)?.use { it.write(bytes) }
                    callback?.success(true)
                } catch (_: Exception) {
                    callback?.success(false)
                }
            } else {
                callback?.success(false)
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun resolveDisplayName(uri: Uri): String? {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (idx >= 0 && cursor.moveToFirst()) {
                return cursor.getString(idx)
            }
        }
        return uri.lastPathSegment
    }
}
