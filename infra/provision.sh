#!/usr/bin/env bash
# Create the task-tracker stack in us-east-1.
# Run from AWS CloudShell, from the repo root or from anywhere:
#   ALERT_EMAIL=you@example.com bash infra/provision.sh
# Instances stay at 0 until:
#   ASG_MIN=2 ASG_DESIRED=2 ALERT_EMAIL=you@example.com bash infra/provision.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWS_REGION="${AWS_REGION:-us-east-1}"
export AWS_REGION AWS_DEFAULT_REGION="${AWS_REGION}" AWS_PAGER=""

ASG_MIN="${ASG_MIN:-0}"
ASG_DESIRED="${ASG_DESIRED:-0}"
ASG_MAX="${ASG_MAX:-4}"
BUDGET_USD="${BUDGET_USD:-10}"
NAME="devops-task-tracker"
PASSWORD_FILE="${HOME}/.devops-task-tracker-db-password"

log() { printf '==> %s\n' "$*" >&2; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

command -v aws >/dev/null 2>&1 || die "The AWS CLI is not installed. Open AWS CloudShell and run this there."
command -v python3 >/dev/null 2>&1 || die "python3 is required. AWS CloudShell has it."

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
[[ "${ACCOUNT_ID}" =~ ^[0-9]{12}$ ]] || die "Could not read an AWS account id. Sign in first."

log "Account ${ACCOUNT_ID}, region ${AWS_REGION}."
log "A NAT gateway starts billing as soon as it exists. Run infra/teardown.sh when grading is over."

WORKDIR="$(mktemp -d)"
trap 'rm -rf "${WORKDIR}"' EXIT

render() {
  sed \
    -e "s/REPLACE_AWS_ACCOUNT_ID/${ACCOUNT_ID}/g" \
    -e "s/REPLACE_AWS_REGION/${AWS_REGION}/g" \
    -e "s|REPLACE_ALB_FULL_NAME|${ALB_FULL:-REPLACE_ALB_FULL_NAME}|g" \
    "$1"
}

first_id() {
  local value="$1"
  if [[ -z "${value}" || "${value}" == "None" ]]; then
    printf ''
  else
    printf '%s' "${value}"
  fi
}

ensure_budget() {
  if [[ -z "${ALERT_EMAIL:-}" ]]; then
    log "ALERT_EMAIL is unset, so no AWS Budget was created."
    return 0
  fi
  if aws budgets describe-budget --account-id "${ACCOUNT_ID}" --budget-name "${NAME}-monthly" >/dev/null 2>&1; then
    log "Budget ${NAME}-monthly already exists."
    return 0
  fi
  cat >"${WORKDIR}/budget.json" <<EOF
{"BudgetName":"${NAME}-monthly","BudgetLimit":{"Amount":"${BUDGET_USD}","Unit":"USD"},"TimeUnit":"MONTHLY","BudgetType":"COST"}
EOF
  cat >"${WORKDIR}/budget-notifications.json" <<EOF
[
  {"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":50,"ThresholdType":"PERCENTAGE"},"Subscribers":[{"SubscriptionType":"EMAIL","Address":"${ALERT_EMAIL}"}]},
  {"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":80,"ThresholdType":"PERCENTAGE"},"Subscribers":[{"SubscriptionType":"EMAIL","Address":"${ALERT_EMAIL}"}]},
  {"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":100,"ThresholdType":"PERCENTAGE"},"Subscribers":[{"SubscriptionType":"EMAIL","Address":"${ALERT_EMAIL}"}]}
]
EOF
  if aws budgets create-budget \
    --account-id "${ACCOUNT_ID}" \
    --budget "file://${WORKDIR}/budget.json" \
    --notifications-with-subscribers "file://${WORKDIR}/budget-notifications.json" >/dev/null; then
    log "Created a \$${BUDGET_USD}/month budget. Confirm the budget email if AWS sends one."
  else
    log "Budget API call failed. The rest of the stack will still be created. Check billing access and re-run."
  fi
}

ensure_ecr() {
  local repo="$1"
  if ! aws ecr describe-repositories --repository-names "${repo}" --region "${AWS_REGION}" >/dev/null 2>&1; then
    aws ecr create-repository --repository-name "${repo}" --image-tag-mutability IMMUTABLE --region "${AWS_REGION}" >/dev/null
  fi
  aws ecr put-image-tag-mutability --repository-name "${repo}" --image-tag-mutability IMMUTABLE --region "${AWS_REGION}" >/dev/null
  log "ECR ${repo} is immutable."
}

ensure_oidc_and_roles() {
  local oidc_arn="arn:aws:iam::${ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com"
  if ! aws iam get-open-id-connect-provider --open-id-connect-provider-arn "${oidc_arn}" >/dev/null 2>&1; then
    aws iam create-open-id-connect-provider \
      --url https://token.actions.githubusercontent.com \
      --client-id-list sts.amazonaws.com \
      --thumbprint-list 6938fd4d98bab03faadb97b34396831e3780aea1 1c58a3a8518e8759bf075b76b750d4f2df264fcd >/dev/null
    log "Created the GitHub OIDC provider."
  else
    log "GitHub OIDC provider already exists."
  fi

  render "${ROOT}/infra/iam/github-oidc-trust-policy.json" >"${WORKDIR}/github-trust.json"
  render "${ROOT}/infra/iam/ci-ecr-policy.json" >"${WORKDIR}/ci-ecr-policy.json"
  render "${ROOT}/infra/iam/deploy-asg-policy.json" >"${WORKDIR}/deploy-asg-policy.json"
  render "${ROOT}/infra/iam/ec2-instance-policy.json" >"${WORKDIR}/ec2-instance-policy.json"
  cat >"${WORKDIR}/ec2-trust.json" <<'EOF'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}
EOF

  put_role "DevOps-CI-ECR-Role" "${WORKDIR}/github-trust.json" "DevOps-CI-ECR" "${WORKDIR}/ci-ecr-policy.json"
  put_role "DevOps-Deploy-ASG-Role" "${WORKDIR}/github-trust.json" "DevOps-Deploy-ASG" "${WORKDIR}/deploy-asg-policy.json"
  put_role "DevOps-EC2-Instance-Role" "${WORKDIR}/ec2-trust.json" "DevOps-EC2-Instance" "${WORKDIR}/ec2-instance-policy.json"
  aws iam attach-role-policy \
    --role-name DevOps-EC2-Instance-Role \
    --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore >/dev/null

  if ! aws iam get-instance-profile --instance-profile-name DevOps-EC2-Instance-Role >/dev/null 2>&1; then
    aws iam create-instance-profile --instance-profile-name DevOps-EC2-Instance-Role >/dev/null
  fi
  local members
  members="$(aws iam get-instance-profile --instance-profile-name DevOps-EC2-Instance-Role --query 'InstanceProfile.Roles[].RoleName' --output text)"
  if [[ "${members}" != *"DevOps-EC2-Instance-Role"* ]]; then
    aws iam add-role-to-instance-profile \
      --instance-profile-name DevOps-EC2-Instance-Role \
      --role-name DevOps-EC2-Instance-Role >/dev/null
    log "Waiting for the instance profile to become usable."
    sleep 15
  fi
}

put_role() {
  local name="$1" trust="$2" policy_name="$3" policy="$4"
  if ! aws iam get-role --role-name "${name}" >/dev/null 2>&1; then
    aws iam create-role --role-name "${name}" --assume-role-policy-document "file://${trust}" >/dev/null
  else
    aws iam update-assume-role-policy --role-name "${name}" --policy-document "file://${trust}" >/dev/null
  fi
  aws iam put-role-policy --role-name "${name}" --policy-name "${policy_name}" --policy-document "file://${policy}" >/dev/null
  log "IAM role ${name} is in place."
}

ensure_network() {
  VPC_ID="$(first_id "$(aws ec2 describe-vpcs --filters Name=tag:Name,Values=${NAME}-vpc --query 'Vpcs[0].VpcId' --output text)")"
  if [[ -z "${VPC_ID}" ]]; then
    VPC_ID="$(aws ec2 create-vpc --cidr-block 10.0.0.0/16 --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=${NAME}-vpc}]" --query 'Vpc.VpcId' --output text)"
  fi
  aws ec2 modify-vpc-attribute --vpc-id "${VPC_ID}" --enable-dns-hostnames '{"Value":true}' >/dev/null
  aws ec2 modify-vpc-attribute --vpc-id "${VPC_ID}" --enable-dns-support '{"Value":true}' >/dev/null
  log "VPC ${VPC_ID}"

  PUB_A="$(ensure_subnet "${NAME}-public-a" "10.0.1.0/24" "us-east-1a")"
  PUB_B="$(ensure_subnet "${NAME}-public-b" "10.0.2.0/24" "us-east-1b")"
  PRIV_A="$(ensure_subnet "${NAME}-private-a" "10.0.11.0/24" "us-east-1a")"
  PRIV_B="$(ensure_subnet "${NAME}-private-b" "10.0.12.0/24" "us-east-1b")"

  IGW_ID="$(first_id "$(aws ec2 describe-internet-gateways --filters Name=tag:Name,Values=${NAME}-igw --query 'InternetGateways[0].InternetGatewayId' --output text)")"
  if [[ -z "${IGW_ID}" ]]; then
    IGW_ID="$(aws ec2 create-internet-gateway --tag-specifications "ResourceType=internet-gateway,Tags=[{Key=Name,Value=${NAME}-igw}]" --query 'InternetGateway.InternetGatewayId' --output text)"
  fi
  if ! aws ec2 describe-internet-gateways --internet-gateway-ids "${IGW_ID}" --query "InternetGateways[0].Attachments[?VpcId=='${VPC_ID}'] | [0].State" --output text | grep -q available; then
    aws ec2 attach-internet-gateway --internet-gateway-id "${IGW_ID}" --vpc-id "${VPC_ID}" >/dev/null
  fi

  PUBLIC_RT="$(ensure_route_table "${NAME}-public-rt")"
  PRIVATE_RT="$(ensure_route_table "${NAME}-private-rt")"
  ensure_igw_route "${PUBLIC_RT}" "${IGW_ID}"
  associate_route "${PUBLIC_RT}" "${PUB_A}"
  associate_route "${PUBLIC_RT}" "${PUB_B}"

  EIP_ALLOC="$(first_id "$(aws ec2 describe-addresses --filters Name=tag:Name,Values=${NAME}-nat-eip --query 'Addresses[0].AllocationId' --output text)")"
  if [[ -z "${EIP_ALLOC}" ]]; then
    EIP_ALLOC="$(aws ec2 allocate-address --domain vpc --tag-specifications "ResourceType=elastic-ip,Tags=[{Key=Name,Value=${NAME}-nat-eip}]" --query 'AllocationId' --output text)"
  fi
  NAT_ID="$(first_id "$(aws ec2 describe-nat-gateways --filter Name=vpc-id,Values="${VPC_ID}" Name=state,Values=pending,available --query 'NatGateways[0].NatGatewayId' --output text)")"
  if [[ -z "${NAT_ID}" ]]; then
    NAT_ID="$(aws ec2 create-nat-gateway --subnet-id "${PUB_A}" --allocation-id "${EIP_ALLOC}" --tag-specifications "ResourceType=natgateway,Tags=[{Key=Name,Value=${NAME}-nat}]" --query 'NatGateway.NatGatewayId' --output text)"
  fi
  log "Waiting for NAT gateway ${NAT_ID}."
  aws ec2 wait nat-gateway-available --nat-gateway-ids "${NAT_ID}"
  ensure_nat_route "${PRIVATE_RT}" "${NAT_ID}"
  associate_route "${PRIVATE_RT}" "${PRIV_A}"
  associate_route "${PRIVATE_RT}" "${PRIV_B}"

  ALB_SG="$(ensure_sg alb-sg "Task tracker load balancer")"
  EC2_SG="$(ensure_sg ec2-sg "Task tracker instances")"
  RDS_SG="$(ensure_sg rds-sg "Task tracker database")"
  authorize_cidr "${ALB_SG}" 80 "0.0.0.0/0"
  authorize_sg "${EC2_SG}" 3000 "${ALB_SG}"
  authorize_sg "${EC2_SG}" 3001 "${ALB_SG}"
  authorize_sg "${RDS_SG}" 5432 "${EC2_SG}"
}

ensure_subnet() {
  local subnet_name="$1" cidr="$2" az="$3" subnet_id
  subnet_id="$(first_id "$(aws ec2 describe-subnets --filters Name=tag:Name,Values="${subnet_name}" Name=vpc-id,Values="${VPC_ID}" --query 'Subnets[0].SubnetId' --output text)")"
  if [[ -z "${subnet_id}" ]]; then
    subnet_id="$(aws ec2 create-subnet --vpc-id "${VPC_ID}" --cidr-block "${cidr}" --availability-zone "${az}" --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${subnet_name}}]" --query 'Subnet.SubnetId' --output text)"
  fi
  printf '%s\n' "${subnet_id}"
}

ensure_route_table() {
  local rt_name="$1" rt_id
  rt_id="$(first_id "$(aws ec2 describe-route-tables --filters Name=tag:Name,Values="${rt_name}" Name=vpc-id,Values="${VPC_ID}" --query 'RouteTables[0].RouteTableId' --output text)")"
  if [[ -z "${rt_id}" ]]; then
    rt_id="$(aws ec2 create-route-table --vpc-id "${VPC_ID}" --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=${rt_name}}]" --query 'RouteTable.RouteTableId' --output text)"
  fi
  printf '%s\n' "${rt_id}"
}

ensure_igw_route() {
  local rt_id="$1" igw="$2" current
  current="$(aws ec2 describe-route-tables --route-table-ids "${rt_id}" --query "RouteTables[0].Routes[?DestinationCidrBlock=='0.0.0.0/0'].GatewayId | [0]" --output text)"
  if [[ "${current}" != "${igw}" ]]; then
    aws ec2 create-route --route-table-id "${rt_id}" --destination-cidr-block 0.0.0.0/0 --gateway-id "${igw}" >/dev/null
  fi
}

ensure_nat_route() {
  local rt_id="$1" nat="$2" current
  current="$(aws ec2 describe-route-tables --route-table-ids "${rt_id}" --query "RouteTables[0].Routes[?DestinationCidrBlock=='0.0.0.0/0'].NatGatewayId | [0]" --output text)"
  if [[ "${current}" != "${nat}" ]]; then
    aws ec2 create-route --route-table-id "${rt_id}" --destination-cidr-block 0.0.0.0/0 --nat-gateway-id "${nat}" >/dev/null
  fi
}

associate_route() {
  local rt_id="$1" subnet_id="$2" current
  current="$(aws ec2 describe-route-tables --filters "Name=association.subnet-id,Values=${subnet_id}" --query 'RouteTables[0].RouteTableId' --output text)"
  if [[ "${current}" != "${rt_id}" ]]; then
    aws ec2 associate-route-table --route-table-id "${rt_id}" --subnet-id "${subnet_id}" >/dev/null
  fi
}

ensure_sg() {
  local group_name="$1" description="$2" group_id
  group_id="$(first_id "$(aws ec2 describe-security-groups --filters Name=group-name,Values="${group_name}" Name=vpc-id,Values="${VPC_ID}" --query 'SecurityGroups[0].GroupId' --output text)")"
  if [[ -z "${group_id}" ]]; then
    group_id="$(aws ec2 create-security-group --group-name "${group_name}" --description "${description}" --vpc-id "${VPC_ID}" --tag-specifications "ResourceType=security-group,Tags=[{Key=Name,Value=${group_name}}]" --query 'GroupId' --output text)"
  fi
  printf '%s\n' "${group_id}"
}

authorize_cidr() {
  local group_id="$1" port="$2" cidr="$3" err
  if ! err="$(aws ec2 authorize-security-group-ingress --group-id "${group_id}" --protocol tcp --port "${port}" --cidr "${cidr}" 2>&1)"; then
    [[ "${err}" == *"InvalidPermission.Duplicate"* ]] || die "${err}"
  fi
}

authorize_sg() {
  local group_id="$1" port="$2" source_group="$3" err
  if ! err="$(aws ec2 authorize-security-group-ingress --group-id "${group_id}" --protocol tcp --port "${port}" --source-group "${source_group}" 2>&1)"; then
    [[ "${err}" == *"InvalidPermission.Duplicate"* ]] || die "${err}"
  fi
}

ensure_database() {
  if ! aws rds describe-db-subnet-groups --db-subnet-group-name "${NAME}-db" >/dev/null 2>&1; then
    aws rds create-db-subnet-group \
      --db-subnet-group-name "${NAME}-db" \
      --db-subnet-group-description "Private subnets for the task tracker" \
      --subnet-ids "${PRIV_A}" "${PRIV_B}" >/dev/null
  fi

  local status password endpoint
  status="$(aws rds describe-db-instances --db-instance-identifier "${NAME}-db" --query 'DBInstances[0].DBInstanceStatus' --output text 2>/dev/null || true)"
  if [[ -z "${status}" || "${status}" == "None" ]]; then
    password="$(openssl rand -hex 16)"
    umask 077
    printf '%s' "${password}" >"${PASSWORD_FILE}"
    local engine_version
    engine_version="$(aws rds describe-db-engine-versions --engine postgres --region "${AWS_REGION}" --query 'DBEngineVersions[].EngineVersion' --output text | tr '\t' '\n' | grep '^16\.' | sort -V | tail -n 1)"
    [[ -n "${engine_version}" ]] || die "No PostgreSQL 16 engine version is available in ${AWS_REGION}."
    log "Creating RDS PostgreSQL ${engine_version}. This takes several minutes."
    aws rds create-db-instance \
      --db-instance-identifier "${NAME}-db" \
      --db-instance-class db.t3.micro \
      --engine postgres \
      --engine-version "${engine_version}" \
      --allocated-storage 20 \
      --storage-type gp3 \
      --master-username tasktracker \
      --master-user-password "${password}" \
      --db-name tasktracker \
      --vpc-security-group-ids "${RDS_SG}" \
      --db-subnet-group-name "${NAME}-db" \
      --no-publicly-accessible \
      --backup-retention-period 1 \
      --no-deletion-protection >/dev/null
  elif [[ ! -f "${PASSWORD_FILE}" ]] && ! aws secretsmanager describe-secret --secret-id "${NAME}/db-url" >/dev/null 2>&1; then
    die "RDS already exists but the local password file and the Secrets Manager secret are both missing."
  fi

  log "Waiting until RDS is available."
  aws rds wait db-instance-available --db-instance-identifier "${NAME}-db"
  endpoint="$(aws rds describe-db-instances --db-instance-identifier "${NAME}-db" --query 'DBInstances[0].Endpoint.Address' --output text)"

  if aws secretsmanager describe-secret --secret-id "${NAME}/db-url" >/dev/null 2>&1; then
    log "Database secret already exists."
  else
    [[ -f "${PASSWORD_FILE}" ]] || die "Cannot build the database URL without ${PASSWORD_FILE}."
    password="$(cat "${PASSWORD_FILE}")"
    aws secretsmanager create-secret \
      --name "${NAME}/db-url" \
      --secret-string "postgresql://tasktracker:${password}@${endpoint}:5432/tasktracker" >/dev/null
    log "Stored the database URL in Secrets Manager as ${NAME}/db-url."
  fi

  if ! aws ssm get-parameter --name "/${NAME}/image-tag" >/dev/null 2>&1; then
    aws ssm put-parameter --name "/${NAME}/image-tag" --type String --value bootstrap >/dev/null
    log "SSM image tag is bootstrap until the pipeline pushes a real tag."
  fi
}

ensure_load_balancer() {
  TG_FE="$(first_id "$(aws elbv2 describe-target-groups --names tg-frontend --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null || true)")"
  if [[ -z "${TG_FE}" ]]; then
    TG_FE="$(aws elbv2 create-target-group --name tg-frontend --protocol HTTP --port 3000 --vpc-id "${VPC_ID}" --health-check-path /health --health-check-protocol HTTP --matcher HttpCode=200 --query 'TargetGroups[0].TargetGroupArn' --output text)"
  fi
  TG_API="$(first_id "$(aws elbv2 describe-target-groups --names tg-api --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null || true)")"
  if [[ -z "${TG_API}" ]]; then
    TG_API="$(aws elbv2 create-target-group --name tg-api --protocol HTTP --port 3001 --vpc-id "${VPC_ID}" --health-check-path /api/health --health-check-protocol HTTP --matcher HttpCode=200 --query 'TargetGroups[0].TargetGroupArn' --output text)"
  fi

  ALB_ARN="$(first_id "$(aws elbv2 describe-load-balancers --names "${NAME}-alb" --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null || true)")"
  if [[ -z "${ALB_ARN}" ]]; then
    ALB_ARN="$(aws elbv2 create-load-balancer --name "${NAME}-alb" --type application --scheme internet-facing --subnets "${PUB_A}" "${PUB_B}" --security-groups "${ALB_SG}" --query 'LoadBalancers[0].LoadBalancerArn' --output text)"
  fi
  ALB_DNS="$(aws elbv2 describe-load-balancers --load-balancer-arns "${ALB_ARN}" --query 'LoadBalancers[0].DNSName' --output text)"
  ALB_FULL="${ALB_ARN#*:loadbalancer/}"
  TG_FE_FULL="targetgroup/${TG_FE#*:targetgroup/}"
  TG_API_FULL="targetgroup/${TG_API#*:targetgroup/}"
  log "Load balancer http://${ALB_DNS}"

  local listener
  listener="$(first_id "$(aws elbv2 describe-listeners --load-balancer-arn "${ALB_ARN}" --query 'Listeners[?Port==`80`].ListenerArn | [0]' --output text)")"
  if [[ -z "${listener}" ]]; then
    listener="$(aws elbv2 create-listener --load-balancer-arn "${ALB_ARN}" --protocol HTTP --port 80 --default-actions "Type=forward,TargetGroupArn=${TG_FE}" --query 'Listeners[0].ListenerArn' --output text)"
    aws elbv2 create-rule --listener-arn "${listener}" --priority 10 --conditions Field=path-pattern,Values='/api/*' --actions "Type=forward,TargetGroupArn=${TG_API}" >/dev/null
  fi
}

ensure_compute() {
  local ami user_data_b64
  ami="$(aws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 --query 'Parameter.Value' --output text)"
  user_data_b64="$(base64 -w 0 "${ROOT}/infra/user-data.sh")"
  AMI_ID="${ami}" USER_DATA_B64="${user_data_b64}" EC2_SG="${EC2_SG}" LT_JSON="${WORKDIR}/launch-template.json" python3 - <<'PY'
import json, os
data = {
    "ImageId": os.environ["AMI_ID"],
    "InstanceType": "t3.micro",
    "IamInstanceProfile": {"Name": "DevOps-EC2-Instance-Role"},
    "SecurityGroupIds": [os.environ["EC2_SG"]],
    "MetadataOptions": {"HttpTokens": "required", "HttpEndpoint": "enabled", "HttpPutResponseHopLimit": 2},
    "UserData": os.environ["USER_DATA_B64"],
    "TagSpecifications": [{"ResourceType": "instance", "Tags": [{"Key": "Name", "Value": "devops-task-tracker"}]}],
}
with open(os.environ["LT_JSON"], "w", encoding="utf-8") as handle:
    json.dump(data, handle)
PY

  if aws ec2 describe-launch-templates --launch-template-names devops-task-tracker-lt >/dev/null 2>&1; then
    local version
    version="$(aws ec2 create-launch-template-version --launch-template-name devops-task-tracker-lt --launch-template-data "file://${WORKDIR}/launch-template.json" --query 'LaunchTemplateVersion.VersionNumber' --output text)"
    aws ec2 modify-launch-template --launch-template-name devops-task-tracker-lt --default-version "${version}" >/dev/null
  else
    aws ec2 create-launch-template --launch-template-name devops-task-tracker-lt --launch-template-data "file://${WORKDIR}/launch-template.json" >/dev/null
  fi

  if aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names devops-task-tracker-asg --query 'AutoScalingGroups[0].AutoScalingGroupName' --output text | grep -q devops-task-tracker-asg; then
    aws autoscaling update-auto-scaling-group \
      --auto-scaling-group-name devops-task-tracker-asg \
      --launch-template LaunchTemplateName=devops-task-tracker-lt,Version='$Latest' \
      --min-size "${ASG_MIN}" \
      --max-size "${ASG_MAX}" \
      --desired-capacity "${ASG_DESIRED}" \
      --vpc-zone-identifier "${PRIV_A},${PRIV_B}" \
      --health-check-type ELB \
      --health-check-grace-period 600 >/dev/null
    aws autoscaling attach-load-balancer-target-groups \
      --auto-scaling-group-name devops-task-tracker-asg \
      --target-group-arns "${TG_FE}" "${TG_API}" >/dev/null || true
  else
    aws autoscaling create-auto-scaling-group \
      --auto-scaling-group-name devops-task-tracker-asg \
      --launch-template LaunchTemplateName=devops-task-tracker-lt,Version='$Latest' \
      --min-size "${ASG_MIN}" \
      --max-size "${ASG_MAX}" \
      --desired-capacity "${ASG_DESIRED}" \
      --vpc-zone-identifier "${PRIV_A},${PRIV_B}" \
      --target-group-arns "${TG_FE}" "${TG_API}" \
      --health-check-type ELB \
      --health-check-grace-period 600 \
      --tags Key=Name,Value=devops-task-tracker,PropagateAtLaunch=true
  fi
  aws autoscaling put-scaling-policy \
    --auto-scaling-group-name devops-task-tracker-asg \
    --policy-name cpu-50 \
    --policy-type TargetTrackingScaling \
    --target-tracking-configuration '{"PredefinedMetricSpecification":{"PredefinedMetricType":"ASGAverageCPUUtilization"},"TargetValue":50.0}' >/dev/null
  log "Auto Scaling Group min=${ASG_MIN} desired=${ASG_DESIRED} max=${ASG_MAX}."
}

ensure_observability() {
  TOPIC_ARN="$(aws sns create-topic --name "${NAME}-alerts" --query 'TopicArn' --output text)"
  if [[ -n "${ALERT_EMAIL:-}" ]]; then
    aws sns subscribe --topic-arn "${TOPIC_ARN}" --protocol email --notification-endpoint "${ALERT_EMAIL}" >/dev/null
    log "Confirm the SNS subscription email sent to ${ALERT_EMAIL}."
  else
    log "ALERT_EMAIL is unset, so the alarms have no email subscriber yet."
  fi

  cat >"${WORKDIR}/unhealthy-alarm.json" <<EOF
{
  "AlarmName": "Unhealthy-Targets-Alarm",
  "AlarmDescription": "Either task-tracker target group has an unhealthy instance",
  "EvaluationPeriods": 1,
  "DatapointsToAlarm": 1,
  "Threshold": 1,
  "ComparisonOperator": "GreaterThanOrEqualToThreshold",
  "TreatMissingData": "notBreaching",
  "AlarmActions": ["${TOPIC_ARN}"],
  "Metrics": [
    {"Id": "fe", "ReturnData": false, "MetricStat": {"Metric": {"Namespace": "AWS/ApplicationELB", "MetricName": "UnHealthyHostCount", "Dimensions": [{"Name": "LoadBalancer", "Value": "${ALB_FULL}"}, {"Name": "TargetGroup", "Value": "${TG_FE_FULL}"}]}, "Period": 60, "Stat": "Maximum"}},
    {"Id": "api", "ReturnData": false, "MetricStat": {"Metric": {"Namespace": "AWS/ApplicationELB", "MetricName": "UnHealthyHostCount", "Dimensions": [{"Name": "LoadBalancer", "Value": "${ALB_FULL}"}, {"Name": "TargetGroup", "Value": "${TG_API_FULL}"}]}, "Period": 60, "Stat": "Maximum"}},
    {"Id": "total", "Expression": "fe+api", "Label": "UnhealthyHosts", "ReturnData": true}
  ]
}
EOF
  aws cloudwatch put-metric-alarm --cli-input-json "file://${WORKDIR}/unhealthy-alarm.json" >/dev/null
  aws cloudwatch put-metric-alarm \
    --alarm-name High-5XX-Errors-Alarm \
    --alarm-description "ALB target 5XX count" \
    --namespace AWS/ApplicationELB \
    --metric-name HTTPCode_Target_5XX_Count \
    --dimensions "Name=LoadBalancer,Value=${ALB_FULL}" \
    --statistic Sum \
    --period 60 \
    --evaluation-periods 1 \
    --threshold 5 \
    --comparison-operator GreaterThanOrEqualToThreshold \
    --treat-missing-data notBreaching \
    --alarm-actions "${TOPIC_ARN}" >/dev/null

  render "${ROOT}/infra/cloudwatch-dashboard.json" >"${WORKDIR}/dashboard.json"
  aws cloudwatch put-dashboard --dashboard-name "${NAME}" --dashboard-body "file://${WORKDIR}/dashboard.json" >/dev/null
  log "CloudWatch dashboard ${NAME} and both alarms are in place."
}

write_outputs() {
  cat >"${ROOT}/infra/outputs.env" <<EOF
AWS_ACCOUNT_ID=${ACCOUNT_ID}
AWS_REGION=${AWS_REGION}
AWS_ROLE_CI_ARN=arn:aws:iam::${ACCOUNT_ID}:role/DevOps-CI-ECR-Role
AWS_ROLE_DEPLOY_ARN=arn:aws:iam::${ACCOUNT_ID}:role/DevOps-Deploy-ASG-Role
ALB_DNS=${ALB_DNS}
ALB_URL=http://${ALB_DNS}
EOF
  chmod 600 "${ROOT}/infra/outputs.env"
  log "Wrote infra/outputs.env. Add these GitHub Actions secrets:"
  printf 'AWS_ROLE_CI_ARN=%s\n' "arn:aws:iam::${ACCOUNT_ID}:role/DevOps-CI-ECR-Role"
  printf 'AWS_ROLE_DEPLOY_ARN=%s\n' "arn:aws:iam::${ACCOUNT_ID}:role/DevOps-Deploy-ASG-Role"
  printf 'ALB_URL=%s\n' "http://${ALB_DNS}"
  if [[ "${ASG_MIN}" == "0" ]]; then
    log "EC2 is still off. After images exist in ECR, run: ASG_MIN=2 ASG_DESIRED=2 bash infra/provision.sh"
  fi
}

ensure_budget
ensure_ecr task-tracker-api
ensure_ecr task-tracker-frontend
ensure_oidc_and_roles
ensure_network
ensure_database
ensure_load_balancer
ensure_compute
ensure_observability
write_outputs
log "Provisioning finished."
