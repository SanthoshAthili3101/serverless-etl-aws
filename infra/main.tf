########################################
# Random suffix, locals, and tagging   #
########################################

resource "random_id" "suffix" {
  byte_length = 3
}

locals {
  name_prefix = "${var.project}-${var.env}-${random_id.suffix.hex}"
  tags = {
    Project     = var.project
    Environment = var.env
    ManagedBy   = "terraform"
  }
}

########################
# S3 ingestion bucket  #
########################

resource "aws_s3_bucket" "ingest" {
  bucket = "${local.name_prefix}-ingest"
  tags   = local.tags
}

resource "aws_s3_bucket_versioning" "ingest" {
  bucket = aws_s3_bucket.ingest.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "ingest" {
  bucket                  = aws_s3_bucket.ingest.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

########################
# SQS queues (main/DLQ)#
########################

resource "aws_sqs_queue" "etl_dlq" {
  name                       = "${local.name_prefix}-dlq"
  message_retention_seconds  = 1209600 # 14 days
  visibility_timeout_seconds = 60
  tags                       = local.tags
}

resource "aws_sqs_queue" "etl_main" {
  name                        = "${local.name_prefix}-queue"
  visibility_timeout_seconds  = 180
  message_retention_seconds   = 345600 # 4 days
  receive_wait_time_seconds   = 10
  sqs_managed_sse_enabled     = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.etl_dlq.arn
    maxReceiveCount     = 8
  })

  tags = local.tags
}

#####################################
# DynamoDB target + idempotency DDB #
#####################################

resource "aws_dynamodb_table" "records" {
  name         = "${local.name_prefix}-records"
  billing_mode = "PAY_PER_REQUEST"

  hash_key = "pk"
  attribute {
    name = "pk"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }

  tags = local.tags
}

resource "aws_dynamodb_table" "idempotency" {
  name         = "${local.name_prefix}-idem"
  billing_mode = "PAY_PER_REQUEST"

  hash_key = "idempotency_key"
  attribute {
    name = "idempotency_key"
    type = "S"
  }

  ttl {
    attribute_name = "expiration"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }

  tags = local.tags
}

#############################
# IAM roles and policies    #
#############################

data "aws_iam_policy_document" "assume_role_lambda" {
  statement {
    effect = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "parser_role" {
  name               = "${local.name_prefix}-parser-role"
  assume_role_policy = data.aws_iam_policy_document.assume_role_lambda.json
  tags               = local.tags
}

resource "aws_iam_role" "worker_role" {
  name               = "${local.name_prefix}-worker-role"
  assume_role_policy = data.aws_iam_policy_document.assume_role_lambda.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "parser_logs" {
  role       = aws_iam_role.parser_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "worker_logs" {
  role       = aws_iam_role.worker_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Parser: S3 read + SQS send
data "aws_iam_policy_document" "parser_inline" {
  statement {
    sid     = "ReadIngestObjects"
    effect  = "Allow"
    actions = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = [
      "${aws_s3_bucket.ingest.arn}/*"
    ]
  }
  statement {
    sid     = "ListIngestBucket"
    effect  = "Allow"
    actions = ["s3:ListBucket"]
    resources = [aws_s3_bucket.ingest.arn]
  }
  statement {
    sid     = "SendToMainQueue"
    effect  = "Allow"
    actions = ["sqs:SendMessage", "sqs:GetQueueAttributes"]
    resources = [aws_sqs_queue.etl_main.arn]
  }
}

resource "aws_iam_role_policy" "parser_policy" {
  name   = "${local.name_prefix}-parser-inline"
  role   = aws_iam_role.parser_role.id
  policy = data.aws_iam_policy_document.parser_inline.json
}

# Worker: SQS consume + DynamoDB write (records + idempotency)
data "aws_iam_policy_document" "worker_inline" {
  statement {
    sid     = "ConsumeFromQueue"
    effect  = "Allow"
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes",
      "sqs:ChangeMessageVisibility"
    ]
    resources = [aws_sqs_queue.etl_main.arn]
  }
  statement {
    sid     = "WriteDynamoDB"
    effect  = "Allow"
    actions = [
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:DescribeTable",
      "dynamodb:ConditionCheckItem",
      "dynamodb:DeleteItem"
    ]
    resources = [
      aws_dynamodb_table.records.arn,
      aws_dynamodb_table.idempotency.arn
    ]
  }
}

resource "aws_iam_role_policy" "worker_policy" {
  name   = "${local.name_prefix}-worker-inline"
  role   = aws_iam_role.worker_role.id
  policy = data.aws_iam_policy_document.worker_inline.json
}

#############################
# Lambda functions (stubs)  #
#############################

resource "aws_lambda_function" "parser" {
  function_name = "${local.name_prefix}-parser"
  role          = aws_iam_role.parser_role.arn
  handler       = "handler.handler"
  runtime       = "python3.11"
  filename      = "${path.module}/../lambdas/parser/handler.zip"

  environment {
    variables = {
      QUEUE_URL = aws_sqs_queue.etl_main.url
    }
  }

  tags = local.tags
}

resource "aws_lambda_function" "worker" {
  function_name = "${local.name_prefix}-worker"
  role          = aws_iam_role.worker_role.arn
  handler       = "handler.handler"
  runtime       = "python3.11"
  filename      = "${path.module}/../lambdas/worker/handler.zip"
  layers = [
    "arn:aws:lambda:us-east-1:017000801446:layer:AWSLambdaPowertoolsPythonV3-python311-x86_64:23"
  ]

  environment {
    variables = {
      RECORDS_TABLE     = aws_dynamodb_table.records.name
      IDEMPOTENCY_TABLE = aws_dynamodb_table.idempotency.name
    }
  }

  tags = local.tags
}

########################################
# Triggers: S3 -> parser, SQS -> worker
########################################

# Allow S3 to invoke parser Lambda
resource "aws_lambda_permission" "allow_s3_invoke_parser" {
  statement_id  = "AllowS3InvokeParser"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.parser.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.ingest.arn
}

# S3 notifications: object created in 'incoming/' and '.json' files
resource "aws_s3_bucket_notification" "ingest_events" {
  bucket = aws_s3_bucket.ingest.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.parser.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "incoming/"
    filter_suffix       = ".json"
  }

  depends_on = [
    aws_lambda_permission.allow_s3_invoke_parser
  ]
}

# SQS event source mapping with partial batch response
resource "aws_lambda_event_source_mapping" "worker_sqs" {
  event_source_arn                   = aws_sqs_queue.etl_main.arn
  function_name                      = aws_lambda_function.worker.arn
  batch_size                         = 10
  maximum_batching_window_in_seconds = 5
  function_response_types            = ["ReportBatchItemFailures"]
  enabled                            = true
}

#############################
# Alarms and notifications  #
#############################

resource "aws_sns_topic" "alerts" {
  name = "${local.name_prefix}-alerts"
  tags = local.tags
}

# Replace endpoint with a real email and confirm subscription manually
resource "aws_sns_topic_subscription" "alerts_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = "someone@example.com"
}

# DLQ alarm: any visible message triggers
resource "aws_cloudwatch_metric_alarm" "dlq_has_messages" {
  alarm_name          = "${local.name_prefix}-dlq-has-messages"
  alarm_description   = "DLQ has at least 1 visible message"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  threshold           = 0
  metric_name         = "ApproximateNumberOfMessagesVisible"
  namespace           = "AWS/SQS"
  period              = 60
  statistic           = "Sum"

  dimensions = {
    QueueName = aws_sqs_queue.etl_dlq.name
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
  tags          = local.tags
}

# Worker Lambda Errors > 0
resource "aws_cloudwatch_metric_alarm" "worker_errors" {
  alarm_name          = "${local.name_prefix}-worker-errors"
  alarm_description   = "Worker Lambda reporting errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  threshold           = 0
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = 60
  statistic           = "Sum"

  dimensions = {
    FunctionName = aws_lambda_function.worker.function_name
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
  tags          = local.tags
}

# Worker Lambda Throttles > 0
resource "aws_cloudwatch_metric_alarm" "worker_throttles" {
  alarm_name          = "${local.name_prefix}-worker-throttles"
  alarm_description   = "Worker Lambda throttling detected"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  threshold           = 0
  metric_name         = "Throttles"
  namespace           = "AWS/Lambda"
  period              = 60
  statistic           = "Sum"

  dimensions = {
    FunctionName = aws_lambda_function.worker.function_name
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
  tags          = local.tags
}
