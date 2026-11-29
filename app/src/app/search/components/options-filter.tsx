import { Button } from "@/components/ui/button";
import { Check, PlusCircle, X } from "lucide-react";
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover";
import {
  Command,
  CommandEmpty,
  CommandGroup,
  CommandInput,
  CommandItem,
  CommandList,
} from "@/components/ui/command";
import * as React from "react";
import { Separator } from "@/components/ui/separator";
import { Badge } from "@/components/ui/badge";
import { cn } from "@/lib/utils";
import { SearchFilterOption } from "../search";

interface ITableFilterProps {
  title: string;
  options: SearchFilterOption[];
  selectedValues: (string | null)[];
  onToggle: (option: SearchFilterOption) => void;
  onReset: () => void;
  className?: string;
}

export function OptionsFilter({
  title,
  options,
  selectedValues,
  onToggle,
  onReset,
  className,
}: ITableFilterProps) {
  if (options.length === 0) {
    return null;
  }

  return (
    <Popover>
      <PopoverTrigger asChild>
        <Button
          variant="outline"
          className={cn("h-auto min-h-9 space-x-2 border-dashed", className)}
          data-filter-active={selectedValues.length ? "" : undefined}
        >
          <PlusCircle className="mr-2 h-4 w-4" />
          {title}
          {selectedValues.length ? (
            <>
              <Separator orientation="vertical" className="h-1/2" />
              {options
                .filter((option) => selectedValues.includes(option.value))
                .map((option) => (
                  <Badge
                    variant="secondary"
                    key={option.value}
                    title={option.humanReadableValue ?? option.value ?? ""}
                    className={cn(
                      // The whole value shows (owner 2026-11-29 08:36): a long name wraps inside
                      // its badge rather than being cut, so the filter itself says what it holds.
                      "rounded-sm px-2 py-0.5 text-left font-normal whitespace-normal",
                      option.className
                    )}
                  >
                    {option.icon && <span className="mr-1">{option.icon}</span>}
                    {option.humanReadableValue ?? option.value}
                    {/* Each tag carries the ✕ that lifts its own value (owner 2026-11-29 09:01,
                        attached to the tag 09:24), so what it removes is plain; with several
                        values each goes on its own. A span, as a button cannot hold a button;
                        it keeps the click from opening the popover. */}
                    <span
                      role="button"
                      tabIndex={0}
                      className="-mr-1 ml-1 inline-flex shrink-0 rounded-sm p-0.5 opacity-70 hover:bg-black/10 hover:opacity-100"
                      title={`Remove ${option.humanReadableValue ?? option.value ?? ""}`}
                      aria-label={`Remove ${title} ${option.humanReadableValue ?? option.value ?? ""}`}
                      onPointerDown={(e) => e.stopPropagation()}
                      onClick={(e) => {
                        e.stopPropagation();
                        e.preventDefault();
                        onToggle(option);
                      }}
                      onKeyDown={(e) => {
                        if (e.key === "Enter" || e.key === " ") {
                          e.stopPropagation();
                          e.preventDefault();
                          onToggle(option);
                        }
                      }}
                      data-filter-clear=""
                    >
                      <X className="h-3.5 w-3.5" />
                    </span>
                  </Badge>
                ))}
            </>
          ) : null}
        </Button>
      </PopoverTrigger>
      <PopoverContent
        className="w-auto max-w-[350px] p-0 md:max-w-[500px]"
        align="start"
      >
        <Command>
          <CommandInput placeholder={title} />
          <CommandList>
            <CommandEmpty>No results found.</CommandEmpty>
            <CommandGroup>
              {options.map((option) => (
                <CommandItem
                  key={`${option.value}_${option.label}`}
                  value={option.label}
                  onSelect={() => onToggle(option)}
                  className="space-x-2"
                >
                  {selectedValues.includes(option.value) ? (
                    <Check size={14} />
                  ) : null}
                  {option.icon}
                  <span>{option.label}</span>
                  {option.info}
                </CommandItem>
              ))}
            </CommandGroup>
          </CommandList>
        </Command>
        {selectedValues.length ? (
          <div className="w-full p-2">
            <Button onClick={onReset} variant="outline" className="w-full">
              Clear
            </Button>
          </div>
        ) : null}
      </PopoverContent>
    </Popover>
  );
}
