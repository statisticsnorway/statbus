/**
 * A country's flag image (p9xte6, owner 2026-11-29 14:16): one SVG per code of the country table
 * in public/flags, 4:3, from flag-icons (MIT, public/flags/LICENSE-flag-icons.txt), so every
 * system draws the same flag (emoji flags fall back to two letters on Windows). KK, the code the
 * country table made up for the Turkish Republic of Northern Cyprus (Kuzey Kıbrıs Türk
 * Cumhuriyeti, dbseed/country/country_codes.csv) for an installation there, is not in that set and
 * is drawn by hand in public/flags/kk.svg. Null without a two-letter code.
 */
export function flagImage(iso2: string | null | undefined): string | null {
  if (!iso2 || !/^[A-Za-z]{2}$/.test(iso2)) return null;
  return `/flags/${iso2.toLowerCase()}.svg`;
}
