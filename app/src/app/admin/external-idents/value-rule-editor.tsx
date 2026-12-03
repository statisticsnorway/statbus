"use client";
import { useState } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { RadioGroup, RadioGroupItem } from "@/components/ui/radio-group";
import { Switch } from "@/components/ui/switch";
import { getBrowserRestClient } from "@/context/RestClientStore";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { Tables } from "@/lib/database.types";
import {
  ValueRuleForm,
  checkFunctionOptionLabel,
  explainExpression,
  expressionFromRuleForm,
  generatedRuleMessage,
  ruleFormFromExpression,
  ruleSummary,
} from "./value-rule";

type SampleResult = { sample: string; error: string | null };
type FailingValue = {
  external_ident_id: number;
  ident: string;
  unit_type: string | null;
  unit_id: number;
  error: string;
};
type CheckFunction = { name: string; description: string | null };
type Exemption = Pick<
  Tables<"external_ident_exemption">,
  "id" | "ident" | "reason" | "edit_at"
>;

const DEFAULT_SAMPLES = "";
const SHOWN_FAILING_VALUES = 50;

/**
 * The rule of a regular identifier type (external_ident_type.value_expression): written through
 * simple forms or as a custom expression, tested on sample values by the database, and applied
 * only after the admin has seen the stored values it would exempt
 * (public.external_ident_type_rule_preview, then public.external_ident_type_rule_apply).
 */
export function ValueRuleEditor({
  externalIdentType,
  onApplied,
}: {
  readonly externalIdentType: Tables<"external_ident_type">;
  readonly onApplied: () => void;
}) {
  const [form, setForm] = useState<ValueRuleForm>(() =>
    ruleFormFromExpression(externalIdentType.value_expression)
  );
  const [ruleMessage, setRuleMessage] = useState(
    externalIdentType.rule_message ?? ""
  );
  const [checkFunction, setCheckFunction] = useState(
    externalIdentType.check_function ?? ""
  );
  const [checkFunctions, setCheckFunctions] = useState<CheckFunction[]>([]);
  const [samples, setSamples] = useState(DEFAULT_SAMPLES);
  const [sampleResults, setSampleResults] = useState<SampleResult[]>([]);
  const [ruleError, setRuleError] = useState<string | null>(null);
  const [failingValues, setFailingValues] = useState<FailingValue[] | null>(
    null
  );
  const [applyMessage, setApplyMessage] = useState<string | null>(null);
  const [exemptions, setExemptions] = useState<Exemption[]>([]);
  const [exemptionsVersion, setExemptionsVersion] = useState(0);

  const storedExpression = externalIdentType.value_expression ?? "";
  const storedCheckFunction = externalIdentType.check_function ?? "";
  const storedHasRule = storedExpression !== "" || storedCheckFunction !== "";
  // 'Check values' on: the type has a rule. A stored rule shows as its one-line
  // summary until opened, so the dialog stays short.
  const [checking, setChecking] = useState(storedHasRule);
  const [open, setOpen] = useState(false);

  const expression = expressionFromRuleForm(form);
  const storedMessage = externalIdentType.rule_message ?? "";
  const isChanged =
    expression !== storedExpression ||
    ruleMessage !== storedMessage ||
    checkFunction !== storedCheckFunction;
  const code = externalIdentType.code;

  // The tester: each sample is decided by the database under the rule being edited.
  useGuardedEffect(
    () => {
      const sampleList = samples
        .split("\n")
        .map((line) => line.trim())
        .filter((line) => line !== "");
      let cancelled = false;
      const timer = setTimeout(async () => {
        if (sampleList.length === 0) {
          setSampleResults([]);
          setRuleError(null);
          return;
        }
        const client = await getBrowserRestClient();
        const { data, error } = await client.rpc("ident_check_test", {
          type_code: code,
          value_expression: expression,
          rule_message: ruleMessage,
          check_function: checkFunction,
          samples: sampleList,
        });
        if (cancelled) return;
        if (error) {
          setRuleError(error.message);
          setSampleResults([]);
        } else {
          setRuleError(null);
          setSampleResults((data ?? []) as SampleResult[]);
        }
      }, 300);
      return () => {
        cancelled = true;
        clearTimeout(timer);
      };
    },
    [samples, expression, ruleMessage, checkFunction, code],
    "ValueRuleEditor:testSamples"
  );

  useGuardedEffect(
    () => {
      let cancelled = false;
      (async () => {
        const client = await getBrowserRestClient();
        const { data } = await client
          .from("external_ident_exemption")
          .select("id, ident, reason, edit_at")
          .eq("type_id", externalIdentType.id)
          .order("ident");
        if (!cancelled) setExemptions(data ?? []);
      })();
      return () => {
        cancelled = true;
      };
    },
    [externalIdentType.id, exemptionsVersion],
    "ValueRuleEditor:loadExemptions"
  );

  // The check functions the database offers (public.ident_check_function).
  useGuardedEffect(
    () => {
      let cancelled = false;
      (async () => {
        const client = await getBrowserRestClient();
        const { data } = await client
          .from("ident_check_function")
          .select("name, description");
        if (!cancelled) setCheckFunctions((data ?? []) as CheckFunction[]);
      })();
      return () => {
        cancelled = true;
      };
    },
    [],
    "ValueRuleEditor:loadCheckFunctions"
  );

  const changeChecking = (on: boolean) => {
    setChecking(on);
    setOpen(on);
    if (!on) {
      changeForm({ kind: "none" });
      setCheckFunction("");
    }
  };

  const changeForm = (next: ValueRuleForm) => {
    setForm(next);
    setFailingValues(null);
    setApplyMessage(null);
  };

  const preview = async () => {
    setApplyMessage(null);
    const client = await getBrowserRestClient();
    const { data, error } = await client.rpc(
      "external_ident_type_rule_preview",
      {
        type_code: code,
        value_expression: expression,
        rule_message: ruleMessage,
        check_function: checkFunction,
      }
    );
    if (error) {
      setRuleError(error.message);
      setFailingValues(null);
      return;
    }
    setFailingValues((data ?? []) as FailingValue[]);
  };

  const apply = async () => {
    if (failingValues === null) return;
    const confirmedCount = new Set(failingValues.map((value) => value.ident))
      .size;
    const client = await getBrowserRestClient();
    const { data, error } = await client.rpc("external_ident_type_rule_apply", {
      type_code: code,
      value_expression: expression,
      rule_message: ruleMessage,
      check_function: checkFunction,
      confirmed_count: confirmedCount,
    });
    if (error) {
      setRuleError(error.message);
      return;
    }
    setFailingValues(null);
    setApplyMessage(
      data
        ? `Rule applied. ${data} stored values were exempted.`
        : "Rule applied."
    );
    setExemptionsVersion((version) => version + 1);
    onApplied();
  };

  const explanation =
    form.kind === "custom" && expression !== ""
      ? explainExpression(expression)
      : null;
  const distinctFailing = failingValues
    ? new Set(failingValues.map((value) => value.ident)).size
    : 0;

  // Whether the rule being edited holds against stored values, and applying it.
  const outcome = (
    <>
      {ruleError && (
        <div className="text-sm text-red-700" role="alert">
          {ruleError}
        </div>
      )}

      {isChanged && (
        <div className="grid gap-2">
          {failingValues === null ? (
            <Button type="button" variant="outline" onClick={preview}>
              Check stored values against this rule
            </Button>
          ) : (
            <>
              <div className="text-sm" data-testid="rule-preview">
                {distinctFailing === 0
                  ? "Every stored value passes this rule."
                  : `${distinctFailing} stored values fail this rule. Applying it exempts them, with the reason "present before the rule of today".`}
              </div>
              {failingValues.length > 0 && (
                <ul className="text-xs font-mono max-h-32 overflow-auto">
                  {failingValues.slice(0, SHOWN_FAILING_VALUES).map((value) => (
                    <li key={value.external_ident_id}>
                      {value.ident} ({value.unit_type ?? "person"}{" "}
                      {value.unit_id})
                    </li>
                  ))}
                  {failingValues.length > SHOWN_FAILING_VALUES && (
                    <li>
                      and {failingValues.length - SHOWN_FAILING_VALUES} more
                    </li>
                  )}
                </ul>
              )}
              <Button type="button" onClick={apply}>
                {distinctFailing === 0
                  ? "Apply rule"
                  : `Apply rule and exempt ${distinctFailing} values`}
              </Button>
            </>
          )}
        </div>
      )}
      {applyMessage && (
        <div className="text-sm text-green-700" role="status">
          {applyMessage}
        </div>
      )}
    </>
  );

  return (
    <div
      className="grid gap-3 bg-gray-50 border-1 rounded-md p-3"
      data-testid="value-rule-editor"
    >
      <div className="flex items-center justify-between gap-2">
        <Label className="text-xs uppercase text-gray-600">Value rule</Label>
        <div className="flex items-center gap-2">
          <Label htmlFor="rule-check-values" className="text-sm">
            Check values
          </Label>
          <Switch
            id="rule-check-values"
            checked={checking}
            onCheckedChange={changeChecking}
          />
        </div>
      </div>
      {!checking && !isChanged && (
        <span className="text-xs text-gray-500">
          Any value is accepted. Turn on to require a pattern or a check digit.
        </span>
      )}
      {checking && !open && (
        <div className="flex items-center justify-between gap-2 text-sm">
          <code className="font-mono truncate" data-testid="rule-summary">
            {ruleSummary(form, checkFunction) || "Any value"}
          </code>
          <Button
            type="button"
            variant="outline"
            size="sm"
            onClick={() => setOpen(true)}
          >
            Edit rule
          </Button>
        </div>
      )}
      {checking && open && (
        <div className="grid gap-3 md:grid-cols-2 md:gap-6">
          <div className="flex flex-col gap-3 min-w-0" data-testid="rule-pick">
            <RadioGroup
              value={form.kind}
              onValueChange={(kind) => {
                switch (kind) {
                  case "digits_exactly":
                    return changeForm({ kind, length: 9 });
                  case "digits_between":
                    return changeForm({ kind, min: 1, max: 9 });
                  case "custom":
                    return changeForm({ kind, expression });
                  default:
                    return changeForm({ kind: "none" });
                }
              }}
              className="grid gap-2"
            >
              <div className="flex items-center space-x-2">
                <RadioGroupItem value="none" id="rule-none" />
                <Label htmlFor="rule-none">Any value</Label>
              </div>
              <div className="flex items-center space-x-2">
                <RadioGroupItem
                  value="digits_exactly"
                  id="rule-digits-exactly"
                />
                <Label htmlFor="rule-digits-exactly">Digits, exactly</Label>
                {form.kind === "digits_exactly" && (
                  <Input
                    aria-label="Number of digits"
                    type="number"
                    min={1}
                    className="w-20 h-7"
                    value={form.length}
                    onChange={(event) =>
                      changeForm({
                        ...form,
                        length: Number(event.target.value),
                      })
                    }
                  />
                )}
              </div>
              <div className="flex items-center space-x-2">
                <RadioGroupItem
                  value="digits_between"
                  id="rule-digits-between"
                />
                <Label htmlFor="rule-digits-between">Digits, from</Label>
                {form.kind === "digits_between" && (
                  <>
                    <Input
                      aria-label="Fewest digits"
                      type="number"
                      min={0}
                      className="w-20 h-7"
                      value={form.min}
                      onChange={(event) =>
                        changeForm({ ...form, min: Number(event.target.value) })
                      }
                    />
                    <span>to</span>
                    <Input
                      aria-label="Most digits"
                      type="number"
                      min={1}
                      className="w-20 h-7"
                      value={form.max}
                      onChange={(event) =>
                        changeForm({ ...form, max: Number(event.target.value) })
                      }
                    />
                  </>
                )}
              </div>
              <div className="flex items-center space-x-2">
                <RadioGroupItem value="custom" id="rule-custom" />
                <Label htmlFor="rule-custom">Custom expression</Label>
              </div>
            </RadioGroup>

            {form.kind === "custom" ? (
              <Input
                aria-label="Regular expression"
                className="font-mono"
                placeholder="e.g. ^[A-Z]{2}[0-9]{6}$"
                value={form.expression}
                onChange={(event) =>
                  changeForm({ kind: "custom", expression: event.target.value })
                }
              />
            ) : (
              expression !== "" && (
                <div className="text-xs text-gray-600">
                  Expression:{" "}
                  <code data-testid="rule-expression" className="font-mono">
                    {expression}
                  </code>
                </div>
              )
            )}

            {explanation && (
              <div
                className="text-xs text-gray-700"
                data-testid="rule-explanation"
              >
                {explanation.explained ? (
                  <ul className="list-disc pl-5">
                    {explanation.lines.map((line, index) => (
                      <li key={index}>{line}</li>
                    ))}
                  </ul>
                ) : (
                  <span>
                    <code className="font-mono">{expression}</code>: cannot
                    explain this part. The tester below shows what import
                    accepts.
                  </span>
                )}
              </div>
            )}

            {expression !== "" && (
              <div className="grid gap-1">
                <Label htmlFor="rule-message" className="text-xs">
                  Message for a value that fails
                </Label>
                <Input
                  id="rule-message"
                  value={ruleMessage}
                  placeholder={generatedRuleMessage(code, expression)}
                  onChange={(event) => setRuleMessage(event.target.value)}
                />
              </div>
            )}

            <div className="grid gap-1">
              <Label htmlFor="rule-check-function" className="text-xs">
                Check function
              </Label>
              <select
                id="rule-check-function"
                className="border rounded-md p-1 text-sm bg-white w-full min-w-0"
                value={checkFunction}
                onChange={(event) => {
                  setCheckFunction(event.target.value);
                  setFailingValues(null);
                  setApplyMessage(null);
                }}
              >
                <option value="">None</option>
                {checkFunctions.map((fn) => (
                  <option key={fn.name} value={fn.name}>
                    {checkFunctionOptionLabel(fn)}
                  </option>
                ))}
              </select>
              {checkFunction !== "" && (
                <span
                  className="text-xs text-gray-600"
                  data-testid="check-function-description"
                >
                  {checkFunctions.find((fn) => fn.name === checkFunction)
                    ?.description ?? ""}
                </span>
              )}
            </div>
          </div>
          <div
            className="flex flex-col gap-3 min-w-0"
            data-testid="rule-validate"
          >
            <div className="grid gap-1">
              <Label htmlFor="rule-samples" className="text-xs">
                Test values, one per line
              </Label>
              <textarea
                id="rule-samples"
                className="border rounded-md p-2 font-mono text-sm bg-white"
                rows={3}
                value={samples}
                onChange={(event) => setSamples(event.target.value)}
              />
              {sampleResults.length > 0 && (
                <ul className="text-sm" data-testid="rule-sample-results">
                  {sampleResults.map((result, index) => (
                    <li key={index} data-sample={result.sample}>
                      <code className="font-mono">{result.sample}</code>{" "}
                      {result.error === null ? (
                        <span className="text-green-700">passes</span>
                      ) : (
                        <span className="text-red-700">
                          fails: {result.error}
                        </span>
                      )}
                    </li>
                  ))}
                </ul>
              )}
            </div>
            {outcome}
            {exemptions.length > 0 && (
              <div className="grid gap-1" data-testid="rule-exemptions">
                <Label className="text-xs">Exempted values</Label>
                <ul className="text-xs max-h-32 overflow-auto">
                  {exemptions.map((exemption) => (
                    <li key={exemption.id}>
                      <code className="font-mono">{exemption.ident}</code>:{" "}
                      {exemption.reason}
                    </li>
                  ))}
                </ul>
              </div>
            )}
          </div>
        </div>
      )}

      {!(checking && open) && outcome}
    </div>
  );
}
