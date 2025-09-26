output "name_prefix" {
  description = "Standard name prefix for all resources"
  value       = local.name_prefix
}

output "s3_ingest_bucket" {
  value       = aws_s3_bucket.ingest.bucket
  description = "Ingestion bucket name"
}

output "sqs_main_url" {
  value       = aws_sqs_queue.etl_main.url
  description = "Main SQS queue URL"
}

output "sqs_dlq_url" {
  value       = aws_sqs_queue.etl_dlq.url
  description = "DLQ URL"
}

output "dynamodb_records_name" {
  value       = aws_dynamodb_table.records.name
  description = "Records table name"
}

output "dynamodb_idempotency_name" {
  value       = aws_dynamodb_table.idempotency.name
  description = "Idempotency table name"
}
