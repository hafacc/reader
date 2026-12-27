/**
 * The text up to its last `>`, for finding tags in: one that starts after it
 * never ends, and each such start would search the whole rest in vain.
 */
export function closedMarkup(html: string): string {
  return html.slice(0, html.lastIndexOf(">") + 1);
}
