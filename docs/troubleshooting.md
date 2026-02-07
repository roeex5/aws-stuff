# EC2 Claude Sandbox Troubleshooting

Created: 2026-02-06

## SSH Connection Times Out

1. Check AWS CLI session: `aws sts get-caller-identity`
2. Verify security group allows SSH from `172.31.0.0/16`
3. Check disk space: `df -h /` (if you can connect)

## Instance Unresponsive But Running

Check via CloudWatch (no SSH needed):
```bash
# Memory usage
aws cloudwatch get-metric-statistics --namespace CWAgent \
  --metric-name mem_used_percent \
  --dimensions Name=InstanceId,Value=$INSTANCE_ID \
  --start-time $(date -u -v-30M +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 60 --statistics Average

# CPU usage
aws cloudwatch get-metric-statistics --namespace AWS/EC2 \
  --metric-name CPUUtilization \
  --dimensions Name=InstanceId,Value=$INSTANCE_ID \
  --start-time $(date -u -v-30M +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 60 --statistics Average

# Check logs for OOM/errors
aws logs filter-log-events --log-group-name /ec2/claude-sandbox \
  --filter-pattern "?oom ?kill ?error ?No ?space" \
  --start-time $(date -u -v-1H +%s000)

# Force stop if needed
aws ec2 stop-instances --instance-ids $INSTANCE_ID --force
```

## Disk Full

EBS volumes can only be increased, not shrunk.

```bash
# Expand EBS volume
aws ec2 modify-volume --volume-id $VOL_ID --size 200

# Then on the instance
sudo growpart /dev/nvme0n1 1
sudo resize2fs /dev/nvme0n1p1
```

## Memory Exhaustion

earlyoom should handle this automatically. If not:

```bash
# Check earlyoom logs
journalctl -u earlyoom | grep -i kill

# Check current config
cat /etc/default/earlyoom
```

Common issues:
- earlyoom requires BOTH mem AND swap thresholds — use `-s 100,100` to trigger on memory alone
- earlyoom matches `/proc/<pid>/comm` (15 char limit), not full command path
- Add tool names like `pytest`, `pip` to `--prefer` regex

## Claude Command Not Found

```bash
sudo npm install -g @anthropic-ai/claude-code
```

## API Key Errors

```bash
echo $ANTHROPIC_API_KEY          # Should show your key
cat ~/.env                        # Should have export line
grep -q '.env' ~/.bashrc && echo OK  # Should say OK
```
