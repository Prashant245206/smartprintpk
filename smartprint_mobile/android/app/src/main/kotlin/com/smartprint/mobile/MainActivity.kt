package com.smartprint.mobile

import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.File
import java.security.MessageDigest
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate

class MainActivity : FlutterActivity() {
    private val installerChannel = "com.smartprint.mobile/installer"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, installerChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInstalledAppVersion" -> {
                        try {
                            val info = packageManager.getPackageInfo(packageName, 0)
                            val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                info.longVersionCode
                            } else {
                                @Suppress("DEPRECATION")
                                info.versionCode.toLong()
                            }
                            result.success(
                                mapOf(
                                    "versionName" to (info.versionName ?: ""),
                                    "versionCode" to code,
                                )
                            )
                        } catch (_: Exception) {
                            result.success(null)
                        }
                    }
                    "inspectApkCompatibility" -> {
                        val apkPath = call.argument<String>("apkPath")
                        if (apkPath.isNullOrBlank()) {
                            result.error("ARG_ERROR", "Missing apkPath", null)
                        } else {
                            result.success(inspectApkCompatibility(apkPath))
                        }
                    }
                    "openUnknownSourcesSettings" -> {
                        result.success(openUnknownSourcesSettings())
                    }
                    "saveApkToDownloads" -> {
                        val apkPath = call.argument<String>("apkPath")
                        val fileName = call.argument<String>("fileName") ?: "smartprintpk.apk"
                        if (apkPath.isNullOrBlank()) {
                            result.error("ARG_ERROR", "Missing apkPath", null)
                        } else {
                            try {
                                result.success(saveApkToDownloads(File(apkPath), fileName))
                            } catch (e: Exception) {
                                result.error("SAVE_FAILED", e.message, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun openUnknownSourcesSettings(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val intent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                true
            } else {
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun extractFirstCertDetails(pkgInfo: PackageInfo?): Pair<String, String> {
        if (pkgInfo == null) return "" to ""
        val certBytes: ByteArray? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pkgInfo.signingInfo?.apkContentsSigners?.firstOrNull()?.toByteArray()
                ?: pkgInfo.signatures?.firstOrNull()?.toByteArray()
        } else {
            pkgInfo.signatures?.firstOrNull()?.toByteArray()
        }
        if (certBytes == null) return "" to ""
        val digest = MessageDigest.getInstance("SHA-256").digest(certBytes)
        val sha256 = digest.joinToString(":") { "%02X".format(it) }
        val subject = try {
            val cf = CertificateFactory.getInstance("X.509")
            val cert = cf.generateCertificate(ByteArrayInputStream(certBytes)) as? X509Certificate
            cert?.subjectX500Principal?.name ?: ""
        } catch (_: Exception) {
            ""
        }
        return sha256 to subject
    }

    @Suppress("DEPRECATION")
    private fun inspectApkCompatibility(apkPath: String): Map<String, Any> {
        val canRequest = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            packageManager.canRequestPackageInstalls()
        } else {
            true
        }
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES
        } else {
            PackageManager.GET_SIGNATURES
        }

        val installedInfo = try {
            packageManager.getPackageInfo(packageName, flags)
        } catch (_: Exception) {
            null
        }
        val archiveInfo = try {
            packageManager.getPackageArchiveInfo(apkPath, flags)
        } catch (_: Exception) {
            null
        }

        val (installedSha, _) = extractFirstCertDetails(installedInfo)
        val (apkSha, apkSubject) = extractFirstCertDetails(archiveInfo)

        val installedVer = if (installedInfo != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) installedInfo.longVersionCode
            else installedInfo.versionCode.toLong()
        } else 0L

        val archiveVer = if (archiveInfo != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) archiveInfo.longVersionCode
            else archiveInfo.versionCode.toLong()
        } else 0L

        val apkValid = archiveInfo != null && apkSha.isNotEmpty()
        val samePackage = archiveInfo?.packageName == packageName
        val signatureMatches = installedSha.isNotEmpty() && apkSha.isNotEmpty() && installedSha == apkSha
        val isDowngrade = apkValid && installedVer > 0L && archiveVer > 0L && archiveVer < installedVer
        val apkIsDebugSigned = apkSubject.contains("Android Debug", ignoreCase = true)

        return mapOf(
            "canRequestInstalls" to canRequest,
            "apkValid" to apkValid,
            "samePackage" to samePackage,
            "signatureMatches" to signatureMatches,
            "isDowngrade" to isDowngrade,
            "apkIsDebugSigned" to apkIsDebugSigned,
            "installedSha256" to installedSha,
            "apkSha256" to apkSha,
        )
    }

    private fun saveApkToDownloads(srcFile: File, fileName: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                put(MediaStore.Downloads.MIME_TYPE, "application/vnd.android.package-archive")
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Unable to create Downloads entry.")
            contentResolver.openOutputStream(uri)?.use { out ->
                srcFile.inputStream().use { input -> input.copyTo(out) }
            } ?: throw IllegalStateException("Unable to write APK to Downloads.")
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
            return "Downloads/$fileName"
        }

        @Suppress("DEPRECATION")
        val dlDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        if (!dlDir.exists()) dlDir.mkdirs()
        val outFile = File(dlDir, fileName)
        srcFile.copyTo(outFile, overwrite = true)
        return outFile.absolutePath
    }
}
