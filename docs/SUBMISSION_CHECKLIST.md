# Final Submission Checklist (`GroupX.pdf`)

Combine all 4 required sections into a single PDF named `GroupX.pdf`.
**Page 1 must list all group members (3–5 students) with roll numbers.**

## 1. Architecture Diagram
- [ ] All AWS services (VPC, 2 AZs, Public/Private Subnets, IGW, NAT Gateway, ALB, Target Groups, ASG, EC2, RDS, ECR, Secrets Manager, SSM Parameter Store, IAM OIDC Roles, CloudWatch, SNS)
- [ ] Request flow from Internet → ALB → Frontend/API → RDS
- [ ] All 12 pipeline stages delivering code to EC2 instances

## 2. Proof of Deployment & Screenshots
- [ ] Clickable GitHub repository link (public or instructor/TA invited)
- [ ] CI workflow run showing stages 1–10 as separate visible jobs
- [ ] One PR run where a security stage failed and blocked the merge
- [ ] Branch protection settings for `main`
- [ ] Amazon ECR repository showing immutable tagged images (`SHA` + `SemVer`)
- [ ] IAM OIDC trust policy
- [ ] Multi-AZ setup (2 Availability Zones, public & private subnets)
- [ ] Failure-recovery demonstration (terminated 1 EC2 instance, app stayed up, ASG replaced it)
- [ ] Load test (`k6`) with CloudWatch metrics & ASG activity history showing scale-out and scale-in
- [ ] Automatic commit-to-live deployment (Stages 11–12) AND rollback demonstration
- [ ] CloudWatch monitoring dashboard AND a fired alarm (with SNS notification)

## 3. Live Link
- [ ] Clickable ALB URL (live and working until grading is complete)

## 4. Short Findings Report (1 Page)
- [ ] What the group learned about DevOps, security, automation, reliability, and cloud infrastructure
- [ ] Main problems faced and how they were solved
- [ ] Short post-incident note from the deliberate failure exercise
- [ ] Contribution table: each member's **Name**, **Roll Number**, and **Contributions**
