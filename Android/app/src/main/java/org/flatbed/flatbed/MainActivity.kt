package org.flatbed.flatbed

import android.os.Bundle
import android.view.LayoutInflater
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.drag
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.ui.PlayerView
import java.util.Locale
import kotlin.math.abs
import kotlinx.coroutines.delay

private val Yellow = Color(0xFFFFD60A)

class MainActivity : ComponentActivity() {
    val editor: Editor by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(primary = Yellow, onPrimary = Color.Black)) {
                Surface(Modifier.fillMaxSize()) { EditorScreen(editor) }
            }
        }
    }

    override fun onStop() {
        editor.pause()
        super.onStop()
    }
}

fun formatTime(us: Long): String {
    val cs = us / 10_000
    return String.format(Locale.US, "%d:%02d.%02d", cs / 6000, cs / 100 % 60, cs % 100)
}

@Composable
fun EditorScreen(editor: Editor) {
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) {
        editor.addFiles(it)
    }
    val hasClips = editor.segments.isNotEmpty()
    val hasSelection = editor.selection != null

    LaunchedEffect(editor.message) {
        if (editor.message != null) { delay(4000); editor.message = null }
    }

    Column(
        Modifier.fillMaxSize().safeDrawingPadding().padding(horizontal = 12.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Button({
                picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.VideoOnly))
            }) { Text("Add") }
            Spacer(Modifier.weight(1f))
            TextButton({ editor.undo() }, enabled = editor.canUndo) { Text("Undo") }
            TextButton({ editor.redo() }, enabled = editor.canRedo) { Text("Redo") }
            val p = editor.saveProgress
            if (p != null) CircularProgressIndicator({ p })
            else TextButton({ editor.save() }, enabled = hasClips) { Text("Save") }
        }

        Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
            val first = editor.segments.firstOrNull()?.source
            if (first != null) {
                AndroidView(
                    factory = {
                        (LayoutInflater.from(it).inflate(R.layout.player, null) as PlayerView)
                            .apply { player = editor.player }
                    },
                    modifier = Modifier.aspectRatio(first.width.toFloat() / first.height).clipToBounds(),
                )
            } else {
                Text(if (editor.isImporting) "Opening…" else "Add a video to start")
            }
            editor.message?.let {
                Surface(
                    Modifier.align(Alignment.BottomCenter).padding(8.dp),
                    shape = MaterialTheme.shapes.medium,
                    tonalElevation = 6.dp,
                ) { Text(it, Modifier.padding(12.dp)) }
            }
        }

        Row(verticalAlignment = Alignment.CenterVertically) {
            FilledTonalButton({ editor.togglePlay() }, enabled = hasClips) {
                Text(if (editor.isPlaying) "Pause" else "Play")
            }
            Text(
                "  ${formatTime(editor.playhead)} / ${formatTime(editor.total)}",
                fontFamily = FontFamily.Monospace,
            )
            Spacer(Modifier.weight(1f))
            editor.selection?.let {
                Text(formatTime(it.durationUs), color = Yellow, fontFamily = FontFamily.Monospace)
            }
        }

        TimelineStrip(editor, Modifier.fillMaxWidth().height(64.dp))

        Row(Modifier.horizontalScroll(rememberScrollState())) {
            TextButton({ editor.markIn() }, enabled = hasClips) { Text("In") }
            TextButton({ editor.markOut() }, enabled = hasClips) { Text("Out") }
            TextButton({ editor.cut() }, enabled = hasSelection) { Text("Cut") }
            TextButton({ editor.copy() }, enabled = hasSelection) { Text("Copy") }
            TextButton({ editor.paste() }, enabled = editor.tray.isNotEmpty()) { Text("Paste") }
            TextButton({ editor.delete() }, enabled = hasSelection) { Text("Delete") }
            TextButton({ editor.selectClip(editor.playhead) }, enabled = hasClips) { Text("Clip") }
            TextButton({ editor.selectAll() }, enabled = hasClips) { Text("All") }
            TextButton({ editor.clearSelection() }, enabled = hasSelection) { Text("Clear") }
        }

        // The tray: pieces you copied. Tap one to paste it at the playhead.
        if (editor.tray.isNotEmpty()) {
            Row(
                Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                editor.tray.forEach { clip ->
                    FilledTonalButton({ editor.paste(clip) }) { Text(formatTime(Timeline.duration(clip))) }
                }
            }
        }
    }
}

/** Clips, joins, the yellow In/Out box and the playhead. Drag to scrub, or drag a yellow edge. */
@Composable
fun TimelineStrip(editor: Editor, modifier: Modifier) {
    Canvas(modifier.pointerInput(Unit) {
        awaitEachGesture {
            val down = awaitFirstDown()
            val total = editor.total
            if (total <= 0) return@awaitEachGesture
            fun time(x: Float) = (x / size.width * total).toLong().coerceIn(0, total)
            fun x(t: Long) = t.toFloat() / total * size.width
            val snapPoints = Timeline.boundaries(editor.segments)
            fun snapped(x: Float): Long =
                snapPoints.minByOrNull { abs(x(it) - x) }?.takeIf { abs(x(it) - x) < 8.dp.toPx() } ?: time(x)

            editor.pause()
            val r = editor.selection
            val toIn = r?.let { abs(x(it.startUs) - down.position.x) } ?: Float.MAX_VALUE
            val toOut = r?.let { abs(x(it.endUs) - down.position.x) } ?: Float.MAX_VALUE
            val onEdge = minOf(toIn, toOut) < 22.dp.toPx()
            val minLength = 33_000L

            fun move(px: Float) {
                val t = snapped(px)
                if (r != null && onEdge) {
                    if (toIn <= toOut) {
                        val s = minOf(t, r.endUs - minLength).coerceAtLeast(0)
                        editor.select(s, r.endUs); editor.seek(s)
                    } else {
                        val e = maxOf(t, r.startUs + minLength).coerceAtMost(total)
                        editor.select(r.startUs, e); editor.seek(e)
                    }
                } else editor.seek(t)
            }
            if (!onEdge) move(down.position.x)
            drag(down.id) { it.consume(); move(it.position.x) }
        }
    }) {
        val total = editor.total
        val corner = CornerRadius(6.dp.toPx())
        drawRoundRect(Color(0xFF2C2C2E), cornerRadius = corner)
        if (total <= 0) return@Canvas
        fun x(t: Long) = t.toFloat() / total * size.width

        val b = Timeline.boundaries(editor.segments)
        editor.segments.indices.forEach { i ->
            drawRoundRect(
                if (i % 2 == 0) Color(0xFF3A6EA5) else Color(0xFF4F8A6B),
                Offset(x(b[i]) + 1, 6.dp.toPx()),
                Size((x(b[i + 1]) - x(b[i]) - 2).coerceAtLeast(1f), size.height - 12.dp.toPx()), corner,
            )
        }
        editor.selection?.let {
            val x0 = x(it.startUs)
            val x1 = x(it.endUs)
            drawRect(Color.Black.copy(alpha = 0.45f), size = Size(x0, size.height))
            drawRect(Color.Black.copy(alpha = 0.45f), Offset(x1, 0f), Size(size.width - x1, size.height))
            drawRoundRect(
                Yellow, Offset(x0, 2.dp.toPx()), Size(x1 - x0, size.height - 4.dp.toPx()),
                corner, Stroke(3.dp.toPx()),
            )
            val w = 9.dp.toPx()
            drawRoundRect(Yellow, Offset(x0, 2.dp.toPx()), Size(w, size.height - 4.dp.toPx()), corner)
            drawRoundRect(Yellow, Offset(x1 - w, 2.dp.toPx()), Size(w, size.height - 4.dp.toPx()), corner)
        }
        val px = x(editor.playhead)
        drawLine(Color.Red, Offset(px, 0f), Offset(px, size.height), 2.dp.toPx())
    }
}
