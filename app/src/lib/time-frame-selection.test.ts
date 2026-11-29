import { atom, createStore } from "jotai";
import { RESET } from "jotai/utils";
import { createTabTimeFrameAtoms, TIME_FRAME_IDENT_KEY } from "./time-frame-selection";
import type { TimeFrame } from "./time-frame";

class MemoryStorage implements Storage {
  private items = new Map<string, string>();
  get length() { return this.items.size; }
  clear() { this.items.clear(); }
  getItem(key: string) { return this.items.get(key) ?? null; }
  key(i: number) { return [...this.items.keys()][i] ?? null; }
  removeItem(key: string) { this.items.delete(key); }
  setItem(key: string, value: string) { this.items.set(key, String(value)); }
}

const frame = (ident: string, valid_on: string, kind: TimeFrame["kind"] = "fixed") =>
  ({ ident, valid_on, kind, name: ident }) as unknown as TimeFrame;

/** One browser tab: its own jotai store, its own sessionStorage and its own list of frames. */
function openTab(frames: TimeFrame[], storage = new MemoryStorage()) {
  const timeFramesAtom = atom<TimeFrame[]>(frames);
  const defaultTimeFrameAtom = atom((get) => get(timeFramesAtom).find((f) => f.kind === "live") ?? null);
  const { identAtom, selectedAtom } = createTabTimeFrameAtoms(() => storage, timeFramesAtom, defaultTimeFrameAtom);
  const store = createStore();
  const unsubscribe = store.sub(selectedAtom, () => {});
  return { store, storage, timeFramesAtom, identAtom, selectedAtom, unsubscribe };
}

const frames = () => [frame("live", "2026-11-29", "live"), frame("prev", "2025-12-31", "relative"), frame("y2024", "2024-12-31")];

describe("tab time frame", () => {
  it("keeps each tab's own frame, and one tab reads nothing another wrote", () => {
    const a = openTab(frames());
    const b = openTab(frames());
    a.store.set(a.selectedAtom, frame("prev", "2025-12-31", "relative"));
    b.store.set(b.selectedAtom, frame("y2024", "2024-12-31"));
    expect(a.store.get(a.selectedAtom)?.ident).toBe("prev");
    expect(b.store.get(b.selectedAtom)?.ident).toBe("y2024");
    expect(a.storage.getItem(TIME_FRAME_IDENT_KEY)).toBe(JSON.stringify("prev"));
    expect(b.storage.getItem(TIME_FRAME_IDENT_KEY)).toBe(JSON.stringify("y2024"));
  });

  it("opens a new tab with nothing stored on the live frame", () => {
    const tab = openTab(frames());
    expect(tab.store.get(tab.selectedAtom)).toEqual(frame("live", "2026-11-29", "live"));
    expect(tab.storage.getItem(TIME_FRAME_IDENT_KEY)).toBeNull();
  });

  it("keeps the tab's frame across a reload of the tab", () => {
    const first = openTab(frames());
    first.store.set(first.selectedAtom, frame("y2024", "2024-12-31"));
    const reloaded = openTab(frames(), first.storage);
    expect(reloaded.store.get(reloaded.selectedAtom)?.ident).toBe("y2024");
  });

  it("follows the tab's list when the live frame's valid_on moves, without writing", () => {
    const tab = openTab(frames());
    tab.store.set(tab.timeFramesAtom, [frame("live", "2026-11-30", "live"), ...frames().slice(1)]);
    expect(tab.store.get(tab.selectedAtom)?.valid_on).toBe("2026-11-30");
    expect(tab.storage.getItem(TIME_FRAME_IDENT_KEY)).toBeNull();
  });

  it("takes valid_on from the tab's list, not from the frame it was set with", () => {
    const tab = openTab(frames());
    tab.store.set(tab.selectedAtom, frame("live", "2026-11-27", "live"));
    expect(tab.store.get(tab.selectedAtom)?.valid_on).toBe("2026-11-29");
  });

  it("returns to the live frame on RESET and when the stored ident is gone", () => {
    const tab = openTab(frames());
    tab.store.set(tab.selectedAtom, frame("y2024", "2024-12-31"));
    tab.store.set(tab.selectedAtom, RESET);
    expect(tab.store.get(tab.selectedAtom)?.ident).toBe("live");
    tab.store.set(tab.identAtom, "retired");
    expect(tab.store.get(tab.selectedAtom)?.ident).toBe("live");
  });
});
