<!-- @component
What the landing page says without script: the app is all script, so this is what a visitor
without it, or a crawler, reads.
-->
<script lang="ts">
  import { copy } from "#lib/copy.ts";
  import { siteDescription } from "#lib/site.ts";
  import BetaSteps from "./beta-steps.svelte";
</script>

<noscript>
  <main class="prose mx-auto px-6 pt-10 pb-20">
    <h1>{copy.appName}</h1>
    <p>{siteDescription}</p>
    <p>{copy.noScript}</p>
    <p>
      <a href="/privacy">{copy.privacy}</a> ·
      <a href="/terms">{copy.terms}</a> ·
      <a href="/contact">{copy.contact}</a> ·
      <a href="/#beta">{copy.joinBeta}</a>
    </p>
    <section id="beta">
      <h2>{copy.betaTitle}</h2>
      <p>{copy.betaIntro}</p>
      <BetaSteps />
      <p>{copy.betaAnywhere}</p>
    </section>
  </main>
</noscript>
