package org.flatbed.flatbed

import android.app.Application
import android.content.ContentValues
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.MediaStore
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.effect.Presentation
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** The Android editor: same model as iOS/Sources/Editor.swift. */
class Editor(private val app: Application) : AndroidViewModel(app) {
    var segments by mutableStateOf(emptyList<Segment>()); private set
    var playhead by mutableStateOf(0L); private set
    var isPlaying by mutableStateOf(false); private set
    var selection by mutableStateOf<Range?>(null); private set
    var tray by mutableStateOf(emptyList<List<Segment>>()); private set
    var saveProgress by mutableStateOf<Float?>(null); private set
    var isImporting by mutableStateOf(false); private set
    var message by mutableStateOf<String?>(null)
    var savedUri: Uri? = null; private set
    var lastError: String? = null; private set

    private var undoStack by mutableStateOf(emptyList<List<Segment>>())
    private var redoStack by mutableStateOf(emptyList<List<Segment>>())
    val canUndo get() = undoStack.isNotEmpty()
    val canRedo get() = redoStack.isNotEmpty()
    val total get() = Timeline.duration(segments)

    val player: ExoPlayer = ExoPlayer.Builder(app).build()

    init {
        player.addListener(object : Player.Listener {
            override fun onIsPlayingChanged(playing: Boolean) { isPlaying = playing }
            override fun onPlayerError(error: PlaybackException) = fail("Couldn't play this video", error)
        })
        viewModelScope.launch {
            while (true) {
                if (player.isPlaying) playhead = playerTime()
                delay(33)
            }
        }
    }

    override fun onCleared() = player.release()

    private fun fail(what: String, error: Throwable) {
        lastError = "$what. ${error.message ?: ""} ${error.cause ?: ""}"
        message = lastError
    }

    // Adding videos

    fun addFiles(uris: List<Uri>) {
        if (uris.isEmpty()) return
        isImporting = true
        viewModelScope.launch {
            val clips = mutableListOf<Segment>()
            for (uri in uris) {
                try {
                    val s = withContext(Dispatchers.IO) { measure(uri) }
                    clips += Segment(s, 0, s.durationUs)
                } catch (e: Exception) {
                    fail("Couldn't open that video", e)
                }
            }
            isImporting = false
            insert(clips)
        }
    }

    private fun measure(uri: Uri): Source {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(app, uri)
            fun int(key: Int) = r.extractMetadata(key)?.toIntOrNull() ?: 0
            val w = int(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
            val h = int(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
            val ms = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0
            require(w > 0 && h > 0 && ms > 0) { "It has no picture." }
            val turned = int(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION) % 180 != 0
            val audio = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes"
            return Source(uri.toString(), ms * 1000, if (turned) h else w, if (turned) w else h, audio)
        } finally {
            r.release()
        }
    }

    // Playback. The edit is a playlist of clipped files, so it plays without rendering.

    private fun mediaItem(s: Segment) = MediaItem.Builder().setUri(s.source.uri)
        .setClippingConfiguration(
            MediaItem.ClippingConfiguration.Builder()
                .setStartPositionUs(s.startUs).setEndPositionUs(s.endUs).build()
        ).build()

    private fun playerTime(): Long {
        val i = player.currentMediaItemIndex
        val start = Timeline.boundaries(segments).getOrNull(i) ?: return playhead
        return minOf(total, start + player.currentPosition * 1000)
    }

    fun seek(t: Long) {
        playhead = t.coerceIn(0, total)
        Timeline.locate(segments, playhead)?.let { (i, into) -> player.seekTo(i, into / 1000) }
    }

    /** With a selection, play starts at In unless the playhead is already inside. */
    fun togglePlay() {
        if (segments.isEmpty()) return
        if (player.isPlaying) return pause()
        val r = selection
        if (r != null && playhead !in r.startUs until r.endUs) seek(r.startUs)
        else if (playhead >= total) seek(0)
        player.play()
    }

    fun pause() {
        if (player.isPlaying) playhead = playerTime()
        player.pause()
    }

    // Selecting

    fun markIn() {
        if (playhead >= total) return
        val end = selection?.endUs?.takeIf { it > playhead } ?: total
        selection = Range(playhead, end)
    }

    fun markOut() {
        if (playhead <= 0) return
        val start = selection?.startUs?.takeIf { it < playhead } ?: 0
        selection = Range(start, playhead)
    }

    fun select(startUs: Long, endUs: Long) {
        if (endUs > startUs) selection = Range(startUs, endUs)
    }

    fun selectAll() = select(0, total)
    fun clearSelection() { selection = null }

    fun selectClip(t: Long) {
        val (i, _) = Timeline.locate(segments, t) ?: return
        val b = Timeline.boundaries(segments)
        select(b[i], b[i + 1])
    }

    // Editing

    private fun insert(clip: List<Segment>) {
        if (clip.isEmpty()) return
        val at = playhead
        apply(Timeline.insert(clip, segments, at), at + Timeline.duration(clip))
    }

    fun copy() {
        val r = selection ?: return
        tray = listOf(Timeline.extract(segments, r)) + tray
    }

    fun delete() {
        val r = selection ?: return
        apply(Timeline.remove(segments, r), r.startUs)
    }

    fun cut() { copy(); delete() }
    fun paste(clip: List<Segment>? = tray.firstOrNull()) { clip?.let(::insert) }

    fun undo() {
        val last = undoStack.lastOrNull() ?: return
        undoStack = undoStack.dropLast(1)
        redoStack = redoStack + listOf(segments)
        show(last, playhead)
    }

    fun redo() {
        val next = redoStack.lastOrNull() ?: return
        redoStack = redoStack.dropLast(1)
        undoStack = undoStack + listOf(segments)
        show(next, playhead)
    }

    private fun apply(new: List<Segment>, seekTo: Long) {
        undoStack = undoStack + listOf(segments)
        redoStack = emptyList()
        show(new, seekTo)
    }

    private fun show(new: List<Segment>, seekTo: Long) {
        player.pause()
        selection = null
        segments = new
        playhead = seekTo.coerceIn(0, total)
        val (i, into) = Timeline.locate(new, playhead) ?: (0 to 0L)
        player.setMediaItems(new.map(::mediaItem), i, into / 1000)
        player.prepare()
    }

    // Saving: the first clip sets the picture size and the rest fill it, as on the iPhone.

    private fun composition(): Composition {
        val first = segments.first().source
        val w = first.width / 2 * 2
        val h = first.height / 2 * 2
        val items = segments.map {
            val fill = Presentation.createForWidthAndHeight(w, h, Presentation.LAYOUT_SCALE_TO_FIT_WITH_CROP)
            EditedMediaItem.Builder(mediaItem(it)).setEffects(Effects(listOf(), listOf(fill))).build()
        }
        val sequence = EditedMediaItemSequence.Builder(items)
            .experimentalSetForceAudioTrack(segments.any { it.source.hasAudio })
            .build()
        return Composition.Builder(listOf(sequence))
            .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
            .build()
    }

    fun save() {
        if (segments.isEmpty() || saveProgress != null) return
        pause()
        saveProgress = 0f
        savedUri = null
        val file = File(app.cacheDir, "export.mp4")
        val transformer = Transformer.Builder(app).addListener(object : Transformer.Listener {
            override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                viewModelScope.launch {
                    try {
                        savedUri = withContext(Dispatchers.IO) { addToGallery(file) }
                        message = "Saved to your gallery"
                    } catch (e: Exception) {
                        fail("Couldn't save", e)
                    }
                    saveProgress = null
                }
            }

            override fun onError(composition: Composition, exportResult: ExportResult, exportException: ExportException) {
                saveProgress = null
                file.delete()
                fail("Couldn't save", exportException)
            }
        }).build()
        transformer.start(composition(), file.path)
        viewModelScope.launch {
            val holder = ProgressHolder()
            while (saveProgress != null) {
                if (transformer.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE)
                    saveProgress = holder.progress / 100f
                delay(200)
            }
        }
    }

    private fun addToGallery(file: File): Uri {
        val resolver = app.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, "Flatbed-${System.currentTimeMillis()}.mp4")
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            put(MediaStore.Video.Media.RELATIVE_PATH, "Movies/Flatbed")
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }
        val uri = checkNotNull(
            resolver.insert(MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)
        )
        try {
            checkNotNull(resolver.openOutputStream(uri)).use { out -> file.inputStream().use { it.copyTo(out) } }
            resolver.update(uri, ContentValues().apply { put(MediaStore.Video.Media.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        } finally {
            file.delete()
        }
        return uri
    }
}
