import { DrillDownPoint } from "@/app/reports/types/drill-down";
import { useRef } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import type { Chart } from "highcharts";
import { chart } from "highcharts";

const ROW_HEIGHT = 40;
const BASE_HEIGHT = 50;

interface DrillDownChartProps {
  readonly points: DrillDownPoint[];
  readonly variable: string;
  readonly title: string;
  readonly onSelect: (p: DrillDownPoint) => void;
  readonly maxTopLevelValue: number | undefined;
  readonly categoryHeader: string;
  readonly onChartReady?: (chart: Chart | null) => void;
  /** The path of the point the eye marked in the map view: its bar is drawn darker, so the same
   * region stays picked out when the view flips (owner 2026-11-28 14:46). */
  readonly marked?: string | null;
}

export const DrillDownChart = ({
  points,
  variable,
  title,
  onSelect,
  maxTopLevelValue,
  categoryHeader,
  onChartReady,
  marked = null,
}: DrillDownChartProps) => {
  const chartContainerRef = useRef<HTMLDivElement>(null);

  useGuardedEffect(
    () => {
      // Pinpoint: This error occurs when Highcharts event listeners (like for clicks)
      // remain attached to the DOM after the chart instance has been destroyed. This
      // typically happens during component unmounting or re-rendering if the cleanup
      // is not perfectly synchronized.

      // The fix is to ensure each chart instance is self-contained within a single
      // effect's lifecycle. We create the chart and return a cleanup function that
      // closes over *that specific chart instance*. This avoids race conditions
      // with mutable refs that can occur during fast re-renders or navigation.

      if (!chartContainerRef.current) {
        return;
      }

      const chartInstance = chart({
        lang: {
          thousandsSep: " ",
          exportData: {
            categoryHeader,
          },
        },
        chart: {
          height: BASE_HEIGHT + ROW_HEIGHT * (points?.length ?? 0),
          renderTo: chartContainerRef.current,
          events: {
            drilldown: (e) =>
              onSelect(e.point.options.custom as DrillDownPoint),
          },
          backgroundColor: "transparent",
        },
        exporting: {
          buttons: {
            contextButton: {
              enabled: false,
            },
          },
        },
        plotOptions: {
          series: {
            borderWidth: 0,
            // A bar with no parts below it is selected by a click, as its circle on the map is
            // (owner 2026-11-28 15:11); a bar with parts goes in through the drilldown event.
            point: {
              events: {
                click: function () {
                  const p = this.options.custom as DrillDownPoint | undefined;
                  if (p && !p.has_children) onSelect(p);
                },
              },
            },
            cursor: "pointer",
            dataLabels: {
              enabled: true,
              format: "{point.y:,.0f}",
              style: {
                fontWeight: "normal",
                format: "{point.y:,.0f}",
                textOutline: "none",
              },
            },
          },
        },
        title: {
          text: "",
        },
        xAxis: {
          type: "category",
          // Every region's name reads alike, whether it has parts to go into or not (owner
          // 2026-11-28 15:11: a lowest region's name was too light to read).
          labels: { style: { color: "#111827" } },
        },
        yAxis: {
          max: maxTopLevelValue,
          visible: true,
          gridLineColor: "transparent",
          title: {
            text: title,
          },
          labels: {
            enabled: false,
          },
        },
        credits: {
          href: "",
          style: {
            cursor: "default",
          },
        },
        drilldown: {
          activeAxisLabelStyle: {
            color: "black",
            fontWeight: "normal",
            textDecoration: "none",
          },
          activeDataLabelStyle: {
            color: "black",
            fontWeight: "normal",
            textDecoration: "none",
          },
        },
        tooltip: {
          headerFormat: "",
          pointFormat: "{point.name}: <b>\u200e{point.y}</b>",
          outside: true,
          useHTML: true,
        },
        series: [
          {
            type: "bar",
            name: title,
            showInLegend: false,
            data: points
              ?.filter((point) => getStatValue(point, variable) !== 0)
              .map((point) => toPointOptionObject(point, variable, point.path === marked)),
            groupPadding: 0.05,
            minPointLength: 3,
          },
        ],
      });

      onChartReady?.(chartInstance);

      // This cleanup function is crucial. It's returned by the effect and will be
      // called by React just before the component unmounts or before the effect
      // re-runs. It closes over `chartInstance` ensuring we always destroy the
      // correct chart.
      return () => {
        onChartReady?.(null);
        chartInstance.destroy();
      };
    },
    [
      points,
      onSelect,
      variable,
      title,
      maxTopLevelValue,
      categoryHeader,
      onChartReady,
      marked,
    ],
    "DrillDownChart:createChart"
  );

  return <div ref={chartContainerRef} />;
};

const getStatValue = (point: DrillDownPoint, variable: string): number => {
  if (variable === "count") return point.count;
  const metric = point.stats_summary?.[variable];
  return metric && "sum" in metric ? (metric.sum as number) : 0;
};

const toPointOptionObject = (point: DrillDownPoint, variable: string, isMarked: boolean) => ({
  name: `${point.path} - ${point.name}`,
  y: getStatValue(point, variable),
  drilldown: point.has_children ? "1" : "",
  custom: point,
  color: isMarked ? "#1F4E8C" : "#86ABD4",
});
