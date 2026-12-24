# Healthcare Microservices on Amazon EKS

End-to-end DevOps implementation deploying two containerized Node.js microservices (**Patient Service** and **Appointment Service**) onto **Amazon EKS** using **Terraform**, **Kubernetes (Kustomize + AWS ALB Ingress)**, **GitHub Actions CI/CD**, and **CloudWatch / Splunk / Dynatrace** observability.

## Architecture

See [docs/architecture.md](docs/architecture.md) for the full diagram and security design, and [docs/kubernetes-components.md](docs/kubernetes-components.md) for a complete breakdown of all EKS namespaces, workloads, services, ingress, and add-ons.

```text
├── services/
│   ├── patient-service/        # Express API on port 3000 (/health, /patients)
│   └── appointment-service/    # Express API on port 3001 (/health, /appointments)
├── terraform/
│   ├── bootstrap/              # One-time S3 state bucket (with native S3 locking)
│   └── modules/                # vpc, ecr, iam, eks (with IRSA & CloudWatch add-on)
├── k8s/                        # Namespace, Deployments, ClusterIP Services, ALB Ingress
│   └── monitoring/             # Splunk Fluent Bit DaemonSet & Dynatrace DynaKube
├── .github/workflows/          # Single unified CI/CD pipeline (ci-cd.yml)
└── docs/                       # Architecture and monitoring guides
```

---

## Prerequisites

- AWS account and AWS CLI v2
- Terraform `>= 1.11.0` (for native S3 state locking via `use_lockfile`)
- Docker (for local container builds)
- `kubectl` and `helm`
- GitHub repository with AWS OIDC IAM role configured

---

## Step 1: Terraform Remote State Bucket (Automated in CI/CD)

The default S3 state bucket name is `pruthivn-eks-tfstate-ap-south-2` (configured in [terraform/bootstrap/variables.tf](terraform/bootstrap/variables.tf) and [.github/workflows/ci-cd.yml](.github/workflows/ci-cd.yml)), using S3 native state locking (`use_lockfile = true`).

On push to `main` (or manual `workflow_dispatch`), [.github/workflows/ci-cd.yml](.github/workflows/ci-cd.yml) runs all stages sequentially in one pipeline (Gitleaks + SonarQube -> Terraform validate/lint + Checkov -> S3 bootstrap & Terraform apply -> Docker build + Trivy image scan + ECR push -> EKS deploy). If you prefer a different globally unique bucket name, override it via the `TF_STATE_BUCKET` GitHub secret.

If running locally instead:

```bash
cd terraform/bootstrap
terraform init
terraform apply
```

---

## Step 2: Configure GitHub Actions Secrets & Variables

Add the following in **GitHub Repository Settings -> Secrets and variables -> Actions**:

| Type | Name | Description |
| :--- | :--- | :--- |
| Secret | `AWS_ROLE_ARN` | **Required.** IAM Role ARN trusted by GitHub OIDC (`token.actions.githubusercontent.com`) |
| Secret | `TF_STATE_BUCKET` | *Optional.* Overrides the default S3 bucket (`pruthivn-eks-tfstate-ap-south-2`) |
| Secret | `SONAR_TOKEN` | *Optional (required for SonarCloud).* Authentication token from SonarCloud |
| Variable | `SONAR_ORGANIZATION` | *Optional.* Your SonarCloud organization key (or set `sonar.organization` in `sonar-project.properties`) |
| Variable | `AWS_REGION` | *Optional.* AWS region (default: `ap-south-2`) |
| Variable | `EKS_CLUSTER_NAME` | *Optional.* EKS cluster name (default: `healthcare-eks-cluster`) |

---

## Step 3: Provision EKS Infrastructure with Terraform

You can let [.github/workflows/ci-cd.yml](.github/workflows/ci-cd.yml) run all stages automatically (PR runs security scans, `fmt`, `validate`, `tflint`, Checkov, `plan`, and image build/Trivy verification; merge to `main` applies Terraform, pushes images, and deploys to EKS), or run Terraform locally:

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars

terraform init \
  -backend-config="bucket=pruthivn-eks-tfstate-ap-south-2" \
  -backend-config="region=ap-south-2" \
  -backend-config="key=eks-cluster/terraform.tfstate" \
  -backend-config="use_lockfile=true" \
  -backend-config="encrypt=true"

terraform plan
terraform apply
```

This provisions:
- VPC across 2 AZs with public & private subnets, IGW, and NAT Gateway
- ECR repositories (`patient-service`, `appointment-service`)
- IAM roles (cluster, nodes, IRSA for AWS Load Balancer Controller & CloudWatch)
- Amazon EKS cluster with managed node group in private subnets
- Core EKS add-ons (`vpc-cni`, `coredns`, `kube-proxy`, `amazon-cloudwatch-observability`)
- AWS Load Balancer Controller via Helm

---

## Step 4: Build Images & Deploy to EKS

Once `main` is pushed, Stage 4 & Stage 5 in [.github/workflows/ci-cd.yml](.github/workflows/ci-cd.yml) run automatically:
1. Builds Docker images for `patient-service` and `appointment-service`, scans them with Trivy, and pushes them to ECR.
2. Updates image tags in `k8s/`, applies manifests with `kubectl apply -k k8s`, and verifies pod rollouts.

### Verify Deployment

```bash
aws eks update-kubeconfig --name healthcare-eks-cluster --region ap-south-2
kubectl get pods,svc,ingress -n healthcare-app
```

Retrieve the ALB DNS name from `kubectl get ingress -n healthcare-app` and test:

```bash
ALB_DNS=$(kubectl get ingress healthcare-ingress -n healthcare-app -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
curl http://$ALB_DNS/patients
curl http://$ALB_DNS/appointments
```

---

## Step 5: Monitoring & Logging

- **CloudWatch** is enabled automatically by Terraform (control plane logs + Container Insights).
- **Splunk** and **Dynatrace** manifests are in `k8s/monitoring/`. See [k8s/monitoring/README.md](k8s/monitoring/README.md) (setup, troubleshooting fixes, and live demo walkthrough) and [docs/monitoring-logging.md](docs/monitoring-logging.md).

---

## Step 6: GitOps Deployment (Argo CD)

- **Argo CD** watches `k8s/` on `main` (`argocd/healthcare-app.yaml`) and automatically syncs image tag updates committed by Stage 5 of [.github/workflows/ci-cd.yml](.github/workflows/ci-cd.yml). See [docs/argocd-gitops-setup.md](docs/argocd-gitops-setup.md) for the full setup and operations guide.
