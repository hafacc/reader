import { expect, test } from "bun:test";
// biome-ignore lint/correctness/noNodejsModules: only Bun runs this
import process from "node:process";
import { parseFeed } from "./feed.ts";
import { discoverFeedLinks, discoverIconLinks } from "./resolve.ts";
import { srcsetCandidates } from "./srcset.ts";

const SMALL = 4000;
const GROWTH = 8;
// growing with the square would take 64 times as long
const MOST_GROWTH = 28;

/** Processor time of a call in milliseconds, which other programs do not add to; the least of a few. */
function cost(run: () => unknown, tries: number): number {
  let least = Number.POSITIVE_INFINITY;
  for (let attempt = 0; attempt < tries; attempt += 1) {
    const before = process.cpuUsage();
    try {
      run();
    } catch {
      // giving a hostile text up is fine, as long as it is quick
    }
    const { user, system } = process.cpuUsage(before);
    least = Math.min(least, (user + system) / 1000);
  }
  return least;
}

/** How many times as long `run` takes with `GROWTH` times the text. */
function growth(run: (length: number) => unknown): number {
  const small = Math.max(
    0.5,
    cost(() => run(SMALL), 6),
  );
  return cost(() => run(SMALL * GROWTH), 2) / small;
}

const REPEATED = [
  "<",
  "<img ",
  '<img src="',
  "<img src='",
  '<img width="1" ',
  "<img srcset='a,,",
  "&#1",
  "&#x",
  "&a",
  "a  ",
  "<b>",
  "</b>",
  "\r",
];

test.each(REPEATED)(
  "a description of %j over and over is read in time",
  (part) => {
    expect(
      growth((length) =>
        parseFeed(
          `<rss><channel><item><guid>1</guid><description><![CDATA[${part.repeat(length)}]]></description></item></channel></rss>`,
          "https://a.example/feed",
        ),
      ),
    ).toBeLessThan(MOST_GROWTH);
  },
);

const REPEATED_XML = [
  "<content type='xhtml'>",
  "<content ",
  "<content / ",
  "<summary",
  "<content type='xhtml'></content ",
  "<title>",
  "</title>",
  "<",
];

test.each(REPEATED_XML)(
  "an entry of %j over and over is read in time",
  (part) => {
    expect(
      growth((length) =>
        parseFeed(
          `<feed><entry><id>1</id>${part.repeat(length)}</entry></feed>`,
          "https://a.example/feed",
        ),
      ),
    ).toBeLessThan(MOST_GROWTH);
  },
);

test("contents under ever new prefixes are read in time", () => {
  expect(
    growth((length) =>
      parseFeed(
        `<feed><entry>${Array.from({ length }, (_part, index) => `<x${index}:content type='xhtml'>`).join("")}</entry></feed>`,
        "https://a.example/feed",
      ),
    ),
  ).toBeLessThan(MOST_GROWTH);
});

test("an address ending in many commas is read in time", () => {
  expect(
    growth((length) => srcsetCandidates(`x${",".repeat(length)}y,`)),
  ).toBeLessThan(MOST_GROWTH);
});

test.each(["<link ", "<link rel='", "a", "a="])(
  "a page of %j over and over is read in time",
  (part) => {
    expect(
      growth((length) => [
        discoverFeedLinks(`<link ${part.repeat(length)}`, "https://a.example/"),
        discoverIconLinks(
          `<link ${part.repeat(length)}>`,
          "https://a.example/",
        ),
      ]),
    ).toBeLessThan(MOST_GROWTH);
  },
);
