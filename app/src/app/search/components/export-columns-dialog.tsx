"use client";

import { useState } from "react";
import { atomWithStorage } from "jotai/utils";
import { useAtom } from "jotai";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  EXPORT_COLUMN_GROUPS,
  columnsOfGroups,
  type ExportColumnCodes,
  type ExportColumnGroupKey,
} from "@/app/search/export/export-columns";

/**
 * The column groups last chosen in Customize columns (afs5jm), kept in this browser's local
 * storage so the dialog starts from them next time. Every group until a choice is made.
 */
export const customExportGroupsAtom = atomWithStorage<ExportColumnGroupKey[]>(
  "searchExportCustomGroups",
  EXPORT_COLUMN_GROUPS.map((group) => group.key)
);

/**
 * Which columns the search's Download gives (afs5jm): a preset's key (export-columns.ts
 * EXPORT_PRESETS; "all" is every column, the default) or "custom", the groups of
 * customExportGroupsAtom. Kept in this browser's local storage, so the next download starts from it.
 */
export const exportColumnChoiceAtom = atomWithStorage<string>("searchExportColumnChoice", "all");

/**
 * Customize columns (afs5jm): the export's column groups, each with its columns named, All and None
 * at the top, starting from the last choice. The file keeps the export's order whatever is ticked.
 */
export function ExportColumnsDialog({
  open,
  onOpenChange,
  codes,
  onApply,
}: {
  readonly open: boolean;
  readonly onOpenChange: (open: boolean) => void;
  readonly codes: ExportColumnCodes;
  /** The groups are chosen: the Download menu downloads their columns, in the format picked there. */
  readonly onApply: () => void;
}) {
  const [savedGroups, setSavedGroups] = useAtom(customExportGroupsAtom);
  // The groups ticked while the dialog is open; each opening starts from the last choice (savedGroups).
  const [groups, setGroups] = useState<Set<ExportColumnGroupKey>>(new Set(savedGroups));
  const [shownOpen, setShownOpen] = useState(false);
  if (open !== shownOpen) {
    setShownOpen(open);
    if (open) setGroups(new Set(savedGroups));
  }

  const toggle = (key: ExportColumnGroupKey, on: boolean) =>
    setGroups((current) => {
      const next = new Set(current);
      if (on) next.add(key);
      else next.delete(key);
      return next;
    });
  const apply = () => {
    setSavedGroups(EXPORT_COLUMN_GROUPS.map((group) => group.key).filter((key) => groups.has(key)));
    onApply();
    onOpenChange(false);
  };
  const empty = columnsOfGroups(groups, codes).length === 0;

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-lg" data-export-columns-dialog="">
        <DialogHeader>
          <DialogTitle>Customize columns</DialogTitle>
          <DialogDescription>
            Choose the columns to download, then CSV or Excel in the Download menu. The file keeps
            the usual column order.
          </DialogDescription>
        </DialogHeader>
        <div className="flex gap-2 text-xs">
          <Button
            variant="outline"
            size="sm"
            data-export-columns-all=""
            onClick={() => setGroups(new Set(EXPORT_COLUMN_GROUPS.map((group) => group.key)))}
          >
            All
          </Button>
          <Button variant="outline" size="sm" data-export-columns-none="" onClick={() => setGroups(new Set())}>
            None
          </Button>
        </div>
        <ul className="max-h-96 space-y-2 overflow-y-auto">
          {EXPORT_COLUMN_GROUPS.map((group) => {
            const columns = group.columns(codes);
            if (columns.length === 0) return null;
            return (
              <li key={group.key}>
                <label className="flex items-start gap-2 text-sm">
                  <Checkbox
                    data-export-column-group={group.key}
                    checked={groups.has(group.key)}
                    onCheckedChange={(checked) => toggle(group.key, checked === true)}
                    className="mt-0.5"
                  />
                  <span>
                    <span className="font-medium">{group.label}</span>
                    <span className="block text-xs text-zinc-500">{columns.join(", ")}</span>
                  </span>
                </label>
              </li>
            );
          })}
        </ul>
        {groups.has("identifiers") || (
          <p className="text-xs text-amber-700" data-export-columns-no-identifiers="">
            Without the identifiers, the file cannot be matched back to its units.
          </p>
        )}
        <DialogFooter className="gap-2">
          <Button variant="outline" onClick={() => onOpenChange(false)}>
            Cancel
          </Button>
          <Button disabled={empty} onClick={apply} data-export-columns-apply="">
            Use these columns
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
