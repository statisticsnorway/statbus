/**
 * The line a change of an identifier adds to the unit's notes, before its note: defined by
 * public.identifier_change_text, shown here on the unit's page while the person writes the note.
 */
export function identifierChangeText(code: string, oldValue: string | null, newValue: string | null): string {
  if (!oldValue) return `${code} ${newValue} added`;
  if (!newValue) return `${code} ${oldValue} removed`;
  return `${code} ${oldValue} → ${newValue}`;
}
