package com.antonkarpenko.ffmpegkit.ffaudio;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;
import static org.junit.Assert.fail;

import android.app.Activity;
import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.media.AudioFocusRequest;
import android.media.AudioManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Debug;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.ParcelFileDescriptor;
import android.os.ProxyFileDescriptorCallback;
import android.os.storage.StorageManager;
import android.system.ErrnoException;
import android.system.OsConstants;
import android.util.Log;

import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;

import com.antonkarpenko.ffmpegkit.FFmpegKit;
import com.antonkarpenko.ffmpegkit.FFmpegKitConfig;
import com.antonkarpenko.ffmpegkit.FFmpegKitFlutterPlugin;
import com.antonkarpenko.ffmpegkit.FFmpegSession;
import com.antonkarpenko.ffmpegkit.FFmpegSessionCompleteCallback;
import com.antonkarpenko.ffmpegkit.LogRedirectionStrategy;
import com.antonkarpenko.ffmpegkit.ReturnCode;

import org.junit.After;
import org.junit.Assume;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.FileReader;
import java.io.IOException;
import java.io.OutputStream;
import java.io.RandomAccessFile;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

/** The engine beside FFmpegKit: shared FFmpeg state, counters, descriptors, end position, lifecycle. */
@RunWith(AndroidJUnit4.class)
public class FFaudioLifecycleTest {
    private static final String TAG = "MornyeLifecycleTest";
    private static final int RATE = 48000;

    private final Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
    private final File dir = new File(context.getFilesDir(), "ffaudio-lifecycle");

    @Before
    public void prepare() {
        delete(dir);
        assertTrue(dir.mkdirs());
    }

    @After
    public void cleanUp() {
        FFaudioEngine.shutdown();
        delete(dir);
    }

    // ---- shared FFmpeg state and session attribution ----

    @Test
    public void ffmpegKitKeepsItsLogLevelLogsStatisticsAndReturnCodes() throws Exception {
        File source = Fixtures.sine(dir, "state.flac", 44100, 2, 30, "-c:a", "flac");
        File truncated = truncatedFlac("state-cut.flac");
        int level = FFaudioEngine.debugFfmpegLogLevel();
        List<String> foreign = new ArrayList<>();
        FFmpegKitConfig.enableLogCallback(log -> {
            if (log.getSessionId() == 0) {
                synchronized (foreign) {
                    foreign.add(log.getMessage());
                }
            }
        });
        try {
            assertKitWorks(source, "before");
            start(FFaudioEngine.DEVICE_CHANNELS);
            assertEquals("level after init", level, FFaudioEngine.debugFfmpegLogLevel());
            assertTrue(FFaudioEngine.play(truncated.getPath()) > 0);
            assertKitWorks(source, "during");
            sleep(2000);
            assertEquals("level while playing", level, FFaudioEngine.debugFfmpegLogLevel());
            assertEquals(0, FFaudioEngine.shutdown());
            assertEquals("level after shutdown", level, FFaudioEngine.debugFfmpegLogLevel());
            assertKitWorks(source, "after");
            sleep(500);
            synchronized (foreign) {
                Log.i(TAG, "level=" + level + " engine messages without session=" + foreign.size());
                assertTrue("no engine message reached FFmpegKit's callback", !foreign.isEmpty());
            }
        } finally {
            FFmpegKitConfig.enableLogCallback(null);
        }
    }

    private void assertKitWorks(File source, String when) {
        FFmpegSession good = FFmpegKit.executeWithArguments(
                new String[] {"-i", source.getPath(), "-af", "ebur128", "-f", "null", "-"});
        assertTrue(when, ReturnCode.isSuccess(good.getReturnCode()));
        assertTrue(when + " logs", good.getAllLogsAsString().contains("Summary"));
        assertTrue(when + " statistics", !good.getAllStatistics().isEmpty());
        FFmpegSession bad = FFmpegKit.executeWithArguments(
                new String[] {"-i", new File(dir, "nothing").getPath(), "-f", "null", "-"});
        assertTrue(when + " return code", !ReturnCode.isSuccess(bad.getReturnCode()));
        assertTrue(when + " error log", bad.getAllLogsAsString().contains("No such file"));
    }

    /** The same wrapper over the global completion callback as NativeFinalizerFFmpeg.kt installs. */
    @Test
    public void concurrentSessionsReportOnceToTheirOwnCaller() throws Exception {
        Map<Long, AtomicInteger> forwarded = new ConcurrentHashMap<>();
        Map<Long, AtomicInteger> own = new ConcurrentHashMap<>();
        Map<Long, Boolean> filtered = new ConcurrentHashMap<>();
        FFmpegKitFlutterPlugin.ensureGlobalCallbacksRegistered();
        FFmpegSessionCompleteCallback previous = FFmpegKitConfig.getFFmpegSessionCompleteCallback();
        FFmpegKitConfig.enableFFmpegSessionCompleteCallback(session -> {
            if (filtered.containsKey(session.getSessionId())) return;
            forwarded.computeIfAbsent(session.getSessionId(), id -> new AtomicInteger())
                    .incrementAndGet();
        });
        try {
            start(FFaudioEngine.DEVICE_CHANNELS);
            assertTrue(FFaudioEngine.play(
                    Fixtures.sine(dir, "beside.wav", RATE, 2, 8, "-c:a", "pcm_s16le").getPath()) > 0);
            List<Long> ids = new ArrayList<>();
            CountDownLatch done = new CountDownLatch(8);
            for (int i = 0; i < 8; i++) {
                FFmpegSession session = FFmpegSession.create(
                        new String[] {"-f", "lavfi", "-i", "sine", "-t", "20", "-f", "null", "-"},
                        finished -> {
                            own.computeIfAbsent(finished.getSessionId(), id -> new AtomicInteger())
                                    .incrementAndGet();
                            done.countDown();
                        }, null, null, LogRedirectionStrategy.NEVER_PRINT_LOGS);
                ids.add(session.getSessionId());
                if (i % 2 == 0) filtered.put(session.getSessionId(), true);
                FFmpegKitConfig.asyncFFmpegExecute(session);
            }
            assertTrue("sessions finish", done.await(60, TimeUnit.SECONDS));
            sleep(500);
            for (long id : ids) {
                assertEquals("own caller of " + id, 1, own.get(id).get());
                assertEquals("global callback of " + id, filtered.containsKey(id) ? 0 : 1,
                        forwarded.containsKey(id) ? forwarded.get(id).get() : 0);
            }
            assertTrue("a session without an id", !forwarded.containsKey(0L));
        } finally {
            FFmpegKitConfig.enableFFmpegSessionCompleteCallback(previous);
        }
    }

    @Test
    public void engineLoadedBeforeFfmpegKit() {
        loadOrder("enginefirst");
    }

    @Test
    public void ffmpegKitLoadedBeforeTheEngine() {
        loadOrder("kitfirst");
    }

    private void loadOrder(String process) {
        Fixtures.sine(dir, "order.wav", RATE, 2, 4, "-c:a", "pcm_s16le");
        Bundle result = remote(process, new File(dir, "order.wav").getPath(), null);
        assertEquals("ok", result.getString("result"));
    }

    private Bundle remote(String process, String file, Bundle extras) {
        Uri uri = Uri.parse("content://" + context.getPackageName() + "." + process);
        return context.getContentResolver().call(uri, "run", file, extras);
    }

    /** A provider whose only job is to run code in its own process. */
    public abstract static class Remote extends ContentProvider {
        abstract void run(Context context, String argument, Bundle extras) throws Exception;

        @Override
        public Bundle call(String method, String argument, Bundle extras) {
            Bundle result = new Bundle();
            try {
                run(getContext(), argument, extras);
                result.putString("result", "ok");
            } catch (Throwable t) {
                Log.e(TAG, "remote", t);
                result.putString("result", t.toString());
            } finally {
                FFaudioEngine.shutdown();
            }
            return result;
        }

        @Override public boolean onCreate() { return true; }
        @Override public Cursor query(Uri u, String[] p, String s, String[] a, String o) { return null; }
        @Override public String getType(Uri uri) { return null; }
        @Override public Uri insert(Uri uri, ContentValues values) { return null; }
        @Override public int delete(Uri uri, String s, String[] a) { return 0; }
        @Override public int update(Uri uri, ContentValues v, String s, String[] a) { return 0; }
    }

    private static boolean mapped(String library) throws IOException {
        try (BufferedReader reader = new BufferedReader(new FileReader("/proc/self/maps"))) {
            for (String line; (line = reader.readLine()) != null; ) {
                if (line.endsWith("/" + library)) return true;
            }
        }
        return false;
    }

    private static void playsBeside(String file) {
        assertEquals(0, FFaudioEngine.setVolume(0.2f));
        int handle = FFaudioEngine.play(file);
        assertTrue(handle > 0);
        await("audible", 5, () -> FFaudioEngine.status().handle == handle);
    }

    public static final class EngineFirst extends Remote {
        @Override
        void run(Context context, String file, Bundle extras) throws Exception {
            int untouched = FFaudioEngine.debugFfmpegLogLevel();
            assertTrue("FFmpegKit loaded too early", !mapped("libffmpegkit.so"));
            assertEquals(0, FFaudioEngine.init(FFaudioEngine.DEVICE_CHANNELS));
            assertEquals(untouched, FFaudioEngine.debugFfmpegLogLevel());
            playsBeside(file);
            assertTrue("FFmpegKit starts lazily", !mapped("libffmpegkit.so"));
            String output = Fixtures.ffmpeg("-i", file, "-f", "null", "-");
            assertTrue("no FFmpegKit logs: " + output, output.contains("Stream #0"));
            int level = FFaudioEngine.debugFfmpegLogLevel();
            assertEquals(0, FFaudioEngine.shutdown());
            assertEquals(level, FFaudioEngine.debugFfmpegLogLevel());
            Fixtures.ffmpeg("-i", file, "-f", "null", "-");
        }
    }

    public static final class KitFirst extends Remote {
        @Override
        void run(Context context, String file, Bundle extras) {
            Fixtures.ffmpeg("-i", file, "-f", "null", "-");
            int level = FFaudioEngine.debugFfmpegLogLevel();
            assertEquals(0, FFaudioEngine.init(FFaudioEngine.DEVICE_CHANNELS));
            assertEquals(level, FFaudioEngine.debugFfmpegLogLevel());
            playsBeside(file);
            String output = Fixtures.ffmpeg("-i", file, "-f", "null", "-");
            assertTrue("no FFmpegKit logs: " + output, output.contains("Stream #0"));
            assertEquals(0, FFaudioEngine.shutdown());
            assertEquals(level, FFaudioEngine.debugFfmpegLogLevel());
            Fixtures.ffmpeg("-i", file, "-f", "null", "-");
        }
    }

    /** The SoXR arguments the app builds (audio_conversion_utils.dart), with and without the engine. */
    public static final class Soxr extends Remote {
        @Override
        void run(Context context, String source, Bundle extras) {
            boolean engine = extras.getBoolean("engine");
            if (engine) {
                assertEquals(0, FFaudioEngine.init(FFaudioEngine.DEVICE_CHANNELS));
                playsBeside(source);
            }
            String out = source + (engine ? ".with.flac" : ".alone.flac");
            String[] filters = {"aresample=resampler=soxr:precision=28",
                    "aresample=resampler=soxr:precision=33:cutoff=0.95:cheby=1"};
            for (int round = 0; round < 3; round++) {
                for (String filter : filters) {
                    Fixtures.ffmpeg("-y", "-i", source, "-af", filter, "-ar", "96000",
                            "-c:a", "flac", out);
                    Fixtures.ffmpeg("-y", "-i", source, "-af", filter, "-ar", "44100",
                            "-c:a", "flac", out);
                }
            }
            new File(out).delete();
        }
    }

    @Test
    public void soxrConversionBesidePlayback() {
        File source = Fixtures.sine(dir, "soxr.wav", RATE, 2, 30, "-c:a", "pcm_s16le");
        String[] results = new String[2];
        for (int engine = 0; engine <= 1; engine++) {
            Bundle extras = new Bundle();
            extras.putBoolean("engine", engine == 1);
            try {
                Bundle result = remote("soxr", source.getPath(), extras);
                results[engine] = result == null ? "no result" : result.getString("result");
            } catch (RuntimeException crashed) {
                results[engine] = "process died: " + crashed;
            }
            sleep(2000);
        }
        Log.i(TAG, "soxr without engine: " + results[0] + "; with engine: " + results[1]);
        if ("ok".equals(results[0])) assertEquals("ok", results[1]);
    }

    // ---- counters ----

    @Test
    public void silencePauseMuteAndFadesAreNoShortfall() throws IOException {
        File silence = Fixtures.wav(dir, "silence.wav", RATE, 2, 16, new int[RATE * 2 * 3]);
        File tone = Fixtures.sine(dir, "tone.wav", RATE, 2, 3, "-c:a", "pcm_s16le");
        start(FFaudioEngine.DEVICE_CHANNELS);
        assertEquals(0, FFaudioEngine.setCrossfade(1));
        int first = FFaudioEngine.play(silence.getPath());
        int second = FFaudioEngine.queue(tone.getPath());
        assertTrue(first > 0 && second > 0);
        await("audible", 5, () -> FFaudioEngine.status().position > 0.2);
        assertEquals(0, FFaudioEngine.pause(true));
        sleep(500);
        assertEquals(0, FFaudioEngine.pause(false));
        assertEquals(0, FFaudioEngine.setVolume(0));
        sleep(500);
        assertEquals(0, FFaudioEngine.setVolume(0.2f));
        await("both played", 12, () -> FFaudioEngine.status().handle == 0);
        FFaudioEngine.Output output = FFaudioEngine.output();
        Log.i(TAG, "silence, pause, mute, crossfade: " + output);
        assertEquals("shortfall", 0, output.shortfallFrames);
        assertEquals("network", 0, output.networkFrames);
    }

    @Test
    public void aDecoderHeldBackAddsTheFramesItMissed() throws Exception {
        start(FFaudioEngine.DEVICE_CHANNELS);
        ParcelFileDescriptor[] pipe = ParcelFileDescriptor.createPipe();
        CountDownLatch release = new CountDownLatch(1);
        Thread writer = new Thread(() -> {
            try (OutputStream out = new ParcelFileDescriptor.AutoCloseOutputStream(pipe[1])) {
                out.write(wavHeader(RATE * 4 * 30));
                // More than FFmpeg reads to open a file
                out.write(new byte[RATE * 4 * 8]);
                release.await();
                out.write(new byte[RATE * 4]);
            } catch (Exception ignored) {
                // The reader may be gone first
            }
        });
        writer.start();
        try {
            assertTrue(FFaudioEngine.play("/proc/self/fd/" + pipe[0].getFd()) > 0);
            await("audible", 10, () -> FFaudioEngine.status().position > 0.1);
            await("starved", 15, () -> FFaudioEngine.output().shortfallFrames > RATE / 5);
            FFaudioEngine.Output before = FFaudioEngine.output();
            sleep(1500);
            FFaudioEngine.Output after = FFaudioEngine.output();
            long callback = (after.frames - before.frames)
                    / Math.max(1, after.callbacks - before.callbacks);
            long played = after.frames - before.frames;
            long missed = after.shortfallFrames - before.shortfallFrames;
            Log.i(TAG, "held back: output frames=" + played + " missing=" + missed + " callback="
                    + callback + " underruns " + before.underruns + " -> " + after.underruns);
            assertTrue("too short a window", played > after.sampleRate);
            // The mix runs at the stream's rate, and the counters are of one instant: every frame played
            // meanwhile is missing
            assertEquals(played, missed);
            assertEquals("Oboe underruns", before.underruns, after.underruns);
            assertEquals(before.startFrames, after.startFrames);
        } finally {
            release.countDown();
            FFaudioEngine.shutdown();
            pipe[0].close();
            writer.join(5000);
        }
    }

    @Test
    public void countersStayLevelBesideFfmpegKitSessions() throws Exception {
        File music = Fixtures.sine(dir, "long.wav", RATE, 2, 60, "-c:a", "pcm_s16le");
        File work = Fixtures.sine(dir, "work.flac", 44100, 2, 120, "-c:a", "flac");
        start(FFaudioEngine.DEVICE_CHANNELS);
        assertTrue(FFaudioEngine.play(music.getPath()) > 0);
        await("audible", 5, () -> FFaudioEngine.status().position > 1);
        FFaudioEngine.Output start = FFaudioEngine.output();
        sleep(5000);
        FFaudioEngine.Output quiet = FFaudioEngine.output();

        FFmpegSession cancelled = FFmpegKit.executeWithArgumentsAsync(new String[] {
                "-re", "-i", work.getPath(), "-af", "ebur128", "-f", "null", "-"}, s -> {});
        AtomicBoolean stop = new AtomicBoolean();
        AtomicInteger finished = new AtomicInteger();
        AtomicInteger failed = new AtomicInteger();
        List<Thread> workers = new ArrayList<>();
        for (int i = 0; i < 2; i++) {
            File decoded = new File(dir, "decoded" + i + ".wav");
            Thread worker = new Thread(() -> {
                while (!stop.get()) {
                    FFmpegSession session = FFmpegKit.executeWithArguments(new String[] {
                            "-y", "-i", work.getPath(), "-af", "ebur128", "-ar", "96000",
                            decoded.getPath()});
                    (ReturnCode.isSuccess(session.getReturnCode()) ? finished : failed)
                            .incrementAndGet();
                }
            });
            worker.start();
            workers.add(worker);
        }
        sleep(2500);
        FFmpegKit.cancel(cancelled.getSessionId());
        sleep(2500);
        FFaudioEngine.Output busy = FFaudioEngine.output();
        stop.set(true);
        for (Thread worker : workers) worker.join(60000);
        await("cancelled session ends", 10, () -> cancelled.getReturnCode() != null);
        assertTrue("cancel", ReturnCode.isCancel(cancelled.getReturnCode()));
        assertEquals("the other sessions", 0, failed.get());
        assertTrue(finished.get() >= 2);
        Log.i(TAG, "quiet " + quiet + "\nbusy " + busy + " sessions=" + finished.get());
        keep("ffaudio-counters.json", "{\"sessions\":" + finished.get()
                + ",\"start\":" + counters(start) + ",\"quiet\":" + counters(quiet)
                + ",\"busy\":" + counters(busy) + "}");
        assertEquals(0, quiet.shortfallFrames - start.shortfallFrames);
        assertEquals("shortfall", 0, busy.shortfallFrames - quiet.shortfallFrames);
        assertTrue("underruns", busy.underruns - quiet.underruns
                <= quiet.underruns - start.underruns);
    }

    private static String counters(FFaudioEngine.Output output) {
        return "{\"underruns\":" + output.underruns + ",\"shortfallFrames\":" + output.shortfallFrames
                + ",\"soundFrames\":" + output.soundFrames + ",\"callbacks\":" + output.callbacks
                + ",\"sampleRate\":" + output.sampleRate + "}";
    }

    /** Kept with the test results: Gradle copies this folder's files, and the status names the text. */
    private void keep(String name, String text) throws IOException {
        String folder = InstrumentationRegistry.getArguments().getString("additionalTestOutputDir");
        File file = new File(folder != null ? new File(folder) : dir, name);
        Files.write(file.toPath(), text.getBytes(StandardCharsets.UTF_8));
        Bundle status = new Bundle();
        status.putString(name, text);
        InstrumentationRegistry.getInstrumentation().sendStatus(0, status);
        assertEquals(text, new String(Files.readAllBytes(file.toPath()), StandardCharsets.UTF_8));
    }

    // ---- audio focus ----

    /**
     * Not a check: the app playback test's host runs it, so that another app takes the audio focus
     * for a while, see integration_test/README.md.
     */
    @Test
    public void holdsTheAudioFocusForTheHost() throws Exception {
        Assume.assumeTrue(Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && "true".equals(
                InstrumentationRegistry.getArguments().getString("holdFocus")));
        AudioManager audio = context.getSystemService(AudioManager.class);
        AudioFocusRequest request =
                new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT).build();
        // Android 15 refuses the request unless this app is in front.
        Activity front = InstrumentationRegistry.getInstrumentation().startActivitySync(
                new Intent(Intent.ACTION_MAIN)
                        .setClassName(context,
                                "androidx.test.core.app.InstrumentationActivityInvoker$EmptyActivity")
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        try {
            await("audio focus", 5, () -> audio.requestAudioFocus(request)
                    == AudioManager.AUDIOFOCUS_REQUEST_GRANTED);
            sleep(5000);
        } finally {
            audio.abandonAudioFocusRequest(request);
            front.finish();
        }
    }

    // ---- descriptors ----

    @Test
    public void proxyDescriptorsPlayAndSeekAfterTheCallerClosedThem() throws Exception {
        int[] first = ramp(RATE, 3);
        int[] second = ramp(RATE / 2, 7);
        byte[] a = Files.readAllBytes(Fixtures.wav(dir, "a.wav", RATE, 2, 16, first).toPath());
        byte[] b = Files.readAllBytes(Fixtures.wav(dir, "b.wav", RATE, 2, 16, second).toPath());
        File other = Fixtures.wav(dir, "other.wav", RATE, 2, 16, ramp(RATE, 11));
        start(FFaudioEngine.OFFLINE);
        try (Proxy one = new Proxy(a, Long.MAX_VALUE); Proxy two = new Proxy(b, Long.MAX_VALUE)) {
            try (FileInputStream reopened = new FileInputStream("/proc/self/fd/" + one.fd.getFd())) {
                reopened.read();
                fail("the proxy descriptor can be opened again by path");
            } catch (IOException expected) {
                Log.i(TAG, "proxy reopen refused: " + expected.getMessage());
            }
            int numberOne = one.fd.getFd();
            int numberTwo = two.fd.getFd();
            assertTrue(FFaudioEngine.play(FFaudioEngine.descriptorPath(numberOne)) > 0);
            int queued = FFaudioEngine.queue(FFaudioEngine.descriptorPath(numberTwo));
            assertTrue(queued > 0);
            one.fd.close();
            two.fd.close();
            // The numbers are taken again at once, by another file
            List<ParcelFileDescriptor> reuse = new ArrayList<>();
            for (int i = 0; i < 2; i++) {
                reuse.add(ParcelFileDescriptor.open(other, ParcelFileDescriptor.MODE_READ_ONLY));
            }
            float[] mix = renderUntilEnded(queued);
            for (ParcelFileDescriptor descriptor : reuse) descriptor.close();
            assertEquals((first.length + second.length) / 2, mix.length / 2);
            assertSamples(first, 0, mix, 0, first.length);
            assertSamples(second, 0, mix, first.length, second.length);

            // Seek, on a descriptor that is closed before anything is decoded
            try (Proxy three = new Proxy(a, Long.MAX_VALUE)) {
                int seeked = FFaudioEngine.play(
                        FFaudioEngine.descriptorPath(three.fd.getFd()));
                assertTrue(seeked > 0);
                three.fd.close();
                assertEquals(0, FFaudioEngine.seek(0.5));
                mix = renderUntilEnded(seeked);
                assertEquals(RATE / 2, mix.length / 2);
                assertSamples(first, RATE, mix, 0, RATE);
                assertEquals(0, FFaudioEngine.shutdown());
                assertTrue("released", three.released.await(5, TimeUnit.SECONDS));
            }
            assertTrue("released", one.released.await(5, TimeUnit.SECONDS));
            assertTrue("released", two.released.await(5, TimeUnit.SECONDS));
        }
        // A seek back while it plays, on a 24 bit FLAC behind a closed descriptor
        int[] fine = new int[RATE * 3 * 2];
        for (int i = 0; i < fine.length; i++) fine[i] = i * 6007 % 16_000_000 - 8_000_000;
        File wav = Fixtures.wav(dir, "fine.wav", RATE, 2, 24, fine);
        File flac = new File(dir, "fine.flac");
        Fixtures.ffmpeg("-y", "-i", wav.getPath(), "-c:a", "flac", flac.getPath());
        start(FFaudioEngine.OFFLINE);
        try (Proxy four = new Proxy(Files.readAllBytes(flac.toPath()), Long.MAX_VALUE)) {
            int handle = FFaudioEngine.play(FFaudioEngine.descriptorPath(four.fd.getFd()));
            assertTrue(handle > 0);
            four.fd.close();
            float[] buffer = new float[997 * 2];
            long deadline = System.nanoTime() + 20_000_000_000L;
            for (int frames = 0; frames < RATE; ) {
                assertTrue("offline render stalled", System.nanoTime() < deadline);
                int got = FFaudioEngine.renderOffline(buffer, 2, RATE);
                assertTrue("render: " + got, got >= 0);
                for (int i = 0; i < got * 2; i++) {
                    assertEquals(fine[frames * 2 + i] / 8388608f, buffer[i], 0f);
                }
                frames += got;
                if (got == 0) sleep(5);
            }
            assertEquals(0, FFaudioEngine.seek(0.25));
            float[] mix = renderUntilEnded(handle);
            assertEquals(RATE * 3 - RATE / 4, mix.length / 2);
            for (int i = 0; i < mix.length; i++) {
                assertEquals("sample " + i, fine[RATE / 4 * 2 + i] / 8388608f, mix[i], 0f);
            }
            assertEquals(0, FFaudioEngine.shutdown());
            assertTrue("released", four.released.await(5, TimeUnit.SECONDS));
        }
        start(FFaudioEngine.OFFLINE);
        try (Proxy decoded = new Proxy(a, Long.MAX_VALUE)) {
            assertEquals(RATE, FFaudioEngine.decode(
                    FFaudioEngine.descriptorPath(decoded.fd.getFd())));
        }
    }

    @Test
    public void unseekableRevokedAndClosedDescriptorsFailAndAreReleased() throws Exception {
        byte[] wav = Files.readAllBytes(
                Fixtures.wav(dir, "revoked.wav", RATE, 2, 16, ramp(RATE * 4, 5)).toPath());
        start(FFaudioEngine.DEVICE_CHANNELS);
        assertTrue("closed", FFaudioEngine.play(FFaudioEngine.descriptorPath(99999)) < 0);
        int descriptors = count("/proc/self/fd");

        ParcelFileDescriptor[] pipe = ParcelFileDescriptor.createPipe();
        int handle = FFaudioEngine.play(FFaudioEngine.descriptorPath(pipe[0].getFd()));
        assertTrue(handle > 0);
        awaitError(handle);
        pipe[0].close();
        pipe[1].close();

        // Revoked at once, and revoked while it plays
        for (long limit : new long[] {0, wav.length / 2}) {
            try (Proxy proxy = new Proxy(wav, limit)) {
                handle = FFaudioEngine.play(FFaudioEngine.descriptorPath(proxy.fd.getFd()));
                assertTrue(handle > 0);
                proxy.fd.close();
                awaitError(handle);
                assertTrue("released after " + limit, proxy.released.await(5, TimeUnit.SECONDS));
            }
        }
        sleep(500);
        assertTrue("descriptors left open", count("/proc/self/fd") <= descriptors + 1);
    }

    // ---- end position and rendering ----

    @Test
    public void theNextTrackStartsOnTheEndPositionWithTheFade() throws IOException {
        File a = Fixtures.wav(dir, "half.wav", RATE, 2, 16, constant(RATE, 16384));
        File b = Fixtures.wav(dir, "quarter.wav", RATE, 2, 16, constant(RATE, -8192));
        for (double fade : new double[] {0, 0.1}) {
            start(FFaudioEngine.OFFLINE);
            assertEquals(0, FFaudioEngine.setCrossfade(fade));
            int first = FFaudioEngine.play(a.getPath());
            int next = FFaudioEngine.queue(b.getPath());
            assertEquals(0, FFaudioEngine.setTrackEnd(first, 0.5));
            assertEquals(0, FFaudioEngine.setTrackEnd(next, 0.75));
            sleep(300);
            float[] mix = renderUntilEnded(next);
            int end = RATE / 2;
            int begin = end - (int) Math.round(fade * RATE);
            assertEquals("frames, fade " + fade, begin + RATE * 3 / 4, mix.length / 2);
            for (int frame = 0; frame < mix.length / 2; frame++) {
                float expected;
                if (frame < begin) {
                    expected = 0.5f;
                } else if (frame >= end) {
                    expected = -0.25f;
                } else {
                    float in = (frame - begin) / (float) (end - begin);
                    expected = 0.5f * (1 - in) - 0.25f * in;
                }
                assertEquals("frame " + frame + " fade " + fade, expected, mix[frame * 2],
                        fade == 0 ? 0f : 0.002f);
            }
            assertEquals(0, FFaudioEngine.shutdown());
        }
    }

    @Test
    public void aPlannedMixEntersAtItsPointAndFadesWithEqualPower() throws IOException {
        File a = Fixtures.wav(dir, "out.wav", RATE, 2, 16, constant(RATE, 16384));
        // Silent before the entry point, so a track that entered at its start would show it
        int[] second = constant(RATE, 8192);
        Arrays.fill(second, 0, RATE / 2, 0);
        File b = Fixtures.wav(dir, "in.wav", RATE, 2, 16, second);
        double fade = 0.2;
        for (boolean limit : new boolean[] {false, true}) {
            start(FFaudioEngine.OFFLINE);
            int first = FFaudioEngine.play(a.getPath());
            int next = FFaudioEngine.queueMix(b.getPath(), 0.25, fade, limit);
            assertTrue("queued: " + next, next > 0);
            assertEquals(0, FFaudioEngine.setTrackEnd(first, 0.6));
            sleep(300);
            float[] mix = renderUntilEnded(next);
            int end = (int) Math.round(0.6 * RATE);
            int begin = end - (int) Math.round(fade * RATE);
            assertEquals("the entry point is skipped", begin + RATE * 3 / 4, mix.length / 2);
            for (int frame = 0; frame < mix.length / 2; frame++) {
                double out = frame < begin ? 1 : 0;
                double in = frame >= end ? 1 : 0;
                if (frame >= begin && frame < end) {
                    double t = (frame - begin) / (double) (end - begin);
                    out = Math.cos(t * Math.PI / 2);
                    in = Math.sin(t * Math.PI / 2);
                    double sum = limit ? Math.max(1, out + in) : 1;
                    out /= sum;
                    in /= sum;
                }
                assertEquals("frame " + frame + " limit " + limit, 0.5 * out + 0.25 * in,
                        mix[frame * 2], 0.003);
            }
            assertEquals(0, FFaudioEngine.shutdown());
        }
    }

    @Test
    public void aPlannedMixThatCannotBeUsedNeverCutsTheCurrentSong() throws IOException {
        File a = Fixtures.wav(dir, "out.wav", RATE, 2, 16, constant(RATE, 16384));
        start(FFaudioEngine.OFFLINE);
        int first = FFaudioEngine.play(a.getPath());
        for (double[] bad : new double[][] {
                {-1, 1}, {0, -1}, {Double.NaN, 1}, {0, Double.POSITIVE_INFINITY}}) {
            assertTrue(FFaudioEngine.queueMix(a.getPath(), bad[0], bad[1], false) < 0);
        }
        int next = FFaudioEngine.queueMix(new File(dir, "missing.wav").getPath(), 0.25, 0.2, false);
        assertTrue("queued: " + next, next > 0);
        sleep(300);
        float[] mix = renderUntilEnded(first);
        assertEquals("the current song plays to its end", RATE, mix.length / 2);
        for (int frame = 0; frame < RATE; frame++) {
            assertEquals("frame " + frame, 0.5f, mix[frame * 2], 0f);
        }

        // An entry point past the end of the next song
        assertEquals(0, FFaudioEngine.shutdown());
        start(FFaudioEngine.OFFLINE);
        first = FFaudioEngine.play(a.getPath());
        next = FFaudioEngine.queueMix(a.getPath(), 60, 0.2, false);
        sleep(300);
        mix = renderUntilEnded(next);
        assertEquals("the current song is not cut", 0.5f, mix[RATE / 2 * 2], 0f);
    }

    @Test
    public void aQueuedTrackHasItsOwnLevelFromItsFirstSample() throws IOException {
        File a = Fixtures.wav(dir, "one.wav", RATE, 2, 16, constant(RATE, 16384));
        start(FFaudioEngine.OFFLINE);
        int first = FFaudioEngine.play(a.getPath());
        int next = FFaudioEngine.queue(a.getPath());
        assertEquals(0, FFaudioEngine.setTrackGain(next, 0.5f));
        assertTrue("above 4", FFaudioEngine.setTrackGain(next, 4.5f) < 0);
        assertTrue("negative", FFaudioEngine.setTrackGain(next, -1f) < 0);
        assertTrue("not a number", FFaudioEngine.setTrackGain(next, Float.NaN) < 0);
        assertTrue("unknown track", FFaudioEngine.setTrackGain(9999, 1f) < 0);
        sleep(300);
        float[] mix = renderUntilEnded(next);
        assertEquals(RATE * 2, mix.length / 2);
        for (int frame = 0; frame < RATE * 2; frame++) {
            assertEquals("frame " + frame, frame < RATE ? 0.5f : 0.25f, mix[frame * 2], 0f);
        }
        assertTrue("ended track", FFaudioEngine.setTrackGain(first, 1f) < 0);
    }

    @Test
    public void aTrackKeepsItsOwnTempoUntilItIsSetBackToNormal() throws IOException {
        File a = Fixtures.wav(dir, "one.wav", RATE, 2, 16, constant(RATE, 8192));
        File b = Fixtures.wav(dir, "four.wav", RATE, 2, 16, constant(RATE * 4, 16384));
        start(FFaudioEngine.OFFLINE);
        int first = FFaudioEngine.play(a.getPath());
        int next = FFaudioEngine.queue(b.getPath());
        assertEquals(0, FFaudioEngine.setTrackSpeed(next, 2.0));
        sleep(300);
        float[] mix = renderUntilEnded(next);
        assertEquals("the queued track alone at twice the tempo", RATE * 3, mix.length / 2, RATE / 10);
        assertEquals("the first track untouched", 0.25f, mix[RATE], 0f);
        assertEquals(0, FFaudioEngine.shutdown());

        // Back to normal while it plays: what is left takes its own length, nothing is skipped
        start(FFaudioEngine.OFFLINE);
        first = FFaudioEngine.play(b.getPath());
        assertEquals(0, FFaudioEngine.setTrackSpeed(first, 2.0));
        sleep(300);
        float[] buffer = new float[RATE * 2];
        int total = 0;
        long deadline = System.nanoTime() + 10_000_000_000L;
        while (total < RATE) {
            assertTrue("offline render stalled", System.nanoTime() < deadline);
            total += FFaudioEngine.renderOffline(buffer, 2, RATE);
            sleep(5);
        }
        double position = FFaudioEngine.status().position;
        assertEquals("positions stay in file time", 2.0 * total / RATE, position, 0.15);
        assertEquals(0, FFaudioEngine.setTrackSpeed(first, 1.0));
        sleep(300);
        total += renderUntilEnded(first).length / 2;
        double left = 4 - position;
        // Audio decoded ahead still plays at the old tempo for up to about half a second
        assertTrue("frames " + total, total > RATE * (position / 2 + left) - RATE * 0.6
                && total < RATE * (position / 2 + left) + RATE / 10);
        assertTrue("unknown track", FFaudioEngine.setTrackSpeed(9999, 1.5) < 0);
        assertTrue("ended track", FFaudioEngine.setTrackSpeed(first, 1.5) < 0);
        assertTrue("end of an unknown track", FFaudioEngine.setTrackEnd(9999, 1) < 0);
    }

    @Test
    public void aLiveFilterGraphLowersOneChannelAndComesOffAgain() throws IOException {
        File file = Fixtures.wav(dir, "both.wav", RATE, 2, 16, constant(RATE * 3, 16384));
        start(FFaudioEngine.OFFLINE);
        // Balance without the pan filter: a gain on one channel
        assertEquals(0, FFaudioEngine.setFilters("biquad=b0=0.5:b1=0:b2=0:a0=1:a1=0:a2=0:c=FL"));
        int handle = FFaudioEngine.play(file.getPath());
        sleep(300);
        float[] buffer = new float[RATE * 2];
        int got = 0;
        long deadline = System.nanoTime() + 10_000_000_000L;
        while (got == 0) {
            assertTrue("offline render stalled", System.nanoTime() < deadline);
            got = FFaudioEngine.renderOffline(buffer, 2, RATE);
        }
        assertEquals("left", 0.25f, buffer[0], 0.001f);
        assertEquals("right", 0.5f, buffer[1], 0.001f);
        assertEquals(0, FFaudioEngine.setFilters(""));
        sleep(300);
        float[] rest = renderUntilEnded(handle);
        assertEquals("left again", 0.5f, rest[rest.length - 2], 0.001f);
        assertEquals("no frame lost or repeated", RATE * 3, got + rest.length / 2);
    }

    // The graphs of autoMixLiveFilters for a mix from 1 s lasting 1 s;
    // test/ffaudio_playback_deck_test.dart asserts the app builds these.
    static String liveEffect(String ramp, String wet) {
        String progress = "clip((t-1.240000)/" + ramp + ",0,1)";
        String eased = "(" + progress + "*" + progress + "*(3-2*" + progress + "))";
        return "aresample=48000,aformat=sample_fmts=fltp,asplit=2[dry][wet];"
                + "[dry]volume='1-" + eased + "':eval=frame[clean];"
                + "[wet]" + wet + ",volume='" + eased + "':eval=frame[effect];"
                + "[clean][effect]amix=inputs=2:normalize=0,"
                + "alimiter=limit=0.98:level=false:latency=true";
    }

    private float[] renderTone(int hertz, String filters) throws IOException {
        int[] tone = new int[RATE * 4 * 2];
        for (int frame = 0; frame < RATE * 4; frame++) {
            tone[frame * 2] = tone[frame * 2 + 1] =
                    (int) Math.round(8192 * Math.sin(2 * Math.PI * hertz * frame / RATE));
        }
        File file = Fixtures.wav(dir, "tone" + hertz + ".wav", RATE, 2, 16, tone);
        start(FFaudioEngine.OFFLINE);
        int handle = FFaudioEngine.play(file.getPath());
        assertEquals(filters, 0, FFaudioEngine.setTrackFilters(handle, filters));
        sleep(500);
        float[] mix = renderUntilEnded(handle);
        assertEquals(0, FFaudioEngine.shutdown());
        return mix;
    }

    private static double rms(float[] mix, double from, double to) {
        double sum = 0;
        for (int frame = (int) (from * RATE); frame < (int) (to * RATE); frame++) {
            sum += mix[frame * 2] * mix[frame * 2];
        }
        return Math.sqrt(sum / ((int) (to * RATE) - (int) (from * RATE)));
    }

    private static double hertz(float[] mix, double from, double to) {
        int rises = 0;
        for (int frame = (int) (from * RATE); frame < (int) (to * RATE); frame++) {
            if (mix[frame * 2] < 0 && mix[frame * 2 + 2] >= 0) rises++;
        }
        return rises / (to - from);
    }

    @Test
    public void everyLiveMixEffectStartsAtTheMixAndNotBefore() throws IOException {
        double level = 0.25 / Math.sqrt(2);
        String[][] effects = {
                // name, tone, ramp, wet branch
                {"muffled", "6000", "0.333333", "lowpass=f=1200"},
                {"bass handoff", "60", "0.260000", "highpass=f=260"},
                {"echo", "1000", "0.333333", "aecho=0.6:0.75:180|360:0.3|0.15"},
                {"pitch", "1000", "0.333333", "asetrate=57081.941520,aresample=48000,"
                        + "asetpts=PTS*1.189207115,atempo@fx=0.840896"},
                {"speed", "1000", "0.333333",
                        "asendcmd=c='1.000000 atempo@fx tempo 1.100000',atempo@fx=1.000000"},
        };
        for (String[] effect : effects) {
            String name = effect[0];
            int tone = Integer.parseInt(effect[1]);
            float[] mix = renderTone(tone, liveEffect(effect[2], effect[3]));
            double seconds = mix.length / 2.0 / RATE;
            assertEquals(name + " dry level", level, rms(mix, 0.2, 0.9), 0.005);
            assertEquals(name + " dry tone", tone, hertz(mix, 0.2, 0.9), 3);
            double after = rms(mix, 2.0, 3.0);
            if (name.equals("muffled") || name.equals("bass handoff")) {
                assertTrue(name + " level " + after, after < level * 0.2);
            } else if (name.equals("echo")) {
                assertEquals(name, level * 0.79, after, level * 0.05);
            } else if (name.equals("pitch")) {
                assertEquals(name, tone * 1.189207, hertz(mix, 2.0, 3.0), 15);
            } else {
                assertEquals(name + " keeps pitch", tone, hertz(mix, 2.0, 3.0), 10);
                // The faster copy has used up the song at 3.73 s, and the dry one is faded out
                assertTrue(name + " ran ahead", rms(mix, 3.8, 3.95) < level * 0.05);
            }
            // The echo rings out for its longest delay; in a mix the fade has ended by then
            assertEquals(name + " length", name.equals("echo") ? 4.36 : 4, seconds, 0.1);
        }
    }

    @Test
    public void finishingAMixDropsTheOutgoingSongAtOnce() throws IOException {
        File a = Fixtures.wav(dir, "out.wav", RATE, 2, 16, constant(RATE * 4, 16384));
        File b = Fixtures.wav(dir, "in.wav", RATE, 2, 16, constant(RATE * 4, 8192));
        start(FFaudioEngine.OFFLINE);
        int first = FFaudioEngine.play(a.getPath());
        int next = FFaudioEngine.queueMix(b.getPath(), 0, 1.5, false);
        assertEquals(0, FFaudioEngine.setTrackEnd(first, 3.5));
        sleep(300);
        float[] buffer = new float[RATE * 2];
        int got = 0;
        long deadline = System.nanoTime() + 10_000_000_000L;
        while (got < RATE * 5 / 2) {
            assertTrue("offline render stalled", System.nanoTime() < deadline);
            got += FFaudioEngine.renderOffline(buffer, 2, RATE);
            sleep(5);
        }
        assertEquals("mixing", next, FFaudioEngine.status().handle);
        assertEquals(0, FFaudioEngine.finishFade());
        sleep(300);
        float[] rest = renderUntilEnded(next);
        for (int frame = 0; frame < rest.length / 2; frame++) {
            assertEquals("frame " + frame, 0.25f, rest[frame * 2], 0.001f);
        }
    }

    @Test
    public void aRunningMixFollowsASpeedChangeToTheOutgoingSongsEnd() throws IOException {
        // Each song on a channel of its own, so their gains can be read apart. The outgoing one is louder over its
        // last half second, which shows whether, and at what gain, that part is heard.
        // It goes on past its set end at 4 s, so that the set end is what ends it.
        int[] first = new int[RATE * 5 * 2];
        for (int frame = 0; frame < RATE * 5; frame++) first[frame * 2] = frame < RATE * 7 / 2 ? 16384 : 32767;
        int[] second = new int[RATE * 6 * 2];
        for (int frame = 0; frame < RATE * 6; frame++) second[frame * 2 + 1] = 8192;
        File a = Fixtures.wav(dir, "leaving.wav", RATE, 2, 16, first);
        File b = Fixtures.wav(dir, "coming.wav", RATE, 2, 16, second);
        for (double speed : new double[] {0.5, 2.0}) {
            String when = "at " + speed + "x: ";
            start(FFaudioEngine.OFFLINE);
            int leaving = FFaudioEngine.play(a.getPath());
            int coming = FFaudioEngine.queueMix(b.getPath(), 0, 2.0, false);
            assertTrue("queued: " + coming, coming > 0);
            assertEquals(0, FFaudioEngine.setTrackEnd(leaving, 4.0));
            sleep(300);
            // 0.3 s into the fade
            float[] buffer = new float[RATE / 10 * 2];
            List<float[]> blocks = new ArrayList<>();
            int got = 0;
            long deadline = System.nanoTime() + 10_000_000_000L;
            while (got < RATE * 23 / 10) {
                assertTrue("offline render stalled", System.nanoTime() < deadline);
                int frames = FFaudioEngine.renderOffline(buffer, 2, RATE);
                assertTrue("render: " + frames, frames >= 0);
                blocks.add(Arrays.copyOf(buffer, frames * 2));
                got += frames;
                sleep(5);
            }
            assertEquals(when + "mixing", coming, FFaudioEngine.status().handle);
            float[] rest;
            try {
                assertEquals(0, FFaudioEngine.setSpeed(speed, true));
                sleep(300);
                rest = renderUntilEnded(coming);
            } finally {
                FFaudioEngine.setSpeed(1.0, true);
            }
            float[] mix = new float[got * 2 + rest.length];
            int at = 0;
            for (float[] block : blocks) {
                System.arraycopy(block, 0, mix, at, block.length);
                at += block.length;
            }
            System.arraycopy(rest, 0, mix, at, rest.length);

            int rise = -1;
            float low = 1;
            for (int frame = RATE * 2; frame < mix.length / 2 && rise < 0; frame++) {
                low = Math.min(low, mix[frame * 2]);
                if (mix[frame * 2] > low + 0.06f) rise = frame;
            }
            assertTrue(when + "the outgoing song's last part is heard", rise > 0);
            // Read a twentieth of a second of output before the step at 3.5 s of the outgoing song, so just before
            // three quarters of its fade
            double done = (3.5 - 0.05 * speed - 2) / 2;
            assertEquals(when + "outgoing gain there", 0.5 * Math.cos(done * Math.PI / 2),
                    mix[(rise - RATE / 20) * 2], 0.03);
            assertEquals(when + "incoming gain there", 0.25 * Math.sin(done * Math.PI / 2),
                    mix[(rise - RATE / 20) * 2 + 1], 0.02);
            int silent = rise;
            while (silent < mix.length / 2 && mix[silent * 2] > 0.005f) silent++;
            // The tempo filters hold some audio, so the position that ends the song may run slightly ahead of it
            assertEquals(when + "the fade ends where the song does", 0.5 / speed, (silent - rise) / (double) RATE,
                    0.15);
            assertEquals(when + "the incoming song is at full level", 0.25f, mix[(silent + RATE / 10) * 2 + 1],
                    0.01f);
            // Neither gain jumps, apart from the step in the outgoing song itself
            for (int frame = RATE * 2 - RATE / 10; frame < silent + RATE / 10; frame++) {
                if (Math.abs(frame - rise) > RATE / 10) {
                    assertEquals(when + "outgoing at " + frame, mix[frame * 2], mix[frame * 2 + 2], 0.02f);
                }
                assertEquals(when + "incoming at " + frame, mix[frame * 2 + 1], mix[frame * 2 + 3], 0.02f);
            }
            assertEquals(0, FFaudioEngine.shutdown());
        }
    }

    @Test
    public void aSlowdownThatReachesAMixInItsLastBlockKeepsTheOutgoingSongsEnd() throws IOException {
        // The outgoing song is a 3 kHz tone, so a slower speed that lowers the pitch shows where it reaches the mix.
        int[] first = new int[RATE * 5 * 2];
        for (int frame = 0; frame < RATE * 5; frame++) {
            first[frame * 2] = (int) Math.round(32000 * Math.sin((frame + 0.5) * Math.PI / 8));
        }
        int[] second = new int[RATE * 8 * 2];
        for (int frame = 0; frame < RATE * 8; frame++) second[frame * 2 + 1] = 8192;
        File a = Fixtures.wav(dir, "tone.wav", RATE, 2, 16, first);
        File b = Fixtures.wav(dir, "after.wav", RATE, 2, 16, second);
        // The fade is the 1.5 seconds before the set end of the outgoing song. Decoded audio already waits to
        // be mixed, at the old speed, so the change shows later than it is made, where a decoded chunk ends:
        // once that place is known, the set end is put just after it
        int end = RATE * 4;
        int change = end - 32768;
        boolean inTheLastBlock = false;
        for (int attempt = 0; attempt < 10 && !inTheLastBlock; attempt++) {
            start(FFaudioEngine.OFFLINE);
            int leaving = FFaudioEngine.play(a.getPath());
            int coming = FFaudioEngine.queueMix(b.getPath(), 0, 1.5, false);
            assertTrue("queued: " + coming, coming > 0);
            assertEquals(0, FFaudioEngine.setTrackEnd(leaving, end / (double) RATE));
            sleep(300);
            List<float[]> blocks = new ArrayList<>();
            renderExactly(blocks, change);
            sleep(300); // as much audio waits as ever does
            float[] rest;
            try {
                assertEquals(0, FFaudioEngine.setSpeed(0.25, false));
                sleep(300);
                renderExactly(blocks, end - 1000 - change);
                sleep(300);
                // One block that reaches the fade's planned end
                renderExactly(blocks, 1000);
                rest = renderUntilEnded(coming);
            } finally {
                FFaudioEngine.setSpeed(1.0, true);
            }
            float[] mix = new float[end * 2 + rest.length];
            int at = 0;
            for (float[] block : blocks) {
                System.arraycopy(block, 0, mix, at, block.length);
                at += block.length;
            }
            System.arraycopy(rest, 0, mix, at, rest.length);

            int fadeStart = 0;
            while (mix[fadeStart * 2 + 1] == 0) fadeStart++;
            assertEquals("where the fade starts", end - RATE * 3 / 2, fadeStart, 50);
            // Where the tone's half waves grow from 8 frames, and where the outgoing song is heard last
            int marker = -1;
            int crossing = change - 2000;
            int silent = crossing;
            for (int frame = crossing + 1; frame < mix.length / 2; frame++) {
                if (Math.abs(mix[frame * 2]) > 1e-5f) silent = frame;
                if (marker < 0 && mix[frame * 2] * mix[(frame - 1) * 2] < 0) {
                    if (frame - crossing > 16 && crossing > change - 2000) marker = crossing;
                    crossing = frame;
                }
            }
            Log.i(TAG, "end " + end + " change " + change + " marker " + marker + " heard until " + silent);
            if (marker < 0) {
                change -= 1024; // the slower speed reached the mix only after the fade
            } else {
                int planned = end - marker;
                inTheLastBlock = planned >= 200 && planned <= 990;
                if (planned >= 200) {
                    assertTrue("slowed " + planned + " frames before the planned end, the outgoing song is heard for "
                            + (silent - marker), silent - marker >= 3 * planned);
                }
                end = marker + 600;
            }
            assertEquals(0, FFaudioEngine.shutdown());
        }
        assertTrue("the slower speed reached the mix in the fade's last block", inTheLastBlock);
    }

    /** Renders {@code frames} more frames of the offline mix, in blocks of at most 1000. */
    private void renderExactly(List<float[]> blocks, int frames) {
        long deadline = System.nanoTime() + 10_000_000_000L;
        for (int got = 0; got < frames; ) {
            assertTrue("offline render stalled", System.nanoTime() < deadline);
            float[] buffer = new float[Math.min(1000, frames - got) * 2];
            int rendered = FFaudioEngine.renderOffline(buffer, 2, RATE);
            assertTrue("render: " + rendered, rendered >= 0);
            blocks.add(Arrays.copyOf(buffer, rendered * 2));
            got += rendered;
            if (got < frames) sleep(2);
        }
    }

    @Test
    public void aDescriptorNameNeverKeysAGain() {
        start(FFaudioEngine.OFFLINE);
        assertTrue("a path keeps its gain", FFaudioEngine.gainCacheKeeps(new File(dir, "a.flac").getPath()));
        // The number names another file after the descriptor is closed
        assertTrue("a descriptor name does not", !FFaudioEngine.gainCacheKeeps("fdsource:42"));
    }

    @Test
    public void renderRefusesBadArgumentsAndKeepsTheArray() {
        start(FFaudioEngine.OFFLINE);
        float[] out = new float[64];
        Arrays.fill(out, 7f);
        assertTrue(FFaudioEngine.renderOffline(null, 2, RATE) < 0);
        for (int channels : new int[] {-1, 0, 9}) {
            assertTrue(channels + " channels", FFaudioEngine.renderOffline(out, channels, RATE) < 0);
        }
        assertTrue("bad rate", FFaudioEngine.renderOffline(out, 2, 1) < 0);
        assertEquals(0, FFaudioEngine.shutdown());
        assertTrue("not initialised", FFaudioEngine.renderOffline(out, 2, RATE) < 0);
        start(FFaudioEngine.DEVICE_CHANNELS);
        assertTrue("device output", FFaudioEngine.renderOffline(out, 2, RATE) < 0);
        for (float value : out) assertEquals(7f, value, 0f);
    }

    // ---- lifecycle ----

    @Test
    public void shutdownEndsARenderAndADecodeWaitingForAStalledStream() throws Exception {
        try (Trickle server = new Trickle()) {
            for (int round = 0; round < 3; round++) {
                start(FFaudioEngine.OFFLINE);
                assertTrue(FFaudioEngine.play(server.url()) > 0);
                AtomicLong rendered = new AtomicLong();
                Thread render = new Thread(() -> {
                    float[] out = new float[2 * 4096];
                    while (FFaudioEngine.renderOffline(out, 2, RATE) >= 0) {
                        rendered.incrementAndGet();
                    }
                });
                AtomicLong decoded = new AtomicLong(Long.MIN_VALUE);
                Thread decode = new Thread(() -> decoded.set(FFaudioEngine.decode(server.url())));
                render.start();
                decode.start();
                sleep(3000);
                long before = rendered.get();
                sleep(500);
                assertEquals("the render does not wait", before, rendered.get());
                assertTrue("the decode does not wait", decode.isAlive());
                long started = System.nanoTime();
                assertEquals(0, FFaudioEngine.shutdown());
                double seconds = (System.nanoTime() - started) / 1e9;
                render.join(5000);
                decode.join(5000);
                Log.i(TAG, "shutdown of stalled render and decode: " + seconds + " s, decode "
                        + decoded.get());
                assertTrue("slow shutdown " + seconds, seconds < 3);
                assertTrue("render still running", !render.isAlive());
                assertTrue("decode still running", !decode.isAlive());
                assertTrue(decoded.get() < 0);
            }
        }
    }

    @Test
    public void shutdownEndsADecodeThatIsStillOpening() throws Exception {
        // Accepts and never answers
        try (ServerSocket server = new ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))) {
            String url = "http://127.0.0.1:" + server.getLocalPort() + "/hang.wav";
            for (int round = 0; round < 3; round++) {
                start(FFaudioEngine.OFFLINE);
                AtomicLong decoded = new AtomicLong(Long.MIN_VALUE);
                Thread decode = new Thread(() -> decoded.set(FFaudioEngine.decode(url)));
                decode.start();
                try (Socket client = server.accept()) {
                    sleep(300);
                    assertTrue("the decode does not wait", decode.isAlive());
                    long started = System.nanoTime();
                    assertEquals(0, FFaudioEngine.shutdown());
                    double seconds = (System.nanoTime() - started) / 1e9;
                    Log.i(TAG, "shutdown of a stalled open: " + seconds + " s");
                    assertTrue("slow shutdown " + seconds, seconds < 3);
                    decode.join(1000);
                    assertTrue("the open outlived shutdown", !decode.isAlive());
                    assertTrue(decoded.get() < 0);
                }
            }
        }
    }

    @Test
    public void shutdownEndsADecodeWhoseSourceKeepsStallingWhileItOpens() throws Exception {
        File tone = Fixtures.sine(dir, "after.wav", RATE, 2, 5, "-c:a", "pcm_s16le");
        List<Socket> clients = new CopyOnWriteArrayList<>();
        // Sends the headers and the first bytes of a WAVE, then nothing, to every connection
        try (ServerSocket server = new ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))) {
            Thread answers = new Thread(() -> {
                try {
                    while (true) {
                        Socket client = server.accept();
                        clients.add(client);
                        client.getInputStream().read(new byte[4096]);
                        client.getOutputStream().write(("HTTP/1.1 200 OK\r\nAccept-Ranges: bytes\r\n"
                                + "Content-Length: 1000000\r\n\r\nRIFF$\0\20\0WAVE")
                                .getBytes(StandardCharsets.ISO_8859_1));
                        client.getOutputStream().flush();
                    }
                } catch (IOException closed) {
                    // the test is over
                }
            });
            answers.start();
            String url = "http://127.0.0.1:" + server.getLocalPort() + "/stall.wav";
            start(FFaudioEngine.OFFLINE);
            AtomicLong decoded = new AtomicLong(Long.MIN_VALUE);
            Thread decode = new Thread(() -> decoded.set(FFaudioEngine.decode(url)));
            decode.start();
            await("connected", 5, () -> !clients.isEmpty());
            sleep(1000);
            assertTrue("the decode does not wait", decode.isAlive());
            long started = System.nanoTime();
            assertEquals(0, FFaudioEngine.shutdown());
            double seconds = (System.nanoTime() - started) / 1e9;
            Log.i(TAG, "shutdown of an open that stalls after its first bytes: " + seconds + " s");
            assertTrue("slow shutdown " + seconds, seconds < 3);
            decode.join(1000);
            assertTrue("the open outlived shutdown", !decode.isAlive());
            assertTrue(decoded.get() < 0);
        } finally {
            for (Socket client : clients) client.close();
        }
        start(FFaudioEngine.DEVICE_CHANNELS);
        assertTrue(FFaudioEngine.play(tone.getPath()) > 0);
        await("plays again", 5, () -> FFaudioEngine.status().position > 0.2);
    }

    /** What is still in the output's buffer plays on after a pause: the position goes with it. */
    @Test
    public void aPauseRunsThePositionOutToWhatWasRenderedWithoutAJump() throws Exception {
        File music = Fixtures.sine(dir, "tail.wav", RATE, 2, 30, "-c:a", "pcm_s16le");
        start(FFaudioEngine.DEVICE_CHANNELS);
        assertTrue(FFaudioEngine.play(music.getPath()) > 0);
        await("audible", 5, () -> FFaudioEngine.status().position > 1);
        for (int round = 0; round < 3; round++) {
            sleep(700);
            double last = FFaudioEngine.status().position;
            long at = System.nanoTime();
            long end = at + 800_000_000L;
            assertEquals(0, FFaudioEngine.pause(true));
            double jump = 0, back = 0;
            while (System.nanoTime() < end) {
                sleep(5);
                double position = FFaudioEngine.status().position;
                long now = System.nanoTime();
                jump = Math.max(jump, position - last - (now - at) / 1e9);
                back = Math.max(back, last - position);
                last = position;
                at = now;
            }
            sleep(1500);
            double held = FFaudioEngine.status().position - last;
            Log.i(TAG, "pause: latency " + FFaudioEngine.output().latencyMs + " ms, jump "
                    + jump + " s, back " + back + " s, moved after " + held + " s");
            assertTrue("jumped " + jump, jump < 0.08);
            assertTrue("went back " + back, back < 0.05);
            assertEquals("still moving", 0, held, 0.001);
            assertEquals(0, FFaudioEngine.pause(false));
        }
    }

    @Test
    public void theRenderLockLendsItsPriorityAndKeepsUpUnderLoad() throws Exception {
        File music = Fixtures.sine(dir, "load.wav", RATE, 2, 60, "-c:a", "pcm_s16le");
        start(FFaudioEngine.DEVICE_CHANNELS);
        boolean offered = Build.VERSION.SDK_INT >= 28;
        assertEquals(offered ? 1 : 0, FFaudioEngine.debugPriorityInheritance());
        Assume.assumeTrue(offered);
        assertTrue(FFaudioEngine.play(music.getPath()) > 0);
        await("audible", 5, () -> FFaudioEngine.status().position > 1);
        FFaudioEngine.Output start = FFaudioEngine.output();
        sleep(5000);
        FFaudioEngine.Output quiet = FFaudioEngine.output();
        AtomicBoolean stop = new AtomicBoolean();
        List<Thread> hogs = new ArrayList<>();
        try {
            for (int i = 0; i < Runtime.getRuntime().availableProcessors(); i++) {
                Thread hog = new Thread(() -> {
                    while (!stop.get()) { /* busy */ }
                });
                hog.start();
                hogs.add(hog);
            }
            sleep(5000);
        } finally {
            stop.set(true);
            for (Thread hog : hogs) hog.join(5000);
        }
        sleep(500);
        FFaudioEngine.Output loaded = FFaudioEngine.output();
        Log.i(TAG, "start " + start + "\nquiet " + quiet + "\nafter " + hogs.size() + " hogs " + loaded);
        assertEquals("shortfall", 0, loaded.shortfallFrames - quiet.shortfallFrames);
        assertTrue("underruns", loaded.underruns - quiet.underruns <= quiet.underruns - start.underruns);
        assertTrue("played", loaded.soundFrames - quiet.soundFrames > loaded.sampleRate * 4L);
    }

    @Test
    public void shutdownDuringATransitionReturnsAtOnce() throws Exception {
        File song = Fixtures.wav(dir, "transition.wav", RATE, 2, 16, constant(RATE * 10, 64));
        // Accepts and never answers
        try (ServerSocket server = new ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))) {
            String hung = "http://127.0.0.1:" + server.getLocalPort() + "/hang.wav";
            for (String incoming : new String[] {song.getPath(), hung}) {
                boolean running = incoming.equals(song.getPath());
                start(FFaudioEngine.DEVICE_CHANNELS);
                int first = FFaudioEngine.play(song.getPath());
                int next = FFaudioEngine.queueMix(incoming, 0, 2, false);
                assertTrue("queued: " + next, next > 0);
                assertEquals(0, FFaudioEngine.setTrackEnd(first, 3));
                try (Socket client = running ? null : server.accept()) {
                    // The mix is due from 1 s to 3 s of the first song
                    if (running) {
                        await("mixing", 10, () -> FFaudioEngine.status().handle == next);
                        Log.i(TAG, "output: " + FFaudioEngine.output());
                    } else {
                        await("mix due", 10, () -> FFaudioEngine.status().position > 1.5);
                        assertEquals("the current song", first, FFaudioEngine.status().handle);
                    }
                    long started = System.nanoTime();
                    assertEquals(0, FFaudioEngine.shutdown());
                    double seconds = (System.nanoTime() - started) / 1e9;
                    Log.i(TAG, "shutdown during a transition, running " + running + ": " + seconds + " s");
                    assertTrue("slow shutdown " + seconds, seconds < 3);
                }
                // The engine starts and plays again
                start(FFaudioEngine.DEVICE_CHANNELS);
                assertTrue(FFaudioEngine.play(song.getPath()) > 0);
                await("plays again", 5, () -> FFaudioEngine.status().position > 0.2);
                assertEquals(0, FFaudioEngine.shutdown());
            }
        }
    }

    @Test
    public void rapidTrackChangesAndRepeatedInitSurviveErrorsAndCancels() throws Exception {
        File wav = Fixtures.sine(dir, "stress.wav", RATE, 2, 3, "-c:a", "pcm_s16le");
        File flac = Fixtures.sine(dir, "stress.flac", 44100, 2, 3, "-c:a", "flac");
        File cut = truncatedFlac("stress-cut.flac");
        String[] sources = {wav.getPath(), flac.getPath(), cut.getPath(),
                new File(dir, "missing.flac").getPath()};
        Random random = new Random(2);
        // Threads FFmpegKit and the audio server keep once created
        for (int i = 0; i < 12; i++) cycle(i, sources, random);
        sleep(1000);
        int threads = ownThreads();
        String names = threadNames();
        int descriptors = count("/proc/self/fd");

        start(FFaudioEngine.DEVICE_CHANNELS);
        try (ParcelFileDescriptor file =
                ParcelFileDescriptor.open(wav, ParcelFileDescriptor.MODE_READ_ONLY)) {
            for (int change = 0; change < 240; change++) {
                String source = change % 5 == 4
                        ? FFaudioEngine.descriptorPath(file.getFd()) : sources[change % 4];
                assertTrue(FFaudioEngine.play(source) > 0);
                if (change % 3 == 0) assertTrue(FFaudioEngine.queue(sources[change % 2]) > 0);
                if (change % 7 == 0) assertEquals(0, FFaudioEngine.seek(1));
                if (change % 11 == 0) assertEquals(0, FFaudioEngine.skip());
                sleep(random.nextInt(60));
                while (FFaudioEngine.pollEvent() != null) continue;
            }
        }
        int last = FFaudioEngine.play(wav.getPath());
        await("plays after the changes", 5, () -> FFaudioEngine.status().handle == last
                && FFaudioEngine.status().position > 0.2);
        assertEquals(0, FFaudioEngine.shutdown());

        for (int i = 0; i < 120; i++) cycle(i, sources, random);
        sleep(2000);
        int threadsAfter = ownThreads();
        int descriptorsAfter = count("/proc/self/fd");
        Log.i(TAG, "240 changes, 120 cycles: threads " + threads + " -> " + threadsAfter
                + " descriptors " + descriptors + " -> " + descriptorsAfter);
        Log.i(TAG, "threads by name: " + names + " -> " + threadNames());
        assertTrue("threads grow: " + names + " -> " + threadNames(),
                threadsAfter <= threads + 5);
        assertTrue("descriptors grow", descriptorsAfter <= descriptors + 5);
    }

    /**
     * The threads this process owns. Android starts its binder threads when calls come in and keeps them in its
     * own pool: in 40 runs no other name changed in number, and these did by up to 4.
     */
    private static int ownThreads() {
        int own = 0;
        for (java.io.File task : new java.io.File("/proc/self/task").listFiles()) {
            try {
                String name = new String(java.nio.file.Files.readAllBytes(
                        new java.io.File(task, "comm").toPath())).trim();
                if (!name.startsWith("binder:")) own++;
            } catch (java.io.IOException gone) {
                // the thread ended meanwhile
            }
        }
        return own;
    }

    /** How many threads run under each name, without the numbers that tell them apart. */
    private static String threadNames() {
        java.util.Map<String, Integer> names = new java.util.TreeMap<>();
        for (java.io.File task : new java.io.File("/proc/self/task").listFiles()) {
            try {
                String name = new String(java.nio.file.Files.readAllBytes(
                        new java.io.File(task, "comm").toPath())).trim();
                names.merge(name.replaceAll("[0-9]+", "#"), 1, Integer::sum);
            } catch (java.io.IOException gone) {
                // the thread ended meanwhile
            }
        }
        return names.toString();
    }

    /** One init to shutdown with a decode, an FFmpegKit session and the stream running. */
    private void cycle(int i, String[] sources, Random random) throws InterruptedException {
        start(i % 4 == 3 ? FFaudioEngine.OFFLINE : FFaudioEngine.DEVICE_CHANNELS);
        assertTrue(FFaudioEngine.play(sources[i % sources.length]) > 0);
        FFmpegSession session = FFmpegKit.executeWithArgumentsAsync(new String[] {
                "-f", "lavfi", "-i", "sine", "-t", "30", "-f", "null", "-"}, s -> {});
        Thread decode = new Thread(() -> FFaudioEngine.decode(sources[(i / 2) % sources.length]));
        decode.start();
        sleep(random.nextInt(120));
        if (i % 2 == 0) FFmpegKit.cancel(session.getSessionId());
        assertEquals(0, FFaudioEngine.shutdown());
        decode.join(10000);
        assertTrue("decode outlives shutdown", !decode.isAlive());
        await("session ends", 30, () -> session.getReturnCode() != null);
    }

    @Test
    public void sustainedPlaybackWithAnalysis() throws Exception {
        Assume.assumeTrue("only with -e longRun true", "true".equals(
                InstrumentationRegistry.getArguments().getString("longRun")));
        final long length = TimeUnit.MINUTES.toNanos(31);
        File music = Fixtures.sine(dir, "sustained.flac", RATE, 2, 120, "-c:a", "flac");
        File work = Fixtures.sine(dir, "analyse.flac", 44100, 2, 120, "-c:a", "flac");
        start(FFaudioEngine.DEVICE_CHANNELS);
        int errors = 0, analyses = 0, decodes = 0, tracks = 1;
        assertTrue(FFaudioEngine.play(music.getPath()) > 0);
        await("audible", 5, () -> FFaudioEngine.status().position > 1);
        long begun = System.nanoTime();
        long rssStart = 0, rssLast = 0, nextReport = 0;
        boolean off = false;
        FFaudioEngine.Output first = FFaudioEngine.output();
        try {
            while (System.nanoTime() - begun < length) {
                long minutes = TimeUnit.NANOSECONDS.toMinutes(System.nanoTime() - begun);
                if (off != (minutes >= 10 && minutes < 22)) {
                    off = !off;
                    shell("input keyevent " + (off ? 223 : 224));
                    Log.i(TAG, "sustained: screen " + (off ? "off" : "on") + " at " + minutes);
                }
                FFmpegSession session = FFmpegKit.executeWithArguments(new String[] {
                        "-i", work.getPath(), "-af", "ebur128", "-f", "null", "-"});
                if (ReturnCode.isSuccess(session.getReturnCode())) analyses++;
                else errors++;
                if (FFaudioEngine.decode(work.getPath()) > 0) decodes++;
                else errors++;
                for (FFaudioEngine.Event event; (event = FFaudioEngine.pollEvent()) != null; ) {
                    if (event.type != FFaudioEngine.EVENT_TRACK_ENDED) continue;
                    if (event.reason == FFaudioEngine.END_ERROR) errors++;
                    assertTrue(FFaudioEngine.play(music.getPath()) > 0);
                    tracks++;
                }
                sleep(3000);
                if (System.nanoTime() - begun >= nextReport) {
                    nextReport += TimeUnit.MINUTES.toNanos(1);
                    rssLast = residentKb();
                    // The first minutes fill the allocator's and FFmpegKit's session caches
                    if (minutes <= 5) rssStart = rssLast;
                    Log.i(TAG, "sustained minute " + minutes + " rssKb=" + rssLast
                            + " nativeHeap=" + Debug.getNativeHeapAllocatedSize()
                            + " threads=" + count("/proc/self/task")
                            + " analyses=" + analyses + " errors=" + errors + " "
                            + FFaudioEngine.output());
                }
            }
        } finally {
            shell("input keyevent 224");
        }
        FFaudioEngine.Output last = FFaudioEngine.output();
        long seconds = TimeUnit.NANOSECONDS.toSeconds(System.nanoTime() - begun);
        Log.i(TAG, "sustained seconds=" + seconds + " tracks=" + tracks + " analyses=" + analyses
                + " decodes=" + decodes + " errors=" + errors + " underruns=" + last.underruns
                + " shortfall=" + (last.shortfallFrames - first.shortfallFrames)
                + " reopens=" + last.reopenCount + " rssKb " + rssStart + " -> " + rssLast);
        assertTrue(last.open);
        assertEquals("errors", 0, errors);
        assertTrue("memory grows: " + rssStart + " -> " + rssLast, rssLast < rssStart + 100_000);
        assertTrue("output stopped", last.frames - first.frames > (seconds - 60) * last.sampleRate);
    }

    // ---- helpers ----

    private void start(int channels) {
        assertEquals("init", 0, FFaudioEngine.init(channels));
        assertEquals(0, FFaudioEngine.setVolume(channels == FFaudioEngine.OFFLINE ? 1f : 0.2f));
    }

    private static void delete(File dir) {
        File[] files = dir.listFiles();
        if (files != null) for (File file : files) file.delete();
        dir.delete();
    }

    private static void sleep(long millis) {
        try {
            Thread.sleep(millis);
        } catch (InterruptedException e) {
            throw new AssertionError(e);
        }
    }

    private interface Condition {
        boolean holds();
    }

    private static void await(String what, double seconds, Condition condition) {
        long deadline = System.nanoTime() + (long) (seconds * 1e9);
        while (!condition.holds()) {
            if (System.nanoTime() > deadline) fail("Timed out waiting for " + what);
            sleep(10);
        }
    }

    private static void awaitError(int handle) {
        await("track " + handle + " to fail", 15, () -> {
            for (FFaudioEngine.Event event; (event = FFaudioEngine.pollEvent()) != null; ) {
                if (event.type != FFaudioEngine.EVENT_TRACK_ENDED || event.handle != handle) {
                    continue;
                }
                assertEquals(FFaudioEngine.END_ERROR, event.reason);
                assertTrue(event.error < 0);
                return true;
            }
            return false;
        });
    }

    /** Everything rendered offline until the track has ended, two channels. */
    private float[] renderUntilEnded(int handle) {
        float[] buffer = new float[997 * 2];
        List<float[]> blocks = new ArrayList<>();
        int total = 0;
        long deadline = System.nanoTime() + 20_000_000_000L;
        boolean ended = false;
        while (!ended) {
            assertTrue("offline render stalled", System.nanoTime() < deadline);
            int got = FFaudioEngine.renderOffline(buffer, 2, RATE);
            assertTrue("render: " + got, got >= 0);
            blocks.add(Arrays.copyOf(buffer, got * 2));
            total += got * 2;
            for (FFaudioEngine.Event event; (event = FFaudioEngine.pollEvent()) != null; ) {
                if (event.type == FFaudioEngine.EVENT_TRACK_ENDED && event.handle == handle) {
                    assertEquals(FFaudioEngine.END_FINISHED, event.reason);
                    ended = true;
                }
            }
            if (got == 0) sleep(5);
        }
        float[] mix = new float[total];
        int at = 0;
        for (float[] block : blocks) {
            System.arraycopy(block, 0, mix, at, block.length);
            at += block.length;
        }
        return mix;
    }

    /** 16 bit stereo samples from index {@code from} against the mix from index {@code at}. */
    private static void assertSamples(int[] samples, int from, float[] mix, int at, int count) {
        for (int i = 0; i < count; i++) {
            float expected = samples[from + i] / 32768f;
            if (mix[at + i] != expected) {
                fail("sample " + i + ": " + mix[at + i] + " != " + expected);
            }
        }
    }

    private static int[] ramp(int frames, int step) {
        int[] samples = new int[frames * 2];
        for (int i = 0; i < samples.length; i++) samples[i] = (i * step) % 20000 - 10000;
        return samples;
    }

    private static int[] constant(int frames, int value) {
        int[] samples = new int[frames * 2];
        Arrays.fill(samples, value);
        return samples;
    }

    private File truncatedFlac(String name) throws IOException {
        File file = Fixtures.sine(dir, name, 96000, 2, 2,
                "-c:a", "flac", "-sample_fmt", "s32", "-bits_per_raw_sample", "24");
        try (RandomAccessFile cut = new RandomAccessFile(file, "rw")) {
            cut.setLength(cut.length() / 2);
        }
        return file;
    }

    private static byte[] wavHeader(int data) {
        ByteBuffer buffer = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN);
        buffer.put("RIFF".getBytes()).putInt(36 + data).put("WAVEfmt ".getBytes());
        buffer.putInt(16).putShort((short) 1).putShort((short) 2).putInt(RATE);
        buffer.putInt(RATE * 4).putShort((short) 4).putShort((short) 16);
        buffer.put("data".getBytes()).putInt(data);
        return buffer.array();
    }

    private static int count(String directory) {
        return new File(directory).list().length;
    }

    private static long residentKb() throws IOException {
        try (BufferedReader reader = new BufferedReader(new FileReader("/proc/self/status"))) {
            for (String line; (line = reader.readLine()) != null; ) {
                if (line.startsWith("VmRSS:")) return Long.parseLong(line.replaceAll("\\D", ""));
            }
        }
        return 0;
    }

    private static void shell(String command) throws IOException {
        try (ParcelFileDescriptor.AutoCloseInputStream out =
                new ParcelFileDescriptor.AutoCloseInputStream(InstrumentationRegistry
                        .getInstrumentation().getUiAutomation().executeShellCommand(command))) {
            while (out.read() >= 0) continue;
        }
    }

    /** A seekable descriptor without a path, as document providers give. Reads past {@code limit} fail. */
    private final class Proxy implements AutoCloseable {
        final CountDownLatch released = new CountDownLatch(1);
        final ParcelFileDescriptor fd;
        private final HandlerThread thread = new HandlerThread("document");

        Proxy(byte[] bytes, long limit) throws IOException {
            thread.start();
            fd = context.getSystemService(StorageManager.class).openProxyFileDescriptor(
                    ParcelFileDescriptor.MODE_READ_ONLY, new ProxyFileDescriptorCallback() {
                        @Override
                        public long onGetSize() {
                            return bytes.length;
                        }

                        @Override
                        public int onRead(long offset, int size, byte[] data) throws ErrnoException {
                            if (offset + size > limit) {
                                throw new ErrnoException("read", OsConstants.EIO);
                            }
                            int count = (int) Math.max(0, Math.min(size, bytes.length - offset));
                            if (count > 0) System.arraycopy(bytes, (int) offset, data, 0, count);
                            return count;
                        }

                        @Override
                        public void onRelease() {
                            released.countDown();
                        }
                    }, new Handler(thread.getLooper()));
        }

        @Override
        public void close() throws Exception {
            fd.close();
            released.await(5, TimeUnit.SECONDS);
            thread.quitSafely();
        }
    }

    /** A local HTTP server that sends the start of a long WAV and then nothing. */
    private static final class Trickle implements AutoCloseable {
        private final ServerSocket server =
                new ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"));
        private final List<Socket> clients = new ArrayList<>();

        Trickle() throws IOException {
            new Thread(() -> {
                try {
                    while (true) {
                        Socket client = server.accept();
                        synchronized (clients) {
                            clients.add(client);
                        }
                        OutputStream out = client.getOutputStream();
                        int data = RATE * 4 * 600;
                        out.write(("HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nContent-Length: "
                                + (44 + data) + "\r\n\r\n").getBytes());
                        out.write(wavHeader(data));
                        // More than FFmpeg reads to open a file
                        out.write(new byte[RATE * 4 * 8]);
                        out.flush();
                    }
                } catch (IOException closed) {
                    // close()
                }
            }).start();
        }

        String url() {
            return "http://127.0.0.1:" + server.getLocalPort() + "/slow.wav";
        }

        @Override
        public void close() throws IOException {
            server.close();
            synchronized (clients) {
                for (Socket client : clients) client.close();
            }
        }
    }
}
