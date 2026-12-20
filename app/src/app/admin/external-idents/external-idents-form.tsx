"use client";
import Link from "next/link";
import { Loader2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Tables } from "@/lib/database.types";
import { useActionState, useCallback, useRef, useState } from "react";
import { FormField } from "@/components/form/form-field";
import { SubmissionFeedbackDebugInfo } from "@/components/form/submission-feedback-debug-info";
import {
  createExternalIdentType,
  updateExternalIdentType,
} from "./update-external-idents";
import { SwitchField } from "@/components/form/switch-field";
import { Label } from "@/components/ui/label";
import { RadioGroup, RadioGroupItem } from "@/components/ui/radio-group";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { RuleState, ValueRuleEditor } from "./value-rule-editor";

/**
 * An identifier type's page form (/admin/external-idents/<code>, or /new to create one): its
 * fields and, for a regular type, its rule. Save is the one commit point.
 */
export function ExternalIdentTypeForm({
  externalIdentType,
  onSuccess,
}: {
  readonly externalIdentType: Tables<"external_ident_type"> | null;
  readonly onSuccess: () => void;
}) {
  const isEdit = !!externalIdentType;
  const action = isEdit
    ? updateExternalIdentType.bind(null, externalIdentType.id)
    : createExternalIdentType;
  // Success leaves the page from the action itself, so a re-render of the page in between
  // cannot lose it.
  const [state, formAction, pending] = useActionState(
    async (previous: UpdateResponse, formData: FormData) => {
      const response = await action(previous, formData);
      if (response?.status === "success") onSuccess();
      return response;
    },
    null
  );
  const [shape, setShape] = useState("regular");
  // Save is the one commit point (public.external_ident_type_save): a changed rule is first
  // checked against the stored values; when some fail, they are shown and Save names how many it
  // exempts, and the next Save sets the rule and exempts them in one transaction.
  const [ruleState, setRuleState] = useState<RuleState | null>(null);
  const ruleStateRef = useRef<RuleState | null>(null);
  const onRuleState = useCallback((next: RuleState) => {
    ruleStateRef.current = next;
    setRuleState(next);
  }, []);
  const formRef = useRef<HTMLFormElement>(null);
  const ruleChanged = shape === "regular" && (ruleState?.changed ?? false);
  const failingCount = ruleChanged ? (ruleState?.failingCount ?? null) : null;
  const handleSubmit = async (event: React.FormEvent<HTMLFormElement>) => {
    const current = ruleStateRef.current;
    if (
      !current?.changed ||
      shape !== "regular" ||
      current.failingCount !== null
    )
      return;
    event.preventDefault();
    const count = await current.preview();
    if (count === 0) formRef.current?.requestSubmit();
  };

  useGuardedEffect(
    () => {
      setShape(isEdit ? externalIdentType.shape : "regular");
    },
    [isEdit, externalIdentType],
    "ExternalIdentsForm:syncShape"
  );

  return (
    <>
      <form
        ref={formRef}
        action={formAction}
        onSubmit={handleSubmit}
        autoComplete="off"
        className="flex flex-col"
      >
        <div className="grid gap-4 pb-4">
          <div className="grid grid-cols-2 gap-2">
            <div>
              <FormField
                label="Name"
                name="name"
                response={state}
                value={isEdit ? externalIdentType.name : ""}
              />
              <span className="text-xs text-gray-500 pl-1">
                Label shown in Statbus
              </span>
            </div>
            <div>
              <FormField
                label="Code"
                name="code"
                response={state}
                value={isEdit ? externalIdentType.code : ""}
              />
              <span className="text-xs text-gray-500 pl-1 pt-1 block">
                Used as column name in CSV files (no spaces or capital letters)
              </span>
            </div>
          </div>
          <FormField
            label="Description"
            name="description"
            response={state}
            value={isEdit ? (externalIdentType.description ?? "") : ""}
            placeholder="Optional description"
          />
          <div className="grid gap-2">
            <Label className="text-xs uppercase text-gray-600">Type</Label>
            <RadioGroup
              name="shape"
              value={shape}
              onValueChange={(value) =>
                setShape(value as "regular" | "hierarchical")
              }
              className="grid gap-2"
            >
              <div className="flex items-start space-x-2">
                <RadioGroupItem
                  value="regular"
                  id="regular"
                  className="mt-0.5"
                />
                <Label htmlFor="regular" className="grid gap-0.5">
                  <span>Regular</span>
                  <span className="text-xs text-gray-500 font-normal">
                    One value per unit, such as a tax number.
                  </span>
                </Label>
              </div>
              <div className="flex items-start space-x-2">
                <RadioGroupItem
                  value="hierarchical"
                  id="hierarchical"
                  className="mt-0.5"
                />
                <Label htmlFor="hierarchical" className="grid gap-0.5">
                  <span>Hierarchical</span>
                  <span className="text-xs text-gray-500 font-normal">
                    A value in levels separated by dots, such as
                    NORTH.KAMPALA.001; name the levels below.
                  </span>
                </Label>
              </div>
            </RadioGroup>
          </div>
          {shape === "hierarchical" && (
            <div className="grid gap-2 bg-gray-50 border-1 rounded-md p-3">
              <FormField
                label="Levels"
                name="labels"
                response={state}
                value={isEdit ? (externalIdentType.labels ?? "") : ""}
                placeholder="e.g. region.province.city"
              />
              <span className="text-xs text-gray-500">
                The name of each level, separated by dots, e.g.
                &quot;region.district.unit&quot; for NORTH.KAMPALA.001
              </span>
            </div>
          )}
          {isEdit && shape === "regular" && (
            <ValueRuleEditor
              externalIdentType={externalIdentType}
              onRuleState={onRuleState}
            />
          )}
          <FormField
            label="Priority"
            name="priority"
            type="number"
            response={state}
            value={isEdit ? (externalIdentType.priority ?? "") : ""}
            placeholder="Display order"
          />
          <div className="mb-2 bg-gray-50 border-1 rounded-md p-2">
            <SwitchField
              name="enabled"
              label={
                <div className="flex flex-col space-x-2 space-y-1">
                  <span>Enabled</span>
                  <span className="text-xs text-gray-400 font-normal">
                    Visible in application and available for loading
                  </span>
                </div>
              }
              response={state}
              value={isEdit ? externalIdentType.enabled : true}
            />
          </div>
        </div>
        {isEdit && (
          <>
            <input
              type="hidden"
              name="rule_changed"
              value={String(ruleChanged)}
            />
            <input
              type="hidden"
              name="value_expression"
              value={ruleState?.valueExpression ?? ""}
            />
            <input
              type="hidden"
              name="rule_message"
              value={ruleState?.ruleMessage ?? ""}
            />
            <input
              type="hidden"
              name="check_function"
              value={ruleState?.checkFunction ?? ""}
            />
            <input
              type="hidden"
              name="confirmed_count"
              value={failingCount ?? ""}
            />
          </>
        )}
        {!pending && state?.status === "error" && !state.errors?.length && (
          <p role="alert" className="text-sm text-red-600">
            {state.message}
          </p>
        )}
        {/* Sticks to the bottom of the window, so Save stays in reach on a long rule. */}
        <div className="sticky bottom-0 flex justify-end gap-2 border-t bg-white py-3">
          <Button variant="outline" disabled={pending} asChild>
            <Link href="/admin/external-idents">Cancel</Link>
          </Button>
          <Button type="submit" disabled={pending}>
            {pending ? (
              <>
                <Loader2 className="animate-spin" aria-hidden />
                Saving…
              </>
            ) : !isEdit ? (
              "Create"
            ) : failingCount ? (
              `Save rule and exempt ${failingCount} values`
            ) : (
              "Save changes"
            )}
          </Button>
        </div>
      </form>
      <SubmissionFeedbackDebugInfo state={state} />
    </>
  );
}
