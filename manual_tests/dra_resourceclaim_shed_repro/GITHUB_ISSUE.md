# GitHub-ready text for kubestellar/kubestellar

**Suggested title:**

`[Bug]: A Pod that uses a DRA ResourceClaim is never created on the edges: the work agent drops spec.resourceClaims[].resourceClaimName`

### Describe the bug

Hi KubeStellar Maintainers,

Good Evening!

We noticed a behaviour we believe to be a bug, concerning Pods that use Dynamic Resource Allocation (DRA).

KubeStellar lets users manage edges that run current Kubernetes versions, but its own control planes come at older versions: the WDS at Kubernetes 1.29.9 and the ITS at 1.27.2. To use DRA we upgraded the WDS and the ITS to 1.36.1, like the edges. With that, the WDS accepts the DRA kinds 1.29 did not know (DeviceClass, ResourceClaim, ResourceClaimTemplate, ResourceSlice in `resource.k8s.io/v1`) and Pods that use them through `spec.resourceClaims[].resourceClaimName`, and KubeStellar delivers the DRA objects to the edges.

The upgrade works well, except for one case: a Pod that uses a ResourceClaim is never created on the edges. The work agent on the edge handles Pods differently from most kinds: it decodes them with an older Kubernetes library whose definition of a Pod predates this field. The field is silently dropped, and the agent sends the edge a Pod that is no longer valid, which the edge rejects. A Deployment with the same claim in its Pod template is delivered intact and its Pods get their claim; only a bare Pod is affected.

### Details

**What the edge reports.** The DeviceClass and the ResourceClaim reach the edge; the Pod's apply fails with

```
Pod "dra-shed-pod" is invalid: spec.resourceClaims[0]: Invalid value: {"Name":"gpu-alias","ResourceClaimName":null,"ResourceClaimTemplateName":null}: must specify one of: `resourceClaimName`, `resourceClaimTemplateName`
```

**Where the field is lost.** The Pod keeps `spec.resourceClaims=[{"name":"gpu-alias","resourceClaimName":"dra-shed-claim"}]` on the WDS and inside the ManifestWork; the edge then sees both names as null, so it is lost inside the work agent, before the agent sends the Pod to the edge's API server.

**Why.** KubeStellar v0.29.0's prerequisites require `clusteradm` 0.10.x ([pre-reqs.md at v0.29.0](https://github.com/kubestellar/kubestellar/blob/v0.29.0/docs/content/direct/pre-reqs.md#L28-L32)), which installs the OCM work agent v0.15.2 on the edges. That agent is built with the Kubernetes 1.30 client libraries ([go.mod](https://github.com/open-cluster-management-io/ocm/blob/v0.15.2/go.mod#L26)). In Kubernetes 1.30 a Pod's resource-claim entry had a different shape; `resourceClaimName` was introduced in 1.31. When the agent reads the Pod, it drops the field it does not know, so the Pod it sends to the edge is invalid. The older 1.30 form cannot be used instead: the 1.36 WDS rejects it as an unknown field.

We believe the cause is the version of the work agent that KubeStellar's prerequisites lead to, not the KubeStellar transport itself: the ManifestWork is correct.

### Steps To Reproduce

Self-contained bundle (same layout as the previous issues):

`manual_tests/dra_resourceclaim_shed_repro/`

Test folder: [dra_resourceclaim_shed_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/dra_resourceclaim_shed_repro)

Sample Log: [dra_resourceclaim_shed_repro Sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/dra_resourceclaim_shed_repro/sample_log.txt)

Full copy/paste steps: `REPRO.txt` in that folder.

**Repro shape:** the steps follow the description. A Namespace, a DeviceClass, a ResourceClaim, a ResourceClaimTemplate, a Pod that uses the claim and a Deployment whose Pod template uses the template (`dra_seed.yaml`) are first created on the default WDS (rejected), then again after moving the WDS and the ITS to Kubernetes 1.36.1, downsynced to `edge-1` (`dra_policy.yaml`); finally the same Pod is created on a plain Kind cluster. No DRA driver is needed: the refusal happens when the Pod is created, before any scheduling.

#### Step 1 — Host prereqs

```bash
cd /path/to/manual_tests/dra_resourceclaim_shed_repro
chmod +x install_requirements.sh
./install_requirements.sh
```

#### Step 2 — KubeStellar cluster setup

```bash
export KUBECONFIG=~/.kube/kubeflex
./setup_kubestellar.sh

kubectl --context edge-1 apply -f fix-klusterlet-rbac.yaml
kubectl --context edge-2 apply -f fix-klusterlet-rbac.yaml
kubectl --context edge-3 apply -f fix-klusterlet-rbac.yaml

kubectl --context its1 get managedclusters -L name
```

#### Step 3 — The default WDS cannot hold DRA objects

```bash
kubectl --context wds1 version | tail -1
kubectl --context wds1 apply -f dra_seed.yaml
```

```
Server Version: v1.29.9
namespace/dra-shed created
[resource mapping not found for name: "dra-shed-class" namespace: "" from "dra_seed.yaml": no matches for kind "DeviceClass" in version "resource.k8s.io/v1"
ensure CRDs are installed first, resource mapping not found for name: "dra-shed-claim" namespace: "dra-shed" from "dra_seed.yaml": no matches for kind "ResourceClaim" in version "resource.k8s.io/v1"
ensure CRDs are installed first, resource mapping not found for name: "dra-shed-claim-template" namespace: "dra-shed" from "dra_seed.yaml": no matches for kind "ResourceClaimTemplate" in version "resource.k8s.io/v1"
ensure CRDs are installed first]
Error from server (BadRequest): error when creating "dra_seed.yaml": Pod in version "v1" cannot be handled as a Pod: strict decoding error: unknown field "spec.resourceClaims[0].resourceClaimName"
Error from server (BadRequest): error when creating "dra_seed.yaml": Deployment in version "v1" cannot be handled as a Deployment: strict decoding error: unknown field "spec.template.spec.resourceClaims[0].resourceClaimTemplateName"
```

#### Step 4 — Move the WDS and the ITS to Kubernetes 1.36.1

```bash
# The WDS is two Deployments on the KubeFlex host, the ITS a vcluster StatefulSet; change their images to 1.36.1.
kubectl --context kind-kubeflex -n wds1-system set image deployment/kube-apiserver \
  kube-apiserver=registry.k8s.io/kube-apiserver:v1.36.1
kubectl --context kind-kubeflex -n wds1-system set image deployment/kube-controller-manager \
  kube-controller-manager=registry.k8s.io/kube-controller-manager:v1.36.1
kubectl --context kind-kubeflex -n its1-system set image statefulset/vcluster vcluster=rancher/k3s:v1.36.1-k3s1

kubectl --context kind-kubeflex -n wds1-system rollout status deployment/kube-apiserver --timeout=300s
kubectl --context kind-kubeflex -n wds1-system rollout status deployment/kube-controller-manager --timeout=300s
kubectl --context kind-kubeflex -n its1-system rollout status statefulset/vcluster --timeout=300s

# KubeStellar's controller learns which kinds the WDS serves when it starts: restart it so it sees resource.k8s.io/v1
kubectl --context kind-kubeflex -n wds1-system rollout restart deployment/kubestellar-controller-manager
kubectl --context kind-kubeflex -n wds1-system rollout status deployment/kubestellar-controller-manager --timeout=180s

# check: the WDS now serves the DRA API
kubectl --context wds1 version | tail -1
kubectl --context wds1 api-resources --api-group=resource.k8s.io
```

```
Server Version: v1.36.1
NAME                     SHORTNAMES   APIVERSION           NAMESPACED   KIND
deviceclasses                         resource.k8s.io/v1   false        DeviceClass
resourceclaims                        resource.k8s.io/v1   true         ResourceClaim
resourceclaimtemplates                resource.k8s.io/v1   true         ResourceClaimTemplate
resourceslices                        resource.k8s.io/v1   false        ResourceSlice
```

#### Step 5 — Create the objects again and downsync them to edge-1

```bash
kubectl --context wds1 apply -f dra_seed.yaml

# the WDS now stores the Pod with its claim
kubectl --context wds1 -n dra-shed get pod dra-shed-pod \
  -o jsonpath='WDS Pod spec.resourceClaims: {.spec.resourceClaims}{"\n"}'

kubectl --context wds1 apply -f dra_policy.yaml

# wait until the Deployment has reached edge-1 (the delivery takes a few seconds)
kubectl --context edge-1 wait --for=create -n dra-shed deployment/dra-shed-deploy --timeout=120s
```

```
namespace/dra-shed unchanged
deviceclass.resource.k8s.io/dra-shed-class created
resourceclaim.resource.k8s.io/dra-shed-claim created
resourceclaimtemplate.resource.k8s.io/dra-shed-claim-template created
pod/dra-shed-pod created
deployment.apps/dra-shed-deploy created
WDS Pod spec.resourceClaims: [{"name":"gpu-alias","resourceClaimName":"dra-shed-claim"}]
bindingpolicy.control.kubestellar.io/dra-shed-repro created
```

#### Step 6 — On edge-1: the DRA objects and the Deployment's Pod arrive, the bare Pod does not

```bash
kubectl --context edge-1 get deviceclass dra-shed-class
kubectl --context edge-1 -n dra-shed get resourceclaims,resourceclaimtemplates,deployments,pods

# the Deployment's Pod on the edge carries its claim
kubectl --context edge-1 -n dra-shed get pods -l app=dra-shed-deploy \
  -o jsonpath='{range .items[*]}edge-1 Deployment Pod spec.resourceClaims: {.spec.resourceClaims}{"\n"}{end}'

# KubeStellar wraps each object in its own ManifestWork on the ITS, in the namespace named after the edge.
# Find the ManifestWork whose (single) wrapped object is a Pod and keep its name.
WORK=$(kubectl --context its1 -n edge-1 get manifestworks \
  -o jsonpath='{range .items[?(@.spec.workload.manifests[0].kind=="Pod")]}{.metadata.name}{"\n"}{end}')

# the bare Pod as KubeStellar shipped it: the claim is still there
kubectl --context its1 -n edge-1 get manifestwork "$WORK" \
  -o jsonpath='ManifestWork Pod spec.resourceClaims: {.spec.workload.manifests[0].spec.resourceClaims}{"\n"}'

# the work agent's report for that object: one line per condition (Applied, Available, ...) with its message
kubectl --context its1 -n edge-1 get manifestwork "$WORK" \
  -o jsonpath='{range .status.resourceStatus.manifests[*].conditions[*]}Work status for edge-1: {.type}={.status} {.message}{"\n"}{end}'

# the work agent version running on edge-1 (set by clusteradm when the edge joined)
kubectl --context edge-1 get klusterlet klusterlet \
  -o jsonpath='edge-1 work agent image: {.spec.workImagePullSpec}{"\n"}'
```

```
NAME             AGE
dra-shed-class   25s
NAME                                                                             STATE     AGE
resourceclaim.resource.k8s.io/dra-shed-claim                                     pending   24s
resourceclaim.resource.k8s.io/dra-shed-deploy-5df4dc6469-k4zfk-gpu-alias-nkwn6   pending   24s

NAME                                                            AGE
resourceclaimtemplate.resource.k8s.io/dra-shed-claim-template   24s

NAME                              READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/dra-shed-deploy   0/1     1            0           25s

NAME                                   READY   STATUS    RESTARTS   AGE
pod/dra-shed-deploy-5df4dc6469-k4zfk   0/1     Pending   0          25s
edge-1 Deployment Pod spec.resourceClaims: [{"name":"gpu-alias","resourceClaimTemplateName":"dra-shed-claim-template"}]
ManifestWork Pod spec.resourceClaims: [{"name":"gpu-alias","resourceClaimName":"dra-shed-claim"}]
Work status for edge-1: Applied=False Failed to apply manifest: Pod "dra-shed-pod" is invalid: spec.resourceClaims[0]: Invalid value: {"Name":"gpu-alias","ResourceClaimName":null,"ResourceClaimTemplateName":null}: must specify one of: `resourceClaimName`, `resourceClaimTemplateName`
Work status for edge-1: Available=False Resource is not available
edge-1 work agent image: quay.io/open-cluster-management/work:v0.15.2
```

The Deployment's Pod gets its claim; the bare Pod reaches the edge's work agent with its claim (ManifestWork line) and leaves it without (`ResourceClaimName:null`), so no `dra-shed-pod` exists on `edge-1`.

#### Step 7 — The same Pod on a plain cluster is valid

```bash
# a plain cluster, not managed by KubeStellar
kind create cluster --name control --kubeconfig ~/.kube/kubeflex
kubectl config rename-context kind-control control

kubectl --context control apply -f dra_seed.yaml
kubectl --context control -n dra-shed get pod dra-shed-pod \
  -o jsonpath='control Pod spec.resourceClaims: {.spec.resourceClaims}{"\n"}'
kubectl --context control delete -f dra_seed.yaml
```

```
namespace/dra-shed created
deviceclass.resource.k8s.io/dra-shed-class created
resourceclaim.resource.k8s.io/dra-shed-claim created
resourceclaimtemplate.resource.k8s.io/dra-shed-claim-template created
pod/dra-shed-pod created
deployment.apps/dra-shed-deploy created
control Pod spec.resourceClaims: [{"name":"gpu-alias","resourceClaimName":"dra-shed-claim"}]
```

Clean up: `kubectl --context wds1 delete -f dra_policy.yaml -f dra_seed.yaml`

### Expected Behavior

The Pod is created on the edge exactly as declared on the WDS, with its `resourceClaimName`, as it is on a plain cluster (Step 7).

### Additional Context

We discovered this bug during our research on testing multi-cluster orchestration systems through differential testing.

KubeStellar snapshot of our run (`kubestellar-snapshot.sh -K ~/.kube/kubeflex -V -Y -L`): `kubestellar-snapshot-dra-pod.tar.gz` in the bundle; the full terminal log of the run: `sample_log.txt`.
