"use client";

import { useState } from "react";
import { Button } from "@/components/ui/button";
import { Trash2, Undo2 } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { getBrowserRestClient } from "@/context/RestClientStore";
import { Tables } from "@/lib/database.types";

/** A table holding rows that refer to a user, and how many (public.user_traces). */
export type UserTrace = { trace_table: string; trace_rows: number };

/**
 * The traces as the dialog reads them: "import_job (3)". Table names are shown as the database
 * names them, so an admin sees exactly what refers to the user.
 */
export const describeTraces = (traces: readonly UserTrace[]): string =>
  traces.map((t) => `${t.trace_table} (${t.trace_rows})`).join(", ");

/**
 * Delete / Deactivate / Restore for one user row (STATBUS-309, 5vkk2h).
 *
 * Delete removes the account for good when the user left no traces (public.user_delete); a user
 * who left traces cannot be deleted, so the dialog names what refers to them and offers Deactivate
 * (public.user_deactivate), which ends their access and keeps the account the rows point to. A
 * deactivated user can be restored (public.user_restore), and deleted too if they left no traces.
 *
 * The rules are NOT here. The functions are SECURITY INVOKER, so RLS decides who may act and
 * database triggers decide which transitions are legal. This component asks for confirmation by
 * name and shows what the database said. Errors are surfaced VERBATIM: the trigger messages are
 * written for the person reading them, and each carries a HINT naming the way forward.
 */
export function UserDeleteAction({
  user,
  onChanged,
}: {
  readonly user: Tables<"user">;
  readonly onChanged: () => void;
}) {
  const [confirming, setConfirming] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // The user's traces, read when the dialog opens; null until read.
  const [traces, setTraces] = useState<UserTrace[] | null>(null);

  const isDeactivated = user.deleted_at !== null;
  const label = user.display_name ?? user.email ?? `user ${user.id}`;
  const hasTraces = traces !== null && traces.length > 0;

  const open = async () => {
    setError(null);
    setTraces(null);
    setConfirming(true);
    if (user.id === null) return;
    const client = await getBrowserRestClient();
    const { data, error: rpcError } = await client.rpc("user_traces", {
      p_user_id: user.id,
    });
    if (rpcError) {
      setError(
        rpcError.hint
          ? `${rpcError.message} — ${rpcError.hint}`
          : rpcError.message
      );
      return;
    }
    setTraces((data ?? []) as UserTrace[]);
  };

  const run = async (
    action: "user_delete" | "user_deactivate" | "user_restore"
  ) => {
    if (user.id === null) return;
    setBusy(true);
    setError(null);
    try {
      const client = await getBrowserRestClient();
      const { data, error: rpcError } = await client.rpc(action, {
        p_user_id: user.id,
      });
      if (rpcError) {
        // Verbatim, hint included when PostgREST supplies one.
        setError(
          rpcError.hint
            ? `${rpcError.message} — ${rpcError.hint}`
            : rpcError.message
        );
        return;
      }
      // A delete the database refused because the user left traces (written since the dialog
      // opened) changes nothing: show those traces and offer Deactivate instead.
      const rows = (data ?? []) as Array<
        { outcome?: string } & Partial<UserTrace>
      >;
      if (
        action === "user_delete" &&
        rows.some((r) => r.outcome === "has_traces")
      ) {
        setTraces(
          rows.map((r) => ({
            trace_table: r.trace_table ?? "",
            trace_rows: r.trace_rows ?? 0,
          }))
        );
        return;
      }
      setConfirming(false);
      onChanged();
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <>
      {isDeactivated && (
        <Badge variant="secondary" className="mr-2 align-middle">
          Deactivated
        </Badge>
      )}
      <Button
        variant="ghost"
        className="inline-block"
        title={isDeactivated ? `Restore or delete ${label}` : `Delete ${label}`}
        onClick={() => void open()}
      >
        {isDeactivated ? (
          <Undo2 className="w-4 h-4" />
        ) : (
          <Trash2 className="w-4 h-4" />
        )}
      </Button>

      <AlertDialog open={confirming} onOpenChange={setConfirming}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>
              {isDeactivated
                ? "Restore or delete this user?"
                : "Delete this user?"}
            </AlertDialogTitle>
            <AlertDialogDescription asChild>
              <div className="space-y-2" data-user-delete-dialog="">
                {traces === null && !error && (
                  <p>Checking what this user left in the register…</p>
                )}
                {traces !== null && !hasTraces && (
                  <p>
                    <strong>{label}</strong> left nothing in the register.
                    Deleting removes the account for good, with its sessions and
                    api keys.
                    {isDeactivated && " Restoring lets them sign in again."}
                  </p>
                )}
                {hasTraces && (
                  <>
                    <p data-user-traces="">
                      <strong>{label}</strong> cannot be deleted, because rows
                      in the register refer to them: {describeTraces(traces)}.
                    </p>
                    <p>
                      {isDeactivated
                        ? "They are deactivated: they cannot sign in, and the rows keep naming them. Restoring lets them sign in again."
                        : "Deactivating ends their access: they can no longer sign in, their sessions end at once, and the rows keep naming them. A deactivated user can be restored."}
                    </p>
                  </>
                )}
              </div>
            </AlertDialogDescription>
          </AlertDialogHeader>

          {error && (
            <p className="text-sm text-red-600 whitespace-pre-wrap">{error}</p>
          )}

          <AlertDialogFooter>
            <AlertDialogCancel disabled={busy}>Cancel</AlertDialogCancel>
            {isDeactivated && (
              <Button
                variant="outline"
                disabled={busy || traces === null}
                onClick={() => void run("user_restore")}
              >
                Restore
              </Button>
            )}
            {traces !== null && !hasTraces && (
              <AlertDialogAction
                disabled={busy}
                onClick={(e) => {
                  // Keep the dialog open so a refusal is readable; it closes on success.
                  e.preventDefault();
                  void run("user_delete");
                }}
              >
                {busy ? "Working…" : "Delete"}
              </AlertDialogAction>
            )}
            {hasTraces && !isDeactivated && (
              <AlertDialogAction
                disabled={busy}
                onClick={(e) => {
                  e.preventDefault();
                  void run("user_deactivate");
                }}
              >
                {busy ? "Working…" : "Deactivate"}
              </AlertDialogAction>
            )}
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}
