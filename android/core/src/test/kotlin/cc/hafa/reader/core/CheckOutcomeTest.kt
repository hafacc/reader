package cc.hafa.reader.core

import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class CheckOutcomeTest {
    private val now = Instant.parse("2026-01-05T12:00:00Z").toEpochMilli()
    private val hour = 60L * 60 * 1000
    private val day = 24 * hour

    private fun rss(guids: List<String>, built: String = "Mon, 05 Jan 2026 12:00:00 GMT"): String =
        "<rss><channel><title>Feed</title><link>https://site.example/</link><lastBuildDate>$built</lastBuildDate>" +
            guids.joinToString("") { guid -> "<item><title>$guid</title><guid>$guid</guid><link>/$guid</link></item>" } +
            "</channel></rss>"

    private fun answer(text: String, status: Int = 200, etag: String = "", lastModified: String = "", hint: Long = 0, url: String = "https://feed.example/rss") =
        FetchOutcome(status = status, text = text, etag = etag, lastModified = lastModified, hint = hint, url = url)

    private val feedUrl = "https://feed.example/rss"

    @Test
    fun `a first look hands the whole feed on`() {
        val result = checkOutcome(FeedSchedule(), feedUrl, answer(rss(listOf("a", "b"))), now)
        assertEquals(listOf("a", "b"), result.pulled?.entries?.map { entry -> entry.guid })
        assertEquals(listOf("a", "b"), result.schedule.guids)
    }

    @Test
    fun `a changed body with nothing new is not handed on`() {
        val first = checkOutcome(FeedSchedule(), feedUrl, answer(rss(listOf("a", "b"))), now)
        val rebuilt = rss(listOf("a", "b"), "Mon, 05 Jan 2026 13:00:00 GMT")
        val second = checkOutcome(first.schedule, feedUrl, answer(rebuilt), now + hour)
        assertNull(second.pulled)
        assertEquals(sha256Hex(rebuilt), second.schedule.hash)
        val third = checkOutcome(second.schedule, feedUrl, answer(rss(listOf("c", "a"))), now + 2 * hour)
        assertEquals(2, third.pulled?.entries?.size)
    }

    @Test
    fun `an unchanged body still keeps the answer's new validators`() {
        val text = rss(listOf("a"))
        val first = checkOutcome(FeedSchedule(), feedUrl, answer(text, etag = "\"1\""), now)
        val second = checkOutcome(
            first.schedule,
            feedUrl,
            answer(text, etag = "\"2\"", lastModified = "Mon, 05 Jan 2026 13:00:00 GMT"),
            now + hour,
        )
        assertNull(second.pulled)
        assertEquals("\"2\"", second.schedule.etag)
        assertEquals("Mon, 05 Jan 2026 13:00:00 GMT", second.schedule.lastModified)
    }

    @Test
    fun `links resolve against the address after redirects`() {
        val result = checkOutcome(FeedSchedule(), "http://old.example/feed", answer(rss(listOf("a")), url = "https://new.example/rss"), now)
        assertEquals("https://new.example/a", result.pulled?.entries?.first()?.url)
    }

    @Test
    fun `a window of only new items is checked again soon`() {
        val first = checkOutcome(FeedSchedule(), feedUrl, answer(rss(listOf("a", "b"))), now)
        val outran = checkOutcome(first.schedule, feedUrl, answer(rss(listOf("c", "d"))), now + day)
        assertEquals(now + day + MIN_INTERVAL_MS, outran.schedule.nextFetch)
        val partly = checkOutcome(first.schedule, feedUrl, answer(rss(listOf("c", "a"))), now + day)
        assertTrue(partly.schedule.nextFetch > now + day + MIN_INTERVAL_MS)
    }

    /** A feed of [count] items that has long posted about once a day, last checked [elapsed] ago. */
    private fun steady(count: Int, elapsed: Long) = FeedSchedule(
        model = FeedModel(alpha = 100.0, beta = 100.0, capacity = count),
        lastChecked = now - elapsed,
        hash = "h",
        guids = List(count) { index -> "old-$index" },
    )

    /** Check a [steady] feed that now shows its first [kept] items after [added] new ones. */
    private fun move(schedule: FeedSchedule, added: Int, kept: Int, hint: Long = 0): CheckResult {
        val guids = List(added) { index -> "new-$index" } + List(kept) { index -> "old-$index" }
        return checkOutcome(schedule, feedUrl, answer(rss(guids), hint = hint), now)
    }

    @Test
    fun `a check with under half of the last one left halves the wait`() {
        val thin = move(steady(20, 4 * hour), added = 11, kept = 9)
        assertTrue(thin.gap)
        assertEquals(now + 2 * hour, thin.schedule.nextFetch)
        assertEquals(now + 3 * hour, move(steady(20, 4 * hour), added = 11, kept = 9, hint = 3 * hour).schedule.nextFetch)
        assertEquals(now + MIN_INTERVAL_MS, move(steady(20, hour / 3), added = 11, kept = 9).schedule.nextFetch)
    }

    @Test
    fun `a check with enough of the last one left keeps the schedule's wait`() {
        val checks = listOf(
            move(steady(20, 4 * hour), added = 10, kept = 10),
            // showing fewer items is no sign of missing any
            move(steady(20, 4 * hour), added = 1, kept = 7),
            move(steady(20, 4 * hour), added = 0, kept = 3),
            move(steady(2, 4 * hour), added = 1, kept = 1),
        )
        for (check in checks) {
            assertEquals(now + chooseInterval(check.schedule.model, now).toLong(), check.schedule.nextFetch)
            assertFalse(check.gap)
        }
    }

    @Test
    fun `only a late check that left a gap probably missed articles`() {
        val schedule = FeedSchedule(nextFetch = now - 2 * hour, lastChecked = now - day)
        val gap = CheckResult(schedule, null, gap = true)
        assertTrue(wasDelayed(schedule, gap, now, offlineAt = 0))
        assertFalse(wasDelayed(schedule, gap, now - 2 * hour + DELAYED_MS, offlineAt = 0))
        assertFalse(wasDelayed(schedule, CheckResult(schedule, null), now, offlineAt = 0))
        assertFalse(wasDelayed(schedule, gap, now, offlineAt = now - hour / 2))
        assertTrue(wasDelayed(schedule, gap, now, offlineAt = now - 3 * hour))
    }

    @Test
    fun `a feed refused for not being on https says so`() {
        val refused = checkOutcome(FeedSchedule(), feedUrl, FetchOutcome(status = 0, insecure = true), now)
        assertEquals(FeedProblem.NotHttps.code, refused.schedule.problem)
        assertEquals(1, refused.schedule.failures)
    }

    @Test
    fun `a 304 is a quiet check and an unreadable body a failure`() {
        val known = FeedSchedule(lastChecked = now - hour, hash = "h", guids = listOf("a"))
        val quiet = checkOutcome(known, feedUrl, answer("", status = 304), now)
        assertNull(quiet.pulled)
        assertEquals(now, quiet.schedule.lastChecked)
        assertEquals(0, quiet.schedule.failures)
        val broken = checkOutcome(known, feedUrl, answer("<html>nope</html>"), now)
        assertNull(broken.pulled)
        assertEquals(1, broken.schedule.failures)
        assertEquals(FeedProblem.Unreadable.code, broken.schedule.problem)
        assertEquals(now - hour, broken.schedule.lastChecked)
    }

    @Test
    fun `new details alone are handed on`() {
        val first = checkOutcome(FeedSchedule(), feedUrl, answer(rss(listOf("a"))), now)
        val renamed = rss(listOf("a")).replace("<title>Feed</title>", "<title>New</title>")
        val second = checkOutcome(first.schedule, feedUrl, answer(renamed), now + hour)
        assertEquals("New", second.pulled?.title)
    }

    @Test
    fun `a failure waits at least as long as the site asks`() {
        val limited = checkOutcome(FeedSchedule(), feedUrl, answer("", status = 429, hint = 3 * hour), now)
        assertEquals(now + 3 * hour, limited.schedule.nextFetch)
        assertEquals("status:429", limited.schedule.problem)
        val plain = checkOutcome(FeedSchedule(), feedUrl, answer("", status = 500), now)
        assertEquals(now + retryInterval(0), plain.schedule.nextFetch)
    }

    @Test
    fun `a check that shares nothing with the last one learns the feed afresh`() {
        val lost = move(steady(20, 7 * day), added = 20, kept = 0)
        val first = move(FeedSchedule(), added = 20, kept = 0)
        assertEquals(first.schedule.model, lost.schedule.model)
        // a feed that only ever shows one item would never learn anything
        assertTrue(move(steady(1, 7 * day), added = 1, kept = 0).schedule.model.beta > 90)
    }

    /** Post times of a feed that posts 40 times a day, less from 3:00 to 11:00 UTC, over [days] from [start]. */
    private fun busyPosts(start: Long, days: Int): List<Long> =
        (0 until days * 48).filter { index ->
            index % 2 == 0 || hourOfDay(start + index * hour / 2) !in 3 until 11
        }.map { index -> start + index * hour / 2 }

    @Test
    fun `a busy feed loses no articles whichever weekday it is added on`() {
        val monday = Instant.parse("2026-01-05T00:00:00Z").toEpochMilli()
        for (weekday in 0 until 7) {
            val start = monday + weekday * (day + 5 * hour)
            val end = start + 20 * day
            val posts = busyPosts(start - day, 21)
            val seen = mutableSetOf<String>()
            var schedule = FeedSchedule()
            var time = start
            while (time < end) {
                val items = posts.filter { posted -> posted <= time }.takeLast(20).joinToString("") { posted ->
                    val date = DateTimeFormatter.RFC_1123_DATE_TIME.format(Instant.ofEpochMilli(posted).atOffset(ZoneOffset.UTC))
                    "<item><title>t</title><guid>$posted</guid><pubDate>$date</pubDate></item>"
                }
                schedule = checkOutcome(schedule, feedUrl, answer("<rss><channel><title>F</title>$items</channel></rss>"), time).schedule
                seen.addAll(schedule.guids)
                time = schedule.nextFetch
            }
            val missed = posts.filter { posted -> posted > start && posted < end - day && posted.toString() !in seen }
            assertEquals(emptyList(), missed, "added $weekday days after a Monday")
        }
    }
}
