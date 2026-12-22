package org.flatbed.flatbed

import android.graphics.Bitmap
import android.graphics.Color
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.SystemClock
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** The whole core job on a real (virtual) phone: add two videos, copy, paste, play, save. */
@RunWith(AndroidJUnit4::class)
class EditFlowTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val app = inst.targetContext
    private val report = File(app.filesDir, "report.txt").apply { delete() }
    private lateinit var editor: Editor

    private fun <T> main(block: () -> T): T {
        var out: Result<T>? = null
        inst.runOnMainSync { out = runCatching(block) }
        return out!!.getOrThrow()
    }

    private fun waitFor(what: String, seconds: Int, done: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + seconds * 1000
        while (!main(done)) {
            assertNull(main { editor.lastError })
            assertTrue("Timed out: $what", SystemClock.elapsedRealtime() < end)
            SystemClock.sleep(50)
        }
    }

    private fun fixture(name: String): Uri {
        val f = File(app.filesDir, name)
        inst.context.assets.open(name).use { i -> f.outputStream().use { i.copyTo(it) } }
        return Uri.fromFile(f)
    }

    private fun screenshot(name: String) {
        File(app.filesDir, name).outputStream().use {
            inst.uiAutomation.takeScreenshot().compress(Bitmap.CompressFormat.PNG, 100, it)
        }
    }

    @Test fun copyPastePlaySave() {
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            scenario.onActivity { editor = it.editor }
            val files = listOf(fixture("demo.mp4"), fixture("portrait.mp4"))
            main { editor.addFiles(files) }
            waitFor("import", 60) { editor.segments.size == 2 }

            // Copy 2s–5s of the first video and paste it into the middle of the second.
            val whole = main { editor.total }
            main { editor.select(2_000_000, 5_000_000); editor.copy(); editor.seek(14_000_000); editor.paste() }
            assertEquals(whole + 3_000_000, main { editor.total })
            assertEquals(4, main { editor.segments.size })
            assertEquals(17_000_000L, main { editor.playhead })

            // Undo and redo.
            main { editor.undo() }
            assertEquals(whole, main { editor.total })
            main { editor.redo() }
            assertEquals(whole + 3_000_000, main { editor.total })

            // Play over both joins around the pasted piece; note the longest hold-up.
            main { editor.seek(13_000_000); editor.togglePlay() }
            waitFor("playback to start", 60) { editor.playhead > 13_100_000 }
            var last = main { editor.playhead }
            var lastChange = SystemClock.elapsedRealtime()
            var longest = 0L
            waitFor("playback over the joins", 90) {
                val now = SystemClock.elapsedRealtime()
                if (editor.playhead != last) {
                    longest = maxOf(longest, now - lastChange); last = editor.playhead; lastChange = now
                }
                editor.playhead > 18_000_000
            }
            val dropped = main { editor.player.videoDecoderCounters?.droppedBufferCount }
            main { editor.pause(); editor.seek(15_000_000); editor.select(14_000_000, 17_000_000) }
            SystemClock.sleep(3000)
            screenshot("android.png")

            // Save, then open the saved file and check it.
            val t0 = SystemClock.elapsedRealtime()
            val expected = main { editor.total }
            main { editor.save() }
            waitFor("save", 300) { editor.savedUri != null }
            val took = SystemClock.elapsedRealtime() - t0
            val r = MediaMetadataRetriever()
            r.setDataSource(app, main { editor.savedUri })
            fun meta(k: Int) = r.extractMetadata(k)
            val ms = meta(MediaMetadataRetriever.METADATA_KEY_DURATION)!!.toLong()
            val size = meta(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH) + "x" +
                meta(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
            val frames = listOf(1L, 11L, 15L, 20L).map { s ->
                val f = r.getFrameAtTime(s * 1_000_000, MediaMetadataRetriever.OPTION_CLOSEST)!!
                (0 until 100).maxOf { i ->
                    val c = f.getPixel(f.width * (i % 10) / 10, f.height * (i / 10) / 10)
                    maxOf(Color.red(c), Color.green(c), Color.blue(c))
                }
            }
            report.writeText(
                "longest hold-up while playing: $longest ms; dropped frames: $dropped\n" +
                    "saved: $ms ms (expected ${expected / 1000}), $size, took $took ms; brightest per frame: $frames\n"
            )
            assertEquals(expected / 1000.0, ms.toDouble(), 300.0)
            assertEquals("640x360", size)
            assertEquals("yes", meta(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO))
            assertTrue("A saved frame is black: $frames", frames.all { it > 40 })
            r.release()
        }
    }
}
