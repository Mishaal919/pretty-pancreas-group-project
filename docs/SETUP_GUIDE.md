# Step-by-Step Setup, Deployment & Demonstration Guide

This guide walks you through setting up everything from scratch (GitHub, SonarCloud, Snyk, AWS) and running every demonstration required for your final submission.

---

## Step 1: Set an AWS Budget Alert (Do This First!)
1. Log in to the **AWS Console** → **Billing and Cost Management** → **Budgets** → **Create budget**.
2. Choose **Zero spend budget** or **Monthly cost budget** (e.g., `$10.00/month`) with email alerts at 50%, 80%, and 100%.
3. Keep EC2 instances at `t3.micro` (or `t2.micro`) and RDS at `db.t3.micro`. Scale ASG min/desired to `0` when not actively testing, then back to `2` before grading.

---

## Step 2: Create GitHub Repository & Branch Protection
1. Create a GitHub repository (e.g. `devops-task-tracker`) and invite all 3–5 group members as collaborators.
2. Push this codebase to `main`.
3. Go to **Settings → Branches → Add branch protection rule** for `main`:
   - Check **Require a pull request before merging** → **Require approvals: 1**.
   - Check **Require status checks to pass before merging** → add all 10 CI jobs (`1. Code Commit & Branch Gate` through `10. Container Image Scan (Trivy)`).
   - Check **Do not allow bypassing the above settings** (optional, recommended).
4. Enable **Dependabot**: **Settings → Code security and analysis → Dependabot alerts & Dependabot security updates**.

---

## Step 3: Set Up SonarCloud & Snyk
1. **SonarCloud** (`https://sonarcloud.io`):
   - Sign in with GitHub → **Analyze new project** → select your repository.
   - Disable **Automatic Analysis** in SonarCloud project settings (since we run it in GitHub Actions).
   - Copy your **Project Key** and **Organization** into `sonar-project.properties`.
   - Generate a token under **My Account → Security** and save it as GitHub Secret `SONAR_TOKEN`.
2. **Snyk** (`https://app.snyk.io`):
   - Sign in with GitHub → **Account Settings → General → Auth Token**.
   - Save it as GitHub Secret `SNYK_TOKEN`.

---

## Step 4: Provision AWS Infrastructure
You can create the infrastructure via the AWS Console or AWS CLI. From AWS CloudShell, `bash infra/provision.sh` applies this design and prints the GitHub secrets to save. It leaves the Auto Scaling Group at 0 instances until you re-run it with `ASG_MIN=2 ASG_DESIRED=2`. `bash infra/teardown.sh` removes the stack after grading. The account id stays a `REPLACE_AWS_ACCOUNT_ID` placeholder in git; the script fills it at run time. Below is the same configuration if you build it by hand:

### 4.1 ECR Repositories (Tag Immutability Enabled)
```bash
aws ecr create-repository --repository-name task-tracker-api --image-tag-mutability IMMUTABLE --region us-east-1
aws ecr create-repository --repository-name task-tracker-frontend --image-tag-mutability IMMUTABLE --region us-east-1
```

### 4.2 GitHub OIDC Provider & Least-Privilege IAM Roles
1. Create the GitHub OIDC Identity Provider in IAM:
   - Provider URL: `https://token.actions.githubusercontent.com`
   - Audience: `sts.amazonaws.com`
2. Replace `REPLACE_AWS_ACCOUNT_ID`, `REPLACE_AWS_REGION`, `REPLACE_GITHUB_ORG`, and `REPLACE_GITHUB_REPO` in `infra/iam/*.json`.
3. Create 3 IAM roles:
   - `DevOps-CI-ECR-Role` (trust: `github-oidc-trust-policy.json`, policy: `ci-ecr-policy.json`) → save ARN as GitHub Secret `AWS_ROLE_CI_ARN`.
   - `DevOps-Deploy-ASG-Role` (trust: `github-oidc-trust-policy.json`, policy: `deploy-asg-policy.json`) → save ARN as GitHub Secret `AWS_ROLE_DEPLOY_ARN`.
   - `DevOps-EC2-Instance-Role` (trust: `ec2.amazonaws.com`, policy: `ec2-instance-policy.json` + AWS managed `AmazonSSMManagedInstanceCore`). Create an Instance Profile with this role.

### 4.3 VPC, Subnets, Route Tables, and Security Groups
- **VPC**: `10.0.0.0/16` (enable DNS hostnames & DNS support).
- **Public Subnets** (2 AZs): `10.0.1.0/24` (`us-east-1a`), `10.0.2.0/24` (`us-east-1b`). Route `0.0.0.0/0` → Internet Gateway.
- **Private Subnets** (2 AZs): `10.0.11.0/24` (`us-east-1a`), `10.0.12.0/24` (`us-east-1b`). Route `0.0.0.0/0` → NAT Gateway (placed in Public Subnet A).
- **Security Groups**:
  - `alb-sg`: Inbound TCP `80` (and `443` if using ACM TLS) from `0.0.0.0/0`.
  - `ec2-sg`: Inbound TCP `3000` and `3001` from `alb-sg` ONLY. **No SSH (port 22) rule.**
  - `rds-sg`: Inbound TCP `5432` from `ec2-sg` ONLY.

### 4.4 RDS PostgreSQL, Secrets Manager & SSM Parameter Store
1. Create an **RDS PostgreSQL** (`db.t3.micro`) in the **private subnets** using `rds-sg`, database name `tasktracker`.
2. Store the connection string in **AWS Secrets Manager** with name `devops-task-tracker/db-url`:
   `postgresql://<user>:<password>@<rds-endpoint>:5432/tasktracker`
3. Create an **SSM Parameter** `/devops-task-tracker/image-tag` (type `String`, initial value `bootstrap`).

### 4.5 Application Load Balancer & Target Groups
1. Create two Target Groups (Target type: `Instances`, VPC: your VPC):
   - `tg-frontend`: HTTP port `3000`, health check path `/health`
   - `tg-api`: HTTP port `3001`, health check path `/api/health`
2. Create an **Application Load Balancer** (`devops-task-tracker-alb`) in the **2 public subnets** with `alb-sg`.
   - Default listener rule (port `80`): Forward to `tg-frontend`.
   - Additional rule (priority `10`): Path `/api/*` → Forward to `tg-api`.
3. Save `http://<ALB-DNS-NAME>` as GitHub Secret `ALB_URL`.

### 4.6 Launch Template & Auto Scaling Group
1. Create a **Launch Template** (`devops-task-tracker-lt`):
   - AMI: **Amazon Linux 2023** (`x86_64`)
   - Instance type: `t3.micro`
   - Key pair: **None** (SSH is disabled; use SSM Session Manager)
   - Security group: `ec2-sg`
   - IAM instance profile: `DevOps-EC2-Instance-Role`
   - User data: paste contents of `infra/user-data.sh`
2. Create an **Auto Scaling Group** (`devops-task-tracker-asg`):
   - Subnets: **Private Subnet A + Private Subnet B**
   - Attach to both Target Groups: `tg-frontend` and `tg-api`
   - Health check type: `ELB`, Grace period: `600` seconds, so the first boot can finish installing Docker before the load balancer marks the instance unhealthy.
   - Capacity: Desired `2`, Min `2`, Max `4`
   - Scaling policy: **Target tracking** on Average CPU Utilization = `50%` (or ALB RequestCountPerTarget).

### 4.7 CloudWatch Dashboard, SNS Topic & Alarms
1. Create an **SNS Topic** (`devops-task-tracker-alerts`) and subscribe your email address (confirm the email!).
2. Create **2 CloudWatch Alarms** sending to that SNS topic:
   - `Unhealthy-Targets-Alarm`: `AWS/ApplicationELB` → `UnHealthyHostCount` >= `1` for 1 period of 1 minute. This metric is published per target group, so include both the `LoadBalancer` and `TargetGroup` dimensions. `infra/provision.sh` sums `tg-frontend` and `tg-api` into one alarm.
   - `High-5XX-Errors-Alarm`: `AWS/ApplicationELB` → `HTTPCode_Target_5XX_Count` >= `5` for 1 period of 1 minute.
3. Replace `REPLACE_ALB_FULL_NAME` in `infra/cloudwatch-dashboard.json` (the region is already `us-east-1`), then create the dashboard in **CloudWatch → Dashboards**.

---

## Step 5: Required Demonstrations for Submission
1. **Security Gate Blocking PR**: Open a feature branch with a dummy secret (or vulnerable package / failing lint), open a PR, screenshot the failed GitHub Actions check blocking the merge, then fix it.
2. **High Availability (Failure Tolerance)**: While hitting the app, terminate 1 of the 2 EC2 instances in the AWS Console. Show the app stays up via ALB and ASG launches a replacement automatically.
3. **Scalability (Load Test)**: Run `k6 run -e ALB_URL=http://<ALB-DNS> scripts/load-test.js`. Screenshot CloudWatch CPU/RequestCount + ASG Activity History showing scale-out (2 → 3/4) and scale-in afterwards.
4. **Deliberate Failure & Post-Incident Note**: Push a broken `/api/health` (or stop the container via SSM Session Manager), observe the CloudWatch Alarm firing and sending an SNS email, inspect CloudWatch Logs (`/devops-task-tracker/api`), fix it, and write your short post-incident note.
5. **Auto-Deploy & Rollback**: Merge a visible UI/API change to `main` (Stages 1–12 run automatically), then trigger `.github/workflows/rollback.yml` with a previous ECR image tag (or demonstrate auto-rollback on a failing smoke test).

---

## Step 6: Teardown (After Grading Is Complete)
1. Delete the Auto Scaling Group (set desired/min to 0 first, then delete).
2. Delete the Application Load Balancer and Target Groups.
3. Delete the RDS PostgreSQL instance (disable deletion protection / skip final snapshot if desired).
4. Delete the NAT Gateway and release the Elastic IP (important—NAT Gateways incur hourly charges!).
5. Delete ECR repositories, Secrets Manager secret, SSM parameter, CloudWatch alarms/dashboard, and VPC.
