#!/bin/bash
# Create CloudWatch alarms for all existing running EC2 instances
# Skips instances tagged with AutoShutdown=false

set -e

CPU_THRESHOLD=5
EVALUATION_PERIODS=48  # 4 hours at 5-minute intervals
PERIOD_SECONDS=300

echo "Bootstrapping CloudWatch alarms for existing EC2 instances"
echo ""

# Get all enabled regions
REGIONS=$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text)

for REGION in $REGIONS; do
    echo "=== Region: $REGION ==="

    # Get all running instances
    INSTANCES=$(aws ec2 describe-instances \
        --region $REGION \
        --filters "Name=instance-state-name,Values=running" \
        --query 'Reservations[].Instances[].[InstanceId,Tags[?Key==`Name`].Value | [0],Tags[?Key==`AutoShutdown`].Value | [0]]' \
        --output text)

    if [ -z "$INSTANCES" ]; then
        echo "No running instances found"
        echo ""
        continue
    fi

    while IFS=$'\t' read -r INSTANCE_ID NAME AUTO_SHUTDOWN; do
        # Handle None/null values
        [ "$NAME" = "None" ] && NAME="$INSTANCE_ID"
        [ -z "$NAME" ] && NAME="$INSTANCE_ID"

        # Check if opted out
        if [ "$AUTO_SHUTDOWN" = "false" ]; then
            echo "  SKIP: $INSTANCE_ID ($NAME) - AutoShutdown=false"
            continue
        fi

        ALARM_NAME="auto-shutdown-${INSTANCE_ID}"

        # Check if alarm already exists
        EXISTING=$(aws cloudwatch describe-alarms \
            --alarm-names "$ALARM_NAME" \
            --region $REGION \
            --query 'MetricAlarms[0].AlarmName' \
            --output text 2>/dev/null)

        if [ "$EXISTING" = "$ALARM_NAME" ]; then
            echo "  EXISTS: $INSTANCE_ID ($NAME)"
            continue
        fi

        # Create alarm
        aws cloudwatch put-metric-alarm \
            --alarm-name "$ALARM_NAME" \
            --alarm-description "Stop $NAME ($INSTANCE_ID) after 4 hours of low CPU" \
            --actions-enabled \
            --alarm-actions "arn:aws:automate:${REGION}:ec2:stop" \
            --metric-name CPUUtilization \
            --namespace AWS/EC2 \
            --statistic Average \
            --dimensions "Name=InstanceId,Value=${INSTANCE_ID}" \
            --period $PERIOD_SECONDS \
            --evaluation-periods $EVALUATION_PERIODS \
            --threshold $CPU_THRESHOLD \
            --comparison-operator LessThanThreshold \
            --treat-missing-data notBreaching \
            --region $REGION

        echo "  CREATED: $INSTANCE_ID ($NAME)"

    done <<< "$INSTANCES"

    echo ""
done

echo "=== Bootstrap Complete ==="
echo ""
echo "To exclude an instance from auto-shutdown, tag it with:"
echo "  Key: AutoShutdown"
echo "  Value: false"
