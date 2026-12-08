# Architecture Overview

## System Architecture

```mermaid
flowchart TB
    Dev["Developer Push / PR"] --> GHA["GitHub Actions CI/CD"]

    subgraph AWS["AWS Account (ap-south-2)"]
        S3["S3 Bucket\n(Terraform Remote State & S3 Lockfile)"]
        ECR["Amazon ECR\npatient-service & appointment-service"]
        CW["AWS CloudWatch\nControl Plane Logs & Container Insights"]

        subgraph VPC["VPC (10.0.0.0/16) across 2 AZs"]
            subgraph Public["Public Subnets (AZ-a, AZ-b)"]
                IGW["Internet Gateway"]
                NAT["NAT Gateway"]
                ALB["Application Load Balancer\n(AWS Load Balancer Controller)"]
            end

            subgraph Private["Private Subnets (AZ-a, AZ-b)"]
                subgraph EKS["Amazon EKS Cluster"]
                    Patient["patient-service Pods\n(:3000)"]
                    Appt["appointment-service Pods\n(:3001)"]
                    Obs["CloudWatch Agent / Fluent Bit / Dynatrace"]
                end
            end
        end
    end

    Ext["External Observability\nSplunk HEC & Dynatrace SaaS"]

    GHA -- "Terraform plan/apply" --> S3
    GHA -- "Provision Infra" --> VPC
    GHA -- "Push Docker Images" --> ECR
    GHA -- "kubectl apply" --> EKS

    Client["Client Traffic"] --> IGW --> ALB
    ALB -- "/patients*" --> Patient
    ALB -- "/appointments*" --> Appt
    EKS -- "Pull Images & Outbound" --> NAT --> IGW
    EKS --> CW
    Obs --> Ext
```

## Key Design Decisions

1. **Network Isolation**: Worker nodes run in private subnets across two Availability Zones; only the Application Load Balancer and NAT Gateway reside in public subnets.
2. **Least-Privilege IAM & IRSA**:
   - GitHub Actions authenticates to AWS via OIDC (no long-lived static AWS keys).
   - EKS pods (AWS Load Balancer Controller and CloudWatch Observability add-on) assume scoped IAM roles via IAM Roles for Service Accounts (IRSA).
3. **Container Security**:
   - Multi-stage `node:20-alpine` Dockerfiles install production dependencies only.
   - Containers run as non-root (`UID 1000`), drop all Linux capabilities, and use read-only root filesystems.
4. **Remote State Locking**: Terraform state is stored in an encrypted, versioned S3 bucket using native S3 state locking (`use_lockfile = true`), eliminating the need for a separate DynamoDB table.
