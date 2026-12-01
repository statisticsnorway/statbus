import type { IControl, Map as MapLibreMap } from "maplibre-gl";

/**
 * The map's + and − buttons and keys, StatBus's own (owner 2026-11-30 20:59, 2026-12-01 09:58 and
 * 10:12, b2wwd3): MapLibre's look (its control classes and icons) with one handler each, so a press
 * does one thing. A selection is centred in the part of the map in view as each step is taken;
 * without one, the map zooms about the place last clicked on it; before any click, about its
 * centre. The + and − keys on a focused map take the same step, and 0 shows everything, as the
 * map's ⤢ button does. MapLibre's own zoom buttons and keys zoomed about the centre whatever else
 * listened to them, so they are not used.
 */
export class ZoomControl implements IControl {
  private container: HTMLDivElement | null = null;
  /** The zoom the map is easing to, so a press during an ease steps on from there, not from mid-way. */
  private heading: number | null = null;

  constructor(
    private readonly target: () => {
      selected: [number, number] | null;
      lastClick: [number, number] | null;
    },
    private readonly visibleCentreOffset: (
      canvas: HTMLElement
    ) => [number, number]
  ) {}

  onAdd(map: MapLibreMap): HTMLElement {
    const container = document.createElement("div");
    container.className = "maplibregl-ctrl maplibregl-ctrl-group";
    container.setAttribute("data-zoom-control", "");
    for (const [zoomIn, label] of [
      [true, "Zoom in"],
      [false, "Zoom out"],
    ] as const) {
      const button = document.createElement("button");
      button.type = "button";
      button.className = zoomIn
        ? "maplibregl-ctrl-zoom-in"
        : "maplibregl-ctrl-zoom-out";
      button.title = label;
      button.setAttribute("aria-label", label);
      const icon = document.createElement("span");
      icon.className = "maplibregl-ctrl-icon";
      icon.setAttribute("aria-hidden", "true");
      button.appendChild(icon);
      button.addEventListener("click", (e) => this.zoom(map, zoomIn, e));
      container.appendChild(button);
    }
    this.container = container;
    // The + and − keys on a focused map (owner 2026-12-01 09:58: he clicks the map, then presses
    // +) take the same step as the buttons; MapLibre's own keyboard zoom, about the centre, is
    // passed over for them. 0 shows everything (⤢). The arrow keys still pan, by MapLibre.
    this.keydown = (e: KeyboardEvent) => {
      if (e.altKey || e.ctrlKey || e.metaKey) return;
      // 0 shows everything here, as the map's ⤢ button does (owner 2026-12-01 10:12).
      if (e.key === "0") {
        const fitAll = map
          .getContainer()
          .querySelector<HTMLButtonElement>("[data-map-fit-all]");
        if (!fitAll) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        this.heading = null;
        fitAll.click();
        return;
      }
      const zoomIn = ZOOM_IN_KEYS.has(e.key)
        ? true
        : ZOOM_OUT_KEYS.has(e.key)
          ? false
          : null;
      if (zoomIn === null) return;
      e.preventDefault();
      e.stopImmediatePropagation();
      this.zoom(map, zoomIn, e, e.shiftKey ? 2 : 1);
    };
    map
      .getCanvasContainer()
      .addEventListener("keydown", this.keydown, { capture: true });
    this.canvasContainer = map.getCanvasContainer();
    return container;
  }
  private keydown: ((e: KeyboardEvent) => void) | null = null;
  private canvasContainer: HTMLElement | null = null;

  /**
   * One step in or out, eased as MapLibre's own buttons are. A selection is centred in the map in
   * view as the step is taken (a map taller than the window has its own centre out of sight).
   */
  private zoom(
    map: MapLibreMap,
    zoomIn: boolean,
    e: MouseEvent | KeyboardEvent,
    steps = 1
  ) {
    const from =
      map.isMoving() && this.heading !== null ? this.heading : map.getZoom();
    const zoom = Math.min(
      Math.max(from + (zoomIn ? steps : -steps), map.getMinZoom()),
      map.getMaxZoom()
    );
    this.heading = zoom;
    const { selected, lastClick } = this.target();
    if (selected)
      map.easeTo(
        {
          zoom,
          center: selected,
          offset: this.visibleCentreOffset(map.getCanvas()),
        },
        { originalEvent: e }
      );
    else if (lastClick)
      map.easeTo({ zoom, around: lastClick }, { originalEvent: e });
    else map.easeTo({ zoom }, { originalEvent: e });
  }

  onRemove(): void {
    if (this.keydown)
      this.canvasContainer?.removeEventListener("keydown", this.keydown, {
        capture: true,
      });
    this.container?.remove();
    this.container = null;
  }
}

/** The keys that zoom in and out on a focused map, as MapLibre's keyboard handler takes them. */
const ZOOM_IN_KEYS = new Set(["+", "="]);
const ZOOM_OUT_KEYS = new Set(["-", "_", "−"]);
