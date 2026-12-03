"use client";
import { useState } from "react";
import { Button } from "@/components/ui/button";
import { Settings2 } from "lucide-react";
import { useTableColumnsManager as useTableColumns } from "@/atoms/search";
import { ColumnSelector } from "./column-selector";
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover";

/**
 * Column settings (owner 2026-11-27): an icon in the table's own header, in the cell above the
 * rows' "⋯" menus, beside what it changes. It belongs to the list's table, so the map view, which
 * has no table, has none.
 *
 * The box stays open while columns are toggled, so several can be changed in one visit; it closes on
 * Esc, a click outside or Done. It sits in the header row, which therefore keeps one identity while
 * the visible columns change (statistical-unit-table-header.tsx).
 */
export const ColumnSelectorButton = () => {
  const { columns, toggleColumn, profiles, setProfile } = useTableColumns();
  const [open, setOpen] = useState(false);
  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger asChild>
        <Button
          variant="ghost"
          size="icon"
          className="h-8 w-8"
          title="Column settings"
          aria-label="Column settings"
          data-column-settings=""
        >
          <Settings2 className="h-4 w-4" />
        </Button>
      </PopoverTrigger>
      <PopoverContent align="end" className="w-[300px] p-0" data-column-settings-box="">
        <ColumnSelector
          columns={columns}
          onToggleColumn={toggleColumn}
          profiles={profiles}
          setProfile={setProfile}
        />
        <div className="flex justify-end border-t p-1">
          <Button variant="ghost" size="sm" onClick={() => setOpen(false)}>
            Done
          </Button>
        </div>
      </PopoverContent>
    </Popover>
  );
};
