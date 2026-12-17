import { stepsSummary, type JobColumnPlan } from "./job-columns";

const plan = (runs: boolean[]): JobColumnPlan =>
  ({
    steps: runs.map((r, i) => ({ stepId: i, name: `Step ${i}`, priority: i, runs: r, reason: r ? "Always" : "The file has none of its columns" })),
  }) as unknown as JobColumnPlan;

describe("stepsSummary", () => {
  it("counts the steps that run and those that do not", () => {
    expect(stepsSummary(plan([true, true, false, true, false]))).toBe("3 run, 2 not run");
  });
  it("says all run when none is skipped", () => {
    expect(stepsSummary(plan([true, true]))).toBe("2 run");
  });
  it("is empty before the plan is loaded", () => {
    expect(stepsSummary(undefined)).toBe("");
  });
});
