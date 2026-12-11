#!/bin/bash
set -euxo pipefail
fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl gnupg unzip fontconfig openjdk-21-jre docker.io git
install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key -o /etc/apt/keyrings/jenkins-keyring.asc
echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" > /etc/apt/sources.list.d/jenkins.list
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y jenkins
curl -fsSL https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o /tmp/a.zip && unzip -q /tmp/a.zip -d /tmp && /tmp/aws/install
KV=$(curl -fsSL https://dl.k8s.io/release/stable-1.34.txt)
curl -fsSLo /usr/local/bin/kubectl https://dl.k8s.io/release/$KV/bin/linux/amd64/kubectl && chmod +x /usr/local/bin/kubectl
curl -sfL https://raw.githubusercontent.com/aquasecurity/trivy/main/contrib/install.sh | sh -s -- -b /usr/local/bin
usermod -aG docker jenkins
systemctl enable --now docker
systemctl enable jenkins
# Restart so the jenkins user picks up its new docker group membership
systemctl restart jenkins