"use client";
import { ArrowBigUp, Command, Menu } from "lucide-react";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";

function showCommandPalette() {
  document.dispatchEvent(new CustomEvent("toggle-command-palette"));
}

export function CommandPaletteTriggerButton({
  className,
}: {
  readonly className?: string;
}) {
  return (
    <Button
      title="Open command palette"
      variant="outline"
      size="sm"
      type="button"
      className={cn("space-x-1 font-normal", className)}
      onClick={showCommandPalette}
    >
      <span>Command Palette</span>
      <span>(</span>
      <Command size={14} />
      <span>+</span>
      <ArrowBigUp size={18} />
      <span>+</span>
      <span>K</span>
      <span>)</span>
    </Button>
  );
}

export function CommandPaletteTriggerMobileMenuButton({
  className,
}: {
  readonly className?: string;
}) {
  // The one menu (owner 2026-11-29 14:38-14:42): the command palette, which adapts to the screen
  // (on a phone it also holds the navigation), opened from the same ☰ at the top right on every
  // size, so its place says it is the menu; ⌘⇧K opens it too.
  return (
    <Button
      title="Menu (⌘ ⇧ K)"
      aria-label="Menu"
      variant="ghost"
      type="button"
      className={cn("h-auto px-0 py-0 hover:bg-white/10", className)}
      onClick={showCommandPalette}
      data-menu-button=""
    >
      <Menu className="h-7 w-7" strokeWidth={2.75} />
    </Button>
  );
}
