import { ALL_ENTITIES } from "@nodable/entities";
import { XMLParser } from "fast-xml-parser";
import { upgradedAddress } from "./address.ts";
import { closedMarkup } from "./markup.ts";
import {
  type CandidateSize,
  candidateSize,
  isLarger,
  srcsetCandidates,
} from "./srcset.ts";

/** One article from a feed. */
export interface FeedEntry {
  /** Identifier unique within the feed. */
  guid: string;
  /** Headline, or the link when the feed gives none. */
  title: string;
  /** Link to the original article. */
  url: string;
  /** Milliseconds since the epoch; zero when the feed gives no readable date. */
  published: number;
  /** Name of the writer; empty if the feed gives none. */
  author: string;
  /** Lead image address. */
  imageUrl: string;
  /** The feed's short description of the article, as plain text. */
  summary: string;
  /** Sections, topics and tags the feed lists for the article. */
  categories: string[];
  /**
   * The scheme of each of `categories` (RSS `domain`, Atom `scheme`), at the
   * same index; empty for none. Missing from older extensions.
   */
  categorySchemes?: string[];
  /** Address of the story's source (RSS `<source url>`); empty for none. Missing from older extensions. */
  sourceUrl?: string;
  /** Article body as HTML, not yet sanitized. */
  html: string;
}

/** A feed's own details and its current entries. */
export interface ParsedFeed {
  /** The feed's own name. */
  title: string;
  /** Address of the site the feed belongs to. */
  siteUrl: string;
  /** Address of the feed's own small picture; empty if it names none. */
  iconUrl: string;
  entries: FeedEntry[];
}

type Node = Record<string, unknown>;

const ARRAY_TAGS = new Set([
  "item",
  "entry",
  "link",
  "enclosure",
  "thumbnail",
  "content",
  "author",
  "category",
]);

const xmlParser = new XMLParser({
  ignoreAttributes: false,
  attributeNamePrefix: "@_",
  textNodeName: "#text",
  // biome-ignore lint/style/useNamingConvention: option name from the library
  removeNSPrefix: true,
  parseTagValue: false,
  parseAttributeValue: false,
  trimValues: true,
  isArray: (name): boolean => ARRAY_TAGS.has(name),
});

function isNode(value: unknown): value is Node {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function list(value: unknown): unknown[] {
  if (Array.isArray(value)) {
    return value;
  } else if (value === undefined || value === null) {
    return [];
  } else {
    return [value];
  }
}

function nestedText(node: Node): string {
  const parts: string[] = [];
  for (const [key, child] of Object.entries(node)) {
    if (!key.startsWith("@_")) {
      parts.push(text(child));
    }
  }
  return parts.filter(Boolean).join(" ");
}

function text(value: unknown): string {
  let result = "";
  if (typeof value === "string") {
    result = value.trim();
  } else if (typeof value === "number" && Number.isFinite(value)) {
    result = String(value);
  } else if (isNode(value)) {
    result = text(value["#text"]) || nestedText(value);
  } else if (Array.isArray(value)) {
    result = value.map(text).find((part) => part !== "") ?? "";
  }
  return result;
}

const TAG_PATTERN = /<[^>]*>/gu;
const DECIMAL_PATTERN = /&#(?<digits>\d+);/gu;
const HEX_PATTERN = /&#x(?<digits>[\da-f]+);/giu;
const NAMED_PATTERN = /&(?<name>[a-z]+);/giu;
const NAMED_ENTITIES: Record<string, string> = {
  amp: "&",
  lt: "<",
  gt: ">",
  quot: '"',
  apos: "'",
  nbsp: " ",
};

// where the markup of an XHTML title is put, beside the title the parser split into nodes
const XHTML_TITLE = "xhtmlTitle";

const MAX_CODE_POINT = 0x10_ff_ff;

const HTML_ESCAPES: Record<string, string> = {
  "&": "&amp;",
  "<": "&lt;",
  ">": "&gt;",
  '"': "&quot;",
  "'": "&#39;",
};
const HTML_SPECIAL_PATTERN = /[&<>"']/gu;
const LINE_BREAK_PATTERN = /\r\n?|\n/gu;

/** HTML that shows plain text as it is, line breaks included. */
function plainTextHtml(source: string): string {
  return source
    .replace(HTML_SPECIAL_PATTERN, (character) => HTML_ESCAPES[character] ?? "")
    .replace(LINE_BREAK_PATTERN, "<br>");
}

function codePointOr(code: number, fallback: string): string {
  return Number.isInteger(code) && code > 0 && code <= MAX_CODE_POINT
    ? String.fromCodePoint(code)
    : fallback;
}

/** HTML text with numeric and common named character references decoded. */
function decodeCharacterReferences(source: string): string {
  return source
    .replace(DECIMAL_PATTERN, (match, digits: string) =>
      codePointOr(Number(digits), match),
    )
    .replace(HEX_PATTERN, (match, digits: string) =>
      codePointOr(Number.parseInt(digits, 16), match),
    );
}

function decodeEntities(html: string): string {
  return decodeCharacterReferences(html).replace(
    NAMED_PATTERN,
    (match, name: string) => NAMED_ENTITIES[name.toLowerCase()] ?? match,
  );
}

/**
 * Text of an XML value for display. The parser decodes named references but
 * leaves numeric ones such as `&#8217;`, so those are decoded here; guids keep
 * the raw text so entry ids stay as they were.
 */
function displayText(value: unknown): string {
  return decodeCharacterReferences(text(value));
}

/** Text of an HTML snippet with tags removed and common entities decoded. */
function plainText(html: string): string {
  const closed = closedMarkup(html);
  const words = closed.replace(TAG_PATTERN, " ") + html.slice(closed.length);
  return decodeEntities(words).replace(/\s+/gu, " ").trim();
}

const HTML_ENTITY_PATTERN = /&(?<name>[a-z][a-z\d]*);/giu;
// tags a browser starts a new line at; the words around any other stay together
const BREAK_TAG_PATTERN =
  /<\/?(?:br|p|div|li|ul|ol|h[1-6]|tr|td|th)(?![a-z\d-])[^>]*>/giu;
// a `<` in running text, as in "a < b", starts no tag
const HTML_TAG_PATTERN = /<[a-z/!?][^>]*>/giu;

/** What a title given as HTML reads as: its markup removed and every named character decoded. */
function htmlTitle(html: string): string {
  const closed = closedMarkup(html);
  const words =
    closed.replace(BREAK_TAG_PATTERN, " ").replace(HTML_TAG_PATTERN, "") +
    html.slice(closed.length);
  return decodeCharacterReferences(words)
    .replace(
      HTML_ENTITY_PATTERN,
      (match, name: string) =>
        NAMED_ENTITIES[name.toLowerCase()] ?? ALL_ENTITIES[name] ?? match,
    )
    .replace(/\s+/gu, " ")
    .trim();
}

/**
 * The title of an Atom feed or entry as shown, by its `type`: markup given as
 * HTML or XHTML is removed, while plain text that mentions a tag stays as
 * written.
 */
function atomTitle(node: Node): string {
  const title = list(node["title"]).find((value) => text(value) !== "");
  const kind = isNode(title) ? title["@_type"] : "";
  let shown = displayText(title);
  if (kind === "html") {
    shown = htmlTitle(text(title));
  } else if (kind === "xhtml") {
    shown = htmlTitle(text(node[XHTML_TITLE])) || shown;
  }
  return shown;
}

/** An article's categories and the scheme of each, at the same index. */
interface Categories {
  categories: string[];
  categorySchemes: string[];
}

/** Category names with their schemes, from the attribute that names the scheme; each pair once. */
function categoryNames(values: unknown[], schemeAttribute: string): Categories {
  const result: Categories = { categories: [], categorySchemes: [] };
  const seen = new Set<string>();
  for (const value of values) {
    const name = isNode(value)
      ? displayText(value["@_term"]) || displayText(value)
      : displayText(value);
    const scheme = isNode(value) ? text(value[schemeAttribute]) : "";
    const pair = `${scheme}\n${name}`;
    if (name !== "" && !seen.has(pair)) {
      seen.add(pair);
      result.categories.push(name);
      result.categorySchemes.push(scheme);
    }
  }
  return result;
}

/** The address an RSS item's `<source>` names; empty for none. */
function sourceAddress(item: Node, base: string): string {
  const source = list(item.source).find(isNode);
  return upgradedAddress(text(source?.["@_url"]), base);
}

const ZONE_OFFSETS = new Map([
  ["CET", "+0100"],
  ["CEST", "+0200"],
  ["EET", "+0200"],
  ["EEST", "+0300"],
  ["WET", "+0000"],
  ["WEST", "+0100"],
  ["BST", "+0100"],
  ["MSK", "+0300"],
  ["JST", "+0900"],
  ["KST", "+0900"],
  ["AEST", "+1000"],
  ["AEDT", "+1100"],
  ["NZST", "+1200"],
  ["NZDT", "+1300"],
  ["HST", "-1000"],
  ["AKST", "-0900"],
  ["AKDT", "-0800"],
]);
const ZONE_PATTERN = /\s(?<zone>[A-Z]{3,4})\s*$/u;

/** Milliseconds since the epoch for a feed date, or zero when it cannot be read. */
function parseDate(value: string): number {
  const zone = ZONE_PATTERN.exec(value)?.groups?.zone ?? "";
  const offset = ZONE_OFFSETS.get(zone);
  const normalized =
    offset === undefined ? value : value.replace(ZONE_PATTERN, ` ${offset}`);
  const parsed = Date.parse(normalized);
  return Number.isNaN(parsed) ? 0 : parsed;
}

function firstDate(node: Node, fields: string[]): number {
  let found = 0;
  for (const field of fields) {
    found = found || parseDate(text(node[field]));
  }
  return found;
}

const IMAGE_TAG = /<img\b[^>]*>/iu;
// an attribute of an image tag the lead image is chosen from, its value quoted or bare
const IMAGE_ATTRIBUTE =
  /[\t\n\f\r ](?<name>srcset|src|width)[\t\n\f\r ]*=[\t\n\f\r ]*(?:"(?<double>[^"]*)"|'(?<single>[^']*)'|(?<bare>[^\t\n\f\r "'>]+))/giu;
const PIXELS = /^\d+$/u;

/** A picture that could lead an article, with its width in pixels when the feed says (else 0). */
interface LeadCandidate {
  address: string;
  size: CandidateSize;
}

const NO_CANDIDATE: LeadCandidate = {
  address: "",
  size: { width: 0, density: 1 },
};

function pixels(value: string): number {
  const trimmed = value.trim();
  return PIXELS.test(trimmed) ? Number(trimmed) : 0;
}

/**
 * The lead picture among candidates in order of preference: the first, given
 * up for a later one only when both widths are known and the later is wider.
 */
function widestLead(candidates: LeadCandidate[]): LeadCandidate {
  let chosen = NO_CANDIDATE;
  for (const candidate of candidates) {
    if (
      candidate.address !== "" &&
      (chosen.address === "" ||
        (chosen.size.width > 0 && candidate.size.width > chosen.size.width))
    ) {
      chosen = candidate;
    }
  }
  return chosen;
}

/** The `src`, `srcset` and `width` of an image tag, by lowercase name, entities decoded; the first of each wins. */
function imageAttributes(tag: string): Map<string, string> {
  const attributes = new Map<string, string>();
  for (const match of tag.matchAll(IMAGE_ATTRIBUTE)) {
    const name = (match.groups?.["name"] ?? "").toLowerCase();
    const value =
      match.groups?.["double"] ??
      match.groups?.["single"] ??
      match.groups?.["bare"] ??
      "";
    if (!attributes.has(name)) {
      attributes.set(name, decodeEntities(value));
    }
  }
  return attributes;
}

/**
 * The first `img` of article HTML as a lead candidate: the largest of its
 * `src` and `srcset` candidates (`width` turns densities into widths), the
 * `src` winning ties.
 */
function firstImage(html: string, base: string): LeadCandidate {
  const attributes = imageAttributes(
    IMAGE_TAG.exec(closedMarkup(html))?.[0] ?? "",
  );
  const declaredWidth = pixels(attributes.get("width") ?? "");
  const source = attributes.get("src") ?? "";
  const resolvedSource = source === "" ? "" : upgradedAddress(source, base);
  let largest =
    resolvedSource === ""
      ? NO_CANDIDATE
      : { address: resolvedSource, size: candidateSize("", declaredWidth) };
  for (const { address, descriptors } of srcsetCandidates(
    attributes.get("srcset") ?? "",
  )) {
    const resolved = upgradedAddress(address, base);
    const size = candidateSize(descriptors, declaredWidth);
    if (
      resolved !== "" &&
      (largest.address === "" || isLarger(size, largest.size))
    ) {
      largest = { address: resolved, size };
    }
  }
  return largest;
}

/** The lead picture: the feed's own unless the body's first picture is known to be wider. */
function leadImage(
  feedImages: LeadCandidate[],
  html: string,
  base: string,
): string {
  return widestLead([...feedImages, firstImage(html, base)]).address;
}

function atomHref(links: unknown[]): string {
  const nodes = links.filter(isNode);
  const alternate = nodes.find(
    (link) => !link["@_rel"] || link["@_rel"] === "alternate",
  );
  const href = alternate?.["@_href"];
  return typeof href === "string" ? href : "";
}

/** The Media RSS groups of an item, which YouTube and others put its picture and description in. */
function mediaGroups(item: Node): Node[] {
  return list(item.group).filter(isNode);
}

/** A Media RSS picture's address and declared width. */
function mediaCandidate(node: Node, base: string): LeadCandidate {
  const url = node["@_url"];
  const width = node["@_width"];
  return {
    address: typeof url === "string" ? upgradedAddress(url, base) : "",
    size: {
      width: typeof width === "string" ? pixels(width) : 0,
      density: 1,
    },
  };
}

/**
 * An item's pictures in order of preference: Media RSS image contents and
 * image enclosures (the picture itself), then thumbnails, then those of its
 * Media RSS groups.
 */
function mediaImages(item: Node, base: string): LeadCandidate[] {
  const contents = list(item.content)
    .filter(isNode)
    .filter((content) =>
      `${content["@_medium"] ?? ""}${content["@_type"] ?? ""}`.includes(
        "image",
      ),
    );
  const enclosures = list(item.enclosure)
    .filter(isNode)
    .filter((enclosure) => {
      const kind = enclosure["@_type"];
      return typeof kind === "string" && kind.startsWith("image/");
    });
  return [
    ...contents.map((content) => mediaCandidate(content, base)),
    ...enclosures.map((enclosure) => ({
      ...mediaCandidate(enclosure, base),
      size: { width: 0, density: 1 },
    })),
    ...list(item.thumbnail)
      .filter(isNode)
      .map((thumbnail) => mediaCandidate(thumbnail, base)),
    ...mediaGroups(item).flatMap((group) => mediaImages(group, base)),
  ];
}

/**
 * An item's Media RSS description as a body and a summary; empty when it has
 * none. `ownDescription` also reads a description on the item itself, which
 * in RSS would be the item's own description instead.
 */
function mediaDescription(
  item: Node,
  ownDescription: boolean,
): { html: string; summary: string } {
  const candidates = [
    ...(ownDescription ? list(item.description) : []),
    ...mediaGroups(item).flatMap((group) => list(group.description)),
  ];
  const description = candidates.find((candidate) => text(candidate) !== "");
  let result = { html: "", summary: "" };
  if (isNode(description) && description["@_type"] === "html") {
    const html = text(description);
    result = { html, summary: plainText(html) };
  } else if (description !== undefined) {
    const shown = displayText(description);
    result = {
      html: plainTextHtml(shown),
      summary: shown.replace(/\s+/gu, " ").trim(),
    };
  }
  return result;
}

/** An Atom entry's own content: not a Media RSS content, which has an address. */
function atomContent(values: unknown[]): string {
  const own = values.find(
    (value) =>
      typeof value === "string" || (isNode(value) && !("@_url" in value)),
  );
  return text(own);
}

function parseRssItem(item: Node, base: string): FeedEntry {
  const link = upgradedAddress(text(item.link), base);
  const title = text(item.title);
  const shownTitle = displayText(item.title);
  const media = mediaDescription(item, false);
  const html = text(item.encoded) || text(item.description) || media.html;
  const published = firstDate(item, [
    "pubDate",
    "date",
    "published",
    "issued",
    "created",
    "updated",
    "modified",
  ]);
  return {
    guid: text(item.guid) || link || title,
    title: shownTitle || link,
    url: link,
    published,
    author: displayText(item.creator) || displayText(item.author),
    imageUrl: leadImage(mediaImages(item, base), html, base),
    summary: plainText(text(item.description)) || media.summary,
    ...categoryNames(list(item.category), "@_domain"),
    sourceUrl: sourceAddress(item, base),
    html,
  };
}

function parseAtomEntry(entry: Node, base: string): FeedEntry {
  const link = upgradedAddress(atomHref(list(entry.link)), base);
  const title = text(entry.title);
  const shownTitle = atomTitle(entry);
  const media = mediaDescription(entry, true);
  const html =
    atomContent(list(entry.content)) || text(entry.summary) || media.html;
  const published = firstDate(entry, [
    "published",
    "issued",
    "created",
    "updated",
    "modified",
  ]);
  const author = list(entry.author).find(isNode);
  return {
    guid: text(entry.id) || link || title,
    title: shownTitle || link,
    url: link,
    published,
    author: author === undefined ? "" : displayText(author.name),
    imageUrl: leadImage(mediaImages(entry, base), html, base),
    summary: plainText(text(entry.summary)) || media.summary,
    ...categoryNames(list(entry.category), "@_scheme"),
    sourceUrl: "",
    html,
  };
}

const JSON_FEED_VERSION_PATTERN = /^https?:\/\/jsonfeed\.org\/version\//u;

/** Whether a JSON object is a JSON Feed: it names the version or lists items. */
function isJsonFeed(source: Node): boolean {
  return (
    Array.isArray(source.items) ||
    (typeof source.version === "string" &&
      JSON_FEED_VERSION_PATTERN.test(source.version))
  );
}

function parseJsonFeed(source: Node, base: string): ParsedFeed {
  const entries: FeedEntry[] = [];
  for (const item of list(source.items).filter(isNode)) {
    const url = upgradedAddress(text(item.url), base);
    const html =
      text(item.content_html) || plainTextHtml(text(item.content_text));
    const title = text(item.title);
    const published = firstDate(item, ["date_published", "date_modified"]);
    const authors = list(item.authors).filter(isNode);
    const tags = list(item.tags)
      .map((tag) => text(tag))
      .filter(Boolean);
    entries.push({
      guid: text(item.id) || url || title,
      title: title || url,
      url,
      published,
      author: authors[0] === undefined ? "" : text(authors[0].name),
      imageUrl: leadImage(
        [
          {
            address: upgradedAddress(text(item.image), base),
            size: NO_CANDIDATE.size,
          },
        ],
        html,
        base,
      ),
      summary: plainText(text(item.summary)),
      categories: tags,
      categorySchemes: tags.map(() => ""),
      sourceUrl: "",
      html,
    });
  }
  return {
    title: text(source.title),
    siteUrl: upgradedAddress(text(source.home_page_url), base),
    iconUrl: upgradedAddress(text(source.favicon) || text(source.icon), base),
    entries,
  };
}

// Atom text given as XHTML, whose markup the parser would split into nodes.
const XHTML_START = /<(?<tag>(?:[\w-]+:)?(?:content|summary|title))\b/gu;
const XHTML_END = /<\/(?<tag>(?:[\w-]+:)?(?:content|summary|title))\s*>/gu;
const TITLE_START_PATTERN = /^<(?:[\w-]+:)?title\b/u;
const XHTML_TYPE_PATTERN = /\btype\s*=\s*["']xhtml["']/u;

/** The end tags of one name in order, and how many of them were passed. */
interface EndTags {
  tags: { start: number; end: number }[];
  passed: number;
}

/** The end tags of each name. */
function endTags(source: string): Map<string, EndTags> {
  const found = new Map<string, EndTags>();
  for (const match of source.matchAll(XHTML_END)) {
    const name = match.groups?.["tag"] ?? "";
    const ends = found.get(name) ?? { tags: [], passed: 0 };
    ends.tags.push({ start: match.index, end: match.index + match[0].length });
    found.set(name, ends);
  }
  return found;
}

/** The first of the end tags after a position, which never moves back. */
function endAfter(
  ends: EndTags | undefined,
  position: number,
): { start: number; end: number } | undefined {
  if (ends !== undefined) {
    while ((ends.tags[ends.passed]?.start ?? position) < position) {
      ends.passed += 1;
    }
  }
  return ends?.tags[ends.passed];
}

/** Where an element starts, its content starts and ends, and what follows it starts. */
interface XhtmlElement {
  start: number;
  inner: number;
  end: number;
  next: number;
}

/** Where the content, summary and title elements lie. */
function xhtmlElements(source: string): XhtmlElement[] {
  const found: XhtmlElement[] = [];
  const ends = endTags(source);
  let inner = 0;
  XHTML_START.lastIndex = 0;
  let match = XHTML_START.exec(source);
  while (match !== null) {
    const named = XHTML_START.lastIndex;
    if (inner <= named) {
      inner = source.indexOf(">", named) + 1 || Number.POSITIVE_INFINITY;
    }
    // one that closes itself holds nothing
    const closed = inner > named + 1 && source[inner - 2] === "/";
    const end = closed
      ? undefined
      : endAfter(ends.get(match.groups?.["tag"] ?? ""), inner);
    if (end !== undefined) {
      found.push({
        start: match.index,
        inner,
        end: end.start,
        next: end.end,
      });
      XHTML_START.lastIndex = end.end;
    }
    match = XHTML_START.exec(source);
  }
  return found;
}

/**
 * Wrap XHTML content in CDATA so it reaches the entry as HTML text. A title
 * stays as it was, since an entry with no id or link is known by it, and its
 * markup goes beside it. End tags are found once, not from each start tag, so
 * the time taken grows no faster than the text.
 */
function protectXhtml(source: string): string {
  const parts: string[] = [];
  let copied = 0;
  for (const { start, inner, end, next } of xhtmlElements(source)) {
    const markup = source.slice(inner, end);
    const open = source.slice(start, inner);
    if (XHTML_TYPE_PATTERN.test(open) && !markup.includes("<![CDATA[")) {
      if (TITLE_START_PATTERN.test(open)) {
        parts.push(
          source.slice(copied, next),
          `<${XHTML_TITLE}><![CDATA[${markup}]]></${XHTML_TITLE}>`,
        );
        copied = next;
      } else {
        parts.push(source.slice(copied, inner), `<![CDATA[${markup}]]>`);
        copied = end;
      }
    }
  }
  parts.push(source.slice(copied));
  return parts.join("");
}

function parseXml(source: string, feedUrl: string): ParsedFeed {
  const document: unknown = xmlParser.parse(protectXhtml(source));
  if (!isNode(document)) {
    throw new Error("not a feed");
  }
  const { rss, RDF: rdf, feed: atom } = document;
  let result: ParsedFeed;
  if (isNode(rss) && isNode(rss.channel)) {
    const { channel } = rss;
    result = {
      title: displayText(channel.title),
      siteUrl: upgradedAddress(text(channel.link), feedUrl),
      iconUrl: upgradedAddress(
        isNode(channel.image) ? text(channel.image.url) : "",
        feedUrl,
      ),
      entries: list(channel.item)
        .filter(isNode)
        .map((item) => parseRssItem(item, feedUrl)),
    };
  } else if (isNode(rdf)) {
    const channel = isNode(rdf.channel) ? rdf.channel : {};
    result = {
      title: displayText(channel.title),
      siteUrl: upgradedAddress(text(channel.link), feedUrl),
      iconUrl: "",
      entries: list(rdf.item)
        .filter(isNode)
        .map((item) => parseRssItem(item, feedUrl)),
    };
  } else if (isNode(atom)) {
    result = {
      title: atomTitle(atom),
      siteUrl: upgradedAddress(atomHref(list(atom.link)), feedUrl),
      iconUrl: upgradedAddress(text(atom.icon) || text(atom.logo), feedUrl),
      entries: list(atom.entry)
        .filter(isNode)
        .map((entry) => parseAtomEntry(entry, feedUrl)),
    };
  } else {
    throw new Error("not a feed");
  }
  return result;
}

/**
 * Parse RSS 2.0, RSS 1.0, Atom or JSON Feed text.
 *
 * Relative links are resolved against `feedUrl`. An entry whose date is missing
 * or unreadable has `published` zero. Throws when the text is none of the
 * supported formats.
 */
export function parseFeed(source: string, feedUrl: string): ParsedFeed {
  const trimmed = source.trim();
  let result: ParsedFeed;
  if (trimmed.startsWith("{")) {
    const json: unknown = JSON.parse(trimmed);
    if (!(isNode(json) && isJsonFeed(json))) {
      throw new Error("not a feed");
    }
    result = parseJsonFeed(json, feedUrl);
  } else {
    result = parseXml(trimmed, feedUrl);
  }
  return {
    ...result,
    entries: result.entries.filter((entry) => entry.guid !== ""),
  };
}
