import hashlib
import json
import os
from datetime import datetime

import boto3


dynamodb = boto3.resource("dynamodb")
s3 = boto3.client("s3")
incidents_table = dynamodb.Table(os.environ["INCIDENTS_TABLE"])
report_bucket = os.environ["REPORT_BUCKET"]
report_prefix = os.environ.get("REPORT_PREFIX", "incident-reports").strip("/")


def lambda_handler(event, context):
    sns_message = event["Records"][0]["Sns"]["Message"]
    alarm = json.loads(sns_message)

    if alarm.get("NewStateValue") != "ALARM":
        return {"status": "ignored", "reason": "notification is not an ALARM state"}

    alarm_name = alarm["AlarmName"]
    state_change_time = alarm["StateChangeTime"]
    dimensions = alarm.get("Trigger", {}).get("Dimensions", [])
    instance_id = next(
        (
            dimension["value"]
            for dimension in dimensions
            if dimension.get("name") == "InstanceId"
        ),
        "unknown",
    )
    incident_id = hashlib.sha256(
        f"{alarm_name}|{state_change_time}|{instance_id}".encode("utf-8")
    ).hexdigest()
    changed_at = datetime.fromisoformat(state_change_time.replace("Z", "+00:00"))
    report_key = (
        f"{report_prefix}/{changed_at:%Y/%m/%d}/{incident_id}.json"
    )

    report = {
        "incidentId": incident_id,
        "alarmName": alarm_name,
        "state": alarm["NewStateValue"],
        "previousState": alarm.get("OldStateValue"),
        "stateChangeTime": state_change_time,
        "instanceId": instance_id,
        "reason": alarm.get("NewStateReason"),
        "trigger": alarm.get("Trigger", {}),
        "region": alarm.get("Region"),
    }

    s3.put_object(
        Bucket=report_bucket,
        Key=report_key,
        Body=json.dumps(report, sort_keys=True).encode("utf-8"),
        ContentType="application/json",
        ServerSideEncryption="AES256",
    )

    incidents_table.put_item(
        Item={
            "id": incident_id,
            "alarmName": alarm_name,
            "instanceId": instance_id,
            "state": alarm["NewStateValue"],
            "stateChangeTime": state_change_time,
            "reportBucket": report_bucket,
            "reportKey": report_key,
        }
    )

    print(f"Recorded incident {incident_id} for {alarm_name}")
    return {
        "status": "recorded",
        "incidentId": incident_id,
        "reportBucket": report_bucket,
        "reportKey": report_key,
    }
