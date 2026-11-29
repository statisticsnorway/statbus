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
  // The one menu (owner 2026-11-29 14:38-17:03): the command palette, which adapts to the screen
  // (on a phone it also holds the navigation), opened from the same ☰ at the top right on every
  // size. The old footer button taught its shortcut; here the ☰ shows it small beneath it on a
  // wide screen, and the palette itself repeats it, so a click teaches the keys.
  return (
    <Button
      title="Menu (⌘ ⇧ K, or Ctrl ⇧ K)"
      aria-label="Menu"
      aria-keyshortcuts="Meta+Shift+K Control+Shift+K"
      variant="ghost"
      type="button"
      className={cn("flex h-auto flex-col items-center gap-0 px-1 py-0 hover:bg-white/10", className)}
      onClick={showCommandPalette}
      data-menu-button=""
    >
      <Menu className="h-7 w-7" strokeWidth={2.75} />
      <kbd className="hidden font-sans text-[10px] leading-none tracking-wide text-gray-300 lg:block" data-menu-shortcut="">
        {shortcutLabel()}
      </kbd>
    </Button>
  );
}

/**
 * The palette's keys as this computer writes them: ⌘⇧K on a Mac, Ctrl⇧K elsewhere (both work
 * everywhere, command-palette.tsx). Read once in the browser; the server writes the Mac form.
 */
export function shortcutLabel(): string {
  const isMac = typeof navigator === "undefined" || /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);
  return isMac ? "⌘⇧K" : "Ctrl⇧K";
}
