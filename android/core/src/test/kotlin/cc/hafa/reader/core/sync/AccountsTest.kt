package cc.hafa.reader.core.sync

import kotlin.test.Test
import kotlin.test.assertEquals

class AccountsTest {
    @Test
    fun `only Google and Apple count as connected`() {
        assertEquals(setOf(AccountProvider.Google, AccountProvider.Apple), connectedProviders(listOf("apple.com", "firebase", "google.com")))
        assertEquals(emptySet(), connectedProviders(listOf("firebase", "password")))
    }

    @Test
    fun `Apple confirms a deletion whenever it is connected`() {
        assertEquals(AccountProvider.Apple, confirmingProvider(setOf(AccountProvider.Google, AccountProvider.Apple)))
        assertEquals(AccountProvider.Apple, confirmingProvider(setOf(AccountProvider.Apple)))
        assertEquals(AccountProvider.Google, confirmingProvider(setOf(AccountProvider.Google)))
    }

    @Test
    fun `the badge's letter comes from the email, or the name when the email is hidden or missing`() {
        assertEquals("R", accountInitial("reader@example.com", "Sam"))
        assertEquals("S", accountInitial("x7k2@privaterelay.appleid.com", "sam"))
        assertEquals("S", accountInitial("", " Sam"))
        assertEquals("", accountInitial("x7k2@privaterelay.appleid.com", ""))
        assertEquals("", accountInitial("", ""))
    }
}
