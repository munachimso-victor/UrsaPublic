# GitHub-ready text for karmada-io/karmada (Bug Report template)

**Suggested title:**

`Deleting a PVC on the Karmada API server never completes when its manifest carries kubernetes.io/pvc-protection`

---

Hi Karmada Maintainers,

**What happened**:

A PersistentVolumeClaim whose manifest lists the finalizer `kubernetes.io/pvc-protection` can never be deleted on the Karmada API server: the delete hangs, the PVC stays there with a `deletionTimestamp`, and the members keep their copies.

Karmada starts its API server with `--disable-admission-plugins=StorageObjectInUseProtection` (`pkg/karmadactl/cmdinit/kubernetes/command.go:77`, `artifacts/deploy/karmada-apiserver.yaml:45`), so it does not add this finalizer itself. But it accepts the finalizer when the user's manifest carries it, and its kube-controller-manager does not run the `pvc-protection` controller that removes it (`command.go:133`, `artifacts/deploy/kube-controller-manager.yaml:51`). Nothing ever removes it.

This is a common manifest: the Grafana Helm chart puts `kubernetes.io/pvc-protection` in its PVC by default ([`persistence.finalizers` in values.yaml](https://github.com/grafana-community/helm-charts/blob/main/charts/grafana/values.yaml#L568-L569)). On a plain cluster this finalizer is harmless, since the cluster adds the same finalizer to every PVC and removes it once no Pod uses the claim.

**What you expected to happen**:

The delete completes, as on a plain cluster, and the PVC is removed from the members. For example, the Karmada API server could drop the `kubernetes.io/*-protection` finalizers it does not handle, or its kube-controller-manager could run `pvc-protection` (no Pod ever uses a PVC on the Karmada API server, so it would just remove the finalizer).

**How to reproduce it (as minimally and precisely as possible)**:

Bundle: [km_pvc_protection_hub_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/km_pvc_protection_hub_repro) (`seed.yaml`, `policy.yaml`, `setup_karmada.sh`, `run.sh`, `sample_log.txt`).

```bash
./setup_karmada.sh                                   # Karmada v1.19.1, two Kind members, Pull mode
export KUBECONFIG=$HOME/.kube/karmada-repro.config
kubectl --context karmada-apiserver apply -f seed.yaml -f policy.yaml   # km-pvc (with the finalizer), km-pvc-control (without)
kubectl --context karmada-apiserver -n km-repro delete pvc km-pvc km-pvc-control --timeout=60s
for c in karmada-apiserver kind-member1 kind-member2; do
  echo "== $c"
  kubectl --context $c -n km-repro get pvc -o custom-columns=NAME:.metadata.name,DELETING:.metadata.deletionTimestamp,FINALIZERS:.metadata.finalizers
done
```

```
error: timed out waiting for the condition on persistentvolumeclaims/km-pvc
== karmada-apiserver
NAME     DELETING               FINALIZERS
km-pvc   2026-12-05T02:01:52Z   [kubernetes.io/pvc-protection]
== kind-member1
NAME     DELETING   FINALIZERS
km-pvc   <none>     [kubernetes.io/pvc-protection]
== kind-member2
NAME     DELETING   FINALIZERS
km-pvc   <none>     [kubernetes.io/pvc-protection]
```

The control PVC is deleted everywhere. Clean up: `kubectl --context karmada-apiserver -n km-repro patch pvc km-pvc --type=merge -p '{"metadata":{"finalizers":null}}'` (the members' copies then go too), then `kubectl --context karmada-apiserver delete -f policy.yaml -f seed.yaml`.

**Anything else we need to know?**:

Found by differential testing against plain Kubernetes (Karmada v1.19.1, Pull mode).

**Environment**:
- Karmada version: v1.19.1 (`karmadactl init`, members via `karmadactl register`, Pull mode)
- karmadactl version: v1.19.1 (GitCommit c64ba38cf7083c99bedaeed6acbdd1a8597fded1)
- Others: Kind v0.34.0-alpha, Kubernetes v1.36.1
