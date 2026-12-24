# Argo CD GitOps Setup Guide for Amazon EKS

This guide shows how to install **Argo CD** on **`healthcare-eks-cluster`** (`ap-south-2`), connect it to **`https://github.com/pruthivn/AWS_ECS.git`** (`main` branch, `k8s/` path), and automatically deploy changes whenever you push to `main`.

> **Current Environment Note:** As of this guide, no EKS cluster exists in `ap-south-2` (`aws eks list-clusters` returned empty). Complete **Step 1** first if the cluster is still destroyed.

---

## How the GitOps Flow Works

```mermaid
flowchart LR
    Dev["Developer"] -- "git push origin main" --> GH["GitHub Repo\npruthivn/AWS_ECS (main)"]
    GH -- "Trigger CI\n(services/** changes)" --> GHA["GitHub Actions\n(Build + Trivy Scan)"]
    GHA -- "Push :<SHA> tag" --> ECR["Amazon ECR\n(116588157966...ap-south-2)"]
    GHA -- "Commit updated tag to\nk8s/kustomization.yaml [skip ci]" --> GH
    Argo["Argo CD\n(argocd namespace)"] -- "Auto-sync (3m poll\nor GitHub Webhook)" --> GH
    Argo -- "Deploy Kustomize k8s/" --> App["EKS Namespace:\nhealthcare-app"]
```

### Important Repo-Specific Catch (`patient-service:latest`)
Right now, [k8s/patient-service/deployment.yaml](../k8s/patient-service/deployment.yaml) and [k8s/appointment-service/deployment.yaml](../k8s/appointment-service/deployment.yaml) reference placeholder images (`patient-service:latest`, `appointment-service:latest`). In [.github/workflows/ci-cd.yml](../.github/workflows/ci-cd.yml), Stage 5 (`deploy-eks`) replaces those tags **only temporarily on the runner** and runs `kubectl apply -k k8s` directly.

If you connect Argo CD without updating that step, **Argo CD will deploy `patient-service:latest` (causing `ImagePullBackOff`) and overwrite `deploy-eks`**. **Step 5** below fixes this cleanly so GitHub Actions updates the image tag in Git and Argo CD handles deployment.

Note that [k8s/kustomization.yaml](../k8s/kustomization.yaml) only lists `namespace.yaml`, `patient-service/*`, `appointment-service/*`, and `ingress.yaml`—it does **not** include `k8s/monitoring/`, so Argo CD will manage `healthcare-app` without touching `dynatrace` or `logging`.

---

## Prerequisites

- AWS CLI v2, `kubectl`, and access to AWS account `116588157966` (`ap-south-2`)
- Optional: Argo CD CLI (`winget install ArgoProj.ArgoCD` or `choco install argocd-cli`)
- Repository visibility: `https://github.com/pruthivn/AWS_ECS.git` is **public**, so Argo CD can read it without credentials (if you make it private later, see [Optional: Private Repository Credentials](#optional-private-repository-credentials)).

---

## Step 1: Ensure the EKS Cluster Is Running & Configure `kubectl`

1. If `healthcare-eks-cluster` is not provisioned, run the existing **GitHub Actions CI/CD Pipeline** via `workflow_dispatch` with `action=deploy` (or run `terraform apply` inside `terraform/`).
2. Update your local kubeconfig (PowerShell):

```powershell
aws eks update-kubeconfig --name healthcare-eks-cluster --region ap-south-2
kubectl get nodes
```

3. *(If you see `You must be logged in to the server` after recreating the cluster via GitHub OIDC)*, ensure your IAM user has cluster admin access:

```powershell
aws eks create-access-entry `
  --cluster-name healthcare-eks-cluster `
  --region ap-south-2 `
  --principal-arn arn:aws:iam::116588157966:user/pruthvi

aws eks associate-access-policy `
  --cluster-name healthcare-eks-cluster `
  --region ap-south-2 `
  --principal-arn arn:aws:iam::116588157966:user/pruthvi `
  --policy-arn arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy `
  --access-scope type=cluster
```

---

## Step 2: Install Argo CD on EKS

Create the `argocd` namespace and install the official stable Argo CD manifests:

```powershell
kubectl create namespace argocd
kubectl apply --server-side --force-conflicts -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
```

Wait until all core Argo CD pods are ready:

```powershell
kubectl wait --for=condition=Ready pods --all -n argocd --timeout=300s
kubectl get pods -n argocd
```

*(Optional sizing check for `t3.medium` nodes: if pods stay `Pending` due to memory/CPU requests alongside monitoring agents, scale your node group up by 1 node.)*

---

## Step 3: Access the Argo CD UI & Retrieve the Admin Password

For secure local access without exposing a public LoadBalancer, port-forward `argocd-server`:

```powershell
kubectl port-forward svc/argocd-server -n argocd 8080:443
```

Open a **second PowerShell window** and decode the initial `admin` password:

```powershell
$b64 = kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}"
[System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($b64))
```

1. Open **`https://localhost:8080`** in your browser (accept the self-signed certificate warning).
2. Sign in with username **`admin`** and the decoded password.
3. *(Recommended)* Change the password under **User Info -> Update Password**, then delete the initial secret:

```powershell
kubectl -n argocd delete secret argocd-initial-admin-secret
```

*(Optional CLI login while port-forward is active: `argocd login localhost:8080 --username admin --password "<PASSWORD>" --insecure`.)*

---

## Step 4: Connect the GitHub Repo & Create the Auto-Sync Application

Save the manifest below as `argocd-app.yaml` (or apply it via **Argo CD UI -> + New App**):

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: healthcare-app
  namespace: argocd
  finalizers:
    # Ensures deleting this Application also cleans up managed resources
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/pruthivn/AWS_ECS.git
    targetRevision: main
    path: k8s
  destination:
    server: https://kubernetes.default.svc
    namespace: healthcare-app
  syncPolicy:
    automated:
      prune: true       # Deletes resources removed from Git
      selfHeal: true    # Reverts manual kubectl drift back to Git state
    syncOptions:
      - CreateNamespace=true
      - ApplyOutOfSyncOnly=true
    retry:
      limit: 5
      backoff:
        duration: 5s
        factor: 2
        maxDuration: 3m
```

Apply it to the cluster:

```powershell
kubectl apply -f argocd-app.yaml
kubectl get application healthcare-app -n argocd
```

- `server: https://kubernetes.default.svc` connects Argo CD directly to the **same EKS cluster** it runs inside.
- `path: k8s` automatically detects [k8s/kustomization.yaml](../k8s/kustomization.yaml) and renders all resources in `healthcare-app`.
- With `automated.prune: true` and `automated.selfHeal: true`, any change pushed to `main` under `k8s/` deploys automatically and manual `kubectl` drift is corrected.

### Optional: Private Repository Credentials
If you later make `pruthivn/AWS_ECS` private, save the manifest below as `repo-secret.yaml` with a GitHub Personal Access Token (fine-grained, **Contents: Read-only**) and apply it (`kubectl apply -f repo-secret.yaml`) before applying the `Application`:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: aws-ecs-repo-creds
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repository
stringData:
  type: git
  url: https://github.com/pruthivn/AWS_ECS.git
  username: pruthivn
  password: <GITHUB_PAT_TOKEN>
```

---

## Step 5: Wire GitHub Actions to Commit Image Tags to `main` (True GitOps)

To ensure pushing **application code** (`services/**`) to `main` automatically triggers an Argo CD rollout **without** `deploy-eks` conflicting with Argo CD:

1. Add the `images:` section once in [k8s/kustomization.yaml](../k8s/kustomization.yaml) (replacing `<AWS_ACCOUNT_ID>` with `116588157966`):

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
  - namespace.yaml
  - patient-service/deployment.yaml
  - patient-service/service.yaml
  - appointment-service/deployment.yaml
  - appointment-service/service.yaml
  - ingress.yaml

images:
  - name: patient-service
    newName: 116588157966.dkr.ecr.ap-south-2.amazonaws.com/patient-service
    newTag: latest
  - name: appointment-service
    newName: 116588157966.dkr.ecr.ap-south-2.amazonaws.com/appointment-service
    newTag: latest
```

2. Update the `deploy-eks` job in [.github/workflows/ci-cd.yml](../.github/workflows/ci-cd.yml):
   - Add `permissions: { contents: write, id-token: write }` on the `deploy-eks` (or rename to `update-manifests`) job so the workflow can push the updated tag back to `main`.
   - Replace `kubectl apply -k k8s` and rollout checks with committing the updated `k8s/kustomization.yaml` back to `main`:

```yaml
  update-manifests:
    name: Stage 5 - Update Image Tags for Argo CD
    needs: [build-and-push]
    if: (github.event_name == 'push' && github.ref == 'refs/heads/main') || (github.event_name == 'workflow_dispatch' && github.event.inputs.action != 'destroy')
    permissions:
      contents: write
      id-token: write
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4
        with:
          ref: main
          fetch-depth: 0

      - name: Configure AWS credentials
        uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: ${{ secrets.AWS_ROLE_ARN }}
          aws-region: ${{ env.AWS_REGION }}

      - name: Login to Amazon ECR (resolve registry URL)
        id: login-ecr
        uses: aws-actions/amazon-ecr-login@v2

      - name: Update Kustomize image tags
        working-directory: k8s
        run: |
          REGISTRY="${{ steps.login-ecr.outputs.registry }}"
          TAG="${{ github.event.inputs.image_tag || github.sha }}"
          kustomize edit set image \
            patient-service="${REGISTRY}/patient-service:${TAG}" \
            appointment-service="${REGISTRY}/appointment-service:${TAG}"

      - name: Commit and push updated manifests
        run: |
          git config user.name "github-actions[bot]"
          git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
          git add k8s/kustomization.yaml
          if git diff --cached --quiet; then
            echo "No image tag changes to commit."
            exit 0
          fi
          git commit -m "chore(gitops): bump image tags to ${{ github.event.inputs.image_tag || github.sha }} [skip ci]"
          git pull --rebase origin main
          git push origin main
```

   - **Loop prevention:** `[skip ci]` stops GitHub Actions from re-running when the bot commits `k8s/kustomization.yaml`. *(If you also want manual edits to `k8s/*.yaml` to deploy only via Argo CD without triggering Terraform, add `paths-ignore: ['k8s/**']` under `on.push` in `ci-cd.yml`.)*
   - **Branch protection check:** If `main` has branch protection rules requiring PRs, allow the GitHub Actions token (or use a dedicated GitHub App / deploy key) or move manifests into a separate `-gitops` repo.

---

## Step 6: Verify Automatic Deployment on Push to `main`

1. **Test a manifest-only change:** Change `replicas: 2` to `replicas: 3` (or add a harmless label/annotation) in [k8s/patient-service/deployment.yaml](../k8s/patient-service/deployment.yaml), then commit and push to `main`:

```powershell
git add k8s/patient-service/deployment.yaml
git commit -m "test: verify argocd auto sync"
git push origin main
```

2. **Watch Argo CD detect and sync** (default poll interval is every **3 minutes**):

```powershell
kubectl get application healthcare-app -n argocd -w
kubectl get pods,svc,ingress -n healthcare-app
```

3. **Test an app code change:** Modify a response string in `services/patient-service/index.js` and push to `main`. GitHub Actions builds/scans/pushes the new ECR SHA tag -> commits `k8s/kustomization.yaml` `[skip ci]` -> Argo CD rolls out the new pods automatically.
4. **Verify via ALB URL:**

```powershell
$alb = kubectl get ingress healthcare-ingress -n healthcare-app -o jsonpath="{.status.loadBalancer.ingress[0].hostname}"
Invoke-RestMethod "http://$alb/patients"
Invoke-RestMethod "http://$alb/appointments"
```

---

## Optional: Instant Deploy via GitHub Webhook (Instead of 3-Minute Polling)

By default, Argo CD polls Git every **180 seconds**. To trigger syncs **immediately** on every push to `main`:

1. Expose `argocd-server` over HTTPS with a real domain and TLS (e.g., an AWS ALB Ingress with ACM certificate—do **not** send webhooks to `localhost`).
2. In **GitHub Repository -> Settings -> Webhooks -> Add webhook**:
   - **Payload URL:** `https://<your-argocd-domain>/api/webhook`
   - **Content type:** `application/json`
   - **Secret:** Optional shared secret (must match `webhook.github.secret` in `argocd-secret`)
   - **Events:** *Just the push event*

---

## Troubleshooting & Cleanup Notes

| Issue | Likely Cause & Fix |
| :--- | :--- |
| `ImagePullBackOff` on `patient-service:latest` | `k8s/kustomization.yaml` lacks the full ECR `images:` override (see Step 5). |
| App stuck `OutOfSync` | Check events in Argo CD UI or run `kubectl describe application healthcare-app -n argocd`. |
| `argocd` pods `Pending` | Check `kubectl describe pod -n argocd`; `t3.medium` node capacity may be full with `dynatrace` + `logging` agents. |
| GitHub Actions `git push` returns `403` | Ensure `permissions: contents: write` is set on `update-manifests` and repo Actions settings allow **Read and write permissions**. |
| Destroying EKS later (Stage 6) | Before running `terraform-destroy`, delete the Argo CD `Application` and `argocd` namespace (`kubectl delete application healthcare-app -n argocd; kubectl delete namespace argocd`) so Argo CD does not recreate `healthcare-app` or leave an ALB behind. |
