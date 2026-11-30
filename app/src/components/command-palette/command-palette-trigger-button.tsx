"use client";
import { useState } from "react";
import { ArrowBigUp, Command, Menu } from "lucide-react";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";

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
  // The one menu (owner 2026-11-29 14:38-17:06): the command palette, which adapts to the screen
  // (on a phone it also holds the navigation), opened from the same ☰ at the top right on every
  // size. The old footer button taught its shortcut; here the ☰ shows it small beneath it on a
  // wide screen, written as this computer writes it, and the menu itself stays free of it.
  return (
    <Button
      title="Menu"
      aria-label="Menu"
      aria-keyshortcuts="Meta+Shift+K Control+Shift+K"
      variant="ghost"
      type="button"
      className={cn("flex h-auto flex-col items-center gap-0 px-1 py-0 hover:bg-white/10", className)}
      onClick={showCommandPalette}
      data-menu-button=""
    >
      <Menu className="h-7 w-7" strokeWidth={2.75} />
      <ShortcutHint className="hidden font-sans text-[10px] leading-none tracking-wide text-gray-300 lg:block" />
    </Button>
  );
}

/**
 * The palette's keys as this computer writes them: ⌘⇧K on a Mac, Ctrl⇧K on Windows and Linux
 * (both open it everywhere, command-palette.tsx). The platform is known only in the browser, so the
 * hint appears once the page has loaded there; the server's page shows none rather than a guess.
 */
export function shortcutLabel(platform: string): string {
  return /Mac|iPhone|iPad/i.test(platform) ? "⌘⇧K" : "Ctrl⇧K";
}

function ShortcutHint({ className }: { className?: string }) {
  const [label, setLabel] = useState<string | null>(null);
  useGuardedEffect(
    () => {
      setLabel(shortcutLabel(navigator.platform || navigator.userAgent));
    },
    [],
    "ShortcutHint:platform"
  );
  if (!label) return null;
  return (
    <kbd className={className} data-menu-shortcut="">
      {label}
    </kbd>
  );
}
