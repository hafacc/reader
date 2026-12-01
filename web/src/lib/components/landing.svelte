<!-- @component
What the landing page says without script: the app is all script, so this is what a visitor
without it, or a crawler, reads.
-->
<script lang="ts">
  import { copy } from "#lib/copy.ts";
  import { siteDescription } from "#lib/site.ts";
</script>

<noscript>
  <main class="prose mx-auto px-6 pt-10 pb-20">
    <h1>{copy.appName}</h1>
    <p>{siteDescription}</p>
    <p>{copy.noScript}</p>
    <p>
      <a href="/privacy">{copy.privacy}</a> ·
      <a href="/terms">{copy.terms}</a> ·
      <a href="/contact">{copy.contact}</a>
    </p>
  </main>
</noscript>
