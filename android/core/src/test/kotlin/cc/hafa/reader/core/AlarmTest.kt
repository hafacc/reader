package cc.hafa.reader.core

import kotlin.math.ceil
import kotlin.math.min
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class AlarmTest {
    private val now = 1_767_571_200_000
    private val minute = 60_000L
    private val hour = 60 * minute
    private val day = 24 * hour
    private val steady = FeedModel(alpha = 400.0, beta = 400.0, capacity = 20)
    private val quick = FeedModel(alpha = 80_000.0, beta = 400.0, capacity = 20)

    /** A feed that waits as long as its model asks, due [dueIn] from [now]. */
    private fun waiting(model: FeedModel, dueIn: Long): FeedSchedule {
        var lastChecked = now
        repeat(30) { lastChecked = now + dueIn - chooseInterval(model, lastChecked).toLong() }
        return FeedSchedule(model = model, lastChecked = lastChecked, nextFetch = lastChecked + ceil(chooseInterval(model, lastChecked)).toLong())
    }

    private fun wait(vararg schedules: FeedSchedule): Long = checkNotNull(nextAlarmAt(schedules.asList(), now)) - now

    /** The latest Android 12 and later ring an alarm set [wait] ahead. */
    private fun latest(wait: Long): Long = now + wait + min((wait * 0.75).toLong(), ALARM_WINDOW_MS)

    @Test
    fun `an alarm rings by the time a feed is due and the feed can be checked then`() {
        for (rate in listOf(0.01, 1.0, 5.0, 20.0, 40.0, 200.0)) {
            val model = FeedModel(alpha = 400 * rate, beta = 400.0, capacity = 20)
            val whole = chooseInterval(model, now).toLong()
            for (share in listOf(0.02, 0.3, 0.6, 1.0)) {
                val schedule = waiting(model, (whole * share).toLong())
                val set = wait(schedule)
                assertTrue(latest(set) <= maxOf(schedule.nextFetch, now + MIN_INTERVAL_MS) + minute, "rate $rate share $share is late")
                assertTrue(set >= MIN_ALARM_MS)
                for (rings in listOf(now + set, latest(set))) {
                    assertEquals(1, wakeBatch(listOf(schedule), rings) { feed -> feed }.size, "rate $rate share $share finds nothing")
                }
            }
        }
    }

    @Test
    fun `a feed that may not be checked early gets its due time`() {
        val slow = waiting(FeedModel(alpha = 400.0, beta = 400.0, capacity = 20), 10 * hour)
        assertEquals(9 * hour, wait(slow), "its own wait", 2)
        assertEquals(10 * hour, wait(slow.copy(failures = 1)), "failing", 2)
        val asked = slow.copy(nextFetch = slow.nextFetch + day)
        assertEquals(asked.nextFetch - now, wait(asked))
    }

    @Test
    fun `the soonest feed sets the alarm, and an overdue one waits a little`() {
        val slow = waiting(FeedModel(alpha = 400.0, beta = 400.0, capacity = 20), 10 * hour)
        val failing = FeedSchedule(nextFetch = now + 2 * hour, lastChecked = now - hour, failures = 2)
        assertEquals(2 * hour, wait(slow, failing))
        assertEquals(MIN_INTERVAL_MS, wait(slow, failing.copy(nextFetch = 0)))
        assertEquals(null, nextAlarmAt(emptyList(), now))
    }

    @Test
    fun `at start-up the alarm keeps its time, or rings soon once that has passed`() {
        assertEquals(null, restoredAlarmAt(null, now))
        assertEquals(now + hour, restoredAlarmAt(now + hour, now))
        assertEquals(now + SOON_MS, restoredAlarmAt(now - hour, now))
        val due = FeedSchedule(nextFetch = now - hour, lastChecked = now - day)
        assertEquals(now + SOON_MS, nextAlarmAt(listOf(due), now, setFor = now - hour))
        assertEquals(now + MIN_ALARM_MS, nextAlarmAt(listOf(waiting(quick, 15 * minute)), now))
    }

    @Test
    fun `setting the alarm again never moves it later for the same feeds`() {
        val overdue = FeedSchedule(nextFetch = now - hour, lastChecked = now - day)
        for (schedule in listOf(waiting(steady, 10 * hour), waiting(quick, 20 * minute), overdue)) {
            val first = checkNotNull(nextAlarmAt(listOf(schedule), now))
            var set = first
            for (later in 1..20) {
                set = checkNotNull(nextAlarmAt(listOf(schedule), now + (first - now) * later / 25, setFor = set))
                assertTrue(set <= first, "moved from ${first - now} to ${set - now}")
            }
        }
    }

    @Test
    fun `an alarm that would find nothing moves on, and a sooner feed brings it forward`() {
        val slow = waiting(steady, 10 * hour)
        assertEquals(nextAlarmAt(listOf(slow), now), nextAlarmAt(listOf(slow), now, setFor = now + hour))
        assertEquals(nextAlarmAt(listOf(slow), now), nextAlarmAt(listOf(slow), now, setFor = now - hour))
        val failing = FeedSchedule(nextFetch = now + 2 * hour, lastChecked = now - hour, failures = 2)
        assertEquals(now + 2 * hour, nextAlarmAt(listOf(slow, failing), now, setFor = now + 9 * hour))
        assertEquals(null, nextAlarmAt(emptyList(), now, setFor = now + hour))
    }

    @Test
    fun `feeds likeliest to have lost articles go first and failing ones last`() {
        val never = FeedSchedule()
        val late = FeedSchedule(model = steady.copy(alpha = 16_000.0), lastChecked = now - 12 * hour)
        val calm = FeedSchedule(model = steady, lastChecked = now - 12 * hour)
        val failing = late.copy(failures = 1)
        assertEquals(listOf(never, late, calm, failing), listOf(failing, calm, late, never).sortedByDescending { lossProbability(it, now) })
    }

    private fun assertEquals(expected: Long, actual: Long, message: String, within: Long) =
        assertTrue(kotlin.math.abs(expected - actual) <= within, "$message: $expected != $actual")
}
