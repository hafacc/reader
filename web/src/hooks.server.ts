import type { Handle } from "@sveltejs/kit/hooks";
import { render } from "svelte/server";
import Landing from "#lib/components/landing.svelte";
import PageHead from "#lib/components/page-head.svelte";
import { siteDescription, siteTitle } from "#lib/site.ts";

/**
 * Write the landing page's head tags and no-script text into its built shell.
 *
 * The app page is built with `ssr = false`, so nothing its components put in the head or body is in the
 * built file; search engines and link previews would get no title, description or text.
 */
export const handle: Handle = async ({ event, resolve }) => {
  if (event.url.pathname === "/") {
    const { head } = render(PageHead, {
      props: {
        path: "",
        title: siteTitle,
        description: siteDescription,
        jsonLd: true,
      },
    });
    const { body } = render(Landing);
    return await resolve(event, {
      transformPageChunk: ({ html }) =>
        html
          .replace("</head>", `${head}</head>`)
          .replace("<body>", `<body>${body}`),
    });
  } else {
    return await resolve(event);
  }
};
