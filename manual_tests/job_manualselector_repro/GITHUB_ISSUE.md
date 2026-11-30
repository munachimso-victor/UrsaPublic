# GitHub-ready text for kubestellar/kubestellar

**Suggested title:**

`[Bug]: A Job with manualSelector: true is never created on the edges (its spec.selector is stripped)`

Related but distinct from:
- https://github.com/kubestellar/kubestellar/issues/3960 (the same Job filter; there the Job is created and only its re-apply is refused)
- https://github.com/kubestellar/kubestellar/issues/1936 (the discussion that introduced the Job filtering)

### Describe the bug

Hi KubeStellar Maintainers,

Good Evening!

We noticed a behaviour we believe to be a bug, concerning Jobs that set `manualSelector: true`.

When a Job is created, Kubernetes generates its `spec.selector` (and the matching Pod labels) from the Job's own UID, so these labels are specific to the cluster the Job was created on. Since KubeStellar sends Jobs from the WDS to the edges, it strips the selector before delivery, and rightly so: each edge then generates its own. However, KubeStellar does this under all conditions, and it breaks a special kind of Job.

If a user has specific constraints on a Job's selector, Kubernetes lets them bring their own selector and mark the Job `manualSelector: true`. In that mode the selector is required: Kubernetes rejects a Job with `manualSelector: true` and no selector ("spec.selector: Required value").

KubeStellar is not aware of this variant of Jobs and assumes every selector was generated, so it wipes the user's selector too and sends the Job to the edges without one. The edges reject it, and the Job never runs anywhere. The ManifestWork reports `Applied=False` with the refusal message, but nothing on the WDS object indicates that the Job does not exist on the edges. KubeStellar turned a valid Job into an invalid one.

### Details

**The mechanism.** Before a Job is wrapped into a ManifestWork, the transport's Job filter removes `spec.selector` unconditionally ([`cleanJob`, job.go L42-L45 at v0.29.0](https://github.com/kubestellar/kubestellar/blob/v0.29.0/pkg/transport/generic/filtering/job.go#L42-L45)):

```go
_, foundSelector, _ := unstructured.NestedFieldNoCopy(objectU, "spec", "selector")
if foundSelector {
	unstructured.RemoveNestedField(objectU, "spec", "selector")
	changed = true
}
```

**We believe the issue is that KubeStellar wipes the selector unconditionally, instead of only when `manualSelector` is not `true`.** For a default Job, the selector on the WDS is the one the WDS generated (`batch.kubernetes.io/controller-uid: <WDS uid>`), which would be wrong on an edge, where the Job gets a different UID; removing it lets each edge generate its own (#1936). With `manualSelector: true` the selector was not generated: it is part of what the user declared, the Pod template labels are written to match it, and Kubernetes requires it.

**A path to a fix.** Keep `spec.selector` when `spec.manualSelector` is `true` (only a generated selector, i.e. one using the `controller-uid` keys that `badJobKey` already recognises, needs to go). The same distinction would also help #3960, where the stripped selector makes every re-apply of an existing Job fail.

### Steps To Reproduce

Self-contained bundle (same layout as the previous issues):

`manual_tests/job_manualselector_repro/`

Test folder: [job_manualselector_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/job_manualselector_repro)

Sample Log: [job_manualselector_repro Sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/job_manualselector_repro/sample_log.txt)

Full copy/paste steps: `REPRO.txt` in that folder.

**Repro shape:** Phase A is the control: a Job with `manualSelector: true` and a default Job are created on a plain Kind cluster, and both run. Phase B creates the same two Jobs on the WDS and downsyncs them to two edges: only the default Job appears.

#### Step 1 — Host prereqs

```bash
cd /path/to/manual_tests/job_manualselector_repro
chmod +x install_requirements.sh
./install_requirements.sh
```

#### Step 2 — KubeStellar cluster setup and a plain cluster

```bash
export KUBECONFIG=~/.kube/kubeflex
./setup_kubestellar.sh

kubectl --context edge-1 apply -f fix-klusterlet-rbac.yaml
kubectl --context edge-2 apply -f fix-klusterlet-rbac.yaml
kubectl --context edge-3 apply -f fix-klusterlet-rbac.yaml

# the plain cluster for the control, not managed by KubeStellar
kind create cluster --name control --kubeconfig ~/.kube/kubeflex
kubectl config rename-context kind-control control

# check: edge-1, edge-2, edge-3 accepted, joined and available
kubectl --context its1 get managedclusters -L name
```

#### Step 3 — Phase A: the control on a plain cluster (no KubeStellar)

```bash
kubectl --context control apply -f job_seed.yaml
sleep 20
kubectl --context control -n job-msel get jobs \
  -o custom-columns='NAME:.metadata.name,MANUAL:.spec.manualSelector,SELECTOR:.spec.selector.matchLabels,COMPLETIONS:.status.succeeded'
kubectl --context control delete namespace job-msel
```

Both Jobs are created and complete; `job-manual-selector` keeps the user's selector:

```
NAME                  MANUAL   SELECTOR                                                                       COMPLETIONS
job-default           false    map[batch.kubernetes.io/controller-uid:794fe15b-9b3d-4280-a868-97d9eed98cef]   1
job-manual-selector   true     map[job:job-manual-selector]                                                   1
```

#### Step 4 — Phase B: the same Jobs through KubeStellar (the bug)

**4.1 The edges: the manualSelector Job is missing.**

```bash
kubectl --context wds1 apply -f job_seed.yaml
kubectl --context wds1 apply -f job_policy.yaml
sleep 60
for E in edge-1 edge-2; do
  echo "== $E"
  kubectl --context $E -n job-msel get jobs \
    -o custom-columns='NAME:.metadata.name,MANUAL:.spec.manualSelector,SELECTOR:.spec.selector.matchLabels,COMPLETIONS:.status.succeeded'
done
```

```
== edge-1
NAME          MANUAL   SELECTOR                                                                       COMPLETIONS
job-default   false    map[batch.kubernetes.io/controller-uid:6eb1b59f-1ff2-49a5-8694-063165976259]   1
== edge-2
NAME          MANUAL   SELECTOR                                                                       COMPLETIONS
job-default   false    map[batch.kubernetes.io/controller-uid:66bd29d3-1611-45bc-8f1d-5b1cb5fa5c48]   1
```

**4.2 What the hub sends: the selector is gone.**

```bash
kubectl --context its1 -n edge-1 get manifestwork \
  -o jsonpath='{range .items[*].spec.workload.manifests[?(@.kind=="Job")]}{.metadata.name}  manualSelector={.spec.manualSelector}  selector={.spec.selector}{"\n"}{end}'
```

```
job-manual-selector  manualSelector=true  selector=
job-default  manualSelector=false  selector=
```

**4.3 What the hub reports: the edge refuses it.**

```bash
kubectl --context its1 -n edge-1 get manifestwork \
  -o jsonpath='{range .items[*].status.resourceStatus.manifests[?(@.resourceMeta.kind=="Job")]}{.resourceMeta.name}  {range .conditions[?(@.type=="Applied")]}Applied={.status}  {.message}{end}{"\n"}{end}'
```

```
job-manual-selector  Applied=False  Failed to apply manifest: Job.batch "job-manual-selector" is invalid: [spec.selector: Required value, spec.template.metadata.labels: Invalid value: {"job":"job-manual-selector"}: `selector` does not match template `labels`]
```

**Bug:** on both edges only `job-default` exists. The ManifestWork carries `job-manual-selector` with `manualSelector=true` and no selector, the edge refuses it, and it never recovers: the Job never runs on any edge. (`job-default` also shows `Applied=False`; that is #3960: it was created and ran, and only its re-apply is refused.)

### Expected Behavior

The Job is created on every edge exactly as declared on the WDS, with the user's `spec.selector`, as it is on a plain cluster (Phase A). If a Job cannot be delivered, that should be visible on the WDS side, not only in the ManifestWork status on the ITS.

### Additional Context

We discovered this bug during our research on testing multi-cluster orchestration systems through differential testing.
