import { describe, expect, test } from "bun:test";
import {
  aheadPictures,
  neighborsOf,
  PictureFetcher,
  withinReach,
} from "./prefetch.ts";
import { sanitize } from "./sanitize.ts";

const BASE = "https://blog.example/posts/hello/";

describe("aheadPictures", () => {
  test("takes the lead picture, then the body's pictures in order", () => {
    const body = sanitize(
      '<p><img src="/one.png"><img src="https://cdn.example/two.png"></p>',
      BASE,
    );
    expect(aheadPictures("https://cdn.example/lead.png", body)).toEqual([
      { src: "https://cdn.example/lead.png", srcset: "" },
      { src: "https://blog.example/one.png", srcset: "" },
      { src: "https://cdn.example/two.png", srcset: "" },
    ]);
  });

  test("skips the lead picture when the body already shows it", () => {
    const body = sanitize('<img src="https://cdn.example/a.png?w=1&h=2">');
    expect(aheadPictures("https://cdn.example/a.png?w=1&h=2", body)).toEqual([
      { src: "https://cdn.example/a.png?w=1&h=2", srcset: "" },
    ]);
  });

  test("fetches only https pictures the sanitizer keeps", () => {
    const body = sanitize(
      '<img src="http://old.example/up.png"><img src="ftp://x.example/a.png"><img src="javascript:alert(1)"><img src="data:image/png;base64,AAAA">',
      BASE,
    );
    expect(aheadPictures("http://old.example/lead.png", body)).toEqual([
      { src: "https://old.example/up.png", srcset: "" },
    ]);
  });

  test("keeps the sanitized srcset so the same candidate loads", () => {
    const body = sanitize(
      '<img srcset="/small.png 400w, ftp://x.example/big.png 800w">',
      BASE,
    );
    expect(aheadPictures("", body)).toEqual([
      { src: "", srcset: "https://blog.example/small.png 400w" },
    ]);
  });

  test("stops at the limit, the lead picture counted", () => {
    const body = sanitize(
      Array.from(
        { length: 6 },
        (_item, index) => `<img src="/${index}.png">`,
      ).join(""),
      BASE,
    );
    const pictures = aheadPictures("https://cdn.example/lead.png", body, 3);
    expect(pictures.map(({ src }) => src)).toEqual([
      "https://cdn.example/lead.png",
      "https://blog.example/0.png",
      "https://blog.example/1.png",
    ]);
  });

  test("finds nothing in a body without pictures", () => {
    expect(aheadPictures("", sanitize("<p>Just text</p>"))).toEqual([]);
  });
});

describe("neighbors", () => {
  const rows = [{ id: "a" }, { id: "b" }, { id: "c" }, { id: "d" }];

  test("are the rows on both sides, the next one first", () => {
    expect(neighborsOf(rows, "b")).toEqual([{ id: "c" }, { id: "a" }]);
    expect(neighborsOf(rows, "d")).toEqual([{ id: "c" }]);
    expect(neighborsOf(rows, "gone")).toEqual([]);
  });

  test("two rows away is still within reach", () => {
    expect(withinReach(rows, "a")).toEqual(new Set(["a", "b", "c"]));
    expect(withinReach(rows, "d")).toEqual(new Set(["b", "c", "d"]));
    expect(withinReach(rows, "gone")).toBeUndefined();
  });
});

describe("PictureFetcher", () => {
  test("keeps the pictures still wanted and stops the others", () => {
    const fetcher = new PictureFetcher();
    const one = { src: "https://a.example/1.png", srcset: "" };
    const two = { src: "https://a.example/2.png", srcset: "" };
    const three = { src: "https://a.example/3.png", srcset: "" };
    fetcher.want([one, two]);
    const [first, second] = [...fetcher["loading"].values()];
    fetcher.want([two, three]);
    const [kept, added] = [...fetcher["loading"].values()];
    expect(kept).toBe(second);
    expect(second?.getAttribute("src")).toBe(two.src);
    expect(first?.hasAttribute("src")).toBe(false);
    expect(added?.getAttribute("src")).toBe(three.src);
    fetcher.clear();
    expect(kept?.hasAttribute("src")).toBe(false);
  });
});
