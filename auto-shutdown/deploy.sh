#!/bin/bash
# Deploy EC2 Auto-Shutdown Lambda and EventBridge rules
# Run from the directory containing this script

set -e

FUNCTION_NAME="ec2-auto-shutdown"
ROLE_NAME="ec2-auto-shutdown-role"
RULE_NAME="ec2-instance-running"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
HOME_REGION=$(aws configure get region)

echo "Account: $ACCOUNT_ID"
echo "Home Region: $HOME_REGION"

# Get all enabled regions
REGIONS=$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text)

echo ""
echo "=== Step 1: Create IAM Role ==="

# Trust policy for Lambda
cat > /tmp/trust-policy.json << 'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Service": "lambda.amazonaws.com"
      },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF

# Check if role exists
if aws iam get-role --role-name $ROLE_NAME 2>/dev/null; then
    echo "Role $ROLE_NAME already exists"
else
    aws iam create-role \
        --role-name $ROLE_NAME \
        --assume-role-policy-document file:///tmp/trust-policy.json
    echo "Created role $ROLE_NAME"
fi

# Permissions policy
cat > /tmp/permissions-policy.json << 'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "ec2:DescribeInstances"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": [
        "cloudwatch:PutMetricAlarm",
        "cloudwatch:DeleteAlarms",
        "cloudwatch:DescribeAlarms"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": [
        "logs:CreateLogGroup",
        "logs:CreateLogStream",
        "logs:PutLogEvents"
      ],
      "Resource": "arn:aws:logs:*:*:*"
    }
  ]
}
EOF

aws iam put-role-policy \
    --role-name $ROLE_NAME \
    --policy-name "${ROLE_NAME}-policy" \
    --policy-document file:///tmp/permissions-policy.json

echo "Attached permissions policy"

# Wait for role to propagate
echo "Waiting for IAM role to propagate..."
sleep 10

ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/${ROLE_NAME}"

echo ""
echo "=== Step 2: Package Lambda ==="

cd "$(dirname "$0")"
zip -j /tmp/lambda.zip lambda_function.py

echo ""
echo "=== Step 3: Deploy Lambda and EventBridge to all regions ==="

for REGION in $REGIONS; do
    echo ""
    echo "--- Region: $REGION ---"

    # Check if Lambda exists
    if aws lambda get-function --function-name $FUNCTION_NAME --region $REGION 2>/dev/null; then
        echo "Updating Lambda function..."
        aws lambda update-function-code \
            --function-name $FUNCTION_NAME \
            --zip-file fileb:///tmp/lambda.zip \
            --region $REGION \
            --output text --query 'FunctionArn'
    else
        echo "Creating Lambda function..."
        aws lambda create-function \
            --function-name $FUNCTION_NAME \
            --runtime python3.12 \
            --role $ROLE_ARN \
            --handler lambda_function.lambda_handler \
            --zip-file fileb:///tmp/lambda.zip \
            --timeout 30 \
            --memory-size 128 \
            --region $REGION \
            --output text --query 'FunctionArn' || echo "Failed to create Lambda in $REGION (may not support python3.12)"

        # Small delay to let Lambda propagate
        sleep 2
    fi

    LAMBDA_ARN="arn:aws:lambda:${REGION}:${ACCOUNT_ID}:function:${FUNCTION_NAME}"

    # Create EventBridge rule
    echo "Creating EventBridge rule..."
    aws events put-rule \
        --name $RULE_NAME \
        --event-pattern '{
            "source": ["aws.ec2"],
            "detail-type": ["EC2 Instance State-change Notification"],
            "detail": {
                "state": ["running"]
            }
        }' \
        --state ENABLED \
        --region $REGION \
        --output text 2>/dev/null || echo "Rule may already exist"

    # Add Lambda permission for EventBridge
    aws lambda add-permission \
        --function-name $FUNCTION_NAME \
        --statement-id "eventbridge-${REGION}" \
        --action lambda:InvokeFunction \
        --principal events.amazonaws.com \
        --source-arn "arn:aws:events:${REGION}:${ACCOUNT_ID}:rule/${RULE_NAME}" \
        --region $REGION 2>/dev/null || echo "Permission may already exist"

    # Add Lambda as target
    aws events put-targets \
        --rule $RULE_NAME \
        --targets "Id=1,Arn=${LAMBDA_ARN}" \
        --region $REGION \
        --output text 2>/dev/null || echo "Target may already exist"

    echo "Done with $REGION"
done

echo ""
echo "=== Deployment Complete ==="
echo ""
echo "Next steps:"
echo "1. Run ./bootstrap-existing.sh to create alarms for existing instances"
echo "2. New instances will automatically get alarms when they start"
echo "3. Tag instances with AutoShutdown=false to exclude them"
