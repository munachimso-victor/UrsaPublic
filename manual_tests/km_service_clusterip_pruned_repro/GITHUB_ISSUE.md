# GitHub-ready text for karmada-io/karmada (Bug Report template)

**Suggested title:**

`A Service's user-set spec.clusterIP never reaches the members: it is always stripped, silently`

---

Hi Karmada Maintainers,

**What happened**:

A Service created with a fixed `spec.clusterIP` is propagated without it: each member allocates its own IP, and the Work still reports `Applied=True`, so the user is never told. An OverridePolicy cannot set it either. `removeServiceIrrelevantField` (`pkg/resourceinterpreter/default/native/prune/prune.go:187`) drops `clusterIP`/`clusterIPs` from every non-headless Service, and it runs after OverridePolicy (`pkg/controllers/ctrlutil/work.go:52`, `pkg/webhook/work/mutating.go:71`).

Dropping the IP that the Karmada API server allocated makes sense: it means nothing on a member. But an IP the user wrote is part of the Service: for example the cluster DNS Service, whose IP is fixed in every kubelet's `--cluster-dns`, or identical edge clusters with the Service IP built into their configuration.

**What you expected to happen**:

If the user set `clusterIP`, keep it (as plain Kubernetes does, or fail visibly if the member refuses it); if the Karmada API server generated it, drop it as today. The two can be told apart: a user-set `clusterIP` is owned by the user's field manager in `managedFields`, an allocated one has no owner.

**How to reproduce it (as minimally and precisely as possible)**:

Bundle: [km_service_clusterip_pruned_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/km_service_clusterip_pruned_repro) (`seed.yaml`, `policy.yaml`, `setup_karmada.sh`, `sample_log.txt`).

```bash
./setup_karmada.sh                                   # Karmada v1.19.1, two Kind members, Pull mode
export KUBECONFIG=$HOME/.kube/karmada-repro.config
kubectl --context karmada-apiserver apply -f seed.yaml -f policy.yaml   # Service with clusterIP: 10.96.100.100
kubectl --context kind-member1 wait --for=create -n km-repro svc/km-svc --timeout=120s
for c in karmada-apiserver kind-member1 kind-member2; do
  echo "$c: $(kubectl --context $c -n km-repro get svc km-svc -o jsonpath='{.spec.clusterIP}')"
done
```

```
karmada-apiserver: 10.96.100.100
kind-member1: 10.96.166.219
kind-member2: 10.96.39.187
```

Both Works are `Applied=True`. Clean up: `kubectl --context karmada-apiserver delete -f policy.yaml -f seed.yaml`

**Anything else we need to know?**:

Found by differential testing against plain Kubernetes (Karmada v1.19.1, Pull mode).

**Environment**:
- Karmada version: v1.19.1 (`karmadactl init`, members via `karmadactl register`, Pull mode)
- karmadactl version: v1.19.1 (GitCommit c64ba38cf7083c99bedaeed6acbdd1a8597fded1)
- Others: Kind v0.34.0-alpha, Kubernetes v1.36.1
