import type { IControl, Map as MapLibreMap } from "maplibre-gl";

/**
 * The map's + and − buttons, StatBus's own (owner 2026-11-30 20:59, b2wwd3): MapLibre's look (its
 * control classes and icons) with one handler each, so a press does one thing. Before zooming, a
 * selection is centred in the part of the map in view; without one, the map zooms about the place
 * last clicked on it; before any click, about its centre. MapLibre's own zoom buttons zoomed about
 * the centre whatever else listened to them, so they are not used.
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
    return container;
  }

  /**
   * One step in or out, eased as MapLibre's own buttons are. A selection is centred in the map in
   * view as the step is taken (a map taller than the window has its own centre out of sight).
   */
  private zoom(map: MapLibreMap, zoomIn: boolean, e: MouseEvent) {
    const from =
      map.isMoving() && this.heading !== null ? this.heading : map.getZoom();
    const zoom = Math.min(
      Math.max(from + (zoomIn ? 1 : -1), map.getMinZoom()),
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
    this.container?.remove();
    this.container = null;
  }
}
