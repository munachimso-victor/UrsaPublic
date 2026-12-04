# GitHub-ready text for karmada-io/karmada (Bug Report template)

**Suggested title:**

`ServiceAccount secret entry with a null or empty name makes Karmada panic repeatedly; the ServiceAccount is never created or updated, and no failure is reported`

---

Hi Karmada Maintainers,

**What happened**:

A ServiceAccount `secrets[]` entry with a null or empty name makes Karmada panic, recover, and panic again in a loop, so a create never reaches the members and an update never lands, yet no failure is reported (an existing Work stays `Applied=True`). If such an entry is set on a member, Karmada's attempt to restore it panics the same way, and later updates from the Karmada API server stop reaching that member. Kubernetes simply stores the entry as `{}`. (Unchecked `["name"].(string)` in `prune.go:177` and `lifted/retain.go:136`.)

**What you expected to happen**:

The ServiceAccount syncs as Kubernetes stores it, or Karmada reports the failure.

**How to reproduce it (as minimally and precisely as possible)**:

Bundle: [km_sa_nameless_secret_panic_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/km_sa_nameless_secret_panic_repro) (`seed.yaml`, `sa_nameless.yaml`, `policy.yaml`, `setup_karmada.sh`, `sample_log.txt`).

1. Karmada v1.19.1 with two members (Kind, Pull mode), and a propagated ServiceAccount:

```bash
./setup_karmada.sh
export KUBECONFIG=$HOME/.kube/karmada-repro.config
kubectl --context karmada-apiserver apply -f seed.yaml -f policy.yaml
kubectl --context kind-member1 wait --for=create -n km-repro sa/km-sa --timeout=120s
```

2. **Update** with an empty entry; the member never gets it:

```bash
kubectl --context karmada-apiserver -n km-repro patch sa km-sa --type=merge \
  -p '{"metadata":{"labels":{"step":"update"}},"secrets":[{"name":"secret-a"},{"name":"secret-b"},{}]}'
sleep 60
kubectl --context kind-member1 -n km-repro get sa km-sa -o jsonpath='{.metadata.labels.step} {.secrets}{"\n"}'
```

```
 [{"name":"secret-a"}]
```

3. **Create** with an empty entry; the members never get it:

```bash
kubectl --context karmada-apiserver -n km-repro delete sa km-sa
kubectl --context karmada-apiserver apply -f sa_nameless.yaml
sleep 60
kubectl --context kind-member1 -n km-repro get sa km-sa
```

```
Error from server (NotFound): serviceaccounts "km-sa" not found
```

4. **Edit on a member**: from a fresh propagated ServiceAccount, set an entry's name to null on member1, then update on the Karmada API server; member1 never gets the update, member2 does:

```bash
kubectl --context karmada-apiserver delete -f policy.yaml -f seed.yaml
kubectl --context karmada-apiserver apply -f seed.yaml -f policy.yaml
kubectl --context kind-member1 wait --for=create -n km-repro sa/km-sa --timeout=120s
kubectl --context kind-member1 -n km-repro patch sa km-sa --type=merge -p '{"secrets":[{"name":"secret-a"},{"name":null}]}'
sleep 60
kubectl --context karmada-apiserver -n km-repro label sa km-sa step=hub-update
sleep 60
kubectl --context kind-member1 -n km-repro get sa km-sa -o jsonpath='member1: {.metadata.labels.step} {.secrets}{"\n"}'
kubectl --context kind-member2 -n km-repro get sa km-sa -o jsonpath='member2: {.metadata.labels.step} {.secrets}{"\n"}'
```

```
member1:  [{"name":"secret-a"},{}]
member2: hub-update [{"name":"secret-a"}]
```

5. In all cases the Works still say `Applied=True`. The panics: karmada-controller-manager for 2 and 3; for 4, karmada-agent on member1 crashes at the edit (its previous log) and then, after restarting, panics on every attempt to restore the ServiceAccount (30 times in 2 minutes in our run):

```bash
kubectl --context karmada-apiserver get work -A -o jsonpath='{range .items[?(@.spec.workload.manifests[0].kind=="ServiceAccount")]}{.metadata.namespace} {range .status.conditions[*]}{.type}={.status} {end}{"\n"}{end}'
kubectl --context kind-karmada-host -n karmada-system logs deploy/karmada-controller-manager | grep -m1 -A14 'Observed a panic' | grep -E 'Observed a panic|prune\.go|retain\.go|controllers/'
kubectl --context kind-member1 -n karmada-system logs deploy/karmada-agent --previous | grep -m1 -A14 'Observed a panic' | grep -E 'Observed a panic|prune\.go|retain\.go|controllers/'
kubectl --context kind-member1 -n karmada-system logs deploy/karmada-agent | grep -m1 -A14 'Observed a panic' | grep -E 'Observed a panic|prune\.go|retain\.go|controllers/'
```

```
karmada-es-member1 Dispatching=True Applied=True
karmada-es-member2 Dispatching=True Applied=True

E1204 13:17:20.291007       1 runtime.go:144] "Observed a panic" panic="interface conversion: interface {} is nil, not string" ...
		/home/runner/work/karmada/karmada/pkg/resourceinterpreter/default/native/prune/prune.go:177 +0x33e
		/home/runner/work/karmada/karmada/pkg/resourceinterpreter/default/native/prune/prune.go:84 +0x8a4
	github.com/karmada-io/karmada/pkg/controllers/ctrlutil.CreateOrUpdateWork(...)
		/home/runner/work/karmada/karmada/pkg/controllers/ctrlutil/work.go:52 +0x1be
	github.com/karmada-io/karmada/pkg/controllers/binding.ensureWork(...)

E1204 18:32:20.724651       1 runtime.go:144] "Observed a panic" panic="interface conversion: interface {} is nil, not string" ...
		/home/runner/work/karmada/karmada/pkg/resourceinterpreter/default/native/prune/prune.go:177 +0x33e
		/home/runner/work/karmada/karmada/pkg/resourceinterpreter/default/native/prune/prune.go:84 +0x8a4
	github.com/karmada-io/karmada/pkg/controllers/execution.(*Controller).onUpdate(...)

E1204 18:32:40.839061       1 runtime.go:144] "Observed a panic" panic="interface conversion: interface {} is nil, not string" ...
		/home/runner/work/karmada/karmada/pkg/util/lifted/retain.go:136 +0x69b
		/home/runner/work/karmada/karmada/pkg/util/lifted/retain.go:104 +0x86
```

6. Clean up: `kubectl --context karmada-apiserver delete -f policy.yaml -f seed.yaml`

**Anything else we need to know?**:

Found by differential testing against plain Kubernetes (Karmada v1.19.1, Pull mode). `imagePullSecrets[]` behaves the same.

**Environment**:
- Karmada version: v1.19.1 (`karmadactl init`, members via `karmadactl register`, Pull mode)
- karmadactl version: v1.19.1 (GitCommit c64ba38cf7083c99bedaeed6acbdd1a8597fded1)
- Others: Kind v0.34.0-alpha, Kubernetes v1.36.1
