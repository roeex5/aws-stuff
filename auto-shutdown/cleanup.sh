#!/bin/bash
# Remove EC2 Auto-Shutdown infrastructure
# This disables the system but does not delete existing alarms

set -e

FUNCTION_NAME="ec2-auto-shutdown"
ROLE_NAME="ec2-auto-shutdown-role"
RULE_NAME="ec2-instance-running"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

echo "This will remove the EC2 Auto-Shutdown Lambda and EventBridge rules."
echo "Existing CloudWatch alarms will NOT be deleted."
echo ""
read -p "Continue? (y/N) " -n 1 -r
echo ""

if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "Aborted"
    exit 1
fi

REGIONS=$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text)

for REGION in $REGIONS; do
    echo "=== Region: $REGION ==="

    # Remove EventBridge target
    aws events remove-targets \
        --rule $RULE_NAME \
        --ids "1" \
        --region $REGION 2>/dev/null || true

    # Delete EventBridge rule
    aws events delete-rule \
        --name $RULE_NAME \
        --region $REGION 2>/dev/null || true

    # Delete Lambda
    aws lambda delete-function \
        --function-name $FUNCTION_NAME \
        --region $REGION 2>/dev/null || true

    echo "  Cleaned up"
done

echo ""
echo "=== Cleaning up IAM ==="

# Delete role policy
aws iam delete-role-policy \
    --role-name $ROLE_NAME \
    --policy-name "${ROLE_NAME}-policy" 2>/dev/null || true

# Delete role
aws iam delete-role \
    --role-name $ROLE_NAME 2>/dev/null || true

echo "  Removed IAM role"

echo ""
echo "=== Cleanup Complete ==="
echo ""
echo "To also delete existing CloudWatch alarms, run:"
echo "  aws cloudwatch delete-alarms --alarm-names \$(aws cloudwatch describe-alarms --alarm-name-prefix 'auto-shutdown-' --query 'MetricAlarms[].AlarmName' --output text)"
