# Kubernetes Architecture & Components Reference

Complete inventory of the **Amazon EKS** cluster, namespaces, workloads, services, ingress, storage, security, and add-ons used in this project.

---

## 1. EKS Cluster & Compute

| Component | Name / Value | Details |
| :--- | :--- | :--- |
| **Cluster Name** | `healthcare-eks-cluster` | AWS Region `ap-south-2`, Kubernetes `v1.31` |
| **Managed Node Group** | `healthcare-eks-cluster-nodes` | `t3.medium` EC2 nodes (Amazon Linux 2023), `desired=2` (`min=1`, `max=3`), deployed in private subnets (`ap-south-2a`, `ap-south-2b`) |
| **Launch Template** | `healthcare-eks-cluster-nodes-*` | Encrypted `20 GiB` `gp3` EBS volume, IMDSv2 enforced (`http_tokens=required`), attached `eks_nodes` + cluster security groups |
| **Secrets Encryption** | KMS CMK (`aws_kms_key.eks_secrets`) | Envelope encryption enabled for Kubernetes `secrets` |
| **Authentication Mode** | `API_AND_CONFIG_MAP` | EKS Access Entries for GitHub CI/CD (`role/GHA`) and local CLI admin (`user/pruthvi` via `AmazonEKSClusterAdminPolicy`) |
| **OIDC Provider (IRSA)** | `aws_iam_openid_connect_provider.eks` | Maps Kubernetes `ServiceAccount`s directly to scoped AWS IAM roles |

---

## 2. Namespaces Overview

| Namespace | Purpose | Managed By |
| :--- | :--- | :--- |
| **`healthcare-app`** | Application microservices (`patient-service`, `appointment-service`) and ALB Ingress | [k8s/kustomization.yaml](../k8s/kustomization.yaml) via CI/CD |
| **`logging`** | Splunk Fluent Bit log collector DaemonSet (`fluent-bit-splunk`) | [k8s/monitoring/fluent-bit-splunk.yaml](../k8s/monitoring/fluent-bit-splunk.yaml) |
| **`dynatrace`** | Dynatrace Operator, ActiveGate, Log Monitoring, OTel Collector, OneAgent CSI, KSPM | Dynatrace Operator (`dtwiz`) / [dynatrace-dynakube.yaml](../k8s/monitoring/dynatrace-dynakube.yaml) |
| **`amazon-cloudwatch`** | AWS CloudWatch Observability add-on (Container Insights, Fluent Bit, ADOT webhook) | Terraform EKS add-on (`amazon-cloudwatch-observability`) |
| **`kube-system`** | Core cluster networking, DNS, kube-proxy, and AWS Load Balancer Controller | Terraform EKS add-ons + Helm |
| **`default` / `kube-public` / `kube-node-lease`** | Standard Kubernetes built-in namespaces (heartbeats, public cluster info) | Kubernetes control plane |

---

## 3. Application Namespace (`healthcare-app`)

Defined in [k8s/](../k8s/):

### Deployments & Pods
| Deployment | Replicas | Container Port | Image | Probes & Security |
| :--- | :--- | :--- | :--- | :--- |
| **`patient-service`** | `2` (`RollingUpdate`, `maxUnavailable: 0`) | `3000` | `<ECR>/patient-service:<sha>` | HTTP `GET /health` readiness & liveness probes; non-root (`UID 1000`), `readOnlyRootFilesystem: true`, `ALL` capabilities dropped; `100m`/`128Mi` req, `250m`/`256Mi` limit |
| **`appointment-service`** | `2` (`RollingUpdate`, `maxUnavailable: 0`) | `3001` | `<ECR>/appointment-service:<sha>` | HTTP `GET /health` readiness & liveness probes; non-root (`UID 1000`), `readOnlyRootFilesystem: true`, `ALL` capabilities dropped; `100m`/`128Mi` req, `250m`/`256Mi` limit |

*(Note: Because `amazon-cloudwatch-observability` auto-instrumentation is active, `patient-service` and `appointment-service` pods also receive ADOT init containers, and Dynatrace `applicationMonitoring` injects Node.js code modules.)*

### Services (`ClusterIP`)
- **`patient-service`** (`ClusterIP`, port `80` -> `targetPort: http (3000)`)
- **`appointment-service`** (`ClusterIP`, port `80` -> `targetPort: http (3001)`)

### Ingress (`AWS Application Load Balancer`)
- **`healthcare-ingress`** (`ingressClassName: alb`) in [k8s/ingress.yaml](../k8s/ingress.yaml):
  - Provisioned by **AWS Load Balancer Controller** as an `internet-facing` ALB with `target-type: ip` (ALB routes directly to pod IPs in private subnets) and health check path `/health` (`200`).
  - **Path Routing**:
    - `/patients` (`Prefix`) -> `patient-service:80`
    - `/appointments` (`Prefix`) -> `appointment-service:80`

---

## 4. Logging Namespace (`logging`) — Splunk Integration

Defined in [k8s/monitoring/fluent-bit-splunk.yaml](../k8s/monitoring/fluent-bit-splunk.yaml):

| Resource Kind | Name | Purpose |
| :--- | :--- | :--- |
| **ServiceAccount** | `fluent-bit` | Identity for Fluent Bit pods |
| **ClusterRole / Binding** | `fluent-bit-read` | Read-only `get`, `list`, `watch` on `namespaces` & `pods` for Kubernetes metadata enrichment |
| **ConfigMap** | `fluent-bit-splunk-config` | `fluent-bit.conf` (tail `/var/log/containers/*.log`, `kubernetes` filter, `splunk` HEC output on port `8088`, `TLS On`, `TLS.Verify Off`) + `parsers.conf` (`cri` parser) |
| **Secret** | `splunk-hec-secret` | Stores `SPLUNK_HOST` and `SPLUNK_HEC_TOKEN` (created manually with `kubectl`, not in Git) |
| **DaemonSet** | `fluent-bit-splunk` | Runs 1 pod per worker node (`aws-for-fluent-bit:stable`), reading `/var/log` (`readOnly: true`) and storing offset DB in writable `emptyDir` (`/flb-state/flb_kube.db`) |

---

## 5. Monitoring Namespace (`dynatrace`) — Dynatrace Integration

Deployed via `dynatrace-operator` Helm chart and configured by two `DynaKube` (`dynatrace.com/v1beta6`) Custom Resources:

| Component / Resource | Kind | Purpose |
| :--- | :--- | :--- |
| **`dynatrace-operator`** | Deployment | Reconciles `DynaKube` CRs and manages agent/ActiveGate lifecycles |
| **`dynatrace-webhook`** | Deployment (`2` pods + PDB) | Mutating/validating webhook injecting OneAgent code modules into application pods |
| **`dynatrace-oneagent-csi-driver`** | DaemonSet (`4` containers/pod) | Mounts OneAgent code modules into instrumented app pods |
| **`arn-aws-eks-ap-south-2`** | `DynaKube` | Manages cluster monitoring ActiveGate (`activegate-0`, ephemeral volume, `512Mi`–`1536Mi`) and KSPM `node-config-collector` DaemonSet |
| **`arn-aws-eks-ap-south-2-agents`** | `DynaKube` | Manages `logMonitoring` (`dynatrace-logmodule` DaemonSet), `applicationMonitoring` (Node.js code modules), `otelCollector` (`dynatrace-otel-collector-0`), and `activeGate` (`routing`, `debugging`) |
| **`telemetry-ingest`** | Service | In-cluster OpenTelemetry/Jaeger/Zipkin/StatsD ingestion service |

*(ActiveGate pods use `useEphemeralVolume: true` to avoid unbound PVCs without EBS CSI and opt out of CloudWatch's ADOT Java auto-injection via `instrumentation.opentelemetry.io/inject-*: "false"`.)*

---

## 6. AWS & System Namespaces (`kube-system` & `amazon-cloudwatch`)

### `kube-system`
- **`aws-node` (`vpc-cni` EKS add-on)**: Assigns VPC ENI IP addresses directly to pods so ALB `target-type: ip` works natively.
- **`coredns` (EKS add-on, `2` pods + PDB)**: In-cluster Kubernetes DNS resolution (e.g., `patient-service.healthcare-app.svc.cluster.local`).
- **`kube-proxy` (EKS add-on, DaemonSet)**: Maintains iptables/IPVS rules for `ClusterIP` service routing.
- **`aws-load-balancer-controller` (Helm release via Terraform)**: Watches `Ingress` objects and creates/updates AWS Application Load Balancers & Target Groups using IRSA (`healthcare-eks-cluster-alb-controller-irsa`).

### `amazon-cloudwatch`
- **`amazon-cloudwatch-observability` (EKS add-on)**: Installed by Terraform with IRSA (`healthcare-eks-cluster-cloudwatch-irsa` -> `CloudWatchAgentServerPolicy` & `AWSXrayWriteOnlyAccess`).
  - Runs **`cloudwatch-agent`**, **`fluent-bit`**, and **`amazon-cloudwatch-observability-controller-manager`** (Container Insights metrics, pod logs, and ADOT mutating webhook).

---

## 7. Cross-Cutting Cluster Objects

- **StorageClass (`gp2`)**: Default EBS StorageClass (`kubernetes.io/aws-ebs`, `WaitForFirstConsumer`). Since `aws-ebs-csi-driver` is not installed, workloads run stateless or with `emptyDir` / ephemeral volumes.
- **Mutating Webhooks**:
  - `aws-load-balancer-webhook`
  - `dynatrace-webhook`
  - `amazon-cloudwatch-observability-mutating-webhook-configuration`
  - `pod-identity-webhook` & `vpc-resource-mutating-webhook`
- **PodDisruptionBudgets (`PDBs`)**:
  - `coredns` (`kube-system`, `MaxUnavailable: 1`)
  - `dynatrace-webhook` (`dynatrace`, `MinAvailable: 1`)
  *(Note: When scaling the node group down to `0`, these PDBs block immediate eviction until EKS completes its managed drain lifecycle.)*
