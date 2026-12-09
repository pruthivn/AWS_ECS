# Monitoring and Logging Overview

This project combines native AWS observability (**CloudWatch**) with enterprise observability integrations for **Splunk** and **Dynatrace**. For the full configuration notes, troubleshooting fixes, and live demo walkthrough, see [k8s/monitoring/README.md](../k8s/monitoring/README.md).

## 1. AWS CloudWatch (Provisioned Automatically via Terraform)

- **EKS Control Plane Logs**: Enabled in `terraform/modules/eks/main.tf` for `api`, `audit`, `authenticator`, `controllerManager`, and `scheduler`. Logs are written to `/aws/eks/healthcare-eks-cluster/cluster` with a 14-day retention policy.
- **Container Insights & Application Logs**: Enabled via the `amazon-cloudwatch-observability` EKS managed add-on paired with a dedicated IRSA role (`healthcare-eks-cluster-cloudwatch-irsa`).
  - Collects node, pod, and container CPU/memory/network metrics into CloudWatch Container Insights.
  - Ships container `stdout`/`stderr` logs from `healthcare-app` pods to CloudWatch Logs.

## 2. Splunk Integration (`k8s/monitoring/fluent-bit-splunk.yaml`)

Ships Kubernetes container logs from `/var/log/containers/*.log` to Splunk via HTTP Event Collector (HEC) using a Fluent Bit DaemonSet.

### Deployment Steps
```bash
kubectl create namespace logging
kubectl create secret generic splunk-hec-secret -n logging \
  --from-literal=SPLUNK_HOST="<your-splunk-host>" \
  --from-literal=SPLUNK_HEC_TOKEN="<your-splunk-hec-token>"

kubectl apply -f k8s/monitoring/fluent-bit-splunk.yaml
```

## 3. Dynatrace Integration (`k8s/monitoring/dynatrace-dynakube.yaml`)

Provides full-stack Kubernetes monitoring, distributed APM tracing for Node.js microservices, and node/cluster metrics via the Dynatrace Operator (`cloudNativeFullStack`).

### Deployment Steps
```bash
helm install dynatrace-operator oci://public.ecr.aws/dynatrace/dynatrace-operator \
  --create-namespace --namespace dynatrace --atomic

kubectl -n dynatrace create secret generic dynakube \
  --from-literal="apiToken=<DYNATRACE_API_TOKEN>" \
  --from-literal="dataIngestToken=<DYNATRACE_DATA_INGEST_TOKEN>"

# Update <ENVIRONMENT_ID> in k8s/monitoring/dynatrace-dynakube.yaml, then:
kubectl apply -f k8s/monitoring/dynatrace-dynakube.yaml
```
