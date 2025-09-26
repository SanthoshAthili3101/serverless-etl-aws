Serverless ETL: S3 → SQS → Lambda → DynamoDB
A production‑ready, idempotent, and observable serverless pipeline that ingests newline‑delimited JSON (NDJSON) files from S3, fans out records via SQS, and writes them to DynamoDB using a worker Lambda guarded by Lambda Powertools Idempotency.

Overview
Source data: NDJSON files uploaded to an S3 bucket under incoming/ with .json suffix.

Parser Lambda: Reads the S3 object, parses records, and enqueues them to the main SQS queue with an IdempotencyKey attribute per record.

Worker Lambda: Consumes SQS messages, applies idempotency, and writes unique items to a DynamoDB table with a conditional put.

Reliability: SQS redrive policy with a DLQ; partial batch responses ensure successful items are not retried.

Observability: CloudWatch alarms for DLQ visibility and Lambda Errors/Throttles; structured logs at INFO level.

Architecture
text
S3 (incoming/*.json)
        │ ObjectCreated
        ▼
Parser Lambda (Python 3.11)
  - Reads file
  - Parses NDJSON / JSON array / single object
  - Sends messages (IdempotencyKey per line)
        │
        ▼
SQS Main Queue  ──▶ DLQ (redrive after maxReceiveCount)
        │ Lambda event source mapping (ReportBatchItemFailures)
        ▼
Worker Lambda (Python 3.11)
  - Powertools Idempotency (DynamoDB ledger)
  - Conditional PutItem
        │
        ▼
DynamoDB (records table)
Key features
Idempotency: Worker short‑circuits re‑deliveries using a DynamoDB ledger; conditional writes also prevent duplicates at the table layer.

Partial batch responses: Only failed SQS messages are retried.

Least privilege IAM: Parser can read S3 and send SQS; worker can receive SQS and write DynamoDB.

Alarms: DLQ visible messages, worker Errors, worker Throttles.

Windows‑friendly packaging steps and optional Lambda Layer for Powertools.

Prerequisites
AWS account with permissions to create S3, SQS, Lambda, IAM, DynamoDB, and CloudWatch resources.

Terraform v1.5+ installed locally.

Python 3.11 locally for packaging parity, or use the official Lambda Layer for Powertools.

AWS CLI configured with credentials and default region where resources are created.

Repository structure
text
serverless-etl-aws/
├─ infra/
│  └─ main.tf                  # Terraform for all resources
├─ lambdas/
│  ├─ parser/
│  │  └─ handler.py            # S3 -> SQS fanout with logging
│  └─ worker/
│     └─ handler.py            # SQS -> DynamoDB with idempotency & logging
├─ .gitignore
├─ .terraformignore
└─ README.md
Configuration
Terraform variables to provide (example via tfvars or environment):

project: short project slug, e.g., serverless-etl.

env: environment name, e.g., dev.

Terraform will generate a random suffix and derive resource names:

S3 ingest bucket: serverless-etl-<env>-<suffix>-ingest

SQS queues: serverless-etl-<env>-<suffix>-queue and ...-dlq

DynamoDB tables: serverless-etl-<env>-<suffix>-records and ...-idem

Lambda environment variables:

Parser: QUEUE_URL

Worker: RECORDS_TABLE, IDEMPOTENCY_TABLE

Lambda code
Parser (lambdas/parser/handler.py)
Reads S3 object, logs processing, supports NDJSON, JSON arrays, and single objects, batches sends to SQS (10 per batch), and sets MessageAttributes.IdempotencyKey.

Key behaviors:

Log event, object path, and batches sent.

Keep code resilient to blank lines or trailing newlines.

Worker (lambdas/worker/handler.py)
Consumes SQS, registers Lambda context with idempotency config, uses idempotent_function on a helper that accepts the full SQS record via a keyword argument record.

Extracts idempotency key from record.messageAttributes.IdempotencyKey.stringValue.

Writes item to DynamoDB with ConditionExpression attribute_not_exists(pk).

Key behaviors:

Log each messageId and processing outcome.

Derive pk from id, email, or sku; fallback to source_key:i pattern.

Configure persistence layer to match the idempotency table’s key and TTL attribute names.

Packaging Lambdas (Windows PowerShell)
Two approaches exist for Powertools in the worker:

Use the official Lambda Layer (recommended)

Avoid bundling the library; attach the layer to the worker function.

Example layer ARNs for us‑east‑1 (Python 3.11):

x86_64: arn:aws:lambda:us-east-1:017000801446:layer:AWSLambdaPowertoolsPythonV3-python311-x86_64:23

arm64: arn:aws:lambda:us-east-1:017000801446:layer:AWSLambdaPowertoolsPythonV3-python311-arm64:23

Vendor Powertools into the worker zip

From lambdas/worker:

Remove-Item handler.zip -ErrorAction Ignore

Remove-Item -Recurse -Force python -ErrorAction Ignore

New-Item -ItemType Directory -Path python | Out-Null

python -m pip install --target .\python --upgrade aws-lambda-powertools==2.30.0

Test-Path .\python\aws_lambda_powertools_init_.py # ensure True

Compress-Archive -Path handler.py, python -DestinationPath handler.zip -Force

From lambdas/parser:

Compress-Archive -Path handler.py -DestinationPath handler.zip -Force

Zip root must contain handler.py (and python/ for worker if vendored). Do not add extra parent folders.

Deploy with Terraform
Ensure handler.zip files exist in:

lambdas/parser/handler.zip

lambdas/worker/handler.zip (if not using a layer)

Optionally add the Powertools layer ARN to the worker Lambda in Terraform and remove vendoring if using the layer.

Initialize and apply:

terraform init

terraform plan

terraform apply

Confirm the email subscription for the SNS alarm topic if configured.

Test end‑to‑end
Prepare NDJSON test file (incoming/sample.json):

text
{"id":"u-1001","name":"Alice","email":"alice@example.com","amount":125.50}
{"id":"u-1002","name":"Bob","email":"bob@example.com","amount":89.00}
{"id":"u-1003","name":"Carol","email":"carol@example.com","amount":42.25}
{"id":"u-1004","name":"Alice1","email":"alice@example.com","amount":125.50}
{"id":"u-1005","name":"Bob1","email":"bob@example.com","amount":89.00}
{"id":"u-1006","name":"Carol1","email":"carol@example.com","amount":42.25}
Upload to S3 with the exact prefix/suffix filter:

aws s3 cp incoming/sample.json s3://<ingest-bucket>/incoming/sample.json

Observe:

Parser logs show object read and SQS SendMessageBatch calls.

SQS visible messages spike then drain as the worker processes.

Worker logs show processed messages; DynamoDB records table contains items keyed by id.

Re‑upload the same file; no duplicates should appear (idempotency + conditional writes).

Monitoring and alarms
DLQ alarm: fires if ApproximateNumberOfMessagesVisible > 0.

Worker alarms: Errors > 0; Throttles > 0.

Optional queue backlog: AgeOfOldestMessage rising indicates consumer lag.

Troubleshooting using metrics and logs:

If parser invoked but SQS shows 0 messages, check parser IAM permissions and QUEUE_URL.

If messages retry repeatedly, check worker logs for exceptions and confirm partial batch responses are returned.

If DLQ accumulates, inspect failed messages and redrive after fixing the worker.

Idempotency details
SQS message attribute IdempotencyKey is set in the parser for each record (e.g., ETag:index or a stable id).

Worker reads the key at messageAttributes.IdempotencyKey.stringValue via IdempotencyConfig.event_key_jmespath.

DynamoDBPersistenceLayer stores entries keyed by idempotency_key with TTL field expiration.

On re‑delivery, Powertools returns a cached result or short‑circuits, preventing side effects.

Recommended worker shape:

Use idempotent_function on a helper that accepts the full record via keyword argument.

Call config.register_lambda_context(context) in the handler at the start of each batch.

Troubleshooting
ImportModuleError: No module named aws_lambda_powertools

Use the official layer, or vendor correctly into a top‑level python/ folder in the zip, not nested deeper.

JSONDecodeError in parser

Ensure NDJSON (one JSON object per line) or switch to array parsing path.

TypeError: process_message() missing positional argument: 'context'

Replace @idempotent with @idempotent_function, pass record=rec, and call config.register_lambda_context(context).

Items not written to DynamoDB

Check IAM for dynamodb:PutItem/ConditionCheckItem and confirm table names in environment variables.

Operations runbook
Redrive DLQ messages:

Fix the worker, then use “Start DLQ redrive” to move messages back to the main queue; idempotency prevents duplicates.

In‑flight messages:

No action required; they reappear after the visibility timeout and will be retried.

Purge queue during development:

Use SQS Purge to clear all messages; this cannot be undone and may take up to ~60 seconds.

Security considerations
IAM least privilege for parser and worker roles.

SQS managed SSE enabled on queues; consider KMS CMKs if required by policy.

Consider KMS for DynamoDB encryption with CMKs if needed.

Avoid putting secrets in Lambda environment variables; use AWS Secrets Manager if credentials are required.

Cost notes
S3 PUT/GET and storage for ingest objects.

SQS requests and payload size.

Lambda invocations, duration, and concurrency.

DynamoDB on-demand reads/writes and storage.

CloudWatch logs and alarms.

Ignore files
.gitignore includes Terraform state dirs, tfvars, Lambda zips, Python caches/venvs, and editor/OS files.

.terraformignore excludes local caches and artifacts from remote runs; keep handler.zip included only if remote runs depend on local packaging.

Cleanup
Remove stacks and data:

Empty the S3 bucket or delete versions if versioning is enabled.

terraform destroy

Ensure DLQ and tables are empty before destroy to avoid residual charges.
