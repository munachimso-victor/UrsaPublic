# GitHub-ready text for karmada-io/karmada (Bug Report template)

**Suggested title:**

`PVC without storageClassName can never be updated after propagation: the member's default class is not retained ("spec is immutable")`

---

Hi Karmada Maintainers,

**What happened**:

A PVC created without `storageClassName` propagates fine, and each member fills in its default class (`standard`). But the next time Karmada updates that PVC, for a change on the Karmada API server (even just a label) or to revert a change made on the member, it sends `storageClassName: null`, the member refuses it (`spec is immutable after creation`), and the Work stays `Applied=False` for good: no later update lands and member drift is never reverted. Kubernetes applies the same label change without trouble. (`retainPersistentVolumeClaimFields`, `native/retain.go:92`, keeps the member's `volumeName` but not its `storageClassName`.)

**What you expected to happen**:

The member's defaulted `storageClassName` is kept on update, like `volumeName`, so updates reach the members.

**How to reproduce it (as minimally and precisely as possible)**:

Bundle: [km_pvc_default_storageclass_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/km_pvc_default_storageclass_repro) (`seed.yaml`, `policy.yaml`, `setup_karmada.sh`, `sample_log.txt`).

1. Karmada v1.19.1 with two members (Kind, Pull mode), and the PVC propagated; the member has filled in `standard`, and the Works are `Applied=True`:

```bash
./setup_karmada.sh
export KUBECONFIG=$HOME/.kube/karmada-repro.config
kubectl --context karmada-apiserver apply -f seed.yaml -f policy.yaml
kubectl --context kind-member1 wait --for=create -n km-repro pvc/km-pvc --timeout=120s
kubectl --context kind-member1 -n km-repro get pvc km-pvc -o jsonpath='member1: storageClassName={.spec.storageClassName}{"\n"}'
```

```
member1: storageClassName=standard
```

2. **Update on the Karmada API server**: add a label; it never reaches the members, and both Works turn `Applied=False`:

```bash
kubectl --context karmada-apiserver -n km-repro label pvc km-pvc step=update
sleep 30
kubectl --context kind-member1 -n km-repro get pvc km-pvc -o jsonpath='member1: step={.metadata.labels.step}{"\n"}'
kubectl --context karmada-apiserver get work -A -o jsonpath='{range .items[?(@.spec.workload.manifests[0].kind=="PersistentVolumeClaim")]}{.metadata.namespace} {range .status.conditions[*]}{.type}={.status} {.message} {end}{"\n"}{end}'
```

```
member1: step=
karmada-es-member1 Dispatching=True Work is being dispatched to member clusters. Applied=False Failed to apply all manifests (0/1): PersistentVolumeClaim "km-pvc" is invalid: spec: Forbidden: spec is immutable after creation except resources.requests and volumeAttributesClassName for bound claims
  ...
- "StorageClassName": "standard",
+ "StorageClassName": null,
  ...
karmada-es-member2 (the same)
```

3. **Change on a member**: from a fresh propagated PVC (repeat step 1 after the clean-up), add a label on member1; Karmada's revert is refused the same way, the label stays, and member1's Work turns `Applied=False`:

```bash
kubectl --context kind-member1 -n km-repro label pvc km-pvc edited=on-member1
sleep 60
kubectl --context kind-member1 -n km-repro get pvc km-pvc -o jsonpath='member1: edited={.metadata.labels.edited}{"\n"}'
kubectl --context karmada-apiserver get work -A -o jsonpath='{range .items[?(@.spec.workload.manifests[0].kind=="PersistentVolumeClaim")]}{.metadata.namespace} {range .status.conditions[*]}{.type}={.status} {end}{"\n"}{end}'
```

```
member1: edited=on-member1
karmada-es-member1 Dispatching=True Applied=False
karmada-es-member2 Dispatching=True Applied=True
```

4. Clean up: `kubectl --context karmada-apiserver delete -f policy.yaml -f seed.yaml`

**Anything else we need to know?**:

Found by differential testing against plain Kubernetes (Karmada v1.19.1, Pull mode).

**Environment**:
- Karmada version: v1.19.1 (`karmadactl init`, members via `karmadactl register`, Pull mode)
- karmadactl version: v1.19.1 (GitCommit c64ba38cf7083c99bedaeed6acbdd1a8597fded1)
- Others: Kind v0.34.0-alpha, Kubernetes v1.36.1
