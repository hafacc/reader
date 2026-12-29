package cc.hafa.reader.core

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.longOrNull
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.nodes.Entities
import org.jsoup.parser.Parser
import kotlin.math.abs

/** One article from a feed. */
data class FeedEntry(
    /** Identifier unique within the feed. */
    val guid: String,
    /** Headline. */
    val title: String,
    /** Link to the original article. */
    val url: String,
    /** Milliseconds since the epoch; zero when the feed gives no readable date. */
    val published: Long,
    /** Writer's name. */
    val author: String,
    /** Lead image address. */
    val imageUrl: String,
    /** The feed's short description of the article, as plain text. */
    val summary: String,
    /** Sections, topics and tags the feed lists for the article. */
    val categories: List<String>,
    /** Article body as HTML, not yet sanitized. */
    val html: String,
    /** The scheme of each of [categories] (RSS `domain`, Atom `scheme`), at the same index; empty for none. */
    val categorySchemes: List<String> = categories.map { "" },
    /** Address of the story's source (RSS `<source url>`); empty for none. */
    val sourceUrl: String = "",
)

/** A feed's own details and its current entries. */
data class ParsedFeed(
    /** The feed's name. */
    val title: String,
    /** Address of the site the feed belongs to. */
    val siteUrl: String,
    /** Address of the feed's own small picture; empty if it names none. */
    val iconUrl: String,
    /** Articles the feed lists now. */
    val entries: List<FeedEntry>,
)

/** Thrown when text is none of the supported feed formats. */
class NotAFeedException(cause: Throwable? = null) : Exception("not a feed", cause)

private val TAG_PATTERN = Regex("<[^>]*>")
private val DECIMAL_PATTERN = Regex("&#(\\d+);")
private val HEX_PATTERN = Regex("&#x([\\da-f]+);", RegexOption.IGNORE_CASE)
private val NAMED_PATTERN = Regex("&([a-z]+);", RegexOption.IGNORE_CASE)
private val NAMED_ENTITIES = mapOf(
    "amp" to "&",
    "lt" to "<",
    "gt" to ">",
    "quot" to "\"",
    "apos" to "'",
    "nbsp" to " ",
)
private const val MAX_CODE_POINT = 0x10FFFF
private val IMAGE_TAG = Regex("<img\\b[^>]*>", RegexOption.IGNORE_CASE)

// an attribute of an image tag the lead image is chosen from, its value quoted or bare
private val IMAGE_ATTRIBUTE = Regex(
    "[\\t\\n\\f\\r ](srcset|src|width)[\\t\\n\\f\\r ]*=[\\t\\n\\f\\r ]*(?:\"([^\"]*)\"|'([^']*)'|([^\\t\\n\\f\\r \"'>]+))",
    RegexOption.IGNORE_CASE,
)
private val PIXELS = Regex("^\\d+$")

private fun codePointOr(code: Long?, fallback: String): String =
    if (code != null && code > 0 && code <= MAX_CODE_POINT) {
        String(Character.toChars(code.toInt()))
    } else {
        fallback
    }

/**
 * The text up to its last `>`, for finding tags in: one that starts after it
 * never ends, and each such start would search the whole rest in vain.
 */
internal fun closedMarkup(html: String): String = html.substring(0, html.lastIndexOf('>') + 1)

private fun withoutTags(html: String): String {
    val closed = closedMarkup(html)
    return closed.replace(TAG_PATTERN, " ") + html.substring(closed.length)
}

/** Text of an HTML snippet with tags removed and common entities decoded. */
fun plainText(html: String): String =
    withoutTags(html)
        .replace(DECIMAL_PATTERN) { match -> codePointOr(match.groupValues[1].toLongOrNull(), match.value) }
        .replace(HEX_PATTERN) { match -> codePointOr(match.groupValues[1].toLongOrNull(16), match.value) }
        .replace(NAMED_PATTERN) { match -> NAMED_ENTITIES[match.groupValues[1].lowercase()] ?: match.value }
        .replace(JS_SPACE_RUN, " ")
        .let(::jsTrim)

private val HTML_ENTITY_PATTERN = Regex("&([a-z][a-z\\d]*);", RegexOption.IGNORE_CASE)

// tags a browser starts a new line at; the words around any other stay together
private val BREAK_TAG_PATTERN =
    Regex("</?(?:br|p|div|li|ul|ol|h[1-6]|tr|td|th)(?![a-z\\d-])[^>]*>", RegexOption.IGNORE_CASE)

// a `<` in running text, as in "a < b", starts no tag
private val HTML_TAG_PATTERN = Regex("<[a-z/!?][^>]*>", RegexOption.IGNORE_CASE)

/** What a title given as HTML reads as: its markup removed and every named character decoded. */
private fun htmlTitle(html: String): String {
    val closed = closedMarkup(html)
    val words = closed.replace(BREAK_TAG_PATTERN, " ").replace(HTML_TAG_PATTERN, "") + html.substring(closed.length)
    return displayText(words)
        .replace(HTML_ENTITY_PATTERN) { match ->
            val name = match.groupValues[1]
            NAMED_ENTITIES[name.lowercase()] ?: Entities.getByName(name).ifEmpty { match.value }
        }
        .replace(JS_SPACE_RUN, " ")
        .let(::jsTrim)
}

/** An address resolved against a base, kept only when it is a web address. */
internal fun resolveWebAddress(address: String, base: String): String =
    if (address.isEmpty()) {
        ""
    } else {
        base.toHttpUrlOrNull()?.resolve(address)?.toString()?.let(::httpsOnly) ?: ""
    }

private fun localName(element: Element): String = element.tagName().substringAfterLast(':')

private fun childrenNamed(parent: Element, name: String): List<Element> =
    parent.children().filter { child -> localName(child) == name }

// Deepest nesting read for text; deeper markup is ignored rather than overflowing the stack.
private const val MAX_TEXT_DEPTH = 64

/** An element's own text, or else its children's texts joined, as the web parser reads a node. */
private fun textOf(element: Element, depth: Int = 0): String {
    val own = jsTrim(raw(element.textNodes().joinToString("") { node -> node.wholeText }))
    return if (own.isNotEmpty() || depth >= MAX_TEXT_DEPTH) {
        own
    } else {
        element.children().map { child -> textOf(child, depth + 1) }.filter { part -> part.isNotEmpty() }.joinToString(" ")
    }
}

// The XML parser would decode numeric character references, which must stay in guids as the
// web's parser leaves them; they are hidden from it behind this character and put back after.
private const val REFERENCE_MARK = '\uE000'

/** Text with numeric character references put back as written. */
private fun raw(text: String): String = text.replace(REFERENCE_MARK, '&')

/** An attribute's value with numeric character references as written. */
private fun attrOf(element: Element, name: String): String = raw(element.attr(name))

/** Numeric character references decoded, as text is shown; guids keep them. */
private fun displayText(text: String): String =
    text
        .replace(DECIMAL_PATTERN) { match -> codePointOr(match.groupValues[1].toLongOrNull(), match.value) }
        .replace(HEX_PATTERN) { match -> codePointOr(match.groupValues[1].toLongOrNull(16), match.value) }

/** The first non-empty text among the children with a name. */
private fun childText(parent: Element, name: String): String =
    childrenNamed(parent, name).map { child -> textOf(child) }.firstOrNull { part -> part.isNotEmpty() } ?: ""

private fun firstDate(node: Element, fields: List<String>): Long {
    var found = 0L
    for (field in fields) {
        if (found == 0L) {
            found = parseFeedDate(childText(node, field))
        }
    }
    return found
}

/** A picture that could lead an article, with its width in pixels when the feed says (else 0). */
private data class LeadCandidate(val address: String, val size: CandidateSize)

private val UNKNOWN_SIZE = CandidateSize(0.0, 1.0)

private fun pixels(value: String): Double {
    val trimmed = value.trim()
    return if (PIXELS.matches(trimmed)) trimmed.toDouble() else 0.0
}

/**
 * The lead picture among candidates in order of preference: the first, given
 * up for a later one only when both widths are known and the later is wider.
 */
private fun widestLead(candidates: List<LeadCandidate>): String {
    var chosen = LeadCandidate("", UNKNOWN_SIZE)
    for (candidate in candidates) {
        if (candidate.address.isNotEmpty() &&
            (chosen.address.isEmpty() || (chosen.size.width > 0 && candidate.size.width > chosen.size.width))
        ) {
            chosen = candidate
        }
    }
    return chosen.address
}

/**
 * The first `img` of article HTML as a lead candidate: the largest of its
 * `src` and `srcset` candidates (`width` turns densities into widths), the
 * `src` winning ties.
 */
private fun firstImage(html: String, base: String): LeadCandidate {
    val tag = IMAGE_TAG.find(closedMarkup(html))?.value ?: ""
    val attributes = mutableMapOf<String, String>()
    for (match in IMAGE_ATTRIBUTE.findAll(tag)) {
        val value = match.groups[2]?.value ?: match.groups[3]?.value ?: match.groups[4]?.value ?: ""
        attributes.putIfAbsent(match.groupValues[1].lowercase(), decodeEntities(value))
    }
    val declaredWidth = pixels(attributes["width"] ?: "")
    val source = attributes["src"] ?: ""
    val resolvedSource = if (source.isEmpty()) "" else resolveWebAddress(source, base)
    var largest = if (resolvedSource.isEmpty()) {
        LeadCandidate("", UNKNOWN_SIZE)
    } else {
        LeadCandidate(resolvedSource, candidateSize("", declaredWidth))
    }
    for (candidate in srcsetCandidates(attributes["srcset"] ?: "")) {
        val resolved = resolveWebAddress(candidate.address, base)
        val size = candidateSize(candidate.descriptor, declaredWidth)
        if (resolved.isNotEmpty() && (largest.address.isEmpty() || isLarger(size, largest.size))) {
            largest = LeadCandidate(resolved, size)
        }
    }
    return largest
}

/** The lead picture: the feed's own unless the body's first picture is known to be wider. */
private fun leadImage(feedImages: List<LeadCandidate>, html: String, base: String): String =
    widestLead(feedImages + firstImage(html, base))

/** Text with common HTML entities decoded, as an attribute value reads in a browser. */
fun decodeHtmlEntities(text: String): String = decodeEntities(text)

private fun decodeEntities(text: String): String =
    text
        .replace(DECIMAL_PATTERN) { match -> codePointOr(match.groupValues[1].toLongOrNull(), match.value) }
        .replace(HEX_PATTERN) { match -> codePointOr(match.groupValues[1].toLongOrNull(16), match.value) }
        .replace(NAMED_PATTERN) { match -> NAMED_ENTITIES[match.groupValues[1].lowercase()] ?: match.value }

/** An article's categories and the scheme of each, at the same index. */
private data class Categories(val names: List<String>, val schemes: List<String>)

/** Category names with their schemes, from the attribute that names the scheme; each pair once. */
private fun categoryNames(elements: List<Element>, schemeAttribute: String): Categories {
    val pairs = LinkedHashSet<Pair<String, String>>()
    for (element in elements) {
        val name = displayText(attrOf(element, "term").trim().ifEmpty { textOf(element) })
        if (name.isNotEmpty()) {
            pairs.add(name to jsTrim(attrOf(element, schemeAttribute)))
        }
    }
    return Categories(pairs.map { (name, _) -> name }, pairs.map { (_, scheme) -> scheme })
}

/** The address an RSS item's `<source>` names; empty for none. */
private fun sourceAddress(item: Element, base: String): String =
    childrenNamed(item, "source").firstOrNull()?.let { source -> resolveWebAddress(jsTrim(attrOf(source, "url")), base) } ?: ""

/** The raw `href` of the alternate link among Atom links; empty if none. */
private fun atomHref(links: List<Element>): String {
    val alternate = links
        .filter { link -> link.attributesSize() > 0 }
        .firstOrNull { link -> !link.hasAttr("rel") || attrOf(link, "rel") == "alternate" }
    return if (alternate != null && alternate.hasAttr("href")) attrOf(alternate, "href") else ""
}

private fun atomLink(links: List<Element>, base: String): String = resolveWebAddress(atomHref(links), base)

/** The Media RSS groups of an item, which YouTube and others put its picture and description in. */
private fun mediaGroups(item: Element): List<Element> = childrenNamed(item, "group")

/** A Media RSS picture's address and declared width. */
private fun mediaCandidate(node: Element, base: String): LeadCandidate =
    LeadCandidate(
        if (node.hasAttr("url")) resolveWebAddress(attrOf(node, "url"), base) else "",
        CandidateSize(pixels(attrOf(node, "width")), 1.0),
    )

/**
 * An item's pictures in order of preference: Media RSS image contents and
 * image enclosures (the picture itself), then thumbnails, then those of its
 * Media RSS groups.
 */
private fun mediaImages(item: Element, base: String, depth: Int = 0): List<LeadCandidate> {
    val contents = childrenNamed(item, "content")
        .filter { content -> "image" in attrOf(content, "medium") + attrOf(content, "type") }
        .map { content -> mediaCandidate(content, base) }
    val enclosures = childrenNamed(item, "enclosure")
        .filter { enclosure -> attrOf(enclosure, "type").startsWith("image/") }
        .map { enclosure -> mediaCandidate(enclosure, base).copy(size = UNKNOWN_SIZE) }
    val thumbnails = childrenNamed(item, "thumbnail").map { thumbnail -> mediaCandidate(thumbnail, base) }
    val groups = if (depth < MAX_TEXT_DEPTH) {
        mediaGroups(item).flatMap { group -> mediaImages(group, base, depth + 1) }
    } else {
        emptyList()
    }
    return contents + enclosures + thumbnails + groups
}

/** An item's Media RSS description as a body and a summary; empty when it has none. */
private data class MediaText(val html: String, val summary: String)

/**
 * An item's Media RSS description. [ownDescription] also reads a description
 * on the item itself, which in RSS would be the item's own description instead.
 */
private fun mediaDescription(item: Element, ownDescription: Boolean): MediaText {
    val candidates = (if (ownDescription) childrenNamed(item, "description") else emptyList()) +
        mediaGroups(item).flatMap { group -> childrenNamed(group, "description") }
    val description = candidates.firstOrNull { candidate -> textOf(candidate).isNotEmpty() }
    return if (description == null) {
        MediaText("", "")
    } else if (description.attr("type") == "html") {
        val html = textOf(description)
        MediaText(html, plainText(html))
    } else {
        val shown = displayText(textOf(description))
        MediaText(plainTextHtml(shown), jsTrim(shown.replace(JS_SPACE_RUN, " ")))
    }
}

private fun parseRssItem(item: Element, base: String): FeedEntry {
    val link = resolveWebAddress(childText(item, "link"), base)
    val title = childText(item, "title")
    val media = mediaDescription(item, ownDescription = false)
    val html = childText(item, "encoded").ifEmpty { childText(item, "description") }.ifEmpty { media.html }
    val published = firstDate(
        item,
        listOf("pubDate", "date", "published", "issued", "created", "updated", "modified"),
    )
    val categories = categoryNames(childrenNamed(item, "category"), "domain")
    return FeedEntry(
        guid = childText(item, "guid").ifEmpty { link }.ifEmpty { title },
        title = displayText(title).ifEmpty { link },
        url = link,
        published = published,
        author = displayText(childText(item, "creator").ifEmpty { childText(item, "author") }),
        imageUrl = leadImage(mediaImages(item, base), html, base),
        summary = plainText(childText(item, "description")).ifEmpty { media.summary },
        categories = categories.names,
        html = html,
        categorySchemes = categories.schemes,
        sourceUrl = sourceAddress(item, base),
    )
}

/** An Atom text construct; XHTML keeps its markup rather than only its words. */
private fun atomText(element: Element): String =
    if (element.attr("type") == "xhtml") {
        jsTrim(raw(element.children().joinToString("") { child -> child.outerHtml() }))
    } else {
        textOf(element)
    }

/** An Atom entry's own content: not a Media RSS content, which has an address. */
private fun atomContent(entry: Element): String =
    childrenNamed(entry, "content").firstOrNull { content -> !content.hasAttr("url") }?.let(::atomText) ?: ""

/** An Atom entry's summary. */
private fun atomSummary(entry: Element): String =
    childrenNamed(entry, "summary").map(::atomText).firstOrNull { part -> part.isNotEmpty() } ?: ""

/**
 * The title of an Atom feed or entry as shown, by its `type`: markup given as
 * HTML or XHTML is removed, while plain text that mentions a tag stays as
 * written.
 */
private fun atomTitle(parent: Element): String {
    val title = childrenNamed(parent, "title").firstOrNull { candidate -> textOf(candidate).isNotEmpty() }
    return when (title?.attr("type")) {
        null -> ""
        "html", "xhtml" -> htmlTitle(atomText(title))
        else -> displayText(textOf(title))
    }
}

private fun parseAtomEntry(entry: Element, base: String): FeedEntry {
    val link = atomLink(childrenNamed(entry, "link"), base)
    val title = childText(entry, "title")
    val media = mediaDescription(entry, ownDescription = true)
    val summary = atomSummary(entry)
    val html = atomContent(entry).ifEmpty { summary }.ifEmpty { media.html }
    val published = firstDate(entry, listOf("published", "issued", "created", "updated", "modified"))
    val author = childrenNamed(entry, "author").firstOrNull()
    val categories = categoryNames(childrenNamed(entry, "category"), "scheme")
    return FeedEntry(
        guid = childText(entry, "id").ifEmpty { link }.ifEmpty { title },
        title = atomTitle(entry).ifEmpty { link },
        url = link,
        published = published,
        author = if (author == null) "" else displayText(childText(author, "name")),
        imageUrl = leadImage(mediaImages(entry, base), html, base),
        summary = plainText(summary).ifEmpty { media.summary },
        categories = categories.names,
        html = html,
        categorySchemes = categories.schemes,
    )
}

/** A JSON number as a browser writes it; empty for anything else. */
private fun numberText(value: JsonPrimitive): String {
    val whole = value.longOrNull
    val fraction = value.doubleOrNull
    return if (whole != null) {
        whole.toString()
    } else if (fraction != null && fraction.isFinite()) {
        if (fraction == Math.rint(fraction) && abs(fraction) < 1e21) fraction.toLong().toString() else fraction.toString()
    } else {
        ""
    }
}

/** HTML that shows plain text as it is, line breaks included. */
private fun plainTextHtml(source: String): String =
    source
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace("\"", "&quot;")
        .replace("'", "&#39;")
        .replace(LINE_BREAK_PATTERN, "<br>")

private val LINE_BREAK_PATTERN = Regex("\r\n?|\n")
private val JSON_FEED_VERSION_PATTERN = Regex("^https?://jsonfeed\\.org/version/")

/** Whether a JSON object is a JSON Feed: it names the version or lists items. */
private fun isJsonFeed(source: JsonObject): Boolean {
    val version = source["version"]
    return source["items"] is JsonArray ||
        (version is JsonPrimitive && version.isString && JSON_FEED_VERSION_PATTERN.containsMatchIn(version.content))
}

/** Text of a JSON value the way the web parser reads it: strings and numbers, first of a list. */
private fun jsonText(value: JsonElement?, depth: Int = 0): String =
    if (depth > MAX_TEXT_DEPTH) {
        ""
    } else {
        when (value) {
            is JsonPrimitive -> if (value.isString) jsTrim(value.content) else numberText(value)
            is JsonObject -> value.values.map { part -> jsonText(part, depth + 1) }.filter { part -> part.isNotEmpty() }.joinToString(" ")
            is JsonArray -> value.map { part -> jsonText(part, depth + 1) }.firstOrNull { part -> part.isNotEmpty() } ?: ""
            else -> ""
        }
    }

private fun jsonList(value: JsonElement?): List<JsonElement> =
    when (value) {
        is JsonArray -> value.toList()
        null, JsonNull -> emptyList()
        else -> listOf(value)
    }

private fun parseJsonFeed(source: JsonObject, base: String): ParsedFeed {
    val entries = mutableListOf<FeedEntry>()
    for (item in jsonList(source["items"]).filterIsInstance<JsonObject>()) {
        val url = resolveWebAddress(jsonText(item["url"]), base)
        val html = jsonText(item["content_html"]).ifEmpty { plainTextHtml(jsonText(item["content_text"])) }
        val title = jsonText(item["title"])
        val published = listOf("date_published", "date_modified")
            .map { field -> parseFeedDate(jsonText(item[field])) }
            .firstOrNull { date -> date != 0L } ?: 0L
        val authors = jsonList(item["authors"]).filterIsInstance<JsonObject>()
        entries.add(
            FeedEntry(
                guid = jsonText(item["id"]).ifEmpty { url }.ifEmpty { title },
                title = title.ifEmpty { url },
                url = url,
                published = published,
                author = authors.firstOrNull()?.let { author -> jsonText(author["name"]) } ?: "",
                imageUrl = leadImage(listOf(LeadCandidate(resolveWebAddress(jsonText(item["image"]), base), UNKNOWN_SIZE)), html, base),
                summary = plainText(jsonText(item["summary"])),
                categories = jsonList(item["tags"]).map { tag -> jsonText(tag) }.filter { tag -> tag.isNotEmpty() },
                html = html,
            ),
        )
    }
    return ParsedFeed(
        title = jsonText(source["title"]),
        siteUrl = resolveWebAddress(jsonText(source["home_page_url"]), base),
        iconUrl = resolveWebAddress(jsonText(source["favicon"]).ifEmpty { jsonText(source["icon"]) }, base),
        entries = entries,
    )
}

private fun parseXml(source: String, feedUrl: String): ParsedFeed {
    val document = Jsoup.parse(source.replace("&#", "$REFERENCE_MARK#"), "", Parser.xmlParser())
    document.outputSettings().prettyPrint(false)
    val roots = document.children()
    val rss = roots.firstOrNull { root -> localName(root) == "rss" }
    val channel = rss?.let { root -> childrenNamed(root, "channel").firstOrNull() }
    val rdf = roots.firstOrNull { root -> localName(root) == "RDF" }
    val atom = roots.firstOrNull { root -> localName(root) == "feed" }
    return if (channel != null) {
        val image = childrenNamed(channel, "image").firstOrNull()
        ParsedFeed(
            title = displayText(childText(channel, "title")),
            siteUrl = resolveWebAddress(childText(channel, "link"), feedUrl),
            iconUrl = resolveWebAddress(if (image == null) "" else childText(image, "url"), feedUrl),
            entries = childrenNamed(channel, "item").map { item -> parseRssItem(item, feedUrl) },
        )
    } else if (rdf != null) {
        val rdfChannel = childrenNamed(rdf, "channel").firstOrNull()
        ParsedFeed(
            title = if (rdfChannel == null) "" else displayText(childText(rdfChannel, "title")),
            siteUrl = resolveWebAddress(if (rdfChannel == null) "" else childText(rdfChannel, "link"), feedUrl),
            iconUrl = "",
            entries = childrenNamed(rdf, "item").map { item -> parseRssItem(item, feedUrl) },
        )
    } else if (atom != null) {
        ParsedFeed(
            title = atomTitle(atom),
            siteUrl = atomLink(childrenNamed(atom, "link"), feedUrl),
            iconUrl = resolveWebAddress(childText(atom, "icon").ifEmpty { childText(atom, "logo") }, feedUrl),
            entries = childrenNamed(atom, "entry").map { entry -> parseAtomEntry(entry, feedUrl) },
        )
    } else {
        throw NotAFeedException()
    }
}

/**
 * Parse RSS 2.0, RSS 1.0, Atom or JSON Feed text.
 *
 * Relative links are resolved against [feedUrl]. An entry whose date is missing
 * or unreadable has `published` zero. Throws [NotAFeedException] when the text
 * is none of the supported formats.
 */
fun parseFeed(source: String, feedUrl: String): ParsedFeed {
    val trimmed = jsTrim(source)
    val result = if (trimmed.startsWith("{")) {
        val json = try {
            Json.parseToJsonElement(trimmed)
        } catch (error: IllegalArgumentException) {
            throw NotAFeedException(error)
        }
        if (json !is JsonObject || !isJsonFeed(json)) {
            throw NotAFeedException()
        } else {
            parseJsonFeed(json, feedUrl)
        }
    } else {
        parseXml(trimmed, feedUrl)
    }
    return result.copy(entries = result.entries.filter { entry -> entry.guid.isNotEmpty() })
}
