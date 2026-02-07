"""
EC2 Auto-Shutdown Lambda

Creates CloudWatch alarms for EC2 instances to stop them after 4 hours of idle CPU.
Triggered by EventBridge when instances enter 'running' state.

Instances tagged with AutoShutdown=false are skipped.
"""

import boto3
import logging

logger = logging.getLogger()
logger.setLevel(logging.INFO)

# Configuration
CPU_THRESHOLD = 5  # Percentage
EVALUATION_PERIODS = 48  # 48 × 5 minutes = 4 hours
PERIOD_SECONDS = 300  # 5 minutes
OPT_OUT_TAG = "AutoShutdown"
OPT_OUT_VALUE = "false"


def lambda_handler(event, context):
    """
    Handle EC2 state change event and create CloudWatch alarm if needed.
    """
    logger.info(f"Received event: {event}")

    # Extract instance details from EventBridge event
    detail = event.get("detail", {})
    instance_id = detail.get("instance-id")
    state = detail.get("state")
    region = event.get("region")

    if not instance_id or not region:
        logger.error("Missing instance-id or region in event")
        return {"statusCode": 400, "body": "Missing required fields"}

    if state != "running":
        logger.info(f"Instance {instance_id} state is {state}, skipping")
        return {"statusCode": 200, "body": "Not a running state event"}

    # Check if instance should be excluded
    ec2 = boto3.client("ec2", region_name=region)

    try:
        response = ec2.describe_instances(InstanceIds=[instance_id])
        reservations = response.get("Reservations", [])

        if not reservations:
            logger.warning(f"Instance {instance_id} not found")
            return {"statusCode": 404, "body": "Instance not found"}

        instance = reservations[0]["Instances"][0]
        tags = {tag["Key"]: tag["Value"] for tag in instance.get("Tags", [])}

        # Check opt-out tag
        if tags.get(OPT_OUT_TAG, "").lower() == OPT_OUT_VALUE:
            logger.info(f"Instance {instance_id} has {OPT_OUT_TAG}={OPT_OUT_VALUE}, skipping")
            return {"statusCode": 200, "body": "Instance opted out"}

        instance_name = tags.get("Name", instance_id)

    except Exception as e:
        logger.error(f"Error describing instance {instance_id}: {e}")
        return {"statusCode": 500, "body": str(e)}

    # Create CloudWatch alarm
    cloudwatch = boto3.client("cloudwatch", region_name=region)
    alarm_name = f"auto-shutdown-{instance_id}"

    try:
        cloudwatch.put_metric_alarm(
            AlarmName=alarm_name,
            AlarmDescription=f"Stop {instance_name} ({instance_id}) after 4 hours of low CPU",
            ActionsEnabled=True,
            AlarmActions=[
                f"arn:aws:automate:{region}:ec2:stop"
            ],
            MetricName="CPUUtilization",
            Namespace="AWS/EC2",
            Statistic="Average",
            Dimensions=[
                {
                    "Name": "InstanceId",
                    "Value": instance_id
                }
            ],
            Period=PERIOD_SECONDS,
            EvaluationPeriods=EVALUATION_PERIODS,
            Threshold=CPU_THRESHOLD,
            ComparisonOperator="LessThanThreshold",
            TreatMissingData="notBreaching",
        )
        logger.info(f"Created alarm {alarm_name} for instance {instance_id}")
        return {"statusCode": 200, "body": f"Created alarm {alarm_name}"}

    except Exception as e:
        logger.error(f"Error creating alarm for {instance_id}: {e}")
        return {"statusCode": 500, "body": str(e)}


def cleanup_alarm(instance_id, region):
    """
    Delete alarm for a terminated instance.
    Can be called from a separate termination-triggered Lambda.
    """
    cloudwatch = boto3.client("cloudwatch", region_name=region)
    alarm_name = f"auto-shutdown-{instance_id}"

    try:
        cloudwatch.delete_alarms(AlarmNames=[alarm_name])
        logger.info(f"Deleted alarm {alarm_name}")
    except Exception as e:
        logger.error(f"Error deleting alarm {alarm_name}: {e}")
