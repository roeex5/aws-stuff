#!/bin/bash
# EC2 Claude Code Sandbox - User Data Script
# This script runs on first boot to harden the instance and install Claude Code.
# Usage: aws ec2 run-instances ... --user-data file://scripts/user-data.sh
set -e

# Swap file (2GB)
fallocate -l 2G /swapfile && chmod 600 /swapfile
mkswap /swapfile && swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab

# SSH priority - ensures SSH works even under heavy load
mkdir -p /etc/systemd/system/ssh.service.d
printf '[Service]\nCPUWeight=1000\nOOMScoreAdjust=-900\nNice=-10\n' \
  > /etc/systemd/system/ssh.service.d/priority.conf
systemctl daemon-reload && systemctl restart ssh

# earlyoom - kills runaway processes before they freeze the instance
apt-get update -qq
apt-get install -y -qq earlyoom
echo 'EARLYOOM_ARGS="-m 15,10 -s 100,100 -r 60 --avoid \"(^|/)(sshd|systemd|amazon-cloudwatch|dbus)$\" --prefer \"(^|/)(node|python|python3|pytest|pip|docker)$\" -n"' \
  > /etc/default/earlyoom
systemctl restart earlyoom

# CloudWatch Agent
ARCH=$(dpkg --print-architecture)
wget -q "https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/${ARCH}/latest/amazon-cloudwatch-agent.deb"
dpkg -i amazon-cloudwatch-agent.deb && rm amazon-cloudwatch-agent.deb

cat > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json <<'EOF'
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

/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -s \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json

# Claude Code
apt-get install -y -qq nodejs npm git
npm install -g @anthropic-ai/claude-code
