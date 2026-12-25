"""Merging two leads of a form: what is kept, which fields turn into text, and what is left behind."""

import pytest

from src.form_models import FormInput, FormInputType, FormInputValidation, FormInputValidationFormat
from src.leads.errors import LeadsError
from src.leads.models import CaptureFilters, CreateLeadFormRequest, MergeCapturesRequest
from src.leads.repository import CaptureChanged
from src.leads.service import LeadsService
from tests.mock_data import LeadsPlan as Plan
from tests.test_leads_files import PDF, stored_keys, widget  # noqa: F401
from tests.test_leads_service import ACCOUNT, owner_testing, visitor

INPUTS = [
    FormInput(input_type=FormInputType.TEXT, name="name", label="Name"),
    FormInput(input_type=FormInputType.TEXT, name="budget", label="Budget", attr={"optional": "true"},
              validation=FormInputValidation(format=FormInputValidationFormat.NUMBER)),
    FormInput(input_type=FormInputType.SELECT, name="plan", label="Plan", values=["basic", "pro"],
              attr={"optional": "true"}),
    FormInput(input_type=FormInputType.TEXT, name="company", label="Company", attr={"optional": "true"}),
]


@pytest.fixture
def leads(dynamodb_table) -> LeadsService:
    service = LeadsService(limits=Plan())
    service.create_form(ACCOUNT, "owner-1", CreateLeadFormRequest(slug="quote", name="Quote", form_inputs=INPUTS))
    return service


def lead(leads, actor: str, **answers):
    return leads.capture("quote", answers, visitor(actor)).capture


def merge(leads, first, second, **choices):
    return leads.merge_captures(ACCOUNT, first.capture_id, MergeCapturesRequest(source_id=second.capture_id,
                                                                                choices=choices))


def test_fields_are_combined_and_the_merged_in_lead_is_removed(leads):
    first = lead(leads, "a", name="Jane", budget="100")
    second = lead(leads, "b", name="Jane", company="Acme")

    merged = merge(leads, first, second)

    assert merged.answers == {"name": "Jane", "budget": "100", "company": "Acme"}
    assert leads.get_capture(ACCOUNT, first.capture_id).answers == merged.answers
    assert [c.capture_id for c in leads.list_captures(ACCOUNT, CaptureFilters(), limit=10).items] == [first.capture_id]
    assert leads.list_forms(ACCOUNT)[0].capture_count == 1


@pytest.mark.parametrize(("choice", "name"), [("first", "Jane"), ("second", "Janet"), ("both", "Jane, Janet")])
def test_a_disagreement_is_settled_by_the_choice(leads, choice, name):
    merged = merge(leads, lead(leads, "a", name="Jane"), lead(leads, "b", name="Janet"), name=choice)

    assert merged.answers["name"] == name


def test_keeping_both_turns_a_field_that_holds_one_value_into_text(leads):
    first = lead(leads, "a", name="Jane", budget="100", plan="basic")
    second = lead(leads, "b", name="Jane", budget="250", plan="pro")

    merged = merge(leads, first, second, budget="both", plan="both")

    stored = leads.get_capture(ACCOUNT, merged.capture_id)
    assert (stored.answers["budget"], stored.answers["plan"]) == ("100, 250", "basic, pro")
    inputs = {i.name: i for i in stored.form_inputs}
    assert inputs["budget"].input_type == inputs["plan"].input_type == FormInputType.TEXT
    assert inputs["budget"].validation is None
    assert leads.list_forms(ACCOUNT)[0].form_inputs[1].validation.format == FormInputValidationFormat.NUMBER


def test_picking_one_number_keeps_it_a_number(leads):
    merged = merge(leads, lead(leads, "a", name="J", budget="1"), lead(leads, "b", name="J", budget="2"),
                   budget="second")

    assert merged.form_inputs[1].validation.format == FormInputValidationFormat.NUMBER


def test_an_undecided_field_changes_nothing(leads):
    first, second = lead(leads, "a", name="Jane"), lead(leads, "b", name="Janet")

    with pytest.raises(LeadsError) as refused:
        merge(leads, first, second)

    assert refused.value.code == "MERGE_CHOICE_NEEDED"
    assert leads.get_capture(ACCOUNT, second.capture_id).answers == {"name": "Janet"}


def test_only_leads_of_one_form_and_kind_merge(leads):
    leads.create_form(ACCOUNT, "owner-1", CreateLeadFormRequest(slug="other", name="Other", form_inputs=INPUTS))
    first = lead(leads, "a", name="Jane")
    other = leads.capture("other", {"name": "Jane"}, visitor()).capture
    test_lead = leads.capture("quote", {"name": "Jane"}, owner_testing()).capture

    for second, code in [(other, "DIFFERENT_FORMS"), (test_lead, "TEST_LEAD"), (first, "SAME_LEAD")]:
        with pytest.raises(LeadsError) as refused:
            merge(leads, first, second)
        assert refused.value.code == code


def test_a_lead_that_changed_meanwhile_is_not_overwritten(leads):
    first, second = lead(leads, "a", name="Jane"), lead(leads, "b", name="Jane", company="Acme")
    stale = first.model_copy(update={"answers": {"name": "Old"}, "updated_at": first.created_at})

    with pytest.raises(CaptureChanged):
        leads.repository.merge_captures(stale, stale, absorbed=second)

    assert leads.get_capture(ACCOUNT, second.capture_id).answers["company"] == "Acme"


@pytest.mark.parametrize(("choice", "kept"), [("first", [0]), ("second", [1]), ("both", [0, 1])])
def test_files_follow_the_choice(widget, choice, kept):  # noqa: F811
    captures = []
    for name in ("first", "second"):
        conversation_id = widget.conversation()
        file_id = widget.upload(conversation_id, PDF).json()["file_id"]
        captures.append(LeadsService().capture(
            "claim", {"name": "Jane", "evidence": [file_id]}, widget.origin(conversation_id)
        ).capture)
    first, second = captures

    merged = LeadsService().merge_captures(
        widget.account_id, first.capture_id,
        MergeCapturesRequest(source_id=second.capture_id, choices={"evidence": choice}),
    )

    ids = [captures[index].files[0].file_id for index in kept]
    assert [file.file_id for file in merged.files] == ids
    assert stored_keys() == sorted(f"leads/{widget.account_id}/{first.capture_id}/{file_id}.pdf" for file_id in ids)
