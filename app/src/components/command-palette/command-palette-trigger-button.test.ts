import { shortcutLabel } from "./command-palette-trigger-button";

// p9xte6, owner 2026-11-29 17:06: the menu's keys are written as the computer writes them.
describe("shortcutLabel", () => {
  it("writes the Mac's keys on a Mac and Ctrl elsewhere", () => {
    expect([shortcutLabel("MacIntel"), shortcutLabel("iPad"), shortcutLabel("Win32"), shortcutLabel("Linux x86_64")]).toEqual([
      "⌘⇧K",
      "⌘⇧K",
      "Ctrl⇧K",
      "Ctrl⇧K",
    ]);
  });
});
