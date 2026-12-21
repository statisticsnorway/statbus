"use client";
import { useCallback, useState } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { getBrowserRestClient } from "@/context/RestClientStore";
import { useAtomValue } from "jotai";
import { importDownloadContextAtom } from "@/atoms/import-download-context";
import { suggestAnalyseAgain } from "@/lib/import-job-analyse-again";

/**
 * In an import cell refused by its identifier rule, for an admin: exempts that one value
 * (public.external_ident_exemption) with a reason asked here. The database refuses a value that
 * passes or is already exempt (admin.external_ident_exemption_add_guard). Once exempt, the job
 * shown is analysed again to take it (tvnn99): the cell offers Analyse again, which opens the command
 * palette on it (suggestAnalyseAgain), when the job may be (ImportDownloadContext.canAnalyseAgain).
 * A job past review runs its rows again as a clone with its upload.
 *
 * Whether the value is exempt is read from public.external_ident_exemption each time the cell's
 * error opens, and again after an insert, so the cell shows the same state however the value was
 * exempted (here, on the type's exemptions page, or before a reload).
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
  const [exempt, setExempt] = useState<boolean | null>(null);
  const importJob = useAtomValue(importDownloadContextAtom);

  const readExempt = useCallback(async () => {
    const client = await getBrowserRestClient();
    const { data, error } = await client
      .from("external_ident_exemption")
      .select("ident")
      .eq("type_id", typeId)
      .eq("ident", value)
      .limit(1);
    if (error) {
      setError(error.message);
      return;
    }
    setExempt(data.length > 0);
  }, [typeId, value]);

  useGuardedEffect(
    () => {
      void readExempt();
    },
    [readExempt],
    "ExemptValueAction:readExempt"
  );

  if (exempt === null) {
    return error ? (
      <p role="alert" className="text-red-700">
        {error}
      </p>
    ) : null;
  }
  if (exempt) {
    if (importJob?.canAnalyseAgain) {
      return (
        <div className="grid gap-2" role="status" data-testid="exempted">
          <p className="text-green-800">
            {value} is exempt. Run the Import Analysis again to clear the error.
          </p>
          <Button
            type="button"
            size="sm"
            variant="outline"
            className="h-7 justify-self-start bg-white"
            onClick={suggestAnalyseAgain}
          >
            Analyse again…
          </Button>
        </div>
      );
    }
    return (
      <p className="text-green-800" role="status" data-testid="exempted">
        {value} is exempt. Clone the job with its upload to import the row.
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
  const addExemption = async (event: React.FormEvent) => {
    event.preventDefault();
    const client = await getBrowserRestClient();
    const { error } = await client
      .from("external_ident_exemption")
      .insert({ type_id: typeId, ident: value, reason: reason.trim() });
    if (error) {
      setError(error.message);
      return;
    }
    await readExempt();
  };
  return (
    <form
      onSubmit={addExemption}
      className="grid gap-1"
      data-testid="exempt-value"
    >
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
