"""Two leads of one form made into one: which answers survive, and which fields must become plain text to hold them."""

from __future__ import annotations

from typing import Any

from src.form_models import FormInput, FormInputType
from src.form_validation import validate_form_value
from src.leads.errors import LeadsError
from src.leads.models import Capture, MergeChoice


def merge_answers(first: Capture, second: Capture, choices: dict[str, MergeChoice]) -> Capture:
    """`first` holding both leads' answers. A field they disagree on needs a choice."""
    first_inputs = {form_input.name: form_input for form_input in first.form_inputs}
    second_inputs = {form_input.name: form_input for form_input in second.form_inputs}
    form_inputs: list[FormInput] = []
    answers: dict[str, Any] = {}
    undecided: list[str] = []

    # `first`'s fields in order, then any only another version of the form asked for
    for name, form_input in {**first_inputs, **{n: i for n, i in second_inputs.items() if n not in first_inputs}}.items():
        mine, theirs = first.answers.get(name), second.answers.get(name)
        if _is_blank(theirs) or _same(mine, theirs):
            value = mine
        elif _is_blank(mine):
            value = theirs
        elif name not in choices:
            undecided.append(form_input.label)
            continue
        else:
            value = {"first": mine, "second": theirs, "both": _both(mine, theirs)}[choices[name]]

        if not _is_blank(value):
            answers[name] = value
            definitions = [inputs[name] for inputs in (first_inputs, second_inputs) if name in inputs]
            form_input = next((d for d in definitions if _holds(d, value)), None) or _as_text(definitions[0])
        form_inputs.append(form_input)

    if undecided:
        raise LeadsError("MERGE_CHOICE_NEEDED", f"Choose what to keep for: {', '.join(undecided)}.")

    kept_ids = {
        file_id
        for form_input in form_inputs
        if form_input.input_type == FormInputType.FILE_UPLOAD
        for file_id in answers.get(form_input.name, [])
    }
    files = [file for file in [*first.files, *second.files] if file.file_id in kept_ids]
    return first.model_copy(update={"form_inputs": form_inputs, "answers": answers, "files": files})


def _is_blank(value: Any) -> bool:
    return value is None or value == "" or value == []


def _same(mine: Any, theirs: Any) -> bool:
    if isinstance(mine, list) and isinstance(theirs, list):
        return sorted(mine) == sorted(theirs)
    return bool(mine == theirs)


def _both(mine: Any, theirs: Any) -> Any:
    """Lists (checked boxes, files) are joined as lists; anything else is comma separated."""
    if isinstance(mine, list) or isinstance(theirs, list):
        values = [*(mine if isinstance(mine, list) else [mine]), *(theirs if isinstance(theirs, list) else [theirs])]
        return list(dict.fromkeys(values))
    return f"{mine}, {theirs}"


def _holds(form_input: FormInput, value: Any) -> bool:
    if form_input.input_type == FormInputType.FILE_UPLOAD:
        return True
    try:
        validate_form_value(form_input, value)
    except ValueError:
        return False
    return True


def _as_text(form_input: FormInput) -> FormInput:
    """A number, email, date or pick-one field can't hold two values, so on this lead it becomes plain text."""
    is_text = form_input.input_type in {FormInputType.TEXT, FormInputType.TEXT_AREA}
    return form_input.model_copy(update={
        "input_type": form_input.input_type if is_text else FormInputType.TEXT,
        "validation": None,
        "options": None,
        "values": None,
    })
