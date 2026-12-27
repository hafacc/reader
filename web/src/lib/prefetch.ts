import { mentionsUrl } from "./sanitize.ts";

/** Most pictures fetched ahead for one article, its lead picture included. */
export const PICTURES_PER_ARTICLE = 4;
const SECURE = /^https:/iu;

/** A picture to fetch ahead, as an article's `img` would load it. */
export interface AheadPicture {
  /** The picture's address; empty when only `srcset` gives one. */
  src: string;
  /** The `srcset` the sanitizer kept; empty when there is none. */
  srcset: string;
}

/**
 * The pictures an article shows first: its lead picture when the article
 * shows it (https, and not already in the body), then the body's first
 * pictures, at most `limit` in all. `body` must be the sanitized HTML the
 * article renders, so nothing the sanitizer dropped is fetched.
 */
export function aheadPictures(
  imageUrl: string,
  body: string,
  limit = PICTURES_PER_ARTICLE,
): AheadPicture[] {
  const pictures: AheadPicture[] = [];
  if (SECURE.test(imageUrl) && !mentionsUrl(body, imageUrl)) {
    pictures.push({ src: imageUrl, srcset: "" });
  }
  const parsed = new DOMParser().parseFromString(body, "text/html");
  for (const image of Array.from(parsed.querySelectorAll("img"))) {
    const src = image.getAttribute("src") ?? "";
    const srcset = image.getAttribute("srcset") ?? "";
    const fetchable = SECURE.test(src) ? src : "";
    if ((fetchable !== "" || srcset !== "") && pictures.length < limit) {
      pictures.push({ src: fetchable, srcset });
    }
  }
  return pictures.slice(0, limit);
}

/** How many rows from the open article one that is ready is kept, so turning back and forth never prepares it again. */
export const KEEP_DISTANCE = 2;

/** The rows on either side of the open one, the next one first; none when the list no longer holds it. */
export function neighborsOf<Row extends { id: string }>(
  rows: readonly Row[],
  openId: string,
): Row[] {
  const index = rows.findIndex((row) => row.id === openId);
  return index === -1
    ? []
    : [rows[index + 1], rows[index - 1]].filter((row) => row !== undefined);
}

/** The ids of the rows at most `KEEP_DISTANCE` from the open one, itself included; undefined when the list no longer holds it. */
export function withinReach<Row extends { id: string }>(
  rows: readonly Row[],
  openId: string,
): Set<string> | undefined {
  const index = rows.findIndex((row) => row.id === openId);
  return index === -1
    ? undefined
    : new Set(
        rows
          .slice(Math.max(0, index - KEEP_DISTANCE), index + KEEP_DISTANCE + 1)
          .map((row) => row.id),
      );
}

declare global {
  interface Navigator {
    /** The Network Information API, which only Chromium browsers offer. */
    readonly connection?: { readonly saveData?: boolean };
  }
}

/** Whether the browser asks to save data. */
export function savingData(): boolean {
  return navigator.connection?.saveData === true;
}

/**
 * Pictures of articles near the open one, fetched ahead at low priority,
 * without a referrer, as the article itself would load them. Each is fetched
 * once and held while it is wanted, so an article turned back to shows it at once.
 */
export class PictureFetcher {
  private loading = new Map<string, HTMLImageElement>();

  /** Fetch these pictures ahead; ones asked for before go on if still wanted, and stop if not. */
  want(pictures: readonly AheadPicture[]): void {
    if (typeof Image !== "undefined" && !savingData()) {
      const wanted = new Map<string, HTMLImageElement>();
      for (const picture of pictures) {
        const key = `${picture.src} ${picture.srcset}`;
        wanted.set(
          key,
          wanted.get(key) ?? this.loading.get(key) ?? fetchPicture(picture),
        );
      }
      for (const [key, image] of this.loading) {
        if (!wanted.has(key)) {
          stopPicture(image);
        }
      }
      this.loading = wanted;
    } else {
      this.clear();
    }
  }

  /** Stop fetching every picture asked for. */
  clear(): void {
    for (const image of this.loading.values()) {
      stopPicture(image);
    }
    this.loading.clear();
  }
}

function fetchPicture({ src, srcset }: AheadPicture): HTMLImageElement {
  const image = new Image();
  image.referrerPolicy = "no-referrer";
  image.decoding = "async";
  image.setAttribute("fetchpriority", "low");
  if (srcset !== "") {
    image.srcset = srcset;
  }
  if (src !== "") {
    image.src = src;
  }
  return image;
}

function stopPicture(image: HTMLImageElement): void {
  image.removeAttribute("srcset");
  image.removeAttribute("src");
}
