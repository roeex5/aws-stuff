# EC2 Claude Code Sandbox Setup Guide

Created: 2026-02-04
Modified: 2026-02-05

This guide explains how to launch an ARM-based EC2 instance in `il-central-1` and set up Claude Code CLI.

## Prerequisites

- AWS CLI installed and configured (`aws login` or `aws sso login`)
- SSH key pair `claude-sandbox-key` (file: `~/.ssh/claude-sandbox-key.pem`)
- SSH config with EC2 Instance Connect (see below)

## Option A: Use Existing Instance

Connect to the shared sandbox:
```bash
ssh i-05fa82b45f849fa2f
```

## Option B: Create Your Own Instance

### 1. Create Security Group (one-time)

```bash
# Create the security group
SG_ID=$(aws ec2 create-security-group \
  --group-name "claude-sandbox-$(whoami)" \
  --description "Claude sandbox for $(whoami)" \
  --query 'GroupId' --output text)

echo "Created security group: $SG_ID"

# Allow SSH from VPC (required for EC2 Instance Connect)
aws ec2 authorize-security-group-ingress \
  --group-id $SG_ID \
  --protocol tcp \
  --port 22 \
  --cidr 172.31.0.0/16
```

### 2. Launch the Instance

```bash
# Launch t4g.large (ARM, 2 vCPU, 8GB RAM) - ~$0.07/hour
# Use at least 100GB disk — Claude Code can fill disk quickly with packages and Docker
INSTANCE_ID=$(aws ec2 run-instances \
  --image-id ami-09470b14f336652a6 \
  --instance-type t4g.large \
  --key-name claude-sandbox-key \
  --security-group-ids $SG_ID \
  --iam-instance-profile Name=ec2-cloudwatch-profile \
  --block-device-mappings '[{"DeviceName":"/dev/sda1","Ebs":{"VolumeSize":100}}]' \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=claude-sandbox-$(whoami)}]" \
  --query 'Instances[0].InstanceId' \
  --output text)

echo "Launched instance: $INSTANCE_ID"
```

### 2b. (Optional) Automate Setup via User Data

Instead of manually running steps 5-7 after launch, you can pass a user data script to `run-instances` that does it automatically on first boot. Add this to the launch command above:

```bash
  --user-data file://user-data.sh
```

Create `user-data.sh`:

```bash
#!/bin/bash
set -e

# Swap file (2GB)
fallocate -l 2G /swapfile && chmod 600 /swapfile
mkswap /swapfile && swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab

# SSH priority
mkdir -p /etc/systemd/system/ssh.service.d
printf '[Service]\nCPUWeight=1000\nOOMScoreAdjust=-900\nNice=-10\n' \
  > /etc/systemd/system/ssh.service.d/priority.conf
systemctl daemon-reload && systemctl restart ssh

# earlyoom
apt-get update -qq
apt-get install -y -qq earlyoom
echo 'EARLYOOM_ARGS="-m 15,10 -s 100,100 -r 60 --avoid \"(^|/)(sshd|systemd|amazon-cloudwatch|dbus)$\" --prefer \"(^|/)(node|python|python3|pytest|pip|docker)$\" -n"' \
  > /etc/default/earlyoom
systemctl restart earlyoom

# CloudWatch Agent
ARCH=$(dpkg --print-architecture)  # arm64 or amd64
wget -q "https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/${ARCH}/latest/amazon-cloudwatch-agent.deb"
dpkg -i amazon-cloudwatch-agent.deb && rm amazon-cloudwatch-agent.deb

cat > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json <<'CWEOF'
{
  "agent":{"metrics_collection_interval":60,"run_as_user":"root"},
  "logs":{"logs_collected":{"files":{"collect_list":[
    {"file_path":"/var/log/syslog","log_group_name":"/ec2/claude-sandbox","log_stream_name":"{instance_id}/syslog","retention_in_days":7},
    {"file_path":"/var/log/kern.log","log_group_name":"/ec2/claude-sandbox","log_stream_name":"{instance_id}/kern","retention_in_days":7},
    {"file_path":"/var/log/cloud-init-output.log","log_group_name":"/ec2/claude-sandbox","log_stream_name":"{instance_id}/cloud-init","retention_in_days":7}
  ]}}},
  "metrics":{"namespace":"CWAgent","metrics_collected":{
    "mem":{"measurement":["mem_used_percent"]},
    "disk":{"measurement":["disk_used_percent"],"resources":["/"]},
    "swap":{"measurement":["swap_used_percent"]}
  },"append_dimensions":{"InstanceId":"${aws:InstanceId}"}}
}
CWEOF

/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -s \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json

# Claude Code
apt-get install -y -qq nodejs npm git
npm install -g @anthropic-ai/claude-code
```

> With user data, a new instance will be fully hardened and have Claude Code installed by the time you SSH in. You only need to set your API key (step 8).

### 3. Add SSH Config Entry

Add to `~/.ssh/config`:

```
# EC2 Instance Connect proxy (add once, works for all instances)
Host i-*
  ProxyCommand aws ec2-instance-connect open-tunnel --instance-id %h
  ForwardAgent yes

# Your instance
Host i-XXXXXXXXXXXX
  User ubuntu
  IdentityFile ~/.ssh/claude-sandbox-key.pem
```

Replace `i-XXXXXXXXXXXX` with your actual instance ID.

### 4. Wait for Instance and Connect

```bash
# Wait for instance to be running
aws ec2 wait instance-running --instance-ids $INSTANCE_ID

# Connect
ssh $INSTANCE_ID
```

### 5. Harden Instance (on the EC2 instance)

These steps prevent the instance from becoming unresponsive under heavy load.

```bash
# Swap file (2GB) - gives extra breathing room when memory is tight
sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile
sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab

# SSH priority - ensures you can always connect even under heavy load
sudo mkdir -p /etc/systemd/system/ssh.service.d
echo -e '[Service]\nCPUWeight=1000\nOOMScoreAdjust=-900\nNice=-10' | \
  sudo tee /etc/systemd/system/ssh.service.d/priority.conf
sudo systemctl daemon-reload && sudo systemctl restart ssh

# earlyoom - kills runaway processes before they freeze the instance
sudo apt install -y earlyoom
# Configure: SIGTERM at 15% mem free, SIGKILL at 10% mem free
# Swap thresholds set to 100% so earlyoom triggers on memory alone
# Protects sshd/systemd/cloudwatch/dbus, prefers killing node/python/pytest/pip/docker
echo 'EARLYOOM_ARGS="-m 15,10 -s 100,100 -r 60 --avoid \"(^|/)(sshd|systemd|amazon-cloudwatch|dbus)$\" --prefer \"(^|/)(node|python|python3|pytest|pip|docker)$\" -n"' | \
  sudo tee /etc/default/earlyoom
sudo systemctl restart earlyoom
```

> **earlyoom thresholds explained:**
> - `-m 15,10` = SIGTERM when <15% memory free, SIGKILL when <10% free
> - `-s 100,100` = Swap thresholds disabled (earlyoom triggers on memory alone)
> - earlyoom requires BOTH mem AND swap to cross threshold — setting swap to 100% means only memory matters
> - `--avoid dbus` = Prevents earlyoom from killing its own D-Bus notification processes
> - `--prefer pytest|pip` = Matches common Python tool names (earlyoom matches `/proc/<pid>/comm`, not full path)
> - `-n` = Send D-Bus notification when a process is killed
> - Logs to journald → syslog → CloudWatch automatically
> - Check kills: `journalctl -u earlyoom | grep -i kill`

### 6. Install CloudWatch Agent (on the EC2 instance)

Collects system logs and memory/disk/swap metrics for debugging unresponsive instances.

```bash
# Download and install (use arm64 for ARM, amd64 for x86)
wget -q https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/arm64/latest/amazon-cloudwatch-agent.deb
sudo dpkg -i amazon-cloudwatch-agent.deb && rm amazon-cloudwatch-agent.deb

# Write config
sudo tee /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json > /dev/null <<'EOF'
{
  "agent":{"metrics_collection_interval":60,"run_as_user":"root"},
  "logs":{"logs_collected":{"files":{"collect_list":[
    {"file_path":"/var/log/syslog","log_group_name":"/ec2/claude-sandbox","log_stream_name":"{instance_id}/syslog","retention_in_days":7},
    {"file_path":"/var/log/kern.log","log_group_name":"/ec2/claude-sandbox","log_stream_name":"{instance_id}/kern","retention_in_days":7},
    {"file_path":"/var/log/cloud-init-output.log","log_group_name":"/ec2/claude-sandbox","log_stream_name":"{instance_id}/cloud-init","retention_in_days":7}
  ]}}},
  "metrics":{"namespace":"CWAgent","metrics_collected":{
    "mem":{"measurement":["mem_used_percent"]},
    "disk":{"measurement":["disk_used_percent"],"resources":["/"]},
    "swap":{"measurement":["swap_used_percent"]}
  },"append_dimensions":{"InstanceId":"${aws:InstanceId}"}}
}
EOF

# Start agent
sudo /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -s \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
```

> **Requires**: Instance must have the `ec2-cloudwatch-profile` IAM instance profile attached (done in step 2 above via `--iam-instance-profile`).

### 7. Install Claude Code (on the EC2 instance)

```bash
# Install Node.js, npm, and git
sudo apt update && sudo apt install -y nodejs npm git

# Install Claude Code CLI
sudo npm install -g @anthropic-ai/claude-code

# Verify installation
claude --version
```

### 8. Configure API Key

```bash
# Store in a separate .env file (not in .bashrc)
echo 'export ANTHROPIC_API_KEY=your-key-here' > ~/.env
echo 'source ~/.env' >> ~/.bashrc
source ~/.env
```

### 9. (Optional) Set Up Memory Limits via cgroups

Limit Claude Code and its subprocesses to 6GB memory (leaving 2GB for system services).

```bash
# Create user-level systemd slice
mkdir -p ~/.config/systemd/user
cat > ~/.config/systemd/user/claude-sandbox.slice << 'EOF'
[Unit]
Description=Claude Code Sandbox Slice

[Slice]
# 6GB memory limit (leaves 2GB for system on 8GB instance)
MemoryMax=6G
# Soft limit - starts reclaiming memory earlier
MemoryHigh=5G
# Allow swap but limit it
MemorySwapMax=1G
# CPU weight (lower = less priority than system)
CPUWeight=80
EOF
systemctl --user daemon-reload

# Create wrapper script
sudo tee /usr/local/bin/claude-sandboxed << 'EOF'
#!/bin/bash
# Run Claude Code under the claude-sandbox cgroup slice
exec systemd-run --user --slice=claude-sandbox.slice --scope -- claude "$@"
EOF
sudo chmod +x /usr/local/bin/claude-sandboxed
```

### 10. Run Claude

```bash
# Run with memory limits (recommended)
claude-sandboxed --dangerously-skip-permissions

# Or run without limits
claude --dangerously-skip-permissions

# Or run normally with prompts
claude
```

## VS Code Remote Connection

1. Install the "Remote - SSH" extension in VS Code
2. Press `Cmd+Shift+P` (Mac) or `Ctrl+Shift+P` (Windows/Linux)
3. Select "Remote-SSH: Connect to Host"
4. Enter your instance ID: `i-XXXXXXXXXXXX`

## Instance Management

```bash
# Check instance status
aws ec2 describe-instances --instance-ids $INSTANCE_ID \
  --query 'Reservations[0].Instances[0].State.Name' --output text

# Stop instance (saves money, keeps data)
aws ec2 stop-instances --instance-ids $INSTANCE_ID

# Start instance
aws ec2 start-instances --instance-ids $INSTANCE_ID

# Resize instance (must be stopped first)
aws ec2 modify-instance-attribute --instance-id $INSTANCE_ID \
  --instance-type '{"Value": "t4g.xlarge"}'

# Terminate instance (deletes everything)
aws ec2 terminate-instances --instance-ids $INSTANCE_ID
```

## Reference

| Resource | Value |
|----------|-------|
| Region | il-central-1 |
| AMI (Ubuntu 24.04 ARM) | ami-09470b14f336652a6 |
| AMI (Ubuntu 24.04 x86) | ami-0ad01154da7392f3a |
| Instance Type | t4g.large (2 vCPU, 8GB RAM, ARM) |
| Key Pair | claude-sandbox-key |
| VPC CIDR | 172.31.0.0/16 |
| Default User | ubuntu |
| Recommended Disk | 100 GB |
| IAM Instance Profile | ec2-cloudwatch-profile |
| CloudWatch Log Group | /ec2/claude-sandbox |

## Monitoring

**Check instance health remotely (when SSH is down):**
```bash
# Memory, disk, swap (from CloudWatch Agent)
aws cloudwatch get-metric-statistics --namespace CWAgent \
  --metric-name mem_used_percent \
  --dimensions Name=InstanceId,Value=$INSTANCE_ID \
  --start-time $(date -u -v-30M +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 60 --statistics Average

# Check logs for errors
aws logs filter-log-events --log-group-name /ec2/claude-sandbox \
  --filter-pattern "?oom ?kill ?error ?No ?space" --start-time $(date -u -v-1H +%s000)

# Check if earlyoom killed something
aws logs filter-log-events --log-group-name /ec2/claude-sandbox \
  --filter-pattern "earlyoom" --start-time $(date -u -v-1H +%s000)
```

## Troubleshooting

**SSH connection times out:**
- Ensure your AWS CLI session is active (`aws sts get-caller-identity`)
- Verify security group allows SSH from `172.31.0.0/16`
- Check disk isn't full: `df -h /`

**Instance unresponsive but running:**
- Check memory/disk/swap via CloudWatch (see Monitoring section above)
- Check CPU: `aws cloudwatch get-metric-statistics --namespace AWS/EC2 --metric-name CPUUtilization --dimensions Name=InstanceId,Value=$INSTANCE_ID --start-time $(date -u -v-30M +%Y-%m-%dT%H:%M:%S) --end-time $(date -u +%Y-%m-%dT%H:%M:%S) --period 60 --statistics Average`
- Force stop if needed: `aws ec2 stop-instances --instance-ids $INSTANCE_ID --force`

**Disk full:**
- EBS volumes can only be increased, not shrunk
- Expand EBS volume: `aws ec2 modify-volume --volume-id $VOL_ID --size 200`
- Then on the instance: `sudo growpart /dev/nvme0n1 1 && sudo resize2fs /dev/nvme0n1p1`

**Memory exhaustion (earlyoom should handle this automatically):**
- Check earlyoom logs: `journalctl -u earlyoom | grep -i kill`
- If earlyoom didn't fire, thresholds may need adjusting in `/etc/default/earlyoom`

**Claude command not found:**
- Run `sudo npm install -g @anthropic-ai/claude-code`

**API key errors:**
- Verify `ANTHROPIC_API_KEY` is set: `echo $ANTHROPIC_API_KEY`
- Check it's in `~/.env` and sourced from `~/.bashrc`
