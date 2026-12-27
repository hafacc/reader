package cc.hafa.reader.core

import java.lang.management.ManagementFactory
import kotlin.test.Test
import kotlin.test.assertTrue

private const val SMALL = 4000
private const val GROWTH = 8

// growing with the square would take 64 times as long
private const val MOST_GROWTH = 28.0

/** Reading a hostile feed or page takes time in proportion to its length. */
class LinearTest {
    private val threads = ManagementFactory.getThreadMXBean()

    /** Processor time of a call in nanoseconds, which other programs do not add to; the least of a few. */
    private fun cost(tries: Int, run: () -> Unit): Double =
        (1..tries).minOf {
            val before = threads.currentThreadCpuTime
            run()
            threads.currentThreadCpuTime - before
        }.toDouble()

    private fun assertLinear(name: String, run: (length: Int) -> Unit) {
        val small = maxOf(500_000.0, cost(10) { run(SMALL) })
        val growth = cost(2) { run(SMALL * GROWTH) } / small
        assertTrue(growth < MOST_GROWTH, "$name took $growth times as long for $GROWTH times the text")
    }

    @Test
    fun `a description of the same markup over and over is read in time`() {
        val parts = listOf(
            "<", "<img ", "<img src=\"", "<img src='", "<img width=\"1\" ", "<img srcset='a,,",
            "&#1", "&#x", "&a", "a  ", "<b>", "</b>", "\r",
        )
        for (part in parts) {
            assertLinear(part) { length ->
                val body = "<![CDATA[a${part.repeat(length)}b]]>"
                parseFeed(
                    "<rss><channel><item><guid>1</guid><description>$body</description></item></channel></rss>",
                    "https://a.example/feed",
                )
            }
        }
    }

    @Test
    fun `an entry of the same tag over and over is read in time`() {
        for (part in listOf("<content type='xhtml'>", "<content ", "<title>", "</title>", "<", "<b> </b>")) {
            assertLinear(part) { length ->
                parseFeed("<feed><entry><id>1</id>${part.repeat(length)}</entry></feed>", "https://a.example/feed")
            }
        }
    }

    @Test
    fun `white space inside a text is passed over once`() {
        assertLinear("spaces") { length -> jsTrim("a${" ".repeat(length)}b") }
    }

    @Test
    fun `a page of the same markup over and over is read in time`() {
        for (part in listOf("<link ", "<link rel='", "a", "a=")) {
            assertLinear(part) { length ->
                discoverFeedLinks("<link ${part.repeat(length)}", "https://a.example/")
                discoverIconLinks("<link ${part.repeat(length)}>", "https://a.example/")
            }
        }
    }

    @Test
    fun `an article of the same markup over and over is cleaned and shortened in time`() {
        for (part in listOf("<", "<img ", "<img alt='", "<b>", "</b>", "<p>", "a  ", "<a href=x>")) {
            assertLinear(part) { length ->
                val html = "a${part.repeat(length)}b"
                sanitize(html, "https://a.example/")
                excerpt(html)
            }
        }
    }
}
