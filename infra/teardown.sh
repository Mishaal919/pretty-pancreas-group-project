#!/usr/bin/env bash
# Delete the stack created by infra/provision.sh.
# Run in AWS CloudShell: bash infra/teardown.sh
# The GitHub OIDC provider is left in the account because other repositories may use it.
set -euo pipefail

AWS_REGION="${AWS_REGION:-us-east-1}"
export AWS_REGION AWS_DEFAULT_REGION="${AWS_REGION}" AWS_PAGER=""
NAME="devops-task-tracker"

log() { printf '==> %s\n' "$*" >&2; }
blank() {
  [[ -z "${1:-}" || "${1}" == "None" ]]
}

command -v aws >/dev/null 2>&1 || {
  printf 'ERROR: The AWS CLI is not installed. Run this in AWS CloudShell.\n' >&2
  exit 1
}

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
log "Tearing down ${NAME} in account ${ACCOUNT_ID}, region ${AWS_REGION}."

if aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names devops-task-tracker-asg --query 'AutoScalingGroups[0].AutoScalingGroupName' --output text | grep -q devops-task-tracker-asg; then
  log "Deleting the Auto Scaling Group and its instances."
  aws autoscaling delete-auto-scaling-group --auto-scaling-group-name devops-task-tracker-asg --force-delete
  for _ in $(seq 1 40); do
    left="$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names devops-task-tracker-asg --query 'length(AutoScalingGroups)' --output text)"
    [[ "${left}" == "0" ]] && break
    sleep 15
  done
fi

if aws ec2 describe-launch-templates --launch-template-names devops-task-tracker-lt >/dev/null 2>&1; then
  aws ec2 delete-launch-template --launch-template-name devops-task-tracker-lt >/dev/null
  log "Deleted the launch template."
fi

ALB_ARN="$(aws elbv2 describe-load-balancers --names "${NAME}-alb" --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null || true)"
if ! blank "${ALB_ARN}"; then
  log "Deleting the load balancer."
  aws elbv2 delete-load-balancer --load-balancer-arn "${ALB_ARN}" >/dev/null
  aws elbv2 wait load-balancers-deleted --load-balancer-arns "${ALB_ARN}"
fi
for tg_name in tg-frontend tg-api; do
  tg_arn="$(aws elbv2 describe-target-groups --names "${tg_name}" --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null || true)"
  if ! blank "${tg_arn}"; then
    aws elbv2 delete-target-group --target-group-arn "${tg_arn}" >/dev/null || true
    log "Deleted target group ${tg_name}."
  fi
done

if aws rds describe-db-instances --db-instance-identifier "${NAME}-db" >/dev/null 2>&1; then
  log "Deleting RDS. This often takes about 10 minutes."
  aws rds delete-db-instance --db-instance-identifier "${NAME}-db" --skip-final-snapshot --delete-automated-backups >/dev/null
  aws rds wait db-instance-deleted --db-instance-identifier "${NAME}-db"
fi
aws rds delete-db-subnet-group --db-subnet-group-name "${NAME}-db" >/dev/null 2>&1 || true

aws secretsmanager delete-secret --secret-id "${NAME}/db-url" --force-delete-without-recovery >/dev/null 2>&1 || true
aws ssm delete-parameter --name "/${NAME}/image-tag" >/dev/null 2>&1 || true
rm -f "${HOME}/.devops-task-tracker-db-password"

VPC_ID="$(aws ec2 describe-vpcs --filters Name=tag:Name,Values=${NAME}-vpc --query 'Vpcs[0].VpcId' --output text)"
if ! blank "${VPC_ID}"; then
  nat_ids="$(aws ec2 describe-nat-gateways --filter Name=vpc-id,Values="${VPC_ID}" Name=state,Values=pending,available --query 'NatGateways[].NatGatewayId' --output text)"
  for nat_id in ${nat_ids}; do
    blank "${nat_id}" && continue
    log "Deleting NAT gateway ${nat_id}."
    aws ec2 delete-nat-gateway --nat-gateway-id "${nat_id}" >/dev/null
    aws ec2 wait nat-gateway-deleted --nat-gateway-ids "${nat_id}"
  done

  eips="$(aws ec2 describe-addresses --filters Name=tag:Name,Values=${NAME}-nat-eip --query 'Addresses[].AllocationId' --output text)"
  for eip in ${eips}; do
    blank "${eip}" && continue
    aws ec2 release-address --allocation-id "${eip}" >/dev/null || true
  done

  igw_ids="$(aws ec2 describe-internet-gateways --filters Name=attachment.vpc-id,Values="${VPC_ID}" --query 'InternetGateways[].InternetGatewayId' --output text)"
  for igw_id in ${igw_ids}; do
    blank "${igw_id}" && continue
    aws ec2 detach-internet-gateway --internet-gateway-id "${igw_id}" --vpc-id "${VPC_ID}" >/dev/null || true
    aws ec2 delete-internet-gateway --internet-gateway-id "${igw_id}" >/dev/null || true
  done

  subnet_ids="$(aws ec2 describe-subnets --filters Name=vpc-id,Values="${VPC_ID}" --query 'Subnets[].SubnetId' --output text)"
  for subnet_id in ${subnet_ids}; do
    blank "${subnet_id}" && continue
    for _ in $(seq 1 10); do
      aws ec2 delete-subnet --subnet-id "${subnet_id}" >/dev/null 2>&1 && break
      sleep 10
    done
  done

  main_rt="$(aws ec2 describe-route-tables --filters Name=vpc-id,Values="${VPC_ID}" Name=association.main,Values=true --query 'RouteTables[0].RouteTableId' --output text)"
  rt_ids="$(aws ec2 describe-route-tables --filters Name=vpc-id,Values="${VPC_ID}" --query 'RouteTables[].RouteTableId' --output text)"
  for rt_id in ${rt_ids}; do
    [[ "${rt_id}" == "${main_rt}" ]] && continue
    blank "${rt_id}" && continue
    aws ec2 delete-route-table --route-table-id "${rt_id}" >/dev/null 2>&1 || true
  done

  for _ in $(seq 1 6); do
    sg_ids="$(aws ec2 describe-security-groups --filters Name=vpc-id,Values="${VPC_ID}" --query 'SecurityGroups[?GroupName!=`default`].GroupId' --output text)"
    blank "${sg_ids}" && break
    for sg_id in ${sg_ids}; do
      blank "${sg_id}" && continue
      aws ec2 delete-security-group --group-id "${sg_id}" >/dev/null 2>&1 || true
    done
    sleep 5
  done

  aws ec2 delete-vpc --vpc-id "${VPC_ID}" >/dev/null
  log "Deleted VPC ${VPC_ID}."
fi

for repo in task-tracker-api task-tracker-frontend; do
  aws ecr delete-repository --repository-name "${repo}" --force --region "${AWS_REGION}" >/dev/null 2>&1 || true
done

delete_role() {
  local name="$1"
  if ! aws iam get-role --role-name "${name}" >/dev/null 2>&1; then
    return 0
  fi
  policies="$(aws iam list-role-policies --role-name "${name}" --query 'PolicyNames[]' --output text)"
  for policy in ${policies}; do
    blank "${policy}" && continue
    aws iam delete-role-policy --role-name "${name}" --policy-name "${policy}" >/dev/null
  done
  attached="$(aws iam list-attached-role-policies --role-name "${name}" --query 'AttachedPolicies[].PolicyArn' --output text)"
  for arn in ${attached}; do
    blank "${arn}" && continue
    aws iam detach-role-policy --role-name "${name}" --policy-arn "${arn}" >/dev/null
  done
  aws iam delete-role --role-name "${name}" >/dev/null
  log "Deleted IAM role ${name}."
}

if aws iam get-instance-profile --instance-profile-name DevOps-EC2-Instance-Role >/dev/null 2>&1; then
  aws iam remove-role-from-instance-profile --instance-profile-name DevOps-EC2-Instance-Role --role-name DevOps-EC2-Instance-Role >/dev/null 2>&1 || true
  aws iam delete-instance-profile --instance-profile-name DevOps-EC2-Instance-Role >/dev/null 2>&1 || true
fi
delete_role DevOps-EC2-Instance-Role
delete_role DevOps-CI-ECR-Role
delete_role DevOps-Deploy-ASG-Role

aws cloudwatch delete-alarms --alarm-names Unhealthy-Targets-Alarm High-5XX-Errors-Alarm >/dev/null 2>&1 || true
aws cloudwatch delete-dashboards --dashboard-names "${NAME}" >/dev/null 2>&1 || true
topic_arn="$(aws sns list-topics --query "Topics[?ends_with(TopicArn, ':${NAME}-alerts')].TopicArn | [0]" --output text)"
if ! blank "${topic_arn}"; then
  aws sns delete-topic --topic-arn "${topic_arn}" >/dev/null
fi
aws budgets delete-budget --account-id "${ACCOUNT_ID}" --budget-name "${NAME}-monthly" >/dev/null 2>&1 || true

log "Teardown finished. The GitHub OIDC provider was left in place."
log "Confirm in the billing console that the NAT gateway and the Elastic IP are gone."
