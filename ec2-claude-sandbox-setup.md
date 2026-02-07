# EC2 Claude Code Sandbox Setup Guide

Created: 2026-02-04
Modified: 2026-02-06

Launch an ARM-based EC2 instance in `il-central-1` with Claude Code CLI.

## Quick Reference

| Resource | Value |
|----------|-------|
| Region | il-central-1 |
| AMI (Ubuntu 24.04 ARM) | ami-09470b14f336652a6 |
| AMI (Ubuntu 24.04 x86) | ami-0ad01154da7392f3a |
| Instance Type | t4g.large (2 vCPU, 8GB RAM) |
| Key Pair | claude-sandbox-key |
| IAM Profile | ec2-cloudwatch-profile |
| Disk | 100 GB (minimum) |
| VPC CIDR | 172.31.0.0/16 |
| Log Group | /ec2/claude-sandbox |

## Prerequisites

- AWS CLI configured (`aws login`)
- SSH key: `~/.ssh/claude-sandbox-key.pem`
- SSH config (add once):
  ```
  Host i-*
    ProxyCommand aws ec2-instance-connect open-tunnel --instance-id %h
    ForwardAgent yes
  ```

## Option A: Use Existing Instance

```bash
ssh i-05fa82b45f849fa2f
```

## Option B: Launch New Instance

### 1. Create Security Group (one-time)

```bash
SG_ID=$(aws ec2 create-security-group \
  --group-name "claude-sandbox-$(whoami)" \
  --description "Claude sandbox" \
  --query 'GroupId' --output text)

aws ec2 authorize-security-group-ingress \
  --group-id $SG_ID --protocol tcp --port 22 --cidr 172.31.0.0/16
```

### 2. Launch Instance

```bash
INSTANCE_ID=$(aws ec2 run-instances \
  --image-id ami-09470b14f336652a6 \
  --instance-type t4g.large \
  --key-name claude-sandbox-key \
  --security-group-ids $SG_ID \
  --iam-instance-profile Name=ec2-cloudwatch-profile \
  --block-device-mappings '[{"DeviceName":"/dev/sda1","Ebs":{"VolumeSize":100}}]' \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=claude-sandbox-$(whoami)}]" \
  --user-data file://scripts/user-data.sh \
  --query 'Instances[0].InstanceId' --output text)

echo "Launched: $INSTANCE_ID"
```

The `--user-data` script automatically installs: swap, SSH hardening, earlyoom, CloudWatch Agent, Claude Code.

### 3. Add SSH Config

```
Host i-XXXXXXXXXXXX
  User ubuntu
  IdentityFile ~/.ssh/claude-sandbox-key.pem
```

### 4. Connect

```bash
aws ec2 wait instance-running --instance-ids $INSTANCE_ID
ssh $INSTANCE_ID
```

### 5. Configure API Key

```bash
echo 'export ANTHROPIC_API_KEY=your-key-here' > ~/.env
echo 'source ~/.env' >> ~/.bashrc
source ~/.env
```

### 6. (Optional) Memory Limits via cgroups

Limit Claude to 6GB memory (leaves 2GB for system):

```bash
mkdir -p ~/.config/systemd/user
cat > ~/.config/systemd/user/claude-sandbox.slice << 'EOF'
[Unit]
Description=Claude Code Sandbox Slice
[Slice]
MemoryMax=6G
MemoryHigh=5G
MemorySwapMax=1G
CPUWeight=80
EOF
systemctl --user daemon-reload

sudo tee /usr/local/bin/claude-sandboxed << 'EOF'
#!/bin/bash
exec systemd-run --user --slice=claude-sandbox.slice --scope -- claude "$@"
EOF
sudo chmod +x /usr/local/bin/claude-sandboxed
```

### 7. Run Claude

```bash
claude-sandboxed --dangerously-skip-permissions  # With memory limits
claude --dangerously-skip-permissions            # Without limits
```

## Instance Management

```bash
aws ec2 stop-instances --instance-ids $INSTANCE_ID      # Stop (keeps data)
aws ec2 start-instances --instance-ids $INSTANCE_ID     # Start
aws ec2 stop-instances --instance-ids $INSTANCE_ID --force  # Force stop
aws ec2 terminate-instances --instance-ids $INSTANCE_ID # Delete
```

## VS Code Remote

1. Install "Remote - SSH" extension
2. `Cmd+Shift+P` → "Remote-SSH: Connect to Host" → `i-XXXXXXXXXXXX`

## Manual Setup (if not using user-data)

If you launched without `--user-data`, run `scripts/user-data.sh` manually, or see [docs/troubleshooting.md](docs/troubleshooting.md) for individual steps.

## Troubleshooting

See [docs/troubleshooting.md](docs/troubleshooting.md)
