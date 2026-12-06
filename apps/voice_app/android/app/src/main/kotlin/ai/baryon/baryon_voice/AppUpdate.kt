package ai.baryon.baryon_voice

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File

/**
 * The native half of in-app updates (Dart: lib/update.dart, lib/update_ui.dart).
 *
 * Dart downloads the APK into [dir] and checks its size and SHA-256 against the manifest. Here we
 * check the file is this app (same package, same signing certificate, the version the manifest
 * named, newer than what is installed) and hand it to Android's package installer. Android always
 * shows its own confirmation; nothing is installed silently.
 */
object AppUpdate {
    fun dir(context: Context): File = File(context.cacheDir, "updates").apply { mkdirs() }

    fun info(context: Context): Map<String, Any> {
        val pkg = context.packageManager.getPackageInfo(context.packageName, 0)
        return mapOf("versionCode" to pkg.longVersionCode, "versionName" to (pkg.versionName ?: ""))
    }

    /** Returns started, permission, or an error code: missing, unreadable, package, version, signature. */
    fun install(activity: Activity, path: String, expectedVersionCode: Long): String {
        val file = File(path)
        val root = dir(activity).canonicalFile
        if (!file.isFile || file.canonicalFile.parentFile != root) return "missing"
        val pm = activity.packageManager
        val archive = pm.getPackageArchiveInfo(file.path, PackageManager.GET_SIGNING_CERTIFICATES)
            ?: return "unreadable".also { file.delete() }
        val installed = pm.getPackageInfo(activity.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
        val problem = when {
            archive.packageName != activity.packageName -> "package"
            archive.longVersionCode != expectedVersionCode || archive.longVersionCode <= installed.longVersionCode -> "version"
            signers(archive) != signers(installed) -> "signature"
            else -> null
        }
        if (problem != null) {
            file.delete()
            return problem
        }
        if (!pm.canRequestPackageInstalls()) {
            // Android asks once per app: "이 출처 허용". The person comes back and taps 업데이트 again.
            activity.startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}"))
            )
            return "permission"
        }
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", file)
        activity.startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        )
        return "started"
    }

    /** A store or distribution page from the manifest, in the browser. */
    fun openUrl(activity: Activity, url: String): Boolean {
        val uri = Uri.parse(url)
        if (uri.scheme != "https" && uri.scheme != "http") return false
        activity.startActivity(Intent(Intent.ACTION_VIEW, uri))
        return true
    }

    /** Old files from earlier updates (the installer has copied them by the time the app restarts). */
    fun clean(context: Context) {
        dir(context).listFiles()?.forEach { it.delete() }
    }

    private fun signers(info: android.content.pm.PackageInfo): Set<String> {
        val signing = info.signingInfo ?: return emptySet()
        val certs = if (signing.hasMultipleSigners()) signing.apkContentsSigners else signing.signingCertificateHistory
        // With key rotation the history holds the old keys too; the current key is the last one.
        val current = if (signing.hasMultipleSigners()) certs.toList() else listOfNotNull(certs.lastOrNull())
        return current.map { java.security.MessageDigest.getInstance("SHA-256").digest(it.toByteArray()).joinToString("") { b -> "%02x".format(b) } }.toSet()
    }
}
