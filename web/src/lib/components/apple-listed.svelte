<!-- @component Says the account is deleted while Apple still lists the app, and where to remove it. -->
<script lang="ts">
  import { appleAccountUrl } from "#lib/config.ts";
  import { copy } from "#lib/copy.ts";
</script>

{copy.appleListed}
<a
  class="underline"
  href={appleAccountUrl}
  target="_blank"
  rel="noopener noreferrer"
  >{copy.appleListedLink}</a
>
{copy.appleListedSteps}
