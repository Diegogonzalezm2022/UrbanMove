import gzip
import json
import logging
import os
from urllib.parse import unquote_plus

try:
    from lambdas.datalake_common.contract import EventValidationError, curated_record, json_line, partition_paths
except ModuleNotFoundError:
    from datalake_common.contract import EventValidationError, curated_record, json_line, partition_paths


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


def process_trusted_object(s3, bucket, key):
    body = s3.get_object(Bucket=bucket, Key=key)["Body"].read()
    if key.endswith(".gz"):
        body = gzip.decompress(body)

    basename = key.rsplit("/", 1)[-1]
    curated_groups = {}
    for raw_line in body.splitlines():
        if not raw_line.strip():
            continue
        try:
            event = json.loads(raw_line)
            _, _, curated_path = partition_paths(event)
            curated_key = f"curated/{curated_path}/{basename}"
            curated_groups.setdefault(curated_key, []).append(json_line(curated_record(event)))
            LOGGER.info(json.dumps({
                "message": "event_projected_to_curated",
                "event_id": event["event_id"],
                "correlation_id": event["correlation_id"],
            }))
        except (EventValidationError, json.JSONDecodeError, KeyError, TypeError, ValueError) as error:
            LOGGER.error(json.dumps({"message": "trusted_record_rejected", "source_object": key, "error": str(error)}))

    for target_key, lines in curated_groups.items():
        _put_gzip_object(s3, bucket, target_key, lines)


def handle_s3_event(event, context):
    bucket = os.environ["DATALAKE_BUCKET"]
    s3 = _s3_client()
    for notification in event.get("Records", []):
        if notification.get("eventSource") != "aws:s3":
            raise ValueError("Curated Lambda accepts S3 notifications only")
        object_bucket = notification["s3"]["bucket"]["name"]
        object_key = unquote_plus(notification["s3"]["object"]["key"])
        if object_bucket != bucket or not object_key.startswith("trusted/"):
            raise ValueError("Curated Lambda accepts trusted objects only")
        process_trusted_object(s3, bucket, object_key)
