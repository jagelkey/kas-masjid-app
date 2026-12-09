package com.masjidapp.masjid_app

import android.app.DownloadManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATER_CHANNEL)
            .setMethodCallHandler { call, result ->
                try {
                    handleUpdater(call, result)
                } catch (e: Throwable) {
                    result.error("updater", e.message ?: e.javaClass.simpleName, null)
                }
            }
    }

    // ── Pembaruan APK (sideload) ────────────────────────────────────────────
    //
    // Unduhan dijalankan DownloadManager Android, bukan oleh proses aplikasi:
    // ia tetap berjalan saat dialog pembaruan ditutup, aplikasi di-minimize
    // atau dimatikan sistem, dan melanjutkan sendiri ketika jaringan putus
    // lalu kembali. Berkas ditulis ke folder aplikasi di penyimpanan
    // eksternal (`getExternalFilesDir/updates`, tanpa izin penyimpanan) yang
    // dibagikan ke penginstal lewat FileProvider `<applicationId>.updates`.
    private fun handleUpdater(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "appVersion" -> {
                val info = packageManager.getPackageInfo(packageName, 0)
                val code = if (Build.VERSION.SDK_INT >= 28) {
                    info.longVersionCode
                } else {
                    @Suppress("DEPRECATION") info.versionCode.toLong()
                }
                result.success(mapOf("name" to (info.versionName ?: ""), "code" to code))
            }
            "updatesDir" -> result.success(updatesDir().absolutePath)
            "enqueue" -> {
                val url = call.argument<String>("url")!!
                require(url.startsWith("https://")) { "tautan unduhan harus https" }
                val name = call.argument<String>("fileName")!!
                require(name.matches(Regex("^[A-Za-z0-9._-]{1,80}$"))) { "nama berkas tidak sah" }
                File(updatesDir(), name).delete()
                val request = DownloadManager.Request(Uri.parse(url))
                    .setTitle(call.argument<String>("title") ?: "Pembaruan aplikasi")
                    .setDescription(call.argument<String>("description") ?: "")
                    .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE)
                    .setDestinationInExternalFilesDir(this, null, "$UPDATES_DIR/$name")
                    .setAllowedOverMetered(true)
                    .setAllowedOverRoaming(true)
                result.success(downloadManager().enqueue(request))
            }
            "query" -> {
                val id = (call.argument<Number>("id") ?: -1).toLong()
                downloadManager().query(DownloadManager.Query().setFilterById(id)).use { c ->
                    if (!c.moveToFirst()) {
                        result.success(null)
                        return
                    }
                    fun long(col: String) = c.getLong(c.getColumnIndexOrThrow(col))
                    fun int(col: String) = c.getInt(c.getColumnIndexOrThrow(col))
                    result.success(
                        mapOf(
                            "status" to int(DownloadManager.COLUMN_STATUS),
                            "reason" to int(DownloadManager.COLUMN_REASON),
                            "downloaded" to long(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR),
                            "total" to long(DownloadManager.COLUMN_TOTAL_SIZE_BYTES),
                        ),
                    )
                }
            }
            "remove" -> {
                val ids = (call.argument<List<Number>>("ids") ?: emptyList())
                    .map { it.toLong() }.toLongArray()
                if (ids.isNotEmpty()) downloadManager().remove(*ids)
                result.success(null)
            }
            "install" -> {
                val file = File(call.argument<String>("path")!!)
                require(file.canonicalPath.startsWith(updatesDir().canonicalPath + File.separator)) {
                    "berkas di luar folder pembaruan"
                }
                if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                    startActivity(
                        Intent(
                            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:$packageName"),
                        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    )
                    result.success("needs_permission")
                    return
                }
                val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
                startActivity(
                    Intent(Intent.ACTION_VIEW)
                        .setDataAndType(uri, "application/vnd.android.package-archive")
                        .addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_ACTIVITY_NEW_TASK,
                        ),
                )
                result.success("started")
            }
            else -> result.notImplemented()
        }
    }

    private fun downloadManager() =
        getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager

    // DownloadManager menulis ke getExternalFilesDir dan FileProvider
    // (update_paths.xml) hanya membagikan folder itu. Jatuh ke filesDir
    // membuat Dart mencari berkas di folder yang SALAH dan penginstal menolak
    // uri-nya — kedua gejalanya senyap, jadi lebih baik gagal terang.
    private fun updatesDir(): File {
        val luar = getExternalFilesDir(null)
            ?: throw IllegalStateException("penyimpanan eksternal tidak tersedia")
        return File(luar, UPDATES_DIR).apply { mkdirs() }
    }

    companion object {
        private const val UPDATER_CHANNEL = "com.masjidapp.masjid_app/updater"
        private const val UPDATES_DIR = "updates"
    }
}
