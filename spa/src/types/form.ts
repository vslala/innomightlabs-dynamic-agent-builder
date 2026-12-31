/**
 * Form schema types matching backend form_models.py
 */

export type FormInputType =
  | "text"
  | "text_area"
  /** Long text written as Markdown and saved exactly as typed (agent instructions). */
  | "markdown"
  | "password"
  | "select"
  | "search"
  | "choice"
  | "file_upload"
  | "key_value";

export type KeyValueFormValue = Record<string, string>;

export type FormValue = string | FileList | File[] | KeyValueFormValue | null;

export interface SelectOption {
  value: string;
  label: string;
  /** What the option belongs to, e.g. a model's provider. Read by `options_filter`. */
  group?: string | null;
}

/**
 * Offer only the options whose `group` is the current value of `field`. With `within`, the group is the values of
 * those fields and then of `field`, joined with "/".
 */
export interface FormOptionsFilter {
  field: string;
  within?: string[];
}

export interface FormOptionsSource {
  type: string;
  mode?: "hydrate" | "lazy";
  endpoint?: string | null;
}

export type FormInputValidationFormat = "email" | "phone" | "url" | "number" | "date";

/** Enforced by the API (form_validation.py); renderers use it only as hints. */
export interface FormInputValidation {
  format?: FormInputValidationFormat | null;
  multiple?: boolean;
  separator?: string;
  min_items?: number | null;
  max_items?: number | null;
  min_length?: number | null;
  max_length?: number | null;
  pattern?: string | null;
  minimum?: number | null;
  maximum?: number | null;
  max_file_bytes?: number | null;
  accept?: string[] | null;
}

export interface SmartSuggestionConfig {
  enabled?: boolean;
  suggestion_type: string;
  button_label?: string;
  prompt_placeholder?: string | null;
}

export interface FormInput {
  input_type: FormInputType;
  name: string;
  label: string;
  value?: string | null;
  values?: string[] | null;
  options?: SelectOption[] | null;  // For value/label pairs
  options_source?: FormOptionsSource | null;
  options_filter?: FormOptionsFilter | null;
  validation?: FormInputValidation | null;
  smart_suggestion?: SmartSuggestionConfig | null;
  attr?: Record<string, string> | null;
}

export interface FormSchema {
  form_name: string;
  submit_path: string;
  form_inputs: FormInput[];
  /** Markdown shown above the fields, such as setup steps. */
  instructions?: string | null;
}
