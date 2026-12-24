import gzip
import json
import os
import sys
import unittest
import uuid
from io import BytesIO
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from lambdas.datalake_common.contract import (  # noqa: E402
    EVENT_DOMAINS,
    EVENT_TYPES,
    EventValidationError,
    curated_record,
    normalize_event,
    partition_paths,
)
from lambdas.datalake_curated.handler import process_trusted_object  # noqa: E402
from lambdas.datalake_raw.handler import handle_eventbridge_event  # noqa: E402
from lambdas.datalake_trusted.handler import process_raw_object  # noqa: E402


class FakeS3:
    def __init__(self, objects=None):
        self.objects = objects or {}
        self.writes = {}

    def get_object(self, **kwargs):
        return {"Body": BytesIO(self.objects[kwargs["Key"]])}

    def put_object(self, **kwargs):
        self.writes[kwargs["Key"]] = kwargs["Body"]


class DataLakeLayerTests(unittest.TestCase):
    def setUp(self):
        self.detail = {
            "event_id": str(uuid.uuid4()),
            "timestamp": "2026-09-10T12:30:00-04:00",
            "source": "rides",
            "event_type": "RideFinished",
            "schema_version": "1.0",
            "correlation_id": str(uuid.uuid4()),
            "data": {"ride_id": "ride-123", "duration_seconds": 420},
        }
        self.envelope = {
            "source": "com.urbanmove.rides",
            "detail-type": "UrbanMoveDomainEvent",
            "detail": self.detail,
        }

    def test_normalizes_timestamp_and_preserves_correlation(self):
        normalized = normalize_event(self.envelope)
        self.assertEqual(normalized["timestamp"], "2026-09-10T16:30:00.000000Z")
        self.assertEqual(normalized["correlation_id"], self.detail["correlation_id"])

    def test_contract_allowlist_matches_public_schema(self):
        schema = json.loads((ROOT / "docs/contracts/analytics-event.schema.json").read_text(encoding="utf-8"))
        self.assertEqual(set(schema["properties"]["event_type"]["enum"]), EVENT_TYPES)
        self.assertEqual(set(EVENT_DOMAINS), EVENT_TYPES)
        self.assertEqual(set(schema["required"]), {
            "event_id", "timestamp", "source", "event_type", "schema_version", "correlation_id", "data"
        })

    def test_rejects_invalid_contract(self):
        with self.assertRaises(EventValidationError):
            normalize_event({**self.envelope, "detail": {**self.detail, "schema_version": "9.0"}})
        with self.assertRaises(EventValidationError):
            normalize_event({**self.envelope, "detail": {**self.detail, "timestamp": "2026-09-10T12:30:00"}})
        with self.assertRaises(EventValidationError):
            normalize_event({**self.envelope, "source": "com.urbanmove.reservations"})
        with self.assertRaises(EventValidationError):
            normalize_event({**self.envelope, "detail-type": "OtherEvent"})

    def test_partition_paths_and_curated_projection(self):
        normalized = normalize_event(self.envelope)
        raw, trusted, curated = partition_paths(normalized)
        self.assertEqual(raw, "year=2026/month=09/day=10/event_type=RideFinished/source=rides")
        self.assertEqual(trusted, "event_type=RideFinished/year=2026/month=09/day=10/source=rides")
        self.assertEqual(curated, "domain=rides/year=2026/month=09/day=10/source=rides")
        self.assertEqual(curated_record(normalized)["event_date"], "2026-09-10")

    @patch("lambdas.datalake_raw.handler._s3_client")
    def test_raw_lambda_stores_original_envelope(self, client_factory):
        s3 = FakeS3()
        client_factory.return_value = s3
        with patch.dict(os.environ, {"DATALAKE_BUCKET": "lake"}, clear=True):
            handle_eventbridge_event(self.envelope, None)

        self.assertEqual(len(s3.writes), 1)
        key, body = next(iter(s3.writes.items()))
        self.assertTrue(key.startswith("raw/year=2026/month=09/day=10/"))
        self.assertEqual(json.loads(gzip.decompress(body)), self.envelope)

    def test_trusted_lambda_promotes_valid_and_quarantines_invalid(self):
        valid_line = json.dumps(self.envelope).encode("utf-8")
        invalid_line = json.dumps({**self.envelope, "detail": {**self.detail, "schema_version": "9.0"}}).encode("utf-8")
        source_key = "raw/year=2026/month=09/day=10/event_type=RideFinished/source=rides/batch.json.gz"
        s3 = FakeS3({source_key: gzip.compress(valid_line + b"\n" + invalid_line + b"\n")})

        process_raw_object(s3, "lake", source_key)

        self.assertEqual(len([key for key in s3.writes if key.startswith("trusted/")]), 1)
        self.assertIn("quarantine/batch.json.gz", s3.writes)
        trusted = next(body for key, body in s3.writes.items() if key.startswith("trusted/"))
        self.assertEqual(json.loads(gzip.decompress(trusted))["event_id"], self.detail["event_id"])

    def test_curated_lambda_projects_only_trusted_records(self):
        trusted_event = normalize_event(self.envelope)
        source_key = "trusted/event_type=RideFinished/year=2026/month=09/day=10/source=rides/batch.json.gz"
        s3 = FakeS3({source_key: gzip.compress(json.dumps(trusted_event).encode("utf-8"))})

        process_trusted_object(s3, "lake", source_key)

        self.assertEqual(len(s3.writes), 1)
        key, body = next(iter(s3.writes.items()))
        self.assertTrue(key.startswith("curated/domain=rides/"))
        self.assertEqual(json.loads(gzip.decompress(body))["domain"], "rides")
        self.assertEqual(json.loads(gzip.decompress(body))["event_date"], "2026-09-10")

    def test_each_s3_lambda_rejects_the_wrong_layer(self):
        notification = {
            "Records": [{
                "eventSource": "aws:s3",
                "s3": {"bucket": {"name": "lake"}, "object": {"key": "trusted/file.gz"}},
            }]
        }
        with patch.dict(os.environ, {"DATALAKE_BUCKET": "lake"}, clear=True):
            with patch("lambdas.datalake_trusted.handler._s3_client", return_value=Mock()):
                with self.assertRaises(ValueError):
                    from lambdas.datalake_trusted.handler import handle_s3_event
                    handle_s3_event(notification, None)

    def test_s3_endpoint_can_be_configured_for_each_lambda(self):
        fake_boto3 = SimpleNamespace(client=Mock())
        for module_name in (
            "lambdas.datalake_raw.handler",
            "lambdas.datalake_trusted.handler",
            "lambdas.datalake_curated.handler",
        ):
            with self.subTest(module=module_name):
                with patch.dict(sys.modules, {"boto3": fake_boto3}), patch.dict(
                    os.environ, {"S3_ENDPOINT_URL": "http://localhost:4566"}, clear=True
                ):
                    module = __import__(module_name, fromlist=["_s3_client"])
                    module._s3_client()
        self.assertEqual(fake_boto3.client.call_count, 3)
        fake_boto3.client.assert_called_with("s3", endpoint_url="http://localhost:4566")


if __name__ == "__main__":
    unittest.main()
