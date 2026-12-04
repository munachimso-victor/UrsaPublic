# GitHub-ready text for karmada-io/karmada (Bug Report template)

**Suggested title:**

`Delete + re-create of a resource is applied as an update to the member object that is still terminating`

---

Hi Karmada Maintainers,

**What happened**:

When a resource is deleted and created again on the Karmada API server, Karmada deletes the member object, and the new Work arrives while that member object is still terminating (graceful deletion, finalizers). The execution controller then finds the object in its cache and **updates the dying object with the new spec** instead of waiting for it to go and creating a new one. The old object briefly runs the new spec; only when it is finally gone does Karmada create the new object.

In the reproduction, a Pod with a 60 s grace period is re-created with a new image: on the member, the terminating Pod (same UID, `deletionTimestamp` set) gets the new image, and the new Pod appears only after the grace period.

`tryCreateOrUpdateWorkload` (`pkg/controllers/execution/execution_controller.go:356-370`) calls `ObjectWatcher.Update` for any object found in the cache and does not look at its `deletionTimestamp`.

**What you expected to happen**:

The new object is created only once the old one is gone, as on a plain Kubernetes cluster (where the create is refused with `object is being deleted` until then); the terminating object is not changed.

**How to reproduce it (as minimally and precisely as possible)**:

Self-contained bundle: [km_recreate_terminating_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/km_recreate_terminating_repro) (`seed.yaml`, `pod_v2.yaml`, `policy.yaml`, `setup_karmada.sh`; our run: `sample_log.txt`).

1. Karmada v1.19.1 with two members (Kind, Pull mode):

```bash
./setup_karmada.sh
export KUBECONFIG=$HOME/.kube/karmada-repro.config
```

2. Create the Pod and propagate it:

```bash
kubectl --context karmada-apiserver apply -f seed.yaml
kubectl --context karmada-apiserver apply -f policy.yaml
kubectl --context kind-member1 -n km-repro wait --for=create pod/km-pod --timeout=120s
kubectl --context kind-member1 -n km-repro wait --for=condition=Ready pod/km-pod --timeout=180s
```

3. In a second terminal, watch the Pod on member1 (UID, image, deletion timestamp, every 2 s):

```bash
while true; do
  echo "$(date +%T)  $(kubectl --context kind-member1 -n km-repro get pod km-pod \
    -o jsonpath='uid={.metadata.uid} image={.spec.containers[0].image} deletionTimestamp={.metadata.deletionTimestamp}' 2>&1)"
  sleep 2
done
```

4. Delete the Pod and create it again with the new image:

```bash
date +%T
kubectl --context karmada-apiserver -n km-repro delete pod km-pod
kubectl --context karmada-apiserver apply -f pod_v2.yaml
```

In the watch, the old UID gets a `deletionTimestamp` and then, still terminating, `image=busybox:1.37`; about 60 s later a new UID appears with `busybox:1.37`.

```
07:20:23  uid=d26ec5fa-... image=busybox:1.36 deletionTimestamp=
07:20:25  uid=d26ec5fa-... image=busybox:1.36 deletionTimestamp=2026-12-04T13:21:25Z
07:20:27  uid=d26ec5fa-... image=busybox:1.37 deletionTimestamp=2026-12-04T13:21:25Z
  ... (same until)
07:21:28  uid=d26ec5fa-... image=busybox:1.37 deletionTimestamp=2026-12-04T13:21:25Z
07:21:30  uid=d4da3bdb-... image=busybox:1.37 deletionTimestamp=
```

5. Clean up:

```bash
kubectl --context karmada-apiserver delete -f policy.yaml -f seed.yaml --ignore-not-found --grace-period=0 --force
```

**Anything else we need to know?**:

- It mainly affects objects that are not removed at once on delete but first get a `deletionTimestamp` (graceful deletion such as Pods, or finalizers); objects that are deleted immediately are gone before the new Work arrives.
- The final state is right; the old object's last seconds are wrong. With a Pod this means the old Pod is updated in place (here, its image) during termination.
- We found this while testing multi-cluster orchestration systems by differential testing: each change is applied to Karmada and, directly, to plain Kubernetes clusters, and the member clusters are compared with them. It hit 285 of our Pod re-create testcases.

**Environment**:

- Karmada version: v1.19.1 (`karmadactl init`; members registered with `karmadactl register`, Pull mode)
- kubectl-karmada or karmadactl version: v1.19.1 (GitCommit c64ba38cf7083c99bedaeed6acbdd1a8597fded1)
- Others: Kind v0.34.0-alpha, Kubernetes v1.36.1 on the host and member clusters
