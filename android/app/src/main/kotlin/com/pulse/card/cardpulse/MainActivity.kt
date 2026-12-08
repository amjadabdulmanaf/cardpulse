package com.pulse.card.cardpulse

import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val channelName = "com.pulse.card.cardpulse/sms"
    private val appChannelName = "com.pulse.card.cardpulse/app"

    // Content-provider queries can take hundreds of ms on large inboxes, so they must never
    // run on the platform (UI) thread. A single worker also serialises overlapping scans.
    private val smsExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // App metadata (replaces the package_info_plus plugin).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appChannelName).setMethodCallHandler { call, result ->
            if (call.method == "getAppVersion") {
                try {
                    val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
                    } else {
                        @Suppress("DEPRECATION")
                        packageManager.getPackageInfo(packageName, 0)
                    }
                    result.success(info.versionName ?: "")
                } catch (e: Exception) {
                    result.error("VERSION_ERROR", e.localizedMessage, null)
                }
            } else {
                result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
            if (call.method != "getSmsMessages") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            if (ContextCompat.checkSelfPermission(this, android.Manifest.permission.READ_SMS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                result.error("PERMISSION_DENIED", "SMS permission not granted", null)
                return@setMethodCallHandler
            }

            val sinceMillis = (call.argument<Number>("sinceMillis"))?.toLong() ?: 0L

            smsExecutor.execute {
                try {
                    val messages = readSmsAndMmsInbox(sinceMillis)
                    mainHandler.post { result.success(messages) }
                } catch (e: Exception) {
                    mainHandler.post { result.error("SMS_ERROR", e.localizedMessage, null) }
                }
            }
        }
    }

    override fun onDestroy() {
        smsExecutor.shutdown()
        super.onDestroy()
    }

    private fun readSmsAndMmsInbox(sinceMillis: Long): List<Map<String, Any>> {
        val messages = mutableListOf<Map<String, Any>>()

        // 1. Read SMS Inbox (SMS "date" column is in milliseconds)
        try {
            val uri = Uri.parse("content://sms/inbox")
            val projection = arrayOf("body", "date")
            val selection = if (sinceMillis > 0) "date >= ?" else null
            val selectionArgs = if (sinceMillis > 0) arrayOf(sinceMillis.toString()) else null
            contentResolver.query(uri, projection, selection, selectionArgs, "date DESC LIMIT 400")?.use { cursor ->
                val bodyIdx = cursor.getColumnIndex("body")
                val dateIdx = cursor.getColumnIndex("date")

                while (cursor.moveToNext()) {
                    val body = if (bodyIdx != -1) cursor.getString(bodyIdx) ?: "" else ""
                    val date = if (dateIdx != -1) cursor.getLong(dateIdx) else 0L

                    if (body.isNotEmpty()) {
                        messages.add(hashMapOf("address" to "", "body" to body, "date" to date))
                    }
                }
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }

        // 2. Read MMS / RCS Text Parts (e.g. Google Messages RCS). MMS "date" is in seconds.
        try {
            val mmsUri = Uri.parse("content://mms")
            val mmsProjection = arrayOf("_id", "date")
            val sinceSeconds = sinceMillis / 1000L
            val selection = if (sinceMillis > 0) "date >= ?" else null
            val selectionArgs = if (sinceMillis > 0) arrayOf(sinceSeconds.toString()) else null

            val mmsDates = LinkedHashMap<String, Long>()
            contentResolver.query(mmsUri, mmsProjection, selection, selectionArgs, "date DESC LIMIT 150")?.use { cursor ->
                val idIdx = cursor.getColumnIndex("_id")
                val dateIdx = cursor.getColumnIndex("date")
                while (cursor.moveToNext()) {
                    val mmsId = if (idIdx != -1) cursor.getString(idIdx) else continue
                    var date = if (dateIdx != -1) cursor.getLong(dateIdx) else 0L
                    if (date in 1..9999999999L) { // MMS timestamp is in seconds
                        date *= 1000L
                    }
                    mmsDates[mmsId] = date
                }
            }

            if (mmsDates.isNotEmpty()) {
                // One query for all text parts instead of one query per MMS message.
                val placeholders = mmsDates.keys.joinToString(",") { "?" }
                val partSelection = "ct = 'text/plain' AND mid IN ($placeholders)"
                contentResolver.query(
                    Uri.parse("content://mms/part"),
                    arrayOf("mid", "text"),
                    partSelection,
                    mmsDates.keys.toTypedArray(),
                    null
                )?.use { partCursor ->
                    val midIdx = partCursor.getColumnIndex("mid")
                    val textIdx = partCursor.getColumnIndex("text")
                    while (partCursor.moveToNext()) {
                        val mid = if (midIdx != -1) partCursor.getString(midIdx) ?: continue else continue
                        val body = if (textIdx != -1) partCursor.getString(textIdx) ?: "" else ""
                        if (body.isNotEmpty()) {
                            val date = mmsDates[mid] ?: 0L
                            messages.add(
                                hashMapOf(
                                    "address" to "RCS",
                                    "body" to body,
                                    "date" to if (date > 0) date else System.currentTimeMillis()
                                )
                            )
                        }
                    }
                }
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }

        // Sort combined list descending by date
        messages.sortByDescending { (it["date"] as? Long) ?: 0L }
        return messages
    }
}
