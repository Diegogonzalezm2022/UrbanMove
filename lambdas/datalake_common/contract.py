import json
import re
from datetime import datetime, timezone
from uuid import UUID


EVENT_TYPES = frozenset(
    {
        "UserRegistered",
        "VehiclePurchased",
        "VehicleReserved",
        "ReservationCancelled",
        "ReservationExpired",
        "RideStarted",
        "RideFinished",
        "VehicleBatteryLow",
        "VehicleWithdrawnForMaintenance",
        "VehicleReturnedToService",
        "DemandHotspotDetected",
        "RelocationOrderCreated",
        "RelocationOrderCompleted",
    }
)

EVENT_DOMAINS = {
    "UserRegistered": "users",
    "VehiclePurchased": "fleet",
    "VehicleReserved": "reservations",
    "ReservationCancelled": "reservations",
    "ReservationExpired": "reservations",
    "RideStarted": "rides",
    "RideFinished": "rides",
    "VehicleBatteryLow": "fleet",
    "VehicleWithdrawnForMaintenance": "maintenance",
    "VehicleReturnedToService": "maintenance",
    "DemandHotspotDetected": "demand",
    "RelocationOrderCreated": "relocation",
    "RelocationOrderCompleted": "relocation",
}

SOURCE_PATTERN = re.compile(r"^[a-z][a-z0-9-]{0,62}$")
TIMESTAMP_PATTERN = re.compile(
    r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$"
)
REQUIRED_FIELDS = {
    "event_id",
    "timestamp",
    "source",
    "event_type",
    "schema_version",
    "correlation_id",
    "data",
}


class EventValidationError(ValueError):
    pass


def _event_time(value):
    if not isinstance(value, str) or not TIMESTAMP_PATTERN.fullmatch(value):
        raise EventValidationError("timestamp must be an ISO 8601 date-time")
    try:
        event_time = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as error:
        raise EventValidationError("timestamp must be an ISO 8601 date-time") from error
    if event_time.tzinfo is None or event_time.utcoffset() is None:
        raise EventValidationError("timestamp must include a timezone")
    return event_time.astimezone(timezone.utc)


def normalize_event(envelope):
    if not isinstance(envelope, dict) or not isinstance(envelope.get("detail"), dict):
        raise EventValidationError("EventBridge detail must be an object")

    detail = envelope["detail"]
    missing = REQUIRED_FIELDS.difference(detail)
    if missing:
        raise EventValidationError(f"Missing required fields: {', '.join(sorted(missing))}")
    unexpected = set(detail).difference(REQUIRED_FIELDS)
    if unexpected:
        raise EventValidationError(f"Unexpected fields: {', '.join(sorted(unexpected))}")

    try:
        event_id = str(UUID(detail["event_id"]))
        correlation_id = str(UUID(detail["correlation_id"]))
    except (AttributeError, TypeError, ValueError) as error:
        raise EventValidationError("event_id and correlation_id must be UUIDs") from error

    if detail["schema_version"] != "1.0":
        raise EventValidationError("Unsupported schema_version")
    if not isinstance(detail["event_type"], str) or detail["event_type"] not in EVENT_TYPES:
        raise EventValidationError("Unsupported event_type")
    if not isinstance(detail["source"], str) or not SOURCE_PATTERN.fullmatch(detail["source"]):
        raise EventValidationError("source must be a lowercase service identifier")
    if envelope.get("source") != f"com.urbanmove.{detail['source']}":
        raise EventValidationError("EventBridge source must match the detail producer")
    if envelope.get("detail-type") != "UrbanMoveDomainEvent":
        raise EventValidationError("Unsupported EventBridge detail-type")
    if not isinstance(detail["data"], dict):
        raise EventValidationError("data must be an object")

    event_time = _event_time(detail["timestamp"])
    return {
        "event_id": event_id,
        "timestamp": event_time.isoformat(timespec="microseconds").replace("+00:00", "Z"),
        "source": detail["source"],
        "event_type": detail["event_type"],
        "schema_version": detail["schema_version"],
        "correlation_id": correlation_id,
        "data": detail["data"],
    }


def partition_paths(event):
    event_time = _event_time(event["timestamp"])
    date_parts = (
        f"year={event_time:%Y}",
        f"month={event_time:%m}",
        f"day={event_time:%d}",
    )
    raw = "/".join((*date_parts, f"event_type={event['event_type']}", f"source={event['source']}"))
    trusted = "/".join((f"event_type={event['event_type']}", *date_parts, f"source={event['source']}"))
    curated = "/".join((f"domain={EVENT_DOMAINS[event['event_type']]}", *date_parts, f"source={event['source']}"))
    return raw, trusted, curated


def curated_record(event):
    event_time = _event_time(event["timestamp"])
    return {
        "event_id": event["event_id"],
        "timestamp": event["timestamp"],
        "event_date": event_time.date().isoformat(),
        "source": event["source"],
        "event_type": event["event_type"],
        "schema_version": event["schema_version"],
        "correlation_id": event["correlation_id"],
        "domain": EVENT_DOMAINS[event["event_type"]],
        "data": event["data"],
    }


def json_line(value):
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False).encode("utf-8") + b"\n"
