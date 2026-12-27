package com.zarz.mornye

import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import androidx.documentfile.provider.DocumentFile
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import org.junit.After
import org.junit.Before
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class NativeDownloadContainerTest {
    private lateinit var backend: CoreBackend
    private lateinit var backendRoot: File

    @Before
    fun initializeBackend() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        backendRoot = File(context.filesDir, "finalizer-test-${System.nanoTime()}").apply { mkdirs() }
        backend = createCoreBackend(context)
        backend.invokeApplication("initExtensionSystem", mapOf(
            "extensions_dir" to File(backendRoot, "sources").apply { mkdirs() }.path,
            "data_dir" to File(backendRoot, "data").apply { mkdirs() }.path,
            "master_key" to "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
            "allowed_directories" to listOf(context.cacheDir.path),
        ))
    }

    @After
    fun closeBackend() {
        backend.invokeApplication("cleanupExtensions", emptyMap<String, Any>())
        backendRoot.deleteRecursively()
    }

    @Test
    fun selectedLibraryFilesCanBeEditedReenrichedAndExportArtworkOutsideDownloadRoot() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = File(context.filesDir, "selected-library-${System.nanoTime()}").apply { mkdirs() }
        try {
            val input = File(directory, "selected.flac")
            val fixture = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
                "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=48000",
                "-t", "0.5", "-c:a", "flac", input.path,
            ))
            assertTrue(fixture.second, fixture.first)
            val artwork = File(directory, "selected.png")
            val bitmap = android.graphics.Bitmap.createBitmap(4, 4, android.graphics.Bitmap.Config.ARGB_8888)
            bitmap.eraseColor(android.graphics.Color.BLUE)
            artwork.outputStream().use { bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
            bitmap.recycle()
            val edit = JSONObject(backend.editFileMetadata(input.path, JSONObject()
                .put("title", "Edited title").put("cover_path", artwork.path)
                .put("replaygain_track_gain", "-7.00 dB").put("replaygain_track_peak", "0.750000").toString()))
            assertTrue(edit.toString(), edit.getBoolean("success"))
            val request = JSONObject().put("file_path", input.path).put("search_online", false)
                .put("track_name", "Enriched title").put("artist_name", "Example artist")
                .put("update_fields", org.json.JSONArray(listOf("track_name")))
            val enriched = JSONObject(backend.reEnrichFile(request.toString()))
            assertTrue(enriched.toString(), enriched.getBoolean("success"))
            val metadata = JSONObject(backend.readFileMetadata(input.path, input.name))
            assertEquals("Enriched title", metadata.getString("title"))
            assertEquals("-7.00 dB", metadata.getString("replaygain_track_gain"))
            val output = File(directory, "export.png")
            backend.extractCoverToFile(input.path, output.path)
            assertTrue(output.readBytes().contentEquals(artwork.readBytes()))
            val library = JSONObject(backend.readAudioMetadata(input.path, input.name, ""))
            assertEquals("Enriched title", library.getString("trackName"))
        } finally { directory.deleteRecursively() }
    }

    @Test
    fun dolbyNamedFilesAreReadAndOnlyMp4IsEdited() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = File(context.cacheDir, "dolby-names-${System.nanoTime()}").apply { mkdirs() }
        try {
            fun encode(name: String, vararg codec: String) = File(directory, name).also { output ->
                val result = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
                    "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=48000",
                    "-t", "0.5", *codec, output.path,
                ))
                assertTrue(result.second, result.first)
            }
            fun assertReadOnly(file: File) {
                val before = file.readBytes()
                val refused = runCatching { backend.editFileMetadata(file.path, """{"title":"Never"}""") }
                val answer = refused.fold({ it }, { it.message.orEmpty() })
                assertTrue(answer, answer.contains("read-only: "))
                assertTrue(before.contentEquals(file.readBytes()))
            }
            // An open descriptor has only the display name to go by.
            fun read(file: File) = JSONObject(backend.readFileMetadata(file.path, file.name)).also { byPath ->
                android.os.ParcelFileDescriptor.open(file, android.os.ParcelFileDescriptor.MODE_READ_ONLY)
                    .use { descriptor ->
                        val opened = JSONObject(com.mornye.backend.readFileMetadata(
                            "/proc/self/fd/${descriptor.fd}", file.name, null,
                        ))
                        assertEquals(byPath.getString("format"), opened.getString("format"))
                    }
            }

            val flac = encode("held.ac4", "-c:a", "flac", "-f", "flac")
            assertEquals("flac", read(flac).getString("format"))
            assertReadOnly(flac)

            val mp4 = encode("held.ec3", "-c:a", "aac", "-f", "mp4")
            val edit = JSONObject(backend.editFileMetadata(mp4.path, """{"title":"Held title"}"""))
            assertTrue(edit.toString(), edit.getBoolean("success"))
            assertEquals("native_m4a", edit.getString("method"))
            assertEquals("Held title", read(mp4).getString("title"))

            // A raw Dolby Digital stream is readable but has no tag writer.
            val frame = ByteArray(768).also { byteArrayOf(0x0b, 0x77, 0, 0, 0x1c, 0x40).copyInto(it) }
            val raw = File(directory, "raw.ac4").apply { writeBytes(frame + frame) }
            assertEquals("ac3", read(raw).getString("format"))
            assertReadOnly(raw)
        } finally { directory.deleteRecursively() }
    }

    private fun finalizeDolbyNamed(
        input: String, name: String, request: JSONObject = JSONObject(), result: JSONObject = JSONObject(),
    ): JSONObject {
        request.put("contract_version", 1).put("item_id", "example-dolby")
            .put("service", "example-provider").put("track_name", "Never written")
            .put("artist_name", "Example artist").put("album_name", "Example album")
            .put("quality", "LOSSLESS").put("embed_metadata", true)
            .put("embed_lyrics", true).put("lyrics_mode", "both").put("embed_replaygain", true)
        if (!request.has("storage_mode")) request.put("storage_mode", "app")
        if (!request.has("output_ext")) {
            request.put("output_ext", ".flac").put("requires_container_conversion", true)
        }
        return NativeDownloadFinalizer.finalize(
            InstrumentationRegistry.getInstrumentation().targetContext, "example-dolby",
            request.toString(), "{}",
            result.put("success", true).put("file_path", input).put("file_name", name)
                .put("lyrics_lrc", "[00:00.00]Example line"),
            "{\"save_download_history\":false}",
        )
    }

    /** Raw Dolby streams, and WAV and FLAC under a Dolby name. */
    private fun readOnlyDolbyFiles(directory: File): List<File> {
        fun frames(name: String, length: Int, vararg header: Int) = File(directory, name).apply {
            val frame = ByteArray(length)
            header.forEachIndexed { index, value -> frame[index] = value.toByte() }
            writeBytes(frame + frame + frame + frame)
        }
        fun encode(name: String, codec: String, format: String) = File(directory, name).also { output ->
            val made = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
                "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=48000",
                "-t", "0.5", "-c:a", codec, "-f", format, output.path,
            ))
            assertTrue(made.second, made.first)
        }
        return listOf(
            frames("raw one.ac3", 768, 0x0b, 0x77, 0, 0, 0x14, 0x40),
            frames("raw two.ec3", 512, 0x0b, 0x77, 0, 0xff, 0x3f, 0x80),
            frames("raw three.EAC3", 512, 0x0b, 0x77, 0, 0xff, 0x3f, 0x80),
            frames("raw four.ac4", 64, 0xac, 0x40, 0, 60),
            encode("wav.ec3", "pcm_s16le", "wav"),
            encode("flac.ac3", "flac", "flac"),
            encode("flac.ac4", "flac", "flac"),
        )
    }

    private val documents = "com.mornye.test.documents.lookup"
    private val documentTree = DocumentsContract.buildTreeDocumentUri(documents, "root")

    private fun resetDocuments(): DocumentFile {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        context.contentResolver.call(Uri.parse("content://$documents.control"), "lookup.reset", null, Bundle().apply {
            putString("targetPackage", context.packageName)
        })
        return requireNotNull(DocumentFile.fromTreeUri(context, documentTree))
    }

    private fun documentBytes(uri: String?): ByteArray? = InstrumentationRegistry.getInstrumentation()
        .targetContext.contentResolver.openInputStream(Uri.parse(requireNotNull(uri)))?.use { it.readBytes() }

    @Test
    fun mp4IsRecognisedWhenAProviderSendsItsHeaderInPieces() {
        fun inPieces(bytes: ByteArray) = object : java.io.ByteArrayInputStream(bytes) {
            override fun read(target: ByteArray, offset: Int, length: Int) =
                super.read(target, offset, minOf(length, 3))
        }
        val mp4 = byteArrayOf(0, 0, 0, 24) + "ftypM4A ".toByteArray()
        assertTrue(isMP4ContainerStream(inPieces(mp4)))
        assertTrue(isMP4ContainerStream(inPieces(mp4.copyOf(8))))
        assertFalse(isMP4ContainerStream(inPieces(mp4.copyOf(7))))
        assertFalse(isMP4ContainerStream(inPieces("RIFF____WAVE".toByteArray())))
        assertFalse(isMP4ContainerStream(inPieces(ByteArray(0))))
        // A provider that keeps answering with no bytes must not hold the download.
        val stalled = object : java.io.ByteArrayInputStream(mp4) {
            var reads = 0
            override fun read(target: ByteArray, offset: Int, length: Int): Int {
                check(++reads < 10) { "reading never ended" }
                return if (reads == 1) super.read(target, offset, 4) else 0
            }
        }
        assertFalse(isMP4ContainerStream(stalled))
    }

    /** Tag writers pick by suffix, so a document's temporary copy has to keep it. */
    @Test
    fun temporaryCopiesKeepTheDolbySuffix() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val source = File(context.cacheDir, "dolby-copy-${System.nanoTime()}").apply { writeText("audio") }
        try {
            for (suffix in dolbyExtensions) {
                for (name in listOf("Song$suffix", "Song${suffix.uppercase()}")) {
                    val copy = File(
                        requireNotNull(
                            context.copyUriToTemp(backend, Uri.fromFile(source), displayName = name),
                        ),
                    )
                    try {
                        assertTrue("$name: ${copy.name}", copy.name.endsWith(suffix))
                        assertEquals("audio", copy.readText())
                    } finally { copy.delete() }
                }
            }
        } finally { source.delete() }
    }

    @Test
    fun finishedAppDownloadUnderADolbyNameIsKeptUnchanged() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = File(context.cacheDir, "dolby-download-${System.nanoTime()}").apply { mkdirs() }
        try {
            for (file in readOnlyDolbyFiles(directory)) {
                val before = file.readBytes()
                val result = finalizeDolbyNamed(file.path, file.name)
                assertTrue("${file.name}: $result", result.getBoolean("success"))
                assertTrue(result.getBoolean("native_finalized"))
                assertFalse(result.toString(), result.has("replaygain") || result.has("replaygain_warning"))
                assertEquals(file.path, result.getString("file_path"))
                assertEquals(file.name, result.getString("file_name"))
                assertTrue(file.name, before.contentEquals(file.readBytes()))
                val lyrics = File(directory, "${file.nameWithoutExtension}.lrc")
                assertEquals("[00:00.00]Example line", lyrics.readText())
                assertTrue(lyrics.delete() && file.delete())
                assertEquals(
                    "nothing else is left behind", emptyList<String>(),
                    directory.list().orEmpty().filter { it.startsWith(file.nameWithoutExtension + "_") || "partial" in it },
                )
            }
        } finally { directory.deleteRecursively() }
    }

    @Test
    fun finishedDocumentDownloadUnderADolbyNameIsKeptUnchanged() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = File(context.cacheDir, "dolby-document-${System.nanoTime()}").apply { mkdirs() }
        try {
            for (file in readOnlyDolbyFiles(directory)) {
                val before = file.readBytes()
                val folder = resetDocuments()
                val uri = requireNotNull(SafDownloadHandler.writeFileToSaf(
                    context, documentTree.toString(), "", file.name, "application/octet-stream", file.path,
                ))
                val request = JSONObject().put("storage_mode", "saf")
                    .put("saf_tree_uri", documentTree.toString()).put("saf_relative_dir", "")
                    .put("saf_file_name", file.name)
                val result = finalizeDolbyNamed(uri, file.name, request)
                assertTrue("${file.name}: $result", result.getBoolean("success"))
                assertEquals("the document is not replaced", uri, result.getString("file_path"))
                assertEquals(file.name, result.getString("file_name"))
                assertTrue(file.name, before.contentEquals(documentBytes(uri)))
                val lyrics = findSafChild(context, folder, "${file.nameWithoutExtension}.lrc")
                assertEquals("[00:00.00]Example line", documentBytes(lyrics?.uri?.toString())?.decodeToString())
            }
        } finally { directory.deleteRecursively() }
    }

    @Test
    fun deferredDocumentPublishUnderADolbyNameCopiesTheSameBytes() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = File(context.cacheDir, "dolby-deferred-${System.nanoTime()}").apply { mkdirs() }
        try {
            for (file in readOnlyDolbyFiles(directory)) {
                val before = file.readBytes()
                val folder = resetDocuments()
                val request = JSONObject().put("storage_mode", "saf").put("defer_saf_publish", true)
                    .put("saf_tree_uri", documentTree.toString()).put("saf_relative_dir", "")
                    .put("saf_file_name", file.name)
                val result = finalizeDolbyNamed(
                    file.path, file.name, request, JSONObject().put("saf_deferred_publish", true),
                )
                assertTrue("${file.name}: $result", result.getBoolean("success"))
                assertTrue(result.getBoolean("saf_deferred_published"))
                val published = result.getString("file_path")
                assertTrue(published, published.startsWith("content://"))
                assertEquals(file.name.lowercase(), result.getString("file_name").lowercase())
                assertTrue(file.name, before.contentEquals(documentBytes(published)))
                assertTrue(findSafChild(context, folder, "${file.nameWithoutExtension}.lrc") != null)
            }
        } finally { directory.deleteRecursively() }
    }

    @Test
    fun mp4DownloadUnderADolbyNameIsStillTaggedAndNeverLost() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = File(context.cacheDir, "dolby-mp4-${System.nanoTime()}").apply { mkdirs() }
        try {
            val mp4 = File(directory, "movie.ec3")
            val made = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
                "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=48000",
                "-t", "0.5", "-c:a", "aac", "-f", "mp4", mp4.path,
            ))
            assertTrue(made.second, made.first)
            val tagged = finalizeDolbyNamed(mp4.path, mp4.name, JSONObject().put("output_ext", ".ec3"))
            assertTrue(tagged.toString(), tagged.getBoolean("success"))
            assertEquals(mp4.path, tagged.getString("file_path"))
            assertTrue(isMP4ContainerFile(mp4.path))
            assertEquals("Never written", JSONObject(backend.readFileMetadata(mp4.path, mp4.name)).getString("title"))

            // The tag writer fails on an MP4 without a movie box.
            val broken = File(directory, "broken.ec3").apply {
                writeBytes(byteArrayOf(0, 0, 0, 16) + "ftypM4A ".toByteArray() + ByteArray(4))
            }
            val before = broken.readBytes()
            val kept = finalizeDolbyNamed(broken.path, broken.name, JSONObject().put("output_ext", ".ec3"))
            assertTrue(kept.toString(), kept.getBoolean("success"))
            assertTrue(before.contentEquals(broken.readBytes()))
        } finally { directory.deleteRecursively() }
    }

    @Test
    fun libraryMetadataReadsAnOpenDescriptorWithoutGrantingItsFilesystemPath() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val artwork = File(backendRoot, "selected-cover.png")
        val bitmap = android.graphics.Bitmap.createBitmap(4, 4, android.graphics.Bitmap.Config.ARGB_8888)
        bitmap.eraseColor(android.graphics.Color.GREEN)
        artwork.outputStream().use { bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
        val input = File(backendRoot, "selected-track.flac")
        val fixture = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
            "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=48000",
            "-i", artwork.path, "-t", "0.5", "-map", "0:a", "-map", "1:v",
            "-c:a", "flac", "-c:v", "copy", "-disposition:v", "attached_pic",
            "-metadata", "title=Document track", input.path,
        ))
        assertTrue(fixture.second, fixture.first)
        val covers = File(context.cacheDir, "descriptor-covers-${System.nanoTime()}").apply { mkdirs() }
        try {
            backend.setLibraryCoverCacheDirectory(covers.path)
            android.os.ParcelFileDescriptor.open(input, android.os.ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
                val result = JSONObject(backend.readAudioMetadata(
                    "/proc/self/fd/${descriptor.fd}", input.name, "content://example/tree/music/selected-track.flac",
                ))
                assertEquals("Document track", result.getString("trackName"))
                assertEquals(48000, result.getInt("sampleRate"))
                assertFalse(result.optBoolean("metadataFromFilename"))
                val cachedCover = File(result.getString("coverPath"))
                assertEquals(covers.canonicalPath, cachedCover.parentFile!!.canonicalPath)
                assertTrue(cachedCover.readBytes().contentEquals(artwork.readBytes()))
                assertTrue(descriptor.statSize > 0)
            }
        } finally { covers.deleteRecursively() }
    }

    @Test
    fun descriptorArtworkExportPreservesOriginalResolutionAndBytes() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = File(context.cacheDir, "original-artwork-${System.nanoTime()}").apply { mkdirs() }
        try {
            for ((width, height, format) in listOf(
                Triple(3000, 3000, android.graphics.Bitmap.CompressFormat.JPEG),
                Triple(4500, 4500, android.graphics.Bitmap.CompressFormat.PNG),
                Triple(3000, 1500, android.graphics.Bitmap.CompressFormat.PNG),
            )) {
                val artwork = File(directory, "cover-$width-$height.img")
                val bitmap = android.graphics.Bitmap.createBitmap(width, height, android.graphics.Bitmap.Config.ARGB_8888)
                try {
                    bitmap.eraseColor(android.graphics.Color.GREEN)
                    artwork.outputStream().use { assertTrue(bitmap.compress(format, 95, it)) }
                } finally { bitmap.recycle() }
                val original = artwork.readBytes()
                val input = File(directory, "track-$width-$height.flac")
                val fixture = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
                    "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=48000",
                    "-i", artwork.path, "-t", "0.1", "-map", "0:a", "-map", "1:v",
                    "-c:a", "flac", "-c:v", "copy", "-disposition:v", "attached_pic", input.path,
                ))
                assertTrue(fixture.second, fixture.first)
                val before = java.security.MessageDigest.getInstance("SHA-256").digest(input.readBytes())
                val exported = File(directory, "export-$width-$height.img")
                android.os.ParcelFileDescriptor.open(input, android.os.ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
                    backend.extractCoverToFile("/proc/self/fd/${descriptor.fd}", exported.path, input.name)
                    assertTrue("$width x $height artwork must remain byte-identical", exported.readBytes().contentEquals(original))
                    val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    android.graphics.BitmapFactory.decodeFile(exported.path, bounds)
                    assertEquals(width, bounds.outWidth)
                    assertEquals(height, bounds.outHeight)
                    assertTrue(descriptor.statSize > 0)
                    if (width == 3000) {
                        val preview = com.mornye.backend.readLibraryMetadataFromDescriptor(
                            descriptor.fd, input.name, "2026-10-09T00:00:00Z", true, null,
                        ).coverBytes
                        android.graphics.BitmapFactory.decodeByteArray(preview, 0, preview.size, bounds)
                        assertEquals(800, bounds.outWidth)
                        assertEquals(if (height == 3000) 800 else 400, bounds.outHeight)
                    }
                }
                assertTrue(before.contentEquals(java.security.MessageDigest.getInstance("SHA-256").digest(input.readBytes())))
            }
        } finally { directory.deleteRecursively() }
    }

    @Test
    fun nativeFormatsPreserveTagsLyricsAndReplayGain() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val root = File(context.cacheDir, "finalizer-parity-${System.nanoTime()}").apply { mkdirs() }
        try {
            for ((extension, encoder) in listOf("mp3" to "libmp3lame", "opus" to "libopus", "flac" to "flac", "m4a" to "aac")) {
                val input = File(root, "track.$extension")
                val fixture = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
                    "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=48000",
                    "-t", "1.5", "-c:a", encoder, input.path,
                ))
                assertTrue(fixture.second, fixture.first)
                val request = JSONObject()
                    .put("contract_version", 1).put("item_id", "example-$extension")
                    .put("service", "example-provider").put("track_name", "Parity test")
                    .put("artist_name", "Example artist").put("album_name", "Example album")
                    .put("album_artist", "Album Artist").put("track_number", 2).put("total_tracks", 10)
                    .put("quality", "LOSSLESS").put("storage_mode", "app")
                    .put("output_ext", ".$extension").put("embed_metadata", true)
                    .put("embed_lyrics", true).put("lyrics_mode", "both")
                    .put("embed_replaygain", true).put("duration_ms", 1500)
                val result = NativeDownloadFinalizer.finalize(
                    context, "example-$extension", request.toString(), "{}",
                    JSONObject().put("success", true).put("file_path", input.path)
                        .put("file_name", input.name).put("lyrics_lrc", "[00:00.00]Example line"),
                    "{\"save_download_history\":false}",
                )
                assertTrue(result.toString(), result.getBoolean("success"))
                assertFalse(result.toString(), result.has("replaygain_warning"))
                assertEquals(1.5, result.getJSONObject("replaygain").getDouble("duration_secs"), 0.001)
                val output = File(result.getString("file_path"))
                assertEquals(extension, output.extension)
                assertEquals("[00:00.00]Example line", File(root, "track.lrc").readText())
                File(root, "track.lrc").delete()
                val probe = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
                    "-hide_banner", "-i", output.path, "-map", "0:a:0", "-f", "null", "-",
                ))
                assertTrue(probe.second, probe.first)
                val gainTag = if (extension == "opus") "r128_track_gain" else "replaygain_track_gain"
                for (tag in listOf("Parity test", "Album Artist", "Example line", gainTag)) {
                    assertTrue("$extension: missing $tag\n${probe.second}", probe.second.contains(tag, ignoreCase = true))
                }
            }
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun requestedFlacUsesTheActualStreamDespiteM4aProviderAndDecryptionHints() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val root = File(context.cacheDir, "lossless-container-${System.nanoTime()}").apply { mkdirs() }
        try {
            for ((codec, requested, expected) in listOf(
                Triple("flac", ".flac", "flac"),
                Triple("flac", ".m4a", "m4a"),
                Triple("aac", ".flac", "m4a"),
            )) {
                val input = File(root, "track-$codec-$expected.m4a")
                val fixture = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
                    "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=48000",
                    "-t", "0.3", "-c:a", codec, "-strict", "-2", "-f", "mp4", input.path,
                ))
                assertTrue(fixture.second, fixture.first)
                assertTrue(isMP4ContainerFile(input.path))
                fun decodedAudio(file: File, name: String): ByteArray {
                    val pcm = File(root, name)
                    val decoded = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
                        "-v", "error", "-i", file.path, "-map", "0:a:0",
                        "-c:a", "pcm_s32le", "-f", "s32le", "-y", pcm.path,
                    ))
                    assertTrue(decoded.second, decoded.first)
                    return pcm.readBytes()
                }
                val before = decodedAudio(input, "before.pcm")
                val request = JSONObject()
                    .put("contract_version", 1).put("item_id", "example-track")
                    .put("service", "example-provider").put("track_name", "Lossless container test")
                    .put("artist_name", "Example artist").put("album_name", "Example album")
                    .put("quality", "LOSSLESS").put("storage_mode", "app")
                    .put("output_ext", requested).put("embed_metadata", true)
                val result = NativeDownloadFinalizer.finalize(
                    context, "example-track", request.toString(), "{}",
                    JSONObject().put("success", true).put("file_path", input.path)
                        .put("file_name", input.name).put("audio_codec", "m4a")
                        .put("output_extension", ".m4a")
                        .put("decryption", JSONObject().put("output_extension", ".m4a")),
                    "{\"save_download_history\":false}",
                )
                assertTrue(result.toString(), result.getBoolean("success"))
                assertTrue(result.toString(), result.getBoolean("native_finalized"))
                val output = File(result.getString("file_path"))
                assertEquals(expected, output.extension)
                assertEquals(".$expected", result.getString("actual_extension"))
                assertEquals(".$expected", result.getString("output_extension"))
                assertEquals(expected, result.getString("actual_container"))
                assertFalse(result.getBoolean("requires_container_conversion"))
                assertEquals(expected == "flac", NativeDownloadFinalizer.isNativeFlacFile(output.path))
                assertEquals(codec, NativeDownloadFinalizer.probePrimaryAudioCodec(output.path))
                assertTrue("$codec -> $expected changed decoded audio", before.contentEquals(decodedAudio(output, "after.pcm")))
                val tags = JSONObject(backend.readFileMetadata(output.path, output.name))
                assertEquals("Lossless container test", tags.getString("title"))
            }
        } finally { root.deleteRecursively() }
    }

    @Test
    fun misnamedMp4IsTaggedAndPublishedAsM4aWithoutOverwritingExistingAudio() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val root = File(context.cacheDir, "container-test-${System.nanoTime()}").apply { mkdirs() }
        try {
            val input = File(root, "track.flac")
            val existing = File(root, "track.m4a").apply { writeText("existing download") }
            val fixture = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
                "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=44100",
                "-t", "0.2", "-c:a", "aac", "-f", "mp4", input.path,
            ))
            assertTrue(fixture.second, fixture.first)
            assertTrue(isMP4ContainerFile(input.path))
            val request = JSONObject()
                .put("contract_version", 1).put("item_id", "example-track")
                .put("service", "example-provider").put("track_name", "Container test")
                .put("artist_name", "Example artist").put("album_name", "Example album")
                .put("quality", "LOSSLESS").put("storage_mode", "app")
                .put("output_ext", ".flac").put("embed_metadata", true)
            val result = NativeDownloadFinalizer.finalize(
                context, "example-track", request.toString(), "{}",
                JSONObject().put("success", true).put("file_path", input.path)
                    .put("file_name", input.name),
                "{\"save_download_history\":false}",
            )
            assertTrue(result.toString(), result.getBoolean("success"))
            assertTrue(result.getBoolean("native_finalized"))
            val output = File(result.getString("file_path"))
            assertEquals("m4a", output.extension)
            assertTrue(output.length() > 0)
            assertTrue(isMP4ContainerFile(output.path))
            assertFalse(input.exists())
            assertEquals("existing download", existing.readText())
            val probe = NativeDownloadFinalizer.runFFmpegArguments(arrayOf(
                "-hide_banner", "-i", output.path, "-map", "0:a:0", "-f", "null", "-",
            ))
            assertTrue(probe.second, probe.first)
            assertTrue(probe.second, probe.second.contains("Container test"))
            assertTrue(probe.second, probe.second.contains("Audio: aac"))
        } finally {
            root.deleteRecursively()
        }
    }
}
