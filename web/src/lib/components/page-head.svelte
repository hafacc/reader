<!-- @component
A public page's title, description, canonical address and link-preview tags.
-->
<script lang="ts">
  import { copy } from "#lib/copy.ts";
  import { fullTitle, ogImage, pageUrl, siteJsonLd } from "#lib/site.ts";

  const {
    path,
    title,
    description,
    jsonLd = false,
  }: {
    /** The page's path without its leading slash; empty for the landing page. */
    path: string;
    title: string;
    description: string;
    /** Whether to describe the app to search engines, which only the landing page does. */
    jsonLd?: boolean;
  } = $props();

  const url = $derived(pageUrl(path));
  const shownTitle = $derived(fullTitle(title));
  // the closing tag is split so it cannot end this component's script
  const jsonLdTag = `<script type="application/ld+json">${JSON.stringify(siteJsonLd)}</${"script"}>`;
</script>

<svelte:head>
  <title>{shownTitle}</title>
  <meta name="description" content={description}>
  <link rel="canonical" href={url}>
  <meta property="og:type" content="website">
  <meta property="og:url" content={url}>
  <meta property="og:site_name" content={copy.appName}>
  <meta property="og:title" content={shownTitle}>
  <meta property="og:description" content={description}>
  <meta property="og:image" content={ogImage.url}>
  <meta property="og:image:width" content={String(ogImage.width)}>
  <meta property="og:image:height" content={String(ogImage.height)}>
  <meta property="og:image:alt" content={ogImage.alt}>
  <meta property="og:locale" content="en_US">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:title" content={shownTitle}>
  <meta name="twitter:description" content={description}>
  <meta name="twitter:image" content={ogImage.url}>
  <meta name="twitter:image:alt" content={ogImage.alt}>
  {#if jsonLd}
    <!-- biome-ignore lint/nursery/noSvelteAtHtmlTags: the JSON is built from constants in site.ts -->
    {@html jsonLdTag}
  {/if}
</svelte:head>
