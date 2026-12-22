package org.flatbed.flatbed

import org.junit.Assert.assertEquals
import org.junit.Test

class TimelineTest {
    private val a = Segment(Source("a", 10, 640, 360, true), 0, 10)
    private val b = Segment(Source("b", 6, 360, 640, false), 0, 6)

    @Test fun extractAcrossJoin() = assertEquals(
        listOf(a.copy(startUs = 8), b.copy(endUs = 2)), Timeline.extract(listOf(a, b), Range(8, 12))
    )

    @Test fun insertSplitsClip() = assertEquals(
        listOf(a.copy(endUs = 4), b, a.copy(startUs = 4)), Timeline.insert(listOf(b), listOf(a), 4)
    )

    @Test fun removingAnInsertRejoins() = assertEquals(
        listOf(a), Timeline.remove(Timeline.insert(listOf(b), listOf(a), 4), Range(4, 10))
    )

    @Test fun removeEverything() = assertEquals(emptyList<Segment>(), Timeline.remove(listOf(a, b), Range(0, 16)))

    @Test fun locate() {
        assertEquals(1 to 0L, Timeline.locate(listOf(a, b), 10))
        assertEquals(1 to 6L, Timeline.locate(listOf(a, b), 16))
        assertEquals(null, Timeline.locate(emptyList(), 0))
    }
}
