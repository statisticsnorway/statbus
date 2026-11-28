"use client";
import { useRef, useState } from "react";
import * as highcharts from "highcharts";
import { chart, type Chart } from "highcharts";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { ChartExportButton } from "@/components/chart-export-button";
import {
  buildChartExportFilenameBase,
  joinSubtitleParts,
} from "@/lib/chart-export";
import { getUnitTypeLabel } from "@/app/reports/unit-type-tabs";

export const StatisticalVariablesChart = ({
  history,
  isYearlyView,
  onYearSelect,
  unitType,
  year,
  title = "Statistical variables over time",
}: {
  readonly history: StatisticalHistoryHighcharts;
  readonly isYearlyView?: boolean;
  readonly onYearSelect?: (year: number) => void;
  readonly unitType: UnitType;
  readonly year: string;
  readonly title?: string;
}) => {
  const _ref = useRef<HTMLDivElement>(null);
  const [liveChart, setLiveChart] = useState<Chart | null>(null);

  const colors = [
    "#1A3A70",
    "#4B8B3B",
    "#AA4643",
    "#80699B",
    "#D6995C",
    "#628DCB",
    "#C7B491",
    "#f45b5b",
    "#e4d354",
    "#89A54E",
    "#2b908f",
    "#CAC47F",
  ];

  useGuardedEffect(
    () => {
      const chartSeries = history.series;
      if (!_ref.current || !highcharts || !chartSeries) return;

      const chartInstance = chart({
        lang: {
          thousandsSep: " ",
        },
        chart: {
          type: "column",
          renderTo: _ref.current,
          backgroundColor: "white",
        },
        exporting: {
          buttons: {
            contextButton: {
              enabled: false,
            },
          },
        },
        title: {
          text: "",
        },
        xAxis: {
          type: "datetime",
        },
        yAxis: {
          title: {
            text: "",
          },
        },
        tooltip: {
          xDateFormat: "%Y-%m-%d",
          shared: true,
        },
        colors: colors,
        plotOptions: {
          series: {
            connectNulls: false,
            marker: { radius: 3, enabled: true },
            states: {
              inactive: {
                opacity: 1,
              },
            },
          },
          column: {
            borderWidth: 0,
            point: {
              events: {
                click: function () {
                  if (isYearlyView && onYearSelect) {
                    const year = new Date(this.x).getFullYear();
                    onYearSelect(year);
                  }
                },
              },
            },
          },
        },

        series: chartSeries
          .sort((a, b) => a.priority - b.priority)
          .map((s, i) => ({
            type: "column",
            name: s.name,
            data: s.data,
            visible: i < 1,
            color: colors[i % colors.length],
            minPointLength: 3,
          })),
        credits: { enabled: false },
        legend: {
          enabled: true,
        },
      });
      setLiveChart(chartInstance);

      return () => {
        setLiveChart(null);
        chartInstance.destroy();
      };
    },
    [history, isYearlyView, onYearSelect],
    "StatisticalVariablesChart:createChart"
  );

  const filterSubtitle = joinSubtitleParts([
    getUnitTypeLabel(unitType) ?? "Units",
    year === "all" ? "All years" : `Year: ${year}`,
  ]);

  // The chart first, its Download chart button below at the left, as on every report (owner
  // 2026-11-28 15:48).
  return (
    <div>
      <div ref={_ref} />
      <div className="mt-2 flex justify-start">
        <ChartExportButton
          chart={liveChart}
          title={title}
          subtitle={filterSubtitle}
          filenameBase={buildChartExportFilenameBase(
            "statistical_variables",
            unitType,
            year
          )}
          xlsxDateNumberFormat={isYearlyView ? "yyyy" : "yyyy-mm-dd"}
        />
      </div>
    </div>
  );
};
