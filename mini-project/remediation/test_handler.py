import importlib.util
import json
import os
import sys
import types
import unittest
from pathlib import Path
from unittest.mock import Mock, patch


HANDLER_PATH = Path(__file__).with_name("handler.py")


class IncidentHandlerTests(unittest.TestCase):
    def setUp(self):
        self.table = Mock()
        self.s3 = Mock()
        fake_boto3 = types.ModuleType("boto3")
        fake_boto3.resource = Mock(return_value=Mock(Table=Mock(return_value=self.table)))
        fake_boto3.client = Mock(return_value=self.s3)

        with patch.dict(
            os.environ,
            {
                "INCIDENTS_TABLE": "shopops-incidents",
                "REPORT_BUCKET": "shopops-tfstate-123456789012",
                "REPORT_PREFIX": "incident-reports",
            },
        ), patch.dict(sys.modules, {"boto3": fake_boto3}):
            spec = importlib.util.spec_from_file_location(
                "incident_handler_test_target", HANDLER_PATH
            )
            self.handler = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(self.handler)

        self.alarm = {
            "AlarmName": "shopops-eks-node-cpu-i-123",
            "NewStateValue": "ALARM",
            "OldStateValue": "OK",
            "StateChangeTime": "2026-12-11T12:00:00.000+0000",
            "NewStateReason": "CPU exceeded threshold",
            "Region": "us-east-1",
            "Trigger": {
                "Dimensions": [{"name": "InstanceId", "value": "i-123"}]
            },
        }

    def invoke(self, alarm):
        return self.handler.lambda_handler(
            {"Records": [{"Sns": {"Message": json.dumps(alarm)}}]},
            None,
        )

    def test_alarm_writes_incident_and_json_report(self):
        result = self.invoke(self.alarm)

        self.assertEqual(result["status"], "recorded")
        item = self.table.put_item.call_args.kwargs["Item"]
        report_request = self.s3.put_object.call_args.kwargs
        report = json.loads(report_request["Body"])
        self.assertEqual(item["instanceId"], "i-123")
        self.assertEqual(item["reportKey"], result["reportKey"])
        self.assertEqual(report["alarmName"], self.alarm["AlarmName"])
        self.assertEqual(report_request["ContentType"], "application/json")

    def test_non_alarm_notification_is_ignored(self):
        self.alarm["NewStateValue"] = "OK"

        result = self.invoke(self.alarm)

        self.assertEqual(result["status"], "ignored")
        self.table.put_item.assert_not_called()
        self.s3.put_object.assert_not_called()


if __name__ == "__main__":
    unittest.main()
