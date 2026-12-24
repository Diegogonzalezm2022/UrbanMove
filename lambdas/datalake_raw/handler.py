import gzip
import json
import logging
import os

try:
    from lambdas.datalake_common.contract import normalize_event, partition_paths
except ModuleNotFoundError:
    from datalake_common.contract import normalize_event, partition_paths


LOGGER = logging.getLogger()
LOGGER.setLevel(logging.INFO)


def _s3_client():
    import boto3

    endpoint = os.environ.get("S3_ENDPOINT_URL")
    return boto3.client("s3", **({"endpoint_url": endpoint} if endpoint else {}))


def handle_eventbridge_event(event, context):
    bucket = os.environ["DATALAKE_BUCKET"]
    normalized = normalize_event(event)
    raw_path, _, _ = partition_paths(normalized)
    key = f"raw/{raw_path}/{normalized['event_id']}.json.gz"
    _s3_client().put_object(
        Bucket=bucket,
        Key=key,
        Body=gzip.compress(json.dumps(event, separators=(",", ":"), ensure_ascii=False).encode("utf-8") + b"\n"),
        ContentType="application/x-ndjson",
        ContentEncoding="gzip",
    )
    LOGGER.info(json.dumps({
        "message": "raw_event_stored",
        "event_id": normalized["event_id"],
        "correlation_id": normalized["correlation_id"],
        "source_object": key,
    }))
