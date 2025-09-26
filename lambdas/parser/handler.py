# import os
# import csv
# import json
# import boto3
# from urllib.parse import unquote_plus

# s3 = boto3.client("s3")
# sqs = boto3.client("sqs")

# QUEUE_URL = os.environ["QUEUE_URL"]

# def _iter_records_from_body(body_bytes: bytes, key: str):
#     # Heuristic: .json -> each line a JSON object; .csv -> header-based dicts
#     if key.lower().endswith(".json"):
#         for i, line in enumerate(body_bytes.splitlines()):
#             if not line.strip():
#                 continue
#             rec = json.loads(line)
#             yield i, rec
#     else:
#         text = body_bytes.decode("utf-8")
#         reader = csv.DictReader(text.splitlines())
#         for i, row in enumerate(reader):
#             yield i, row

# def handler(event, context):
#     # S3 event may have multiple records (multi-put)
#     for rec in event.get("Records", []):
#         bucket = rec["s3"]["bucket"]["name"]
#         key = unquote_plus(rec["s3"]["object"]["key"])
#         obj = s3.get_object(Bucket=bucket, Key=key)
#         body = obj["Body"].read()
#         etag = obj.get("ETag", "").strip('"') or "noetag"

#         # Stream into SQS; basic validation + idempotency key per record
#         entries = []
#         for idx, item in _iter_records_from_body(body, key):
#             idem_key = f"{etag}:{idx}"
#             message_body = json.dumps({"source_key": key, "i": idx, "item": item})
#             entries.append({
#                 "Id": str(idx),
#                 "MessageBody": message_body,
#                 "MessageAttributes": {
#                     "IdempotencyKey": {"StringValue": idem_key, "DataType": "String"}
#                 }
#             })
#             # SQS send supports max 10 per batch
#             if len(entries) == 10:
#                 sqs.send_message_batch(QueueUrl=QUEUE_URL, Entries=entries)
#                 entries = []
#         if entries:
#             sqs.send_message_batch(QueueUrl=QUEUE_URL, Entries=entries)

#     return {"status": "ok"}


# import os, csv, json, boto3
# from urllib.parse import unquote_plus

# s3  = boto3.client("s3")
# sqs = boto3.client("sqs")
# QUEUE_URL = os.environ["QUEUE_URL"]            # set by Terraform

# # ---------- helpers ----------
# def iter_records(body: bytes, key: str):
#     """
#     Yields (index, record_dict) for:
#       • NDJSON   – one JSON object per line
#       • JSON arr – single file-wide array
#       • CSV      – header row + data rows
#     """
#     if key.lower().endswith(".json"):
#         text = body.decode("utf-8").strip()
#         lines = [ln for ln in text.splitlines() if ln.strip()]

#         # fast path NDJSON (no leading “[”)
#         if lines and not text.lstrip().startswith("["):
#             for i, line in enumerate(lines):
#                 yield i, json.loads(line)
#             return

#         # array or single-object JSON
#         parsed = json.loads(text)
#         if isinstance(parsed, list):
#             for i, item in enumerate(parsed):
#                 yield i, item
#         elif isinstance(parsed, dict):
#             yield 0, parsed
#         else:
#             raise ValueError("Unsupported JSON format")
#     else:                                      # CSV
#         text = body.decode("utf-8")
#         rdr  = csv.DictReader(text.splitlines())
#         for i, row in enumerate(rdr):
#             yield i, row

# # ---------- handler ----------
# def handler(event, _):
#     print("Parser invoked:", json.dumps(event))

#     for rec in event.get("Records", []):
#         bucket = rec["s3"]["bucket"]["name"]
#         key    = unquote_plus(rec["s3"]["object"]["key"])
#         print(f"Reading s3://{bucket}/{key}")

#         obj   = s3.get_object(Bucket=bucket, Key=key)
#         body  = obj["Body"].read()
#         etag  = obj.get("ETag", "").strip('"') or "noetag"

#         batch, count = [], 0
#         for idx, item in iter_records(body, key):
#             idem_key = f"{etag}:{idx}"
#             batch.append({
#                 "Id"             : str(idx),
#                 "MessageBody"    : json.dumps(
#                     {"source_key": key, "i": idx, "item": item}
#                 ),
#                 "MessageAttributes": {
#                     "IdempotencyKey": {
#                         "StringValue": idem_key,
#                         "DataType"   : "String",
#                     }
#                 },
#             })
#             count += 1
#             if len(batch) == 10:               # SQS max per SendMessageBatch
#                 sqs.send_message_batch(QueueUrl=QUEUE_URL, Entries=batch)
#                 print(f"Sent batch of 10 (so far {count})")
#                 batch = []

#         if batch:
#             sqs.send_message_batch(QueueUrl=QUEUE_URL, Entries=batch)
#             print(f"Sent final batch of {len(batch)} (total {count})")

#     return {"status": "ok"}


import os
import json
import boto3
import traceback

s3 = boto3.client("s3")
sqs = boto3.client("sqs")

QUEUE_URL = os.environ["QUEUE_URL"]

def handler(event, context):
    print("=== Parser Lambda invoked ===")
    print("Incoming event:", json.dumps(event))

    for record in event.get("Records", []):
        bucket = record["s3"]["bucket"]["name"]
        key = record["s3"]["object"]["key"]

        print(f"Reading file from S3: bucket={bucket}, key={key}")

        try:
            obj = s3.get_object(Bucket=bucket, Key=key)
            body = obj["Body"].read().decode("utf-8")

            print("Raw file content:")
            print(body)

            for line in body.strip().splitlines():
                if not line.strip():
                    continue
                try:
                    item = json.loads(line)
                    print(f"Parsed line → {item}")

                    resp = sqs.send_message(
                        QueueUrl=QUEUE_URL,
                        MessageBody=json.dumps(item),
                        MessageAttributes={
                            "IdempotencyKey": {
                                "StringValue": item.get("id", "no-id"),
                                "DataType": "String"
                            }
                        }
                    )
                    print("Sent to SQS, MessageId:", resp["MessageId"])

                except Exception as e:
                    print("✗ Failed to parse/send line:", line)
                    print(traceback.format_exc())

        except Exception as e:
            print("✗ Failed to read object from S3")
            print(traceback.format_exc())

    return {"status": "done"}
