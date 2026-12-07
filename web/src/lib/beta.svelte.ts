/** The URL hash that opens the Android beta steps, as hafa.cc links them. */
export const BETA_HASH = "#beta";

/** Whether the Android beta steps are showing. */
export const beta = $state({ open: false });

/** Show the Android beta steps. */
export function openBeta(): void {
  beta.open = true;
}
