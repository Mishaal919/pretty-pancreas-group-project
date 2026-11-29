#!/usr/bin/env bash
set -euo pipefail

# Amazon Linux 2023 launch-template user data.
# Installs Docker and a service that retries until SSM has a real image tag.

imds_token() {
  curl -fsS -X PUT "http://169.254.169.254/latest/api/token" \
    -H "X-aws-ec2-metadata-token-ttl-seconds: 21600" || true
}

TOKEN="$(imds_token)"
if [[ -n "${TOKEN}" ]]; then
  AWS_REGION="$(curl -fsS -H "X-aws-ec2-metadata-token: ${TOKEN}" http://169.254.169.254/latest/meta-data/placement/region)"
else
  AWS_REGION="$(curl -fsS http://169.254.169.254/latest/meta-data/placement/region)"
fi

dnf install -y docker amazon-cloudwatch-agent
systemctl enable --now docker

install -d /usr/local/lib/docker/cli-plugins /usr/libexec/docker/cli-plugins
curl -fsSL "https://github.com/docker/compose/releases/download/v2.29.7/docker-compose-linux-x86_64" \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose
cp /usr/local/lib/docker/cli-plugins/docker-compose /usr/libexec/docker/cli-plugins/docker-compose

cat <<'EOF' >/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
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

install -d /opt/task-tracker

cat <<'EOF' >/opt/task-tracker/docker-compose.prod.yml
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
    healthcheck:
      test:
        [
          'CMD',
          'node',
          '-e',
          'fetch("http://127.0.0.1:3001/health").then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))',
        ]
      interval: 15s
      timeout: 5s
      retries: 3
      start_period: 25s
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
    healthcheck:
      test:
        [
          'CMD',
          'node',
          '-e',
          'fetch("http://127.0.0.1:3000/health").then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))',
        ]
      interval: 15s
      timeout: 5s
      retries: 3
      start_period: 15s
    networks:
      - app-network

networks:
  app-network:
    driver: bridge
EOF

cat <<'EOF' >/opt/task-tracker/start.sh
#!/usr/bin/env bash
set -euo pipefail
cd /opt/task-tracker

token="$(curl -fsS -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600" || true)"
if [[ -n "${token}" ]]; then
  AWS_REGION="$(curl -fsS -H "X-aws-ec2-metadata-token: ${token}" http://169.254.169.254/latest/meta-data/placement/region)"
else
  AWS_REGION="$(curl -fsS http://169.254.169.254/latest/meta-data/placement/region)"
fi
export AWS_REGION AWS_DEFAULT_REGION="${AWS_REGION}"

account_id="$(aws sts get-caller-identity --query Account --output text)"
ecr_registry="${account_id}.dkr.ecr.${AWS_REGION}.amazonaws.com"
image_tag="$(aws ssm get-parameter --region "${AWS_REGION}" --name /devops-task-tracker/image-tag --query 'Parameter.Value' --output text)"

if [[ -z "${image_tag}" || "${image_tag}" == "bootstrap" || "${image_tag}" == "None" ]]; then
  echo "SSM image tag is '${image_tag}'. Waiting for a real ECR tag."
  exit 1
fi

database_url="$(aws secretsmanager get-secret-value --region "${AWS_REGION}" --secret-id devops-task-tracker/db-url --query 'SecretString' --output text)"

cat > .env <<ENV
AWS_REGION=${AWS_REGION}
ECR_REGISTRY=${ecr_registry}
ECR_API_REPO=task-tracker-api
ECR_FRONTEND_REPO=task-tracker-frontend
IMAGE_TAG=${image_tag}
DATABASE_URL=${database_url}
ENV

aws ecr get-login-password --region "${AWS_REGION}" | docker login --username AWS --password-stdin "${ecr_registry}"
docker compose -f docker-compose.prod.yml pull
docker compose -f docker-compose.prod.yml up -d
EOF

cat <<'EOF' >/opt/task-tracker/start-loop.sh
#!/usr/bin/env bash
set -uo pipefail
until /opt/task-tracker/start.sh; do
  echo "Task Tracker is not ready. Retrying in 30s."
  sleep 30
done
sleep infinity
EOF

chmod 700 /opt/task-tracker/start.sh /opt/task-tracker/start-loop.sh

cat <<'EOF' >/etc/systemd/system/task-tracker.service
[Unit]
Description=Task Tracker containers
After=docker.service network-online.target
Requires=docker.service

[Service]
Type=simple
WorkingDirectory=/opt/task-tracker
ExecStart=/opt/task-tracker/start-loop.sh
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now task-tracker.service
