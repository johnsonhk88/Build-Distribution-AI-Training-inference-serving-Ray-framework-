# GPU Cluster Setup Guide  
**K3s + KubeRay + Kueue + vLLM**  
**Desktop: RTX 3080 12GB (Main Node)**  
**Laptop: RTX 4060 (Windows 11) – Client Only (for now)**

This guide sets up a **production-style single-node GPU cluster** optimized for LLM fine-tuning, training, and high-performance inference.

---

## Overview & Architecture

- **Main Node**: Desktop with RTX 3080 12GB running Ubuntu 24.04 + K3s
- **GPU Management**: NVIDIA GPU Operator
- **Workload Orchestration**: KubeRay (for Ray jobs) + Kueue (job queue + fairness)
- **Inference Engine**: vLLM (high-performance LLM serving)
- **User Interface**: Streamlit web app (submit training/inference jobs)
- **Laptop Role**: Windows 11 machine used only as **client** (browser + kubectl). Can be added later as a worker node via dual-boot.

**Current Status (as of this guide)**:  
Desktop is running as a fully functional single-node K3s cluster with GPU support.

---

## Prerequisites

### Hardware
- Desktop with **RTX 3080 12GB**
- Laptop with **RTX 4060** (Windows 11)
- Both machines on the same local network (preferably wired)

### Software Requirements (Desktop)
- Fresh Ubuntu 24.04 LTS installation recommended

---

## Full Installation Process

### 1. Install Ubuntu 24.04 LTS on Desktop

If your desktop is not yet on Ubuntu:

1. Download Ubuntu 24.04 LTS ISO from [ubuntu.com](https://ubuntu.com/download/desktop)
2. Create bootable USB using Rufus
3. Boot from USB and install Ubuntu (erase disk recommended for clean setup)
4. After installation, update the system:

```bash
sudo apt update && sudo apt upgrade -y
sudo reboot
```

## Install driver
```bash
sudo apt install -y build-essential dkms
sudo ubuntu-drivers autoinstall
sudo reboot
```

#### Verify driver
```bash
nvidia-smi
```


# 3. Install K3s (Single Node)

```bash
curl -sfL https://get.k3s.io | sh -
```

#### Configure kubectl:

```bash
sudo chown $USER /etc/rancher/k3s/k3s.yaml
mkdir -p ~/.kube
cp /etc/rancher/k3s/k3s.yaml ~/.kube/config
chmod 600 ~/.kube/config

kubectl get nodes
```


# 4. Install NVIDIA GPU Operator

```bash
helm repo add nvidia https://helm.ngc.nvidia.com/nvidia
helm repo update

helm install gpu-operator nvidia/gpu-operator \
  --namespace gpu-operator \
  --create-namespace \
  --set driver.enabled=false \
  --set toolkit.enabled=true \
  --set devicePlugin.enabled=true \
  --set migManager.enabled=false \
  --set mig.strategy=single \
  --wait
```

### Verify:

```bash
kubectl get pods -n gpu-operator
kubectl get nodes -o custom-columns=NAME:.metadata.name,GPU:.status.allocatable.nvidia.com/gpu
```


# 5. Install KubeRay Operator

```bash
helm repo add kuberay https://ray-project.github.io/kuberay-helm/
helm repo update

helm install kuberay-operator kuberay/kuberay-operator \
  --namespace kuberay-system \
  --create-namespace \
  --version 1.2.2
```

# 6. Install Kueue (Job Queue)

```bash
helm install kueue oci://registry.k8s.io/kueue/charts/kueue \
  --version v0.13.4 \
  --namespace kueue-system \
  --create-namespace \
  --wait
  ```

### Create basic queue resources:

```bash
cat <<EOF | kubectl apply -f -
apiVersion: kueue.x-k8s.io/v1beta1
kind: ResourceFlavor
metadata:
  name: default-flavor
spec:
  nodeLabels:
    kubernetes.io/arch: amd64
---
apiVersion: kueue.x-k8s.io/v1beta1
kind: ClusterQueue
metadata:
  name: cluster-queue
spec:
  namespaceSelector: {}
  resourceGroups:
  - coveredResources: ["cpu", "memory", "nvidia.com/gpu"]
    flavors:
    - name: default-flavor
      resources:
      - name: "cpu"
        nominalQuota: 32
      - name: "memory"
        nominalQuota: "128Gi"
      - name: "nvidia.com/gpu"
        nominalQuota: 1
---
apiVersion: kueue.x-k8s.io/v1beta1
kind: LocalQueue
metadata:
  namespace: default
  name: user-queue
spec:
  clusterQueue: cluster-queue
EOF

```

# 7. Deploy vLLM (Inference) Option A: Persistent Inference Server (Recommended)
## Create a RayService for always-on vLLM:

```yaml
# vllm-rayservice.yaml
apiVersion: ray.io/v1
kind: RayService
metadata:
  name: vllm-service
spec:
  rayClusterConfig:
    rayVersion: '2.40.0'
    headGroupSpec:
      rayStartParams:
        dashboard-host: '0.0.0.0'
      template:
        spec:
          containers:
          - name: ray-head
            image: rayproject/ray:2.40.0-py311-cu124
            resources:
              limits:
                cpu: "4"
                memory: "16Gi"
                nvidia.com/gpu: 1
  serviceUnhealthySecondThreshold: 300
  deploymentUnhealthySecondThreshold: 300
  ```


## Apply it:

```bash
kubectl apply -f vllm-rayservice.yaml
```

#### Option B: On-demand Inference via RayJob (through queue)
You can also submit vLLM as a RayJob when needed.

# 8. Deploy Streamlit UI (Job Submission Frontend)
Create a simple Streamlit app that submits jobs to Kueue.
(Full streamlit-app.py and Dockerfile will be provided in the next update if requested.)
For now, you can deploy a basic version using:

```bash
kubectl create deployment streamlit-ui --image=python:3.11-slim
```