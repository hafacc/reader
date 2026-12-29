package cc.hafa.reader.work

import kotlin.test.Test
import kotlin.test.assertEquals

class BackgroundRunTest {
    private val run = BackgroundRun(plannedAt = 1_767_571_200_000, rangAt = 1_767_571_260_000, bucket = 20, idle = true)

    @Test
    fun `a run reads as one line`() {
        assertEquals(
            "planned=2026-01-05T00:00:00Z rang=2026-01-05T00:01:00Z started=never ended=never bucket=20 idle=true outcome=",
            run.toLine(),
        )
    }

    @Test
    fun `a run survives its job's input`() {
        assertEquals(run, BackgroundRun.fromData(run.toData()))
    }

    @Test
    fun `only the last 50 runs are kept`() {
        val lines = (1..60).fold(emptyList<String>()) { lines, number -> withRun(lines, "$number") }
        assertEquals((11..60).map(Int::toString), lines)
    }
}
