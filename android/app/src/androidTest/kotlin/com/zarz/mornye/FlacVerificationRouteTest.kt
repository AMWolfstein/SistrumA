package com.zarz.mornye

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import androidx.documentfile.provider.DocumentFile
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class FlacVerificationRouteTest {
    private data class Fixtures(
        val valid: ByteArray,
        val truncated: ByteArray,
        val badChecksum: ByteArray,
    )

    private class ResultRecorder : MethodChannel.Result {
        var value: Any? = null
        var error: String? = null
        var notImplemented = false

        override fun success(result: Any?) { value = result }
        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            error = errorMessage ?: errorCode
        }
        override fun notImplemented() { notImplemented = true }
    }

    private val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val authority = "com.mornye.test.documents.lookup"
    private val controlUri = Uri.parse("content://$authority.control")
    private val treeUri = DocumentsContract.buildTreeDocumentUri(authority, "root")
    private val grantFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
        Intent.FLAG_GRANT_WRITE_URI_PERMISSION

    private fun fixtures(): Fixtures {
        val valid = instrumentation.context.assets.open("pcm24-pattern.flac").use {
            it.readBytes()
        }
        assertTrue("FLAC fixture is too short", valid.size > 5000)
        assertTrue("FLAC fixture header", valid.size >= 42 &&
            String(valid, 0, 4, Charsets.US_ASCII) == "fLaC")
        val truncated = valid.copyOfRange(0, valid.size - 5000)
        val badChecksum = valid.copyOf()
        badChecksum[30] = (badChecksum[30].toInt() xor 1).toByte()
        return Fixtures(valid, truncated, badChecksum)
    }

    private fun resetProvider(nonseekable: Boolean): DocumentFile {
        revokeGrant()
        context.contentResolver.call(controlUri, "lookup.reset", null, Bundle().apply {
            putInt("count", 0)
            putString("targetPackage", context.packageName)
            putBoolean("persistable", true)
            putBoolean("nonseekable", nonseekable)
        })
        context.contentResolver.takePersistableUriPermission(treeUri, grantFlags)
        return requireNotNull(DocumentFile.fromTreeUri(context, treeUri))
    }

    private fun writeDocument(root: DocumentFile, name: String, bytes: ByteArray): String {
        val uri = requireNotNull(
            DocumentsContract.createDocument(context.contentResolver, root.uri, "audio/flac", name),
        ) { "Could not create $name" }
        context.contentResolver.openOutputStream(uri, "wt")!!.use { it.write(bytes) }
        val read = context.contentResolver.openInputStream(uri)!!.use { it.readBytes() }
        assertTrue("$name did not retain its fixture bytes", read.contentEquals(bytes))
        return uri.toString()
    }

    private fun writeSafFixtures(root: DocumentFile, fixtures: Fixtures): Map<String, String> =
        mapOf(
            "valid" to writeDocument(root, "valid.flac", fixtures.valid),
            "truncated" to writeDocument(root, "truncated.flac", fixtures.truncated),
            "checksum" to writeDocument(root, "checksum.flac", fixtures.badChecksum),
        )

    private fun writeLocalFixtures(dir: File, fixtures: Fixtures): Map<String, String> {
        fun path(name: String, bytes: ByteArray): String =
            File(dir, name).apply { writeBytes(bytes) }.path
        return mapOf(
            "valid" to path("valid.flac", fixtures.valid),
            "truncated" to path("truncated.flac", fixtures.truncated),
            "checksum" to path("checksum.flac", fixtures.badChecksum),
        )
    }

    private fun request(activity: MainActivity, path: String): JSONObject {
        val recorder = ResultRecorder()
        runBlocking {
            withTimeout(10_000) {
                activity.handleVerifyFlacAudio(
                    MethodCall("verifyFlacAudio", mapOf("file_path" to path)),
                    recorder,
                )
            }
        }
        assertFalse("verifyFlacAudio was not implemented", recorder.notImplemented)
        assertNull("verifyFlacAudio channel error: ${recorder.error}", recorder.error)
        val raw = recorder.value as? String
            ?: throw AssertionError("verifyFlacAudio returned ${recorder.value}")
        return JSONObject(raw)
    }

    private fun assertValid(activity: MainActivity, path: String, route: String) {
        val reply = request(activity, path)
        assertFalse("$route valid FLAC returned an error: $reply", reply.has("error"))
        assertTrue("$route valid FLAC was rejected: $reply", reply.optBoolean("flac_audio_valid", false))
    }

    private fun assertRejected(activity: MainActivity, path: String, route: String) {
        val reply = request(activity, path)
        assertFalse("$route damaged FLAC was accepted: $reply", reply.optBoolean("flac_audio_valid", false))
    }

    private fun assertFixtures(
        activity: MainActivity,
        paths: Map<String, String>,
        route: String,
    ) {
        assertValid(activity, paths.getValue("valid"), route)
        assertRejected(activity, paths.getValue("truncated"), "$route truncated")
        assertRejected(activity, paths.getValue("checksum"), "$route checksum-invalid")
    }

    private fun revokeGrant() {
        if (context.contentResolver.persistedUriPermissions.any { it.uri == treeUri }) {
            context.contentResolver.releasePersistableUriPermission(treeUri, grantFlags)
        }
        context.revokeUriPermission(treeUri, grantFlags)
    }

    private fun awaitBackend(timeoutMs: Long = 15_000) {
        val deadline = android.os.SystemClock.elapsedRealtime() + timeoutMs
        while (RustCoreBackend.manager == null &&
            android.os.SystemClock.elapsedRealtime() < deadline) {
            Thread.sleep(50)
        }
        assertTrue("App backend did not initialize within ${timeoutMs}ms", RustCoreBackend.manager != null)
    }

    private fun cleanupProvider() {
        context.contentResolver.call(controlUri, "lookup.cleanup", null, null)
    }

    @Test(timeout = 120_000)
    fun verifyFlacAudioRouteAcceptsOnlyVerifiedLocalSafAndRevokedInputs() {
        val fixtures = fixtures()
        val localDir = File(context.cacheDir, "verify-flac-${System.nanoTime()}").apply { mkdirs() }
        val activity = instrumentation.startActivitySync(
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as MainActivity
        try {
            awaitBackend()
            assertFixtures(activity, writeLocalFixtures(localDir, fixtures), "local path")

            for (nonseekable in listOf(false, true)) {
                val root = resetProvider(nonseekable)
                val paths = writeSafFixtures(root, fixtures)
                assertFixtures(
                    activity,
                    paths,
                    if (nonseekable) "nonseekable SAF staged copy" else "seekable SAF descriptor",
                )
            }

            val revokedPath = writeSafFixtures(resetProvider(nonseekable = false), fixtures)
                .getValue("valid")
            revokeGrant()
            assertThrows(SecurityException::class.java) {
                context.contentResolver.openFileDescriptor(Uri.parse(revokedPath), "r")?.close()
            }
            val reply = request(activity, revokedPath)
            assertFalse("revoked SAF grant was accepted: $reply", reply.optBoolean("flac_audio_valid", false))
            assertTrue("revoked SAF grant did not fail closed: $reply", reply.optString("error").isNotBlank())
        } finally {
            instrumentation.runOnMainSync { activity.finish() }
            revokeGrant()
            cleanupProvider()
            localDir.deleteRecursively()
        }
    }
}
