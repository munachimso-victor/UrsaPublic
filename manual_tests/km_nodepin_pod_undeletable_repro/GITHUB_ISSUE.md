# GitHub-ready text for karmada-io/karmada (Bug Report template)

**Suggested title:**

`A Pod with spec.nodeName can never be deleted through the Karmada API server (stays Terminating; the member Pod keeps running)`

---

Hi Karmada Maintainers,

**What happened**:

A Pod with `spec.nodeName` set (here, to the member's node, so that it runs there) is propagated to a member. Deleting it on the Karmada API server never completes: because the Pod is bound to a node, the API server deletes it gracefully, setting `deletionTimestamp` and waiting for the kubelet to confirm, but the Karmada control plane has no kubelet (and no Pod GC), so nothing ever confirms. The Pod stays `Terminating` on the Karmada API server forever; its ResourceBinding and Work stay, and the Pod on the member keeps running.

**What you expected to happen**:

Deleting the Pod through Karmada completes and removes it from the member, as `kubectl delete pod` does on a plain Kubernetes cluster, without the user having to know about `--grace-period=0 --force`.

**How to reproduce it (as minimally and precisely as possible)**:

Self-contained bundle: [km_nodepin_pod_undeletable_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/km_nodepin_pod_undeletable_repro) (`seed.yaml`, `policy.yaml`, `setup_karmada.sh`; our run: `sample_log.txt`).

1. Karmada v1.19.1 with two members (Kind, Pull mode):

```bash
./setup_karmada.sh
export KUBECONFIG=$HOME/.kube/karmada-repro.config
```

2. Create the Pod (bound to `member1-control-plane`) and propagate it to member1:

```bash
kubectl --context karmada-apiserver apply -f seed.yaml
kubectl --context karmada-apiserver apply -f policy.yaml
kubectl --context kind-member1 -n km-repro wait --for=create pod/km-bound-pod --timeout=120s
kubectl --context kind-member1 -n km-repro wait --for=condition=Ready pod/km-bound-pod --timeout=180s
```

3. Delete it on the Karmada API server:

```bash
date +%T
kubectl --context karmada-apiserver -n km-repro delete pod km-bound-pod --timeout=120s
```

```
07:28:06
pod "km-bound-pod" deleted from km-repro namespace
error: timed out waiting for the condition on pods/km-bound-pod
```

4. Five minutes later:

```bash
kubectl --context karmada-apiserver -n km-repro get pod km-bound-pod \
  -o jsonpath='karmada: deletionTimestamp={.metadata.deletionTimestamp} gracePeriod={.metadata.deletionGracePeriodSeconds}{"\n"}'
kubectl --context karmada-apiserver -n km-repro get resourcebinding
kubectl --context kind-member1 -n km-repro get pod km-bound-pod
```

The Pod is still on the Karmada API server with its `deletionTimestamp`, the ResourceBinding is still there, and the member Pod is `Running`.

```
karmada: deletionTimestamp=2026-12-04T13:28:36Z gracePeriod=30
NAME               SCHEDULED   FULLYAPPLIED   AGE
km-bound-pod-pod   True        True           5m
NAME           READY   STATUS    RESTARTS   AGE
km-bound-pod   1/1     Running   0          5m
```

5. Clean up (the forced delete is the only way out):

```bash
kubectl --context karmada-apiserver -n km-repro delete pod km-bound-pod --grace-period=0 --force
kubectl --context karmada-apiserver delete -f policy.yaml
kubectl --context karmada-apiserver delete ns km-repro
```

**Anything else we need to know?**:

- We found this while testing multi-cluster orchestration systems by differential testing: each change is applied to Karmada and, directly, to plain Kubernetes clusters, and the member clusters are compared with them.

**Environment**:
- Karmada version: v1.19.1 (`karmadactl init`; members registered with `karmadactl register`, Pull mode)
- kubectl-karmada or karmadactl version: v1.19.1 (GitCommit c64ba38cf7083c99bedaeed6acbdd1a8597fded1)
- Others: Kind v0.34.0-alpha, Kubernetes v1.36.1 on the host and member clusters
