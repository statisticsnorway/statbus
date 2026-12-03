/**
 * An identifier type as a person sees it, in the search filter and on a unit's
 * Identification tab: its name, then its
 * code in small grey text. The code is the one the import column, the URL and
 * the applied filter badge use (e.g. "tax_ident"), so a person can tell which
 * identifier type they are choosing and typing into.
 */
export function IdentTypeName({
  name,
  code,
}: {
  readonly name: string | null;
  readonly code: string | null;
}) {
  return (
    <span data-ident-code={code ?? undefined}>
      {name}
      {code && (
        <span className="ml-1 text-xs font-normal text-gray-500">{code}</span>
      )}
    </span>
  );
}

/** The same as plain text, for places that take only text, such as a placeholder. */
export function identTypeNameText(name: string | null, code: string | null) {
  return code ? `${name} (${code})` : `${name}`;
}
