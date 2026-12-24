import gzip
import json
import logging
import os
from urllib.parse import unquote_plus

try:
    from lambdas.datalake_common.contract import EventValidationError, json_line, normalize_event, partition_paths
except ModuleNotFoundError:
    from datalake_common.contract import EventValidationError, json_line, normalize_event, partition_paths


LOGGER = logging.getLogger()
LOGGER.setLevel(logging.INFO)


def _s3_client():
    import boto3

    endpoint = os.environ.get("S3_ENDPOINT_URL")
    return boto3.client("s3", **({"endpoint_url": endpoint} if endpoint else {}))


def _put_gzip_object(s3, bucket, key, lines):
    if lines:
        s3.put_object(
            Bucket=bucket,
            Key=key,
            Body=gzip.compress(b"".join(lines)),
            ContentType="application/x-ndjson",
            ContentEncoding="gzip",
        )


def process_raw_object(s3, bucket, key):
    body = s3.get_object(Bucket=bucket, Key=key)["Body"].read()
    if key.endswith(".gz"):
        body = gzip.decompress(body)

    basename = key.rsplit("/", 1)[-1]
    trusted_groups = {}
    quarantined = []
    for line_number, raw_line in enumerate(body.splitlines(), start=1):
        if not raw_line.strip():
            continue
        try:
            event = normalize_event(json.loads(raw_line))
            _, trusted_path, _ = partition_paths(event)
            trusted_key = f"trusted/{trusted_path}/{basename}"
            trusted_groups.setdefault(trusted_key, []).append(json_line(event))
            LOGGER.info(json.dumps({
                "message": "event_promoted_to_trusted",
                "event_id": event["event_id"],
                "correlation_id": event["correlation_id"],
            }))
        except (EventValidationError, json.JSONDecodeError, TypeError, UnicodeDecodeError) as error:
            quarantined.append(json_line({
                "source_object": key,
                "line_number": line_number,
                "error": str(error),
                "record": raw_line.decode("utf-8", errors="replace"),
            }))

    for target_key, lines in trusted_groups.items():
        _put_gzip_object(s3, bucket, target_key, lines)
    _put_gzip_object(s3, bucket, f"quarantine/{basename}", quarantined)


def handle_s3_event(event, context):
    bucket = os.environ["DATALAKE_BUCKET"]
    s3 = _s3_client()
    for notification in event.get("Records", []):
        if notification.get("eventSource") != "aws:s3":
            raise ValueError("Trusted Lambda accepts S3 notifications only")
        object_bucket = notification["s3"]["bucket"]["name"]
        object_key = unquote_plus(notification["s3"]["object"]["key"])
        if object_bucket != bucket or not object_key.startswith("raw/"):
            raise ValueError("Trusted Lambda accepts raw objects only")
        process_raw_object(s3, bucket, object_key)
