# UrbanMove analytical data lake

The lake is an analytical destination, not an operational database. Reservations, rides, users, fleet state, and maintenance workflows continue to use their service-owned transactional stores. Producers publish domain events to the dedicated EventBridge bus; the lake never participates in a transaction or command path.

## Event flow

`services -> EventBridge (urbanmove-domain-events) -> Raw Lambda -> S3 Raw -> Trusted Lambda -> S3 Trusted -> Curated Lambda -> S3 Curated`

The Raw Lambda stores the original EventBridge envelope in compressed newline-delimited JSON. The Trusted Lambda validates the `detail` against the version 1.0 event contract, normalizes timestamps to UTC, and preserves both event and correlation IDs. Invalid records go to `quarantine/`; they are not written to Trusted. The Curated Lambda reads only Trusted records and adds the analytical domain and event date. S3 notifications use separate `raw/` and `trusted/` prefixes, so each output layer triggers only the next transition. S3 notifications and the event pipeline are at-least-once; consumers should deduplicate using `event_id`.

The event contract is in `docs/contracts/analytics-event.schema.json`. Each EventBridge event must use source `com.urbanmove.<service>`, detail type `UrbanMoveDomainEvent`, and place this envelope in `detail`:

```json
{
  "event_id": "b20a0915-9901-4f90-bd66-c480d8386443",
  "timestamp": "2026-09-10T12:30:00Z",
  "source": "rides",
  "event_type": "RideFinished",
  "schema_version": "1.0",
  "correlation_id": "4a725fb7-a44b-464e-a33d-5ca37f7655a1",
  "data": {
    "ride_id": "ride-123"
  }
}
```

Supported `event_type` values are `UserRegistered`, `VehiclePurchased`, `VehicleReserved`, `ReservationCancelled`, `ReservationExpired`, `RideStarted`, `RideFinished`, `VehicleBatteryLow`, `VehicleWithdrawnForMaintenance`, `VehicleReturnedToService`, `DemandHotspotDetected`, `RelocationOrderCreated`, and `RelocationOrderCompleted`. Event-specific `data` schemas remain owned by their producer and can be evolved independently under a versioned event contract.

## S3 layout and analytics

- **Raw:** original bus records at `raw/year=YYYY/month=MM/day=DD/event_type=<type>/source=<service>/`.
- **Trusted:** validated canonical event records at `trusted/event_type=<type>/year=YYYY/month=MM/day=DD/source=<service>/`.
- **Curated:** normalized event facts, grouped by analytical domain at `curated/domain=<domain>/year=YYYY/month=MM/day=DD/source=<service>/`. Domains are `users`, `fleet`, `reservations`, `rides`, `maintenance`, `demand`, and `relocation`.
- **Quarantine:** rejected records and validation reasons at `quarantine/`. Do not expose this prefix to standard analytics consumers.

Each S3 data layer is crawled hourly into the Glue Data Catalog database. Correlation IDs are present in Trusted and Curated rows and are included in structured logs from each layer Lambda; Lambda logs are retained in CloudWatch for 30 days. Consumers can query the catalog through Athena or use Glue ETL to build downstream data marts.

## Deploy and test

### Local development with MiniStack

The devcontainer starts MiniStack alongside the workspace. Rebuild or reopen the
container after changing its configuration, then verify the emulator from the
workspace container:

```sh
curl http://ministack:4566/_ministack/health
```

The workspace uses test-only AWS credentials and sets
`AWS_ENDPOINT_URL=http://ministack:4566` and
`TF_VAR_ministack_endpoint=http://ministack:4566`. The AWS CLI, SDKs, and
Terraform therefore target MiniStack from the workspace. The Lambda transformer
uses `http://localhost:4566` for S3 when deployed locally. The `:full`
MiniStack image is used to enable Athena SQL execution with DuckDB.

Deploy and remove the local stack with:

```sh
terraform -chdir=infra/datalake init
terraform -chdir=infra/datalake plan
terraform -chdir=infra/datalake apply
terraform -chdir=infra/datalake destroy
```

Run `destroy` before stopping MiniStack if you want Terraform state to remain
consistent; the emulator's service state is otherwise ephemeral. From outside
the Compose network, use `http://localhost:4566` instead of the `ministack`
service hostname.

### AWS deployment

From the repository root, configure AWS credentials and run:

```sh
terraform -chdir=infra/datalake init
terraform -chdir=infra/datalake plan
terraform -chdir=infra/datalake apply
```

The default bucket name includes the AWS account and region because S3 names are globally unique. Set `-var="bucket_name=<globally-unique-name>"` to choose another. Grant each producer permission to publish to the output `event_bus_arn`; producers should publish only after their service transaction commits. The Terraform execution identity needs permission to create the listed AWS resources and to package the local transformer. Destroying the stack deletes the bucket only if it is empty; lake data is not automatically expired.

Run the local contract and partition tests with `python -m unittest discover -s tests -v`. The `Data lake` GitHub Actions workflow runs those tests and validates Terraform formatting and configuration on relevant changes.
