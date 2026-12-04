# GitHub-ready text for karmada-io/karmada (Bug Report template)

**Suggested title:**

`Pod bound to a node the member does not have is deleted by the member's Pod GC and re-created by Karmada, forever`

---

Hi Karmada Maintainers,

**What happened**:

A Pod with `spec.nodeName` set to a node that a member does not have is propagated to that member. The member's Pod garbage collector deletes it (a Pod bound to a non-existent node is orphaned, about 40 s later), Karmada sees the member object missing and creates it again, the Pod GC deletes it again, and so on: a new Pod every ~40 s for as long as the Pod is propagated. The Work keeps reporting success in between, so nothing tells the user that the Pod can never run there.

**What you expected to happen**:

Karmada reaches a stable state and reports the problem: either it stops re-creating an object the member keeps deleting and reports the Work as failing, or it rejects/flags a Pod bound to a node the target cluster does not have. On a plain Kubernetes cluster the same Pod is deleted once by the Pod GC and stays deleted.

**How to reproduce it (as minimally and precisely as possible)**:

Self-contained bundle: [km_nodepin_pod_pingpong_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/km_nodepin_pod_pingpong_repro) (`seed.yaml`, `policy.yaml`, `setup_karmada.sh`; our run: `sample_log.txt`).

1. Karmada v1.19.1 with two members (Kind, Pull mode):

```bash
./setup_karmada.sh
export KUBECONFIG=$HOME/.kube/karmada-repro.config
```

2. In a second terminal, watch the Pod on member1 (UID and phase, every 5 s):

```bash
while true; do
  echo "$(date +%T)  $(kubectl --context kind-member1 -n km-repro get pod km-pinned-pod \
    -o jsonpath='uid={.metadata.uid} phase={.status.phase} deletionTimestamp={.metadata.deletionTimestamp}' 2>&1)"
  sleep 5
done
```

3. Create the Pod and propagate it:

```bash
date +%T
kubectl --context karmada-apiserver apply -f seed.yaml
kubectl --context karmada-apiserver apply -f policy.yaml
```

In the watch, the Pod gets a new UID every ~40 s: deleted by the Pod GC, re-created by Karmada.

```
07:23:53  uid=49dc2392-... phase=Pending deletionTimestamp=
07:24:39  uid=1788cfa5-... phase=Pending deletionTimestamp=
07:25:20  uid=278b1ce4-... phase=Pending deletionTimestamp=
07:26:01  uid=a32b4568-... phase=Pending deletionTimestamp=
07:26:41  uid=2dc5a80c-... phase=Pending deletionTimestamp=
07:27:17  uid=22e9df17-... phase=Pending deletionTimestamp=
```
(first line of each UID shown)

4. Who deletes and who creates:

```bash
kubectl --context kind-member1 -n kube-system logs kube-controller-manager-member1-control-plane | grep km-pinned-pod | head -4
kubectl --context kind-member1 -n karmada-system logs deploy/karmada-agent | grep km-pinned-pod | tail -5
kubectl --context karmada-apiserver get work -A -o jsonpath='{range .items[?(@.spec.workload.manifests[0].kind=="Pod")]}{.metadata.namespace}  {range .status.conditions[*]}{.type}={.status} {.message} | {end}{"\n"}{end}'
```

```
I1204 13:24:36.417484  1 gc_controller.go:348] "PodGC is force deleting Pod" pod="km-repro/km-pinned-pod"
I1204 13:24:36.593657  1 gc_controller.go:264] "Forced deletion of orphaned Pod succeeded" pod="km-repro/km-pinned-pod"
I1204 13:25:16.598222  1 gc_controller.go:348] "PodGC is force deleting Pod" pod="km-repro/km-pinned-pod"
I1204 13:25:16.813266  1 gc_controller.go:264] "Forced deletion of orphaned Pod succeeded" pod="km-repro/km-pinned-pod"

I1204 13:27:17.402508  1 recorder.go:116] "Successfully applied resource(km-repro/km-pinned-pod) to cluster member1" ...
I1204 13:27:17.403114  1 recorder.go:116] "Interpret health of object(Pod/km-repro/km-pinned-pod) as unhealthy." ...
I1204 13:27:17.403405  1 recorder.go:116] "Sync work(karmada-es-member1/km-pinned-pod-7b84f5f964) to cluster(member1) successful." ...

karmada-es-member1  Dispatching=True Work is being dispatched to member clusters. | Applied=True Manifest has been successfully applied |
karmada-es-member2  Dispatching=True Work is being dispatched to member clusters. | Applied=True Manifest has been successfully applied |
```

5. Clean up:

```bash
kubectl --context karmada-apiserver delete -f policy.yaml
kubectl --context karmada-apiserver -n km-repro delete pod km-pinned-pod --grace-period=0 --force
kubectl --context karmada-apiserver delete ns km-repro
```

(The Pod on the Karmada API server needs `--force` to delete; a graceful delete of a node-bound Pod there never completes.)

**Anything else we need to know?**:

- We found this while testing multi-cluster orchestration systems by differential testing: each change is applied to Karmada and, directly, to plain Kubernetes clusters, and the member clusters are compared with them. In a 25-minute capture the Pod had 12 lives on the member and 1 on the plain cluster.
- KubeStellar has the same behaviour (kubestellar/kubestellar#3964).

**Environment**:
- Karmada version: v1.19.1 (`karmadactl init`; members registered with `karmadactl register`, Pull mode)
- kubectl-karmada or karmadactl version: v1.19.1 (GitCommit c64ba38cf7083c99bedaeed6acbdd1a8597fded1)
- Others: Kind v0.34.0-alpha, Kubernetes v1.36.1 on the host and member clusters
