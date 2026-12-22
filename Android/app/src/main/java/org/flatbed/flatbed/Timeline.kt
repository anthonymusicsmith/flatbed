package org.flatbed.flatbed

/** A video file, measured once when it's added. Sizes are as displayed (rotation applied). */
data class Source(
    val uri: String,
    val durationUs: Long,
    val width: Int,
    val height: Int,
    val hasAudio: Boolean,
)

/** A piece of a source file. Nothing is re-encoded until you save. */
data class Segment(val source: Source, val startUs: Long, val endUs: Long) {
    val durationUs get() = endUs - startUs
}

data class Range(val startUs: Long, val endUs: Long) {
    val durationUs get() = endUs - startUs
}

/** The same edits as Sources/Timeline.swift, on plain lists. Times are microseconds. */
object Timeline {
    fun duration(segs: List<Segment>) = segs.sumOf { it.durationUs }

    /** Start of each clip, plus the end of the last. */
    fun boundaries(segs: List<Segment>) = segs.runningFold(0L) { t, s -> t + s.durationUs }

    /** Which clip is at time t, and how far into it. The very end belongs to the last clip. */
    fun locate(segs: List<Segment>, t: Long): Pair<Int, Long>? {
        if (segs.isEmpty()) return null
        var start = 0L
        segs.forEachIndexed { i, s ->
            if (t < start + s.durationUs) return i to maxOf(0, t - start)
            start += s.durationUs
        }
        return segs.lastIndex to segs.last().durationUs
    }

    fun extract(segs: List<Segment>, r: Range): List<Segment> {
        var start = 0L
        return segs.mapNotNull { s ->
            val a = maxOf(r.startUs, start) - start
            val b = minOf(r.endUs, start + s.durationUs) - start
            start += s.durationUs
            if (b > a) s.copy(startUs = s.startUs + a, endUs = s.startUs + b) else null
        }
    }

    fun remove(segs: List<Segment>, r: Range) = normalize(
        extract(segs, Range(0, r.startUs)) + extract(segs, Range(r.endUs, duration(segs)))
    )

    fun insert(clip: List<Segment>, segs: List<Segment>, at: Long) = normalize(
        extract(segs, Range(0, at)) + clip + extract(segs, Range(at, duration(segs)))
    )

    /** Rejoins neighbours that run straight on from each other in the same file. */
    private fun normalize(segs: List<Segment>) = segs.fold(emptyList<Segment>()) { out, s ->
        val last = out.lastOrNull()
        if (last != null && last.source == s.source && last.endUs == s.startUs)
            out.dropLast(1) + last.copy(endUs = s.endUs)
        else out + s
    }
}
