"use client";
import { useState } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { getBrowserRestClient } from "@/context/RestClientStore";

/**
 * In an import cell refused by its identifier rule, for an admin: exempts that one value
 * (public.external_ident_exemption) with a reason asked here. The database refuses a value that
 * passes or is already exempt (admin.external_ident_exemption_add_guard). The row itself is
 * imported by running the job again, e.g. a clone with its uploaded rows.
 */
export function ExemptValueAction({
  typeId,
  value,
}: {
  readonly typeId: number;
  readonly value: string;
}) {
  const [asking, setAsking] = useState(false);
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [done, setDone] = useState(false);

  if (done) {
    return (
      <p className="text-green-800" role="status" data-testid="exempted">
        {value} is exempt. Import the row again to store it.
      </p>
    );
  }
  if (!asking) {
    return (
      <Button
        type="button"
        size="sm"
        variant="outline"
        className="h-7 bg-white"
        onClick={() => setAsking(true)}
      >
        Exempt this value
      </Button>
    );
  }
  const exempt = async (event: React.FormEvent) => {
    event.preventDefault();
    const client = await getBrowserRestClient();
    const { error } = await client
      .from("external_ident_exemption")
      .insert({ type_id: typeId, ident: value, reason: reason.trim() });
    if (error) {
      setError(error.message);
      return;
    }
    setDone(true);
  };
  return (
    <form onSubmit={exempt} className="grid gap-1" data-testid="exempt-value">
      <Input
        aria-label="Reason for the exemption"
        placeholder="Reason, e.g. confirmed with the register"
        className="h-8 bg-white text-gray-900"
        value={reason}
        onChange={(event) => setReason(event.target.value)}
        required
        autoFocus
      />
      <div className="flex gap-2">
        <Button type="submit" size="sm" className="h-7">
          Exempt {value}
        </Button>
        <Button
          type="button"
          size="sm"
          variant="outline"
          className="h-7 bg-white"
          onClick={() => setAsking(false)}
        >
          Cancel
        </Button>
      </div>
      {error && (
        <p role="alert" className="text-red-700">
          {error}
        </p>
      )}
    </form>
  );
}
