"use client";

/**
 * The confirmation before Upgrade Now (tbs0cr). An upgrade stops the worker, so any recalculation
 * or import it is running starts over afterwards. When the worker is busy the dialog names that
 * work and since when, and Proceed waits for an explicit tick; when it is idle the dialog is the
 * plain confirmation. The work is read when the dialog opens (public.worker_task), so it is what
 * runs at the moment of the decision. Nothing is refused and nothing waits: cancel and press
 * Upgrade Now again later to let the work finish first.
 */
import { useState } from "react";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import { Checkbox } from "@/components/ui/checkbox";
import { getBrowserRestClient } from "@/context/RestClientStore";
import {
  interruptedWork,
  startedAtText,
  UNFINISHED_TASK_STATES,
  USER_WORK_QUEUES,
  type InterruptedWork,
  type RunningWorkerTask,
} from "./interrupted-work";

/** The work the worker is doing now, or null when idle or when it cannot be read: a failed read
 *  must not block an upgrade, which is often the repair, nor a reset (pprqev), which stops the work
 *  itself. */
export async function readInterruptedWork(): Promise<InterruptedWork | null> {
  const client = await getBrowserRestClient();
  const { data, error } = await client
    .from("worker_task")
    .select("id,command,queue,state,process_start_at,created_at")
    .eq("depth", 0)
    .in("state", [...UNFINISHED_TASK_STATES])
    .in("queue", [...USER_WORK_QUEUES]);
  if (error || !data) return null;
  return interruptedWork(data as RunningWorkerTask[]);
}

export function UpgradeNowConfirm({
  trigger,
  displayName,
  hasMigrations,
  superseded,
  onProceed,
}: {
  trigger: React.ReactNode;
  displayName: string;
  hasMigrations: boolean;
  superseded: boolean;
  onProceed: () => void;
}) {
  // undefined while the worker's state is being read, so Proceed cannot run before it is known.
  const [work, setWork] = useState<InterruptedWork | null | undefined>(
    undefined
  );
  const [interruptAccepted, setInterruptAccepted] = useState(false);

  const onOpenChange = (open: boolean) => {
    setInterruptAccepted(false);
    if (!open) return;
    setWork(undefined);
    void readInterruptedWork().then(setWork);
  };

  return (
    <AlertDialog onOpenChange={onOpenChange}>
      <AlertDialogTrigger asChild>{trigger}</AlertDialogTrigger>
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>Confirm Upgrade</AlertDialogTitle>
          <AlertDialogDescription>
            {superseded && <>A newer version is available and recommended. </>}
            This will schedule an immediate upgrade to {displayName}.
            {hasMigrations && " This version includes database migrations."}
            <br />
            The system will briefly go into maintenance mode during the upgrade.
          </AlertDialogDescription>
        </AlertDialogHeader>
        {work && (
          <div
            className="rounded border border-amber-300 bg-amber-50 p-3 text-sm"
            data-upgrade-interrupts=""
          >
            <p>
              The worker is {work.description}, started{" "}
              {startedAtText(work.startedAt)}. Upgrading now interrupts it, and
              the work starts over after the upgrade.
            </p>
            <label className="mt-2 flex items-center gap-2 font-medium">
              <Checkbox
                checked={interruptAccepted}
                onCheckedChange={(checked) =>
                  setInterruptAccepted(checked === true)
                }
              />
              Upgrade anyway, the work restarts afterwards
            </label>
          </div>
        )}
        <AlertDialogFooter>
          <AlertDialogCancel>Cancel</AlertDialogCancel>
          <AlertDialogAction
            onClick={onProceed}
            disabled={
              work === undefined || (work !== null && !interruptAccepted)
            }
          >
            Proceed
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
