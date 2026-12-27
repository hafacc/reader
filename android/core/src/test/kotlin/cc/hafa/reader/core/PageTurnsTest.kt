package cc.hafa.reader.core

import kotlin.test.Test
import kotlin.test.assertEquals

/** A pager and a reader whose snapshots arrive late, one per [arrive]. */
private class Pages(rows: List<String>, open: String, drawn: String = open) {
    /** Every article opened by the pager. */
    val opened = mutableListOf<String>()

    /** The article open in the reader. */
    var open = open
        private set

    /** The page the pager shows. */
    var shown = drawn
        private set
    private var rows = rows
    private var drawn = drawn
    private val waiting = ArrayDeque<Pair<List<String>, String>>()
    private val turns = PageTurns()

    init {
        if (open != drawn) {
            waiting.add(rows to open)
        }
        settle()
    }

    /** Open an article from outside the pager, or none, perhaps while it is [scrolling]. */
    fun openElsewhere(id: String, scrolling: Boolean = false) {
        open = id
        waiting.add(rows to id)
        settle(scrolling)
    }

    /** Rows changed by sync. */
    fun change(changed: List<String>) {
        waiting.add(changed to open)
    }

    /** Start a swipe that has passed on to [id]. */
    fun drag(id: String) {
        settle(scrolling = true)
        shown = id
        settle(scrolling = true)
    }

    /** The swipe comes to rest. */
    fun rest() = settle()

    /** The next snapshot reaches the pager; false when none is left. */
    fun arrive(scrolling: Boolean = false): Boolean {
        val next = waiting.removeFirstOrNull()
        if (next != null) {
            rows = next.first
            drawn = next.second
            settle(scrolling)
        }
        return next != null
    }

    /** Let every snapshot arrive, failing when they never stop. */
    fun finish() {
        var turn = 0
        while (arrive()) {
            turn += 1
            check(turn < 20) { "the pager and the reader chase each other: $opened" }
        }
    }

    private fun settle(scrolling: Boolean = false) {
        when (val move = turns.next(scrolling, shown, rows, drawn, open)) {
            PageMove.Stay -> Unit
            is PageMove.Show -> {
                shown = rows[move.index]
                settle()
            }
            is PageMove.Open -> {
                opened.add(move.id)
                openElsewhere(move.id)
            }
        }
    }
}

class PageTurnsTest {
    private val rows = listOf("a", "b", "c", "d")

    @Test
    fun `an article opened while the pager still draws another is shown and stays open`() {
        val pages = Pages(rows, open = "c", drawn = "a")
        pages.finish()
        assertEquals("c", pages.shown)
        assertEquals("c", pages.open)
        assertEquals(emptyList(), pages.opened)
    }

    @Test
    fun `a swipe opens the article it ends on once`() {
        val pages = Pages(rows, open = "b")
        pages.drag("c")
        assertEquals("b", pages.open)
        pages.rest()
        pages.drag("d")
        pages.rest()
        pages.finish()
        assertEquals(listOf("c", "d"), pages.opened)
        assertEquals("d", pages.shown)
    }

    @Test
    fun `a swipe that springs back opens nothing`() {
        val pages = Pages(rows, open = "c", drawn = "a")
        pages.drag("b")
        pages.drag("a")
        pages.rest()
        pages.finish()
        assertEquals(emptyList(), pages.opened)
        assertEquals("c", pages.shown)
    }

    @Test
    fun `an article opened elsewhere during a swipe wins`() {
        val pages = Pages(rows, open = "a")
        pages.drag("b")
        pages.openElsewhere("d", scrolling = true)
        pages.arrive(scrolling = true)
        pages.rest()
        pages.finish()
        assertEquals(emptyList(), pages.opened)
        assertEquals("d", pages.shown)
    }

    @Test
    fun `rows changing under the pager never open an article`() {
        val pages = Pages(rows, open = "c")
        pages.change(listOf("new", "a", "c", "d"))
        pages.change(listOf("a", "b"))
        pages.change(rows)
        pages.finish()
        assertEquals(emptyList(), pages.opened)
        assertEquals("c", pages.shown)
    }

    @Test
    fun `a closing article opens and follows nothing, and the next one is shown`() {
        val pages = Pages(rows, open = "b")
        pages.drag("c")
        pages.openElsewhere("", scrolling = true)
        pages.rest()
        pages.finish()
        assertEquals(emptyList(), pages.opened)
        pages.openElsewhere("a")
        pages.finish()
        assertEquals("a", pages.shown)
        assertEquals("a", pages.open)
    }
}
