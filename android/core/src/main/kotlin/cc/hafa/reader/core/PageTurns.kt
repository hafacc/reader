package cc.hafa.reader.core

/** What the article pager does next. */
sealed interface PageMove {
    /** Nothing. */
    data object Stay : PageMove

    /** Show the page at [index], where the open article is. */
    data class Show(
        /** The page's place among the rows. */
        val index: Int,
    ) : PageMove

    /** Open the article with this [id], which the person turned to. */
    data class Open(
        /** The article's id. */
        val id: String,
    ) : PageMove
}

/**
 * Keeps the article pager and the reader on one article. The reader alone
 * says which article is open: the pager opens another only when the person's
 * own swipe ends on one, and otherwise goes where the reader is. What the
 * pager draws can be older than the reader, so nothing is followed until the
 * two name the same open article; answering an old one is how a pager and a
 * reader come to chase each other.
 */
class PageTurns {
    // The page shown when the pager was last at rest.
    private var rested = ""

    // The open article when the swipe under way began; null at rest.
    private var from: String? = null

    /**
     * The move to make now that something changed: whether the pager is
     * [scrolling] other than for a [PageMove.Show], the article it has
     * [shown], its [rows], the open article they were [drawn] with, and the
     * one [open] in the reader, empty when none is or it is closing.
     */
    fun next(scrolling: Boolean, shown: String, rows: List<String>, drawn: String, open: String): PageMove =
        if (open.isEmpty()) {
            from = null
            rested = shown
            PageMove.Stay
        } else if (scrolling) {
            from = from ?: open
            PageMove.Stay
        } else {
            // An article opened from elsewhere during the swipe wins over where the swipe ended.
            val turned = from == open && shown != rested && shown != open && shown in rows
            from = null
            rested = shown
            val index = if (drawn == open && shown != open) rows.indexOf(open) else -1
            if (turned) {
                PageMove.Open(shown)
            } else if (index != -1) {
                PageMove.Show(index)
            } else {
                PageMove.Stay
            }
        }
}
