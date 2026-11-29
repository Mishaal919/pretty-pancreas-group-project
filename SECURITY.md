# Security Policy & DevSecOps Controls

## 1. Automated Security Gates
Every push and pull request must pass all security gates before merging to `main`:

| Stage | Tool | Policy / Threshold | Action on Failure |
| --- | --- | --- | --- |
| Secret Scanning | **Gitleaks** | Full git history (`fetch-depth: 0`) | Fails pipeline, blocks PR merge |
| Static Analysis | **SonarCloud** | Quality Gate (`sonar.qualitygate.wait=true`) | Fails pipeline, blocks PR merge |
| Dependency Scan | **Snyk** + **Dependabot** | `HIGH` or `CRITICAL` vulnerabilities | Fails pipeline, blocks PR merge |
| Container Lint | **Hadolint** | Dockerfile best practices (non-root, pinned tags) | Fails pipeline, blocks PR merge |
| Image Scan | **Trivy** | `HIGH` or `CRITICAL` OS/package CVEs | Fails pipeline, blocks PR merge |

## 2. Identity & Access Management (Least Privilege)
- **No long-lived AWS keys** in GitHub Secrets. GitHub Actions authenticates to AWS using **OIDC** (`sts:AssumeRoleWithWebIdentity`) scoped to `main`.
- **CI Role (`infra/iam/ci-ecr-policy.json`)**: Only allowed to authenticate to ECR and push images to `task-tracker-api` and `task-tracker-frontend`.
- **Deploy Role (`infra/iam/deploy-asg-policy.json`)**: Only allowed to read/update `/devops-task-tracker/image-tag` in SSM Parameter Store, describe ECR images, and trigger ASG instance refreshes.
- **EC2 Instance Role (`infra/iam/ec2-instance-policy.json`)**: Read-only ECR pull, read-only Secrets Manager (`devops-task-tracker/db-url`), read-only SSM Parameter Store, CloudWatch Logs/Metrics, and `AmazonSSMManagedInstanceCore` for Session Manager access.

## 3. Infrastructure & Network Security
- Application EC2 instances and RDS PostgreSQL run in **private subnets** with no public IP addresses.
- **SSH (port 22) is closed** on all security groups; administrative access uses **AWS Systems Manager Session Manager**.
- EC2 security group accepts traffic on ports `3000` and `3001` **only from the Application Load Balancer security group**.
- Amazon ECR repositories have **tag immutability** enabled.

## 4. Documented Findings & Exceptions
> All findings are resolved by upgrading dependencies or base images. Any accepted risk or false positive is documented below with justification and review date.

| ID | Scanner | Package / Component | Severity | Justification / Mitigation | Date |
| --- | --- | --- | --- | --- | --- |
| _None_ | - | - | - | - | - |
