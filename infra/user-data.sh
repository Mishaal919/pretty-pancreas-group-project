#!/usr/bin/env bash
set -euo pipefail

# EC2 Launch Template User Data (Amazon Linux 2023)
# Installs Docker, Docker Compose v2, and CloudWatch Agent, then starts the app stack.

AWS_REGION="$(curl -s http://169.254.169.254/latest/meta-data/placement/region)"
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
ECR_REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"

dnf update -y
dnf install -y docker amazon-cloudwatch-agent jq

systemctl enable --now docker

# Install Docker Compose v2 plugin
mkdir -p /usr/local/lib/docker/cli-plugins
curl -SL "https://github.com/docker/compose/releases/download/v2.29.7/docker-compose-linux-x86_64" \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose

# Configure CloudWatch Agent for memory metrics
cat <<'EOF' > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
{
  "metrics": {
    "namespace": "CWAgent",
    "metrics_collected": {
      "mem": {
        "measurement": ["mem_used_percent"]
      }
    },
    "append_dimensions": {
      "AutoScalingGroupName": "${aws:AutoScalingGroupName}",
      "InstanceId": "${aws:InstanceId}"
    }
  }
}
EOF
/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -s -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json

# Fetch runtime config from SSM Parameter Store and Secrets Manager
IMAGE_TAG="$(aws ssm get-parameter --region "$AWS_REGION" --name /devops-task-tracker/image-tag --query 'Parameter.Value' --output text)"
DATABASE_URL="$(aws secretsmanager get-secret-value --region "$AWS_REGION" --secret-id devops-task-tracker/db-url --query 'SecretString' --output text)"

mkdir -p /opt/task-tracker
cd /opt/task-tracker

cat <<EOF > .env
AWS_REGION=${AWS_REGION}
ECR_REGISTRY=${ECR_REGISTRY}
ECR_API_REPO=task-tracker-api
ECR_FRONTEND_REPO=task-tracker-frontend
IMAGE_TAG=${IMAGE_TAG}
DATABASE_URL=${DATABASE_URL}
EOF

cat <<'EOF' > docker-compose.prod.yml
services:
  api:
    image: ${ECR_REGISTRY}/${ECR_API_REPO}:${IMAGE_TAG}
    container_name: task-tracker-api
    restart: always
    environment:
      PORT: 3001
      DATABASE_URL: ${DATABASE_URL}
      APP_VERSION: ${IMAGE_TAG}
    ports:
      - '3001:3001'
    logging:
      driver: awslogs
      options:
        awslogs-region: ${AWS_REGION}
        awslogs-group: /devops-task-tracker/api
        awslogs-create-group: 'true'
    networks:
      - app-network

  frontend:
    image: ${ECR_REGISTRY}/${ECR_FRONTEND_REPO}:${IMAGE_TAG}
    container_name: task-tracker-frontend
    restart: always
    environment:
      PORT: 3000
      API_URL: http://api:3001
      APP_VERSION: ${IMAGE_TAG}
    ports:
      - '3000:3000'
    depends_on:
      - api
    logging:
      driver: awslogs
      options:
        awslogs-region: ${AWS_REGION}
        awslogs-group: /devops-task-tracker/frontend
        awslogs-create-group: 'true'
    networks:
      - app-network

networks:
  app-network:
    driver: bridge
EOF

aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$ECR_REGISTRY"
docker compose -f docker-compose.prod.yml pull
docker compose -f docker-compose.prod.yml up -d
