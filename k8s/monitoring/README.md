# Observability Setup & Demo Guide (Splunk + Dynatrace + CloudWatch)

This guide explains how **Splunk Cloud** and **Dynatrace** were configured alongside **AWS CloudWatch** on the **`healthcare-eks-cluster`** (`ap-south-2`) EKS cluster, including architecture, deployment commands, real troubleshooting fixes applied during setup, and a live demo walkthrough script.

---

## Architecture Overview

```mermaid
flowchart LR
    subgraph EKS["Amazon EKS (healthcare-eks-cluster, ap-south-2)"]
        Apps["healthcare-app Pods\n(patient-service & appointment-service)"]
        CW["CloudWatch Observability Add-on\n(amazon-cloudwatch namespace)"]
        FB["Splunk Fluent Bit DaemonSet\n(logging namespace)"]
        DT["Dynatrace Operator + DynaKube\n(logmonitoring, ActiveGate, OTel, OneAgent)"]
    end

    Apps -- "stdout / stderr + container metrics" --> CW
    Apps -- "/var/log/containers/*.log" --> FB
    Apps -- "Logs + OneAgent / OTel traces" --> DT

    CW --> AWS_CW["AWS CloudWatch Logs & Container Insights"]
    FB -- "HTTPS :8088 (HEC)" --> Splunk["Splunk Cloud\n(prd-p-unnsu.splunkcloud.com)"]
    DT -- "HTTPS :443" --> Dynatrace["Dynatrace SaaS\n(cxx93133.apps.dynatrace.com)"]
```

| Layer | Tool | Namespace | What It Collects |
| :--- | :--- | :--- | :--- |
| **AWS Native** | CloudWatch Add-on + EKS Control Plane Logs | `amazon-cloudwatch` | API/Audit/Scheduler logs, Container Insights metrics, pod logs |
| **Log Analytics** | Fluent Bit DaemonSet -> Splunk HEC | `logging` | All node & container logs (`/var/log/containers/*.log`) |
| **Full-Stack APM & K8s** | Dynatrace Operator (`DynaKube v1beta6`) | `dynatrace` | Kubernetes cluster metrics, Node.js traces, KSPM, pod logs (`logMonitoring`) |

---

## 1. Splunk Configuration

### Manifest & Resources
Configured in [fluent-bit-splunk.yaml](fluent-bit-splunk.yaml):
- **Namespace & RBAC**: `logging` namespace, `fluent-bit` ServiceAccount, `fluent-bit-read` ClusterRole/ClusterRoleBinding (`get`, `list`, `watch` on namespaces & pods to enrich logs with K8s metadata).
- **ConfigMap (`fluent-bit-splunk-config`)**:
  - `[INPUT] tail`: Tails `/var/log/containers/*.log` with the `cri` regex parser.
  - `[FILTER] kubernetes`: Attaches pod, namespace, and container metadata.
  - `[OUTPUT] splunk`: Forwards logs to `${SPLUNK_HOST}:8088` using `${SPLUNK_HEC_TOKEN}`.
- **Secret (`splunk-hec-secret`)**: Holds `SPLUNK_HOST` and `SPLUNK_HEC_TOKEN` (injected via `envFrom`, never committed to Git).
- **DaemonSet (`fluent-bit-splunk`)**: Uses `public.ecr.aws/aws-observability/aws-for-fluent-bit:stable` (1 pod per worker node).

### Setup Steps Used
1. Enabled **HTTP Event Collector (HEC)** in Splunk Cloud (**Settings -> Data Inputs -> HTTP Event Collector -> Global Settings**) and generated an HEC token.
2. Created the Kubernetes Secret in a single PowerShell line (avoiding multiline escape issues):
   ```powershell
   kubectl create namespace logging
   kubectl create secret generic splunk-hec-secret -n logging `
     --from-literal=SPLUNK_HOST="<your-splunk-hec-host>" `
     --from-literal=SPLUNK_HEC_TOKEN="<your-splunk-hec-token>"
   ```
3. Deployed and verified the DaemonSet:
   ```powershell
   kubectl apply -f k8s/monitoring/fluent-bit-splunk.yaml
   kubectl rollout restart daemonset/fluent-bit-splunk -n logging
   kubectl get pods -n logging
   ```

### Key Fixes Applied During Setup (Great Demo Talking Points)
1. **Writable State DB vs. Read-Only `/var/log`**:
   - *Issue*: Mounting `/var/log` as `readOnly: true` for security prevented Fluent Bit from writing `DB /var/log/flb_kube.db`.
   - *Fix*: Kept `/var/log` read-only and mounted an `emptyDir` volume at `/flb-state` (`DB /flb-state/flb_kube.db`).
2. **Fluent Bit v1.9.10 Splunk Output Properties**:
   - *Issue*: `Message_Key` is invalid in Fluent Bit `v1.9.10` (`aws-for-fluent-bit`).
   - *Fix*: Replaced with `Event_Key $log`, `Splunk_Send_Raw On`, and `Retry_Limit False`.
3. **Splunk Cloud Trial TLS Verification (`unexpected EOF`)**:
   - *Issue*: `prd-p-unnsu.splunkcloud.com:8088` uses a private/self-signed CA (`SEC_E_UNTRUSTED_ROOT`), causing `TLS.Verify On` to fail the TLS handshake with `[tls] error: unexpected EOF`.
   - *Fix*: Kept `TLS On` for encrypted transport and set `TLS.Verify Off` in `fluent-bit-splunk-config`.

---

## 2. Dynatrace Configuration

### Manifest & Components
Reference manifest: [dynatrace-dynakube.yaml](dynatrace-dynakube.yaml) (using `dynatrace.com/v1beta6`).

Deployed onto EKS using Dynatrace's **`dtwiz`** onboarding CLI (`dtwiz install kubernetes -y`, which installs Helm + `oci://public.ecr.aws/dynatrace/dynatrace-operator` into the `dynatrace` namespace):
- **Operator & Webhook**: `dynatrace-operator`, `dynatrace-webhook`, and `dynatrace-oneagent-csi-driver` DaemonSet.
- **`DynaKube` (`arn-aws-eks-ap-south-2`)**: Cluster monitoring ActiveGate + KSPM (`node-config-collector`).
- **`DynaKube` (`arn-aws-eks-ap-south-2-agents`)**:
  - `logMonitoring: {}` (`dynatrace-logmodule` DaemonSet shipping container logs to Dynatrace)
  - `oneAgent.applicationMonitoring` (codeModules auto-injection for Node.js microservices)
  - `otelCollector` (`dynatrace-otel-collector` for OTLP/Jaeger/Zipkin/StatsD)
  - `activeGate` (`routing`, `debugging`)

### Setup Steps Used
1. Set Dynatrace environment URL (`https://<ENVIRONMENT_ID>.apps.dynatrace.com`) and Platform Token (`DT_PLATFORM_TOKEN`) in the shell session.
2. Installed Dynatrace Operator and `DynaKube` CRs onto EKS via `dtwiz install kubernetes -y`.
3. Patched `DynaKube` specs for EKS `t3.medium` nodes and restarted the app deployments (`patient-service`, `appointment-service`) so OneAgent attached to the pods.

### Key Fixes Applied During Setup (Great Demo Talking Points)
1. **ActiveGate Memory & Ephemeral Storage on `t3.medium` Nodes**:
   - *Issue*: Default `DynaKube` ActiveGate requested `6Gi` RAM (exceeding a `t3.medium` node's 4 GiB) and created `PersistentVolumeClaims` (`ag-tmp-gateway-*`) that remained `Pending` without an EBS CSI driver.
   - *Fix*: Set `useEphemeralVolume: true`, `replicas: 1`, and sized ActiveGate to `requests: 512Mi / 100m` and `limits: 1536Mi / 1000m`.
2. **Amazon Linux 2023 (EKS) KSPM HostPath Fix**:
   - *Issue*: `node-config-collector` failed mounting `/sys/kernel/security/apparmor` because EKS AL2023 nodes use SELinux instead of AppArmor.
   - *Fix*: Removed `/sys/kernel/security/apparmor` from `spec.kspm.mappedHostPaths`.
3. **CloudWatch ADOT Webhook Conflict with Dynatrace ActiveGate**:
   - *Issue*: The `amazon-cloudwatch-observability` mutating webhook automatically injected an OpenTelemetry Java agent (`opentelemetry-auto-instrumentation-java`) into the Java-based Dynatrace ActiveGate pods, slowing startup past the 90s liveness probe (`Exit Code 137`).
   - *Fix*: Added `instrumentation.opentelemetry.io/inject-*: "false"` annotations to `spec.activeGate.annotations` on both `DynaKube` resources.

---

## 3. Tomorrow's Live Demo Script (5-Minute Walkthrough)

### Step 1: Show Cluster & Application Health (Terminal)
```powershell
# Show all app pods, services, and ALB Ingress
kubectl get pods,svc,ingress -n healthcare-app

# Generate live API traffic through the AWS ALB
$alb = "http://k8s-healthca-healthca-f476f2907a-1512949150.ap-south-2.elb.amazonaws.com"
Invoke-RestMethod "$alb/patients"
Invoke-RestMethod "$alb/appointments"
```

### Step 2: Show Splunk Logging Pipeline
```powershell
# Confirm Fluent Bit DaemonSet pods are healthy (0 errors)
kubectl get pods -n logging
kubectl logs -n logging -l app=fluent-bit-splunk --tail=15
```
Open **Splunk Cloud -> Search & Reporting** (Last 15 minutes):
```spl
index=* ("Patient service" OR "Appointment service" OR "healthcare-app")
```
*Talking point*: Explain how Fluent Bit runs as a DaemonSet, enriches container logs with Kubernetes metadata, keeps `/var/log` read-only with a separate `emptyDir` DB volume, and streams over TLS to Splunk HEC `:8088`.

### Step 3: Show Dynatrace Full-Stack Observability
```powershell
# Confirm all Dynatrace Operator, ActiveGate, CSI, OTel, and LogMonitoring pods are Running
kubectl get dynakube,pods -n dynatrace

# Show live acked log uploads from logmonitoring pod
kubectl logs -n dynatrace -l app.kubernetes.io/component=logmonitoring --tail=10
```
Open **Dynatrace UI (`https://cxx93133.apps.dynatrace.com`)**:
1. **Kubernetes** (`Ctrl+K` -> *Kubernetes*): Show cluster `arn-aws-eks-ap-south-2`, 2 nodes, namespaces, and pod health.
2. **Logs** (`Ctrl+K` -> *Logs*): Filter by `k8s.namespace.name = "healthcare-app"` (or `kube-system` / `logging`).
3. **Services** (`Ctrl+K` -> *Services*): Show `patient-service` and `appointment-service` instrumented automatically without code changes.
*Talking point*: Highlight how we right-sized ActiveGate for `t3.medium`, switched it to ephemeral volumes, adapted KSPM paths for EKS AL2023, and disabled CloudWatch ADOT Java auto-injection on ActiveGate pods so CloudWatch, Splunk, and Dynatrace coexist cleanly on the same cluster.
