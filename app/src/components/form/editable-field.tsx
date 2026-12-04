"use client";

import { useRef, useState } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { Pencil } from "lucide-react";
import { Input } from "../ui/input";
import { DeleteConfirmationDialog } from "./delete-confirmation-dialog";
import { Label } from "../ui/label";
import { useEditManager } from "@/atoms/edits";
import { cn } from "@/lib/utils";
import { IdentTypeName } from "@/components/ident-type-name";
import { useEditableFieldState } from "./use-editable-field-state";
import { EditButton } from "./edit-button";
import { FormCancelButton, FormSaveButton } from "./form-save-buttons";
import { ExemptMark } from "./exempt-mark";
import { identifierChangeText } from "@/lib/identifier-change-text";

interface EditableFieldProps {
  fieldId: string;
  label: string;
  value: string | null;
  formAction: (formData: FormData) => void;
  response: UpdateResponse;
  /** Shown in the empty field, e.g. the value used while this one is empty. */
  placeholder?: string;
  maxLength?: number;
  /** An identifier's code: the label shows as the search filter shows it (name, then code). */
  identCode?: string | null;
}

export const EditableField = ({
  fieldId,
  label,
  value,
  formAction,
  response,
  placeholder,
  maxLength,
  identCode,
}: EditableFieldProps) => {
  const { currentEdit, setEditTarget, exitEditMode } = useEditManager();

  const isEditing = currentEdit?.fieldId === fieldId;
  const [showDeleteDialog, setShowDeleteDialog] = useState(false);
  const inputRef = useRef<HTMLInputElement>(null);
  const formRef = useRef<HTMLFormElement>(null);
  const {
    currentValue,
    setCurrentValue,
    hasUnsavedChanges,
    handleCancel: baseHandleCancel,
  } = useEditableFieldState(value, response, isEditing, exitEditMode);

  useGuardedEffect(
    () => {
      // Focus the input when entering edit mode
      if (isEditing && inputRef.current) {
        inputRef.current.focus();
        const length = inputRef.current.value.length;
        inputRef.current.setSelectionRange(length, length);
      }
    },
    [isEditing],
    "EditableField:focusOnEdit"
  );

  const triggerFormSubmit = () => {
    formRef.current?.requestSubmit();
    setShowDeleteDialog(false); // Ensure dialog is closed if submission was from it
  };

  const handleSave = () => {
    if (!currentValue) {
      setShowDeleteDialog(true);
      return;
    }
    triggerFormSubmit();
  };

  const handleCancel = () => {
    baseHandleCancel();
    setShowDeleteDialog(false);
  };

  return (
    <form ref={formRef} action={formAction} className="flex flex-col">
      <div className="flex items-center justify-between">
        <Label className="flex items-center space-y-2 h-10">
          {identCode ? (
            <IdentTypeName name={label} code={identCode} />
          ) : (
            <span className="text-xs uppercase text-gray-600">{label}</span>
          )}
        </Label>
        <div className="flex space-x-2 items-center">
          {!isEditing ? (
            <EditButton
              className="h-8"
              variant="ghost"
              size="sm"
              type="button"
              onClick={() => setEditTarget(fieldId)}
            >
              <Pencil className="text-zinc-700" />
            </EditButton>
          ) : (
            <>
              <FormCancelButton className="h-8" onClick={handleCancel} />
              <FormSaveButton
                className="h-8"
                disabled={!hasUnsavedChanges}
                type="button"
                onClick={handleSave}
                variant={
                  !currentValue && hasUnsavedChanges ? "destructive" : "default"
                }
              >
                {!currentValue && hasUnsavedChanges ? "Delete" : "Save"}
              </FormSaveButton>
            </>
          )}
        </div>
      </div>
      {showDeleteDialog && (
        <DeleteConfirmationDialog
          label={label}
          onConfirm={triggerFormSubmit}
          onCancel={handleCancel}
        />
      )}
      <Input
        ref={inputRef}
        className={cn(
          "font-medium disabled:opacity-80",
          isEditing && "border-zinc-300"
        )}
        disabled={!isEditing}
        value={currentValue}
        onChange={(e) => setCurrentValue(e.target.value)}
        name={fieldId}
        placeholder={placeholder}
        maxLength={maxLength}
        autoComplete="off"
      />
      {identCode && value && !isEditing && (
        <ExemptMark identCode={identCode} value={value} />
      )}
      {/* An identifier's change is added to the unit's notes (public.external_ident_correct): the
          person sees the line it starts with and may say why; without a note the line says who. */}
      {identCode && isEditing && hasUnsavedChanges && (
        <div className="mt-2 space-y-1" data-identifier-note>
          <Label htmlFor={`${fieldId}-edit-note`} className="text-xs text-gray-600">
            Note (optional), added to the unit&apos;s notes after{" "}
            <span className="font-mono">
              {identifierChangeText(identCode, value ? String(value) : null, currentValue ? String(currentValue) : null)}:
            </span>
          </Label>
          <Input
            id={`${fieldId}-edit-note`}
            name="edit_note"
            placeholder="Why it changes. Without a note, the notes say who changed it."
            autoComplete="off"
          />
        </div>
      )}
    </form>
  );
};
