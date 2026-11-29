# Architecture

Region: `us-east-1`. Two Availability Zones, `us-east-1a` and `us-east-1b`.

```mermaid
flowchart TB
  user[Browser]

  subgraph gh [GitHub]
    pr[Pull request: stages 1 to 10]
    mainpush[Push to main: stages 11 and 12]
  end

  subgraph publicNets [Public subnets 10.0.1.0/24 and 10.0.2.0/24]
    igw[Internet Gateway]
    alb[Application Load Balancer]
    nat[NAT Gateway in 1a]
  end

  subgraph privateNets [Private subnets 10.0.11.0/24 and 10.0.12.0/24]
    asg[Auto Scaling Group t3.micro min 2 max 4]
    fe[frontend container :3000]
    api[api container :3001]
    rds[(RDS PostgreSQL db.t3.micro)]
  end

  ecr[ECR immutable SHA and SemVer tags]
  ssm[SSM Parameter Store image tag]
  secret[Secrets Manager DB URL]
  cw[CloudWatch logs metrics dashboard]
  sns[SNS email alarms]

  user --> igw --> alb
  alb -->|"/*"| fe
  alb -->|"/api/*"| api
  fe --> api
  api --> rds
  asg --> fe
  asg --> api
  privateNets --> nat --> igw

  pr --> mainpush
  mainpush -->|"OIDC DevOps-CI-ECR-Role"| ecr
  mainpush -->|"OIDC DevOps-Deploy-ASG-Role"| ssm
  mainpush --> asg
  asg --> ecr
  asg --> secret
  asg --> ssm
  fe --> cw
  api --> cw
  alb --> cw
  cw --> sns
```

## Request path

1. The browser hits the public load balancer on port 80.
2. `/api/*` goes to the API target group, port 3001, health check `/api/health`.
3. Every other path goes to the frontend target group, port 3000, health check `/health`.
4. The frontend proxies `/api` to the API container on the Docker network.
5. The API reads and writes Amazon RDS in the private subnets. The connection string is in Secrets Manager, not in git.

Instances have no public IP and no SSH. The EC2 security group accepts 3000 and 3001 only from the load balancer security group. Admin access is SSM Session Manager.

## Pipeline

| Stage | Where it runs | What it does |
| --- | --- | --- |
| 1–10 | Every push and pull request | Commit metadata, Gitleaks, ESLint, Prettier, Hadolint, Jest, SonarCloud, Snyk, image build, Trivy |
| 11 | Push to `main` only | OIDC into the CI role, push the SHA tag and a `v1.0.<run>` tag to ECR |
| 12 | Push to `main` only | Write the SHA to SSM, refresh the Auto Scaling Group, smoke test, roll back if the smoke test fails |

GitHub does not store AWS keys. The CI and deploy roles trust `token.actions.githubusercontent.com` for `repo:Mishaal919/pretty-pancreas-group-project:ref:refs/heads/main` only. A manual rollback workflow takes an image tag and refreshes the group again.

## What an instance does on boot

User data installs Docker and a systemd service. The service reads `/devops-task-tracker/image-tag`. While that value is `bootstrap` it waits. When the pipeline writes a real tag, the instance logs into ECR and starts `docker-compose.prod.yml`. Logs go to `/devops-task-tracker/api` and `/devops-task-tracker/frontend`. Memory percent goes to the CloudWatch agent.
