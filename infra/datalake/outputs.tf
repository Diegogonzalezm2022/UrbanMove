output "datalake_bucket_name" {
  description = "S3 bucket containing the isolated analytical data lake."
  value       = aws_s3_bucket.datalake.id
}

output "event_bus_name" {
  description = "EventBridge bus to which domain-event producers should publish."
  value       = aws_cloudwatch_event_bus.domain_events.name
}

output "event_bus_arn" {
  description = "ARN of the domain-event EventBridge bus."
  value       = aws_cloudwatch_event_bus.domain_events.arn
}

output "glue_database_name" {
  description = "Glue Data Catalog database crawled from the lake layers."
  value       = aws_glue_catalog_database.analytics.name
}
