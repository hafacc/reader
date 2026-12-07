<!-- @component
The two steps to join the Android beta, as a numbered list.
-->
<script lang="ts">
  import { betaGroupUrl, playTestingUrl } from "#lib/config.ts";
  import { copy } from "#lib/copy.ts";
</script>

<ol class="flex list-decimal flex-col gap-3 pl-5">
  <li>
    {copy.betaGroupBefore}
    <a
      class="text-accent underline"
      href={betaGroupUrl}
      target="_blank"
      rel="noopener noreferrer"
      >{copy.betaGroupLink}</a
    >
    {copy.betaGroupAfter}
  </li>
  <li>
    {copy.betaTestBefore}
    <a
      class="text-accent underline"
      href={playTestingUrl}
      target="_blank"
      rel="noopener noreferrer"
      >{copy.betaTestLink}</a
    >
    {copy.betaTestAfter}
  </li>
</ol>
