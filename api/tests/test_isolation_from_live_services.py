"""The suite must behave the same whatever credentials the developer's shell holds (see conftest)."""

from src.config import settings


def test_no_test_can_reach_a_paid_or_shared_service():
    assert not settings.is_pinecone_configured()
    assert not (settings.pinecone_api_key or settings.pinecone_host or settings.pinecone_index)
    assert not settings.stripe_secret_key
    assert not (settings.mailjet_api_key or settings.mailjet_secret_key)
