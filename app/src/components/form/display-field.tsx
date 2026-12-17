import { Label } from "@/components/ui/label";
import { Input } from "@/components/ui/input";
import React from "react";
import { IdentTypeName } from "@/components/ident-type-name";

export function DisplayFormField({
  label,
  name,
  value,
  identCode,
  note,
}: {
  readonly label: string;
  readonly name: string;
  readonly value?: string | number | null;
  /** An identifier's code: the label shows as the search filter shows it (name, then code). */
  readonly identCode?: string | null;
  /** A line under the value, such as which codes are stored as no region (5necw2). */
  readonly note?: string | null;
}) {
  return (
    <div>
      <Label className="flex flex-col space-y-2">
        {identCode ? (
          <IdentTypeName name={label} code={identCode} />
        ) : (
          <span className="text-xs uppercase text-gray-600">{label}</span>
        )}
        <Input
          type="text"
          readOnly
          name={name}
          value={value ?? ""}
          className="read-only:opacity-80 read-only:focus:outline-none read-only:focus:ring-0 read-only:focus:shadow-none read-only:focus:border-zinc-200 bg-white"
        />
      </Label>
      {note && (
        <p className="mt-2 text-xs text-gray-500" data-display-note={name}>
          {note}
        </p>
      )}
    </div>
  );
}
