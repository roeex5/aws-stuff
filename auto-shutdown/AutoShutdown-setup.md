# EC2 Auto-Shutdown for Idle Instances

Created: 2026-02-04

## Overview

This solution automatically stops EC2 instances that have been idle (low CPU) for 4 hours, across all AWS regions. It uses CloudWatch Alarms with native EC2 stop actions, triggered by an EventBridge + Lambda setup for automatic alarm creation on new instances.

## Architecture

```
┌─────────────────────────────────────────────────────────────────────┐
│                                                                     │
│  ┌──────────────┐      ┌──────────────┐      ┌──────────────────┐  │
│  │  EventBridge │─────▶│    Lambda    │─────▶│ CloudWatch Alarm │  │
│  │  (EC2 state  │      │ (creates     │      │ (per instance)   │  │
│  │   change)    │      │  alarm)      │      │                  │  │
│  └──────────────┘      └──────────────┘      └────────┬─────────┘  │
│                                                       │            │
│                                                       ▼            │
│                                              ┌──────────────────┐  │
│                                              │   EC2 Instance   │  │
│                                              │   (stopped)      │  │
│                                              └──────────────────┘  │
│                                                                     │
└─────────────────────────────────────────────────────────────────────┘
```

## How It Works

1. **EventBridge Rule** detects when any EC2 instance enters the `running` state
2. **Lambda Function** is triggered and:
   - Checks if the instance has `AutoShutdown=false` tag (if yes, skips)
   - Creates a CloudWatch alarm monitoring `CPUUtilization`
   - Alarm threshold: CPU < 5% for 4 consecutive hours (48 × 5-minute periods)
   - Alarm action: Stop the EC2 instance
3. **CloudWatch Alarm** monitors the instance and stops it when idle

## Opting Out

To prevent an instance from being auto-stopped, add this tag:

| Key | Value |
|-----|-------|
| `AutoShutdown` | `false` |

Instances with this tag will be skipped by the Lambda.

## Components

### 1. IAM Role for Lambda

The Lambda needs permissions to:
- Create/delete CloudWatch alarms (all regions)
- Describe EC2 instances (all regions)
- Logs for debugging

### 2. Lambda Function

- **Runtime**: Python 3.12
- **Timeout**: 30 seconds
- **Memory**: 128 MB
- **Trigger**: EventBridge (EC2 state change)

### 3. EventBridge Rule

Triggers on EC2 instance state change to `running`:

```json
{
  "source": ["aws.ec2"],
  "detail-type": ["EC2 Instance State-change Notification"],
  "detail": {
    "state": ["running"]
  }
}
```

### 4. CloudWatch Alarms (created by Lambda)

- **Metric**: `CPUUtilization`
- **Namespace**: `AWS/EC2`
- **Threshold**: < 5%
- **Evaluation Periods**: 48 (4 hours at 5-minute intervals)
- **Action**: `arn:aws:automate:{region}:ec2:stop`

## Deployment

### Option A: AWS CLI (provided scripts)

```bash
# Deploy everything
./deploy.sh

# Bootstrap existing instances (one-time)
./bootstrap-existing.sh
```

### Option B: Manual / CloudFormation

See `cloudformation.yaml` (if needed).

## Files

| File | Description |
|------|-------------|
| `lambda_function.py` | Lambda code |
| `deploy.sh` | Deployment script |
| `bootstrap-existing.sh` | Creates alarms for existing instances |
| `cleanup.sh` | Removes Lambda, EventBridge rules, and IAM role |
| `AutoShutdown-setup.md` | This document |

## Cost

- **Lambda**: ~$0/month (only runs on instance launches, free tier covers it)
- **CloudWatch Alarms**: $0.10/alarm/month per region
  - 10 instances = ~$1/month
  - 100 instances = ~$10/month

## Considerations

1. **Multi-region**: EventBridge rules are regional. The deployment script creates rules in all active regions.

2. **Cleanup**: When an instance is terminated, its alarm becomes orphaned. Consider adding a cleanup Lambda triggered on instance termination (optional enhancement).

3. **Threshold tuning**: 5% CPU might be too aggressive for some workloads. Adjust `CPU_THRESHOLD` in the Lambda if needed.

4. **Alarm naming**: Alarms are named `auto-shutdown-{instance-id}` for easy identification.

## Testing

1. Launch a test instance without the `AutoShutdown=false` tag
2. Verify alarm is created: `aws cloudwatch describe-alarms --alarm-name-prefix auto-shutdown`
3. Wait 4 hours (or temporarily lower the threshold for testing)
4. Verify instance is stopped

## Rollback

To disable the auto-shutdown system:

```bash
# Delete EventBridge rules (stops new alarms from being created)
./cleanup.sh

# Optionally delete existing alarms
aws cloudwatch delete-alarms --alarm-names $(aws cloudwatch describe-alarms \
  --alarm-name-prefix "auto-shutdown-" --query 'MetricAlarms[].AlarmName' --output text)
```
