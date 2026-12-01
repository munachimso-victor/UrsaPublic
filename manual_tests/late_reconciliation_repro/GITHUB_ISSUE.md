# GitHub-ready text for kubestellar/kubestellar

**Suggested title:**

`[Bug]: Late state reconciliation unable to fix broken StatefulSet`

### Describe the bug

Hi KubeStellar Maintainers,

Good Evening!

We noticed a behaviour we believe to be a bug, regarding how KubeStellar reconciles objects on edges.

When an object that is managed by KubeStellar is updated on the edge away from KubeStellar's desired state, the work agent on the edge does not immediately revert this change; instead, it only fixes such differences at a timed interval. This interval allows the edge's controllers to act on the edited config and cause irreversible actions. An example is a StatefulSet whose pod template is broken on the edge: the StatefulSet controller replaces a Pod with a broken one within seconds; when KubeStellar reverts the template later, the broken Pod is never replaced, so the StatefulSet stays at 1 of 2 Ready for good, while the edge's spec matches the WDS and the Work reports success.

### Details

**What KubeStellar promises.** "KubeStellar continually strives to achieve what you are currently asking it to do" ([user-guide-intro.md L46 at v0.29.0](https://github.com/kubestellar/kubestellar/blob/v0.29.0/docs/content/direct/user-guide-intro.md?plain=1#L46)). An edge copy that drifts from the WDS should therefore be brought back to the WDS's spec, and it is, but late.

**Why a late revert is not enough.** Kubernetes controllers act on a spec change within seconds, and many of their actions are not undone by changing the spec back. The StatefulSet case: with the default `OrderedReady` policy and `RollingUpdate`, the controller replaces the highest Pod with one from the new template right away. If that Pod never becomes Ready and the template is reverted later, the controller waits for that Pod forever instead of replacing it; Kubernetes documents that the broken Pods then have to be deleted by hand ([forced rollback](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#forced-rollback)). Through KubeStellar the user does not manage the edge's Pods, so the edge stays broken.

After the revert, the StatefulSet's spec on the edge equals the WDS's and the Work reports success, so nothing on the hub shows that the workload on the edge is no longer what the WDS describes.

The standard Kubernetes approach for controllers is to open a watch on the objects they manage, so that when a change occurs it can be reverted immediately. This would fix edge drift sooner and keep controllers from causing irreversible damage: if the work agent watched the objects it applied, it would see the drift and revert it at once, before any controller acts on the wrong or broken state.

### Steps To Reproduce

Self-contained bundle (same layout as the previous issues):

`manual_tests/late_reconciliation_repro/`

Test folder: [late_reconciliation_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/late_reconciliation_repro)

Sample Log: [late_reconciliation_repro Sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/late_reconciliation_repro/sample_log.txt)

Full copy/paste steps: `REPRO.txt` in that folder.

**Repro shape:** a Namespace `late-revert`, a headless Service and a StatefulSet `web` (2 replicas, `registry.k8s.io/pause:3.10`, default policies) are created on the WDS and downsynced to `edge-1` (`late_seed.yaml`, `late_policy.yaml`). Then the StatefulSet's image on `edge-1` is changed to a tag that does not exist, and we watch the edge.

#### Step 1 — Host prereqs

```bash
cd /path/to/manual_tests/late_reconciliation_repro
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

#### Step 3 — Create the StatefulSet on the WDS and downsync it

```bash
kubectl --context wds1 apply -f late_seed.yaml
kubectl --context wds1 apply -f late_policy.yaml

kubectl --context edge-1 wait --for=create -n late-revert sts/web --timeout=120s
kubectl --context edge-1 -n late-revert rollout status sts/web --timeout=180s
```

```
statefulset.apps/web condition met
Waiting for 2 pods to be ready...
Waiting for 1 pods to be ready...
Waiting for 1 pods to be ready...
partitioned roll out complete: 2 new pods have been updated...
```

#### Step 4 — Watch the StatefulSet on the edge

In a second terminal, leave this running (one block every 20 s: the template image and readiness, then each Pod's image and state):

```bash
while true; do
  echo "$(date +%T)  $(kubectl --context edge-1 -n late-revert get sts web \
    -o jsonpath='template image: {.spec.template.spec.containers[0].image}  ready: {.status.readyReplicas}/{.spec.replicas}  updated: {.status.updatedReplicas}')"
  kubectl --context edge-1 -n late-revert get pods -l app=web \
    -o jsonpath='{range .items[*]}            pod {.metadata.name}  image: {.spec.containers[0].image}  ready: {.status.containerStatuses[0].ready}  waiting: {.status.containerStatuses[0].state.waiting.reason}{"\n"}{end}'
  sleep 20
done
```

#### Step 5 — Change the image on the edge

In the first terminal:

```bash
date +%T; kubectl --context edge-1 -n late-revert patch sts web --type=json \
  -p '[{"op":"replace","path":"/spec/template/spec/containers/0/image","value":"registry.k8s.io/pause:no-such-tag"}]'
```

```
10:16:45
statefulset.apps/web patched
```

In the watch (our run): the controller replaces `web-1` with the broken image within seconds; KubeStellar reverts the template 189 s later (the work agent's write at 10:19:54), but `web-1` keeps the broken image and the StatefulSet stays at 1/2:

```
10:16:40  template image: registry.k8s.io/pause:3.10  ready: 2/2  updated: 2
            pod web-0  image: registry.k8s.io/pause:3.10  ready: true  waiting: 
            pod web-1  image: registry.k8s.io/pause:3.10  ready: true  waiting: 
10:17:00  template image: registry.k8s.io/pause:no-such-tag  ready: 1/2  updated: 1
            pod web-0  image: registry.k8s.io/pause:3.10  ready: true  waiting: 
            pod web-1  image: registry.k8s.io/pause:no-such-tag  ready: false  waiting: ImagePullBackOff
10:17:20  template image: registry.k8s.io/pause:no-such-tag  ready: 1/2  updated: 1
            pod web-0  image: registry.k8s.io/pause:3.10  ready: true  waiting: 
            pod web-1  image: registry.k8s.io/pause:no-such-tag  ready: false  waiting: ErrImagePull
...
10:19:42  template image: registry.k8s.io/pause:no-such-tag  ready: 1/2  updated: 1
            pod web-0  image: registry.k8s.io/pause:3.10  ready: true  waiting: 
            pod web-1  image: registry.k8s.io/pause:no-such-tag  ready: false  waiting: ImagePullBackOff
10:20:02  template image: registry.k8s.io/pause:3.10  ready: 1/2  updated: 1
            pod web-0  image: registry.k8s.io/pause:3.10  ready: true  waiting: 
            pod web-1  image: registry.k8s.io/pause:no-such-tag  ready: false  waiting: ImagePullBackOff
...
10:23:23  template image: registry.k8s.io/pause:3.10  ready: 1/2  updated: 1
            pod web-0  image: registry.k8s.io/pause:3.10  ready: true  waiting: 
            pod web-1  image: registry.k8s.io/pause:no-such-tag  ready: false  waiting: ImagePullBackOff
```

#### Step 6 — The state on the edge after the revert

```bash
kubectl --context edge-1 -n late-revert get sts web \
  -o jsonpath='template image: {.spec.template.spec.containers[0].image}{"\n"}currentRevision: {.status.currentRevision}{"\n"}updateRevision: {.status.updateRevision}{"\n"}readyReplicas: {.status.readyReplicas}{"\n"}'
kubectl --context edge-1 -n late-revert get pods -l app=web -L controller-revision-hash -o wide

# the last writes to the StatefulSet: the work agent's revert and when it happened
kubectl --context edge-1 -n late-revert get sts web --show-managed-fields \
  -o jsonpath='{range .metadata.managedFields[*]}{.manager} {.operation} {.time}{"\n"}{end}'

# the Work for the StatefulSet
WORK=$(kubectl --context its1 -n edge-1 get manifestworks \
  -o jsonpath='{range .items[?(@.spec.workload.manifests[0].kind=="StatefulSet")]}{.metadata.name}{end}')
kubectl --context its1 -n edge-1 get manifestwork $WORK \
  -o jsonpath='{range .status.conditions[*]}Work status for edge-1: {.type}={.status} {.message}{"\n"}{end}'
```

```
template image: registry.k8s.io/pause:3.10
currentRevision: web-7cb66bf965
updateRevision: web-7cb66bf965
readyReplicas: 1

NAME    READY   STATUS         RESTARTS   AGE     IP            NODE                   NOMINATED NODE   READINESS GATES   CONTROLLER-REVISION-HASH
web-0   1/1     Running        0          4m59s   10.244.0.27   edge-1-control-plane   <none>           <none>            web-7cb66bf965
web-1   0/1     ErrImagePull   0          3m9s    10.244.0.29   edge-1-control-plane   <none>           <none>            web-7db78656c5

kube-controller-manager Update 2026-12-01T16:19:54Z
work-agent Update 2026-12-01T16:19:54Z

Work status for edge-1: Applied=True Apply manifest work complete
Work status for edge-1: Available=True All resources are available
```

The template is back on `pause:3.10` and both revisions in the status point to it, but `web-1` is still the broken revision (`web-7db78656c5`), failing to pull its image, and `readyReplicas` is 1. The work agent's revert is the last write (`work-agent Update` at 16:19:54Z = 10:19:54 local, 189 s after the change). The Work reports `Applied=True` and `Available=True`. Three and a half minutes later nothing had changed:

```
NAME    READY   STATUS             RESTARTS   AGE     IP            NODE                   NOMINATED NODE   READINESS GATES   CONTROLLER-REVISION-HASH
web-0   1/1     Running            0          8m21s   10.244.0.27   edge-1-control-plane   <none>           <none>            web-7cb66bf965
web-1   0/1     ImagePullBackOff   0          6m31s   10.244.0.29   edge-1-control-plane   <none>           <none>            web-7db78656c5
```

Clean up: `kubectl --context wds1 delete -f late_policy.yaml -f late_seed.yaml`

### Expected Behavior

A change made on the edge to a downsynced object is reverted when it happens, before the edge's controllers act on it, so the StatefulSet on `edge-1` keeps both Pods Ready on `registry.k8s.io/pause:3.10`, as the WDS describes.

### Additional Context

We discovered this bug during our research on testing multi-cluster orchestration systems through differential testing.

KubeStellar snapshot of our run (`kubestellar-snapshot.sh -K ~/.kube/kubeflex -V -Y -L`): `kubestellar-snapshot-late-statefulset.tar.gz` in the bundle; the full terminal log of the run: `sample_log.txt`.
