# import os, json, boto3, traceback
# from aws_lambda_powertools.utilities.idempotency import (
#     IdempotencyConfig, DynamoDBPersistenceLayer, idempotent,
# )

# # ---------- env / clients ----------
# RECORDS_TABLE     = os.environ["RECORDS_TABLE"]
# IDEMPOTENCY_TABLE = os.environ["IDEMPOTENCY_TABLE"]

# dynamodb      = boto3.resource("dynamodb")
# records_table = dynamodb.Table(RECORDS_TABLE)

# # ---------- idempotency ----------
# persistence_layer = DynamoDBPersistenceLayer(table_name=IDEMPOTENCY_TABLE)
# config            = IdempotencyConfig(
#     event_key_jmespath="MessageAttributes.IdempotencyKey.StringValue",
#     expires_after_seconds=7 * 24 * 3600,          # 7-day ledger TTL
# )

# # ---------- helpers ----------
# def derive_pk(item: dict) -> str:
#     for key in ("id", "email", "sku"):
#         if key in item and item[key]:
#             return str(item[key])
#     return f"{item.get('source_key','?')}:{item.get('i','0')}"

# def put_record(item: dict):
#     pk = derive_pk(item)
#     records_table.put_item(
#         Item={"pk": pk, "payload": item},
#         ConditionExpression="attribute_not_exists(pk)",
#     )

# @idempotent(persistence_store=persistence_layer, config=config)
# def process(item: dict):
#     put_record(item)

# # ---------- handler ----------
# def handler(event, _):
#     failures = []

#     for rec in event.get("Records", []):
#         msg_id = rec["messageId"]
#         try:
#             body = json.loads(rec["body"])
#             process(body)
#             print(f"✓ processed {msg_id}")
#         except Exception:
#             print(f"✗ failed {msg_id}\n{traceback.format_exc()}")
#             failures.append({"itemIdentifier": msg_id})

#     return {"batchItemFailures": failures}


import os
import json
import boto3
import logging
import traceback
from aws_lambda_powertools.utilities.idempotency import (
    IdempotencyConfig,
    DynamoDBPersistenceLayer,
    idempotent_function,
)

logger = logging.getLogger()
logger.setLevel(logging.INFO)

RECORDS_TABLE     = os.environ["RECORDS_TABLE"]
IDEMPOTENCY_TABLE = os.environ["IDEMPOTENCY_TABLE"]

dynamodb      = boto3.resource("dynamodb")
records_table = dynamodb.Table(RECORDS_TABLE)

# Match your DDB schema for the idempotency table
persistence_layer = DynamoDBPersistenceLayer(
    table_name=IDEMPOTENCY_TABLE,
    key_attr="idempotency_key",
    expiry_attr="expiration",
)

# Read key from SQS record.messageAttributes.IdempotencyKey.stringValue
config = IdempotencyConfig(
    event_key_jmespath="messageAttributes.IdempotencyKey.stringValue",
    expires_after_seconds=7 * 24 * 3600,
)

def _derive_pk(item: dict) -> str:
    for candidate in ("id", "email", "sku"):
        v = item.get(candidate)
        if isinstance(v, str) and v:
            return v
    return f"{item.get('source_key','unknown')}:{item.get('i', '0')}"

def _write_item(item: dict):
    pk = _derive_pk(item)
    logger.info("Writing record pk=%s → %s", pk, json.dumps(item))
    records_table.put_item(
        Item={"pk": pk, "payload": item},
        ConditionExpression="attribute_not_exists(pk)",
    )
    logger.info("Write successful for pk=%s", pk)

# Decorate a helper; pass SQS record via keyword arg 'record'
@idempotent_function(
    persistence_store=persistence_layer,
    config=config,
    data_keyword_argument="record",
)
def process_record(*, record: dict):
    body = json.loads(record["body"])
    logger.info("Processing body: %s", json.dumps(body))
    _write_item(body)

def handler(event, context):
    logger.info("=== Worker Lambda invoked ===")
    # Required when using idempotent_function so Powertools can handle timeouts
    config.register_lambda_context(context)
    failures = []

    for rec in event.get("Records", []):
        msg_id = rec["messageId"]
        try:
            logger.info("Handling messageId=%s body=%s", msg_id, rec.get("body"))
            process_record(record=rec)  # keyword argument required
            logger.info("✓ Processed messageId=%s", msg_id)
        except Exception:
            logger.error("✗ Failed to process messageId=%s\n%s", msg_id, traceback.format_exc())
            failures.append({"itemIdentifier": msg_id})

    logger.info("Batch completed with %d failures", len(failures))
    return {"batchItemFailures": failures}
