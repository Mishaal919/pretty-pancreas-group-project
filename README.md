# DevSecOps Task Tracker (Microservices on AWS)

A containerized two-service Task Tracker application (`frontend` + `api` + PostgreSQL) built to demonstrate a complete 12-stage DevSecOps pipeline, high availability, auto-scaling, observability, and automated rollback on AWS.

## Architecture & Networking

- **VPC (`10.0.0.0/16`)** across 2 Availability Zones (`us-east-1a`, `us-east-1b`):
  - **Public Subnets** (`10.0.1.0/24`, `10.0.2.0/24`): Host the Application Load Balancer (ALB) and NAT Gateway, routing `0.0.0.0/0` to the Internet Gateway (IGW).
  - **Private Subnets** (`10.0.11.0/24`, `10.0.12.0/24`): Host the Auto Scaling Group (EC2 instances) and Amazon RDS PostgreSQL, routing outbound traffic (`0.0.0.0/0`) through the NAT Gateway for ECR image pulls and OS updates.
- **Security Groups**:
  - `alb-sg`: Inbound `80/443` from `0.0.0.0/0`.
  - `ec2-sg`: Inbound `3000` (frontend) and `3001` (api) **only from `alb-sg`**. SSH (`22`) is closed; access is via AWS SSM Session Manager.
  - `rds-sg`: Inbound `5432` **only from `ec2-sg`**.
The diagram source for the submission PDF is [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

- **ALB Path Routing**:
  - `/api/*` → `api` Target Group (port `3001`, health check `/api/health`)
  - `/*` → `frontend` Target Group (port `3000`, health check `/health`)

## Branching & Collaboration Strategy

- `main` is protected: direct pushes are blocked, all 10 CI status checks must pass, and at least 1 peer review approval is required.
- All changes are developed on `feature/<name>` or `fix/<name>` branches and merged via Pull Request.

## Run Locally (One Command)

```bash
docker compose up --build
```

- Frontend UI: `http://localhost:3000`
- Backend API Health: `http://localhost:3001/api/health`

To run local lint, formatting, unit tests, and Docker builds:

```bash
chmod +x scripts/build-and-test.sh
./scripts/build-and-test.sh
```

## Shell Scripts

1. [`scripts/smoke-test.sh`](scripts/smoke-test.sh) — Called in Pipeline Stage 12 after ASG instance refresh. Polls `/health` and `/api/health`, then performs a `POST` → `GET` → `DELETE` task roundtrip against the live ALB. Fails with non-zero exit code to trigger automatic rollback.
2. [`scripts/build-and-test.sh`](scripts/build-and-test.sh) — Runs ShellCheck, ESLint, Prettier, Jest unit tests with coverage, and Docker image builds locally.
3. [`infra/provision.sh`](infra/provision.sh) — Creates the AWS stack (ECR, OIDC, IAM, VPC, RDS, ALB, ASG, alarms) from CloudShell once the AWS CLI is authenticated. EC2 stays at 0 until `ASG_MIN=2 ASG_DESIRED=2`.
4. [`infra/teardown.sh`](infra/teardown.sh) — Deletes that stack after grading, including the NAT gateway.

## 12-Stage DevSecOps Pipeline

Implemented in [`.github/workflows/ci-cd.yml`](.github/workflows/ci-cd.yml):
1. **Code Commit & Branch Gate**
2. **Secret Scanning** (Gitleaks, full history)
3. **Linting** (ESLint)
4. **Format Check** (Prettier `--check`)
5. **Dockerfile Lint** (Hadolint)
6. **Unit Tests & Coverage** (Jest)
7. **Static Analysis** (SonarCloud Quality Gate)
8. **Dependency Scan** (Snyk High/Critical + Dependabot)
9. **Build Images** (Docker multi-stage, non-root, pinned Alpine)
10. **Container Image Scan** (Trivy High/Critical)
11. **Push Images to ECR** (GitHub OIDC, immutable SHA + SemVer tags, `main` only)
12. **Rolling Deploy & Smoke Test** (ASG Instance Refresh + automatic rollback on smoke test failure)

Manual rollback is available via [`.github/workflows/rollback.yml`](.github/workflows/rollback.yml) (`workflow_dispatch` with `image_tag` input).

## Deploy from Scratch & Teardown

See [`docs/SETUP_GUIDE.md`](docs/SETUP_GUIDE.md) for complete step-by-step instructions to provision AWS infrastructure, configure GitHub/SonarCloud/Snyk secrets, run required demonstrations, and tear down all resources when grading is complete.
