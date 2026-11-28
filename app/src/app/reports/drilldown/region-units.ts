/** Largest first ("desc") or smallest first ("asc") by a variable. */
export type UnitOrder = "desc" | "asc";

/**
 * A variable order in Search's own words, so a link to Search opens its list in the order the
 * Reports draw the units. Units that do not report the variable come last either way.
 */
export function unitOrderParam(variable: string, order: UnitOrder): string {
  return order === "desc" ? `${variable}.desc.nullslast` : `${variable}.asc`;
}
