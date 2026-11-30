# GitHub-ready text for kubestellar/kubestellar

`[Bug]: Recreating a broken StatefulSet on the WDS does not fix it on the edges (sub-issue of #4062)`

Sub-issue of: #4062 (a recreate on the WDS is delivered to the edges as an in-place update)

### Describe the bug

Hi KubeStellar Maintainers,

Good Evening!

This is a sub-issue of #4062, where a recreate on the WDS (delete, then create) often reaches the edges as an in-place update. Here we show two examples where a true recreate is needed to fix a failing StatefulSet, but KubeStellar only delivers an in-place update.

Kubernetes documents that a StatefulSet whose Pods are broken cannot always be fixed by updating it. Two common cases:

1. **Crash-looping Pods.** After a bad rollout, reverting the template does not replace the broken Pods: the StatefulSet controller waits for them to become Ready, which they never do ([forced rollback](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#forced-rollback)).
2. **Unready Pods block a scale-down.** With the default `OrderedReady` policy, the controller does not remove a Pod while its predecessors are not Running and Ready ([deployment and scaling guarantees](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#deployment-and-scaling-guarantees)), so lowering `replicas` has no effect.

On a single cluster, the usual way out is to delete the stuck Pods by hand, so that the controller creates them again (the Kubernetes documentation says the same for the forced rollback). With KubeStellar this is not practical: the Pods are not objects the user deployed through the WDS, they are created by the StatefulSet controller on each edge, and the user is managing a fleet of edges, not one cluster. The way out from the WDS is to recreate the StatefulSet: delete it and create the fixed version, which works on a plain cluster.

Through KubeStellar, however, the recreate reached every edge as an update, so the edges stayed broken, while the ManifestWork reported `Applied=True` and `Available=True`.

The point of this sub-issue is not the StatefulSet behaviour itself, which could be addressed on its own. It is to show that delivering exactly what the user asked for (a recreate as a recreate) is not a cosmetic correctness fix: it closes off a whole class of bugs and failure modes like these.

### Details

**Case 1: a crash-looping StatefulSet.** A StatefulSet whose container exits at once (`exit 1`) is fixed by changing the command to `sleep 3600`; nothing else differs.

| | update to the fixed version | recreate as the fixed version |
|---|---|---|
| plain cluster | still broken: `generation` 2 and a new update revision, but the current revision stays the old one and both Pods keep crash-looping | fixed: new UID, `generation` 1, both Pods Running on the new revision |
| KubeStellar (3 edges) | same as the plain cluster | **still broken on every edge**: the old UID, `generation` 2, the old current revision, Pods still crash-looping |

On every edge the StatefulSet was created before the new WDS object, has `generation` 2, and shows a work-agent `Update` after its creation: the fixed spec was written into the old object, which leaves it in the state of the update, not of the recreate.

**Case 2: scaling an unready StatefulSet to 0.** A StatefulSet with 3 Pods that are Running but not Ready is scaled to 0.

| | update `replicas` 3 → 0 | recreate with `replicas: 0` |
|---|---|---|
| plain cluster | blocked: `spec.replicas=0`, still 3 Pods | done: new UID, no Pods left |
| KubeStellar (3 edges) | same as the plain cluster | **blocked on every edge**: the old UID, `spec.replicas=0`, still 3 Pods, none Ready |

In both cases the user did the right thing on the WDS, and the edges got the one operation that the StatefulSet controller cannot act on.

### Steps To Reproduce

Self-contained bundle (same layout as the previous issues):

`manual_tests/recreate_broken_sts_repro/`

Test folder: [recreate_broken_sts_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/recreate_broken_sts_repro)

Sample Log: [recreate_broken_sts_repro Sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/recreate_broken_sts_repro/sample_log.txt)

Full copy/paste steps: `REPRO.txt` in that folder.

**Repro shape:** Phase A is the control on a plain Kind cluster: an update leaves the crash-looping StatefulSet broken, a recreate fixes it. Phase B does the same recreate on the WDS, delivered to three edges. Phase C does the same for a scale-down of an unready StatefulSet. This bundle names the hub `kubeflex-w1` (port 9444) and the edges `edge-w1-1/2/3`, as in the sample log.

#### Step 1 — Host prereqs

```bash
cd /path/to/manual_tests/recreate_broken_sts_repro
chmod +x install_requirements.sh
./install_requirements.sh
```

#### Step 2 — KubeStellar cluster setup and a plain cluster

```bash
export KUBECONFIG=~/.kube/kubeflex-w1
chmod +x setup_kubestellar.sh
./setup_kubestellar.sh --name edge-w1 --host-name kubeflex-w1 --port 9444 --kubeconfig ~/.kube/kubeflex-w1

kubectl --context edge-w1-1 apply -f fix-klusterlet-rbac.yaml
kubectl --context edge-w1-2 apply -f fix-klusterlet-rbac.yaml
kubectl --context edge-w1-3 apply -f fix-klusterlet-rbac.yaml

# the plain cluster for the control, not managed by KubeStellar
kind create cluster --name control-w1 --kubeconfig ~/.kube/kubeflex-w1
kubectl config rename-context kind-control-w1 control

# check: edge-w1-1/2/3 accepted, joined and available
kubectl --context its1 get managedclusters -L name
```

#### Step 3 — Phase A: the control on a plain cluster (no KubeStellar)

**3.1 The broken StatefulSet.**

```bash
kubectl --context control create namespace recreate
kubectl --context control -n recreate apply -f old.yaml
sleep 30
kubectl --context control -n recreate get sts broken-sts \
  -o jsonpath='uid={.metadata.uid} generation={.metadata.generation} current={.status.currentRevision} update={.status.updateRevision}{"\n"}'
kubectl --context control -n recreate get pods -L controller-revision-hash
```

The Pods crash-loop.

**3.2 Update it to the fixed version: still broken.**

```bash
kubectl --context control -n recreate apply -f new.yaml
sleep 60
kubectl --context control -n recreate get sts broken-sts \
  -o jsonpath='uid={.metadata.uid} generation={.metadata.generation} current={.status.currentRevision} update={.status.updateRevision}{"\n"}'
kubectl --context control -n recreate get pods -L controller-revision-hash
```

```
uid=225bb62e-f94b-4a98-8b61-43c20decda97 generation=2 current=broken-sts-6f88d8c89c update=broken-sts-6977cf6796
broken-sts-0   0/1     Error    4 (84s ago)   2m1s   broken-sts-6f88d8c89c
broken-sts-1   0/1     Error    4 (83s ago)   2m     broken-sts-6f88d8c89c
```

The new revision exists, but the current revision stays the old one and both Pods keep crash-looping on it.

**3.3 Recreate it as the fixed version: fixed.**

```bash
kubectl --context control -n recreate delete -f new.yaml --cascade=foreground --wait=true
kubectl --context control -n recreate apply -f new.yaml
# Same recreate in one command: kubectl --context control -n recreate replace --force -f new.yaml
sleep 30
kubectl --context control -n recreate get sts broken-sts \
  -o jsonpath='uid={.metadata.uid} generation={.metadata.generation} current={.status.currentRevision} update={.status.updateRevision}{"\n"}'
kubectl --context control -n recreate get pods -L controller-revision-hash
```

```
uid=ff74ad96-be91-420a-8d27-821e2beda932 generation=1 current=broken-sts-6977cf6796 update=broken-sts-6977cf6796
broken-sts-0   1/1     Running   0          30s   broken-sts-6977cf6796
broken-sts-1   1/1     Running   0          29s   broken-sts-6977cf6796
```

A new UID, `generation` 1, both Pods Running on the new revision.

```bash
kubectl --context control -n recreate delete -f new.yaml
```

#### Step 4 — Phase B: the same recreate through KubeStellar (the bug)

**4.1 The broken StatefulSet, delivered to the three edges.**

```bash
kubectl --context wds1 create namespace recreate
kubectl --context wds1 apply -f policy.yaml
kubectl --context wds1 -n recreate apply -f old.yaml
sleep 40
for E in edge-w1-1 edge-w1-2 edge-w1-3; do
  echo "== $E"
  kubectl --context $E -n recreate get sts broken-sts \
    -o jsonpath='uid={.metadata.uid} generation={.metadata.generation} current={.status.currentRevision} update={.status.updateRevision}{"\n"}'
  kubectl --context $E -n recreate get pods -L controller-revision-hash
done
```

Every edge crash-loops, as in 3.1.

**4.2 Recreate it as the fixed version on the WDS, as in 3.3.**

```bash
kubectl --context wds1 -n recreate get sts broken-sts -o jsonpath='WDS uid before: {.metadata.uid}{"\n"}'
kubectl --context wds1 -n recreate delete -f old.yaml --cascade=foreground --wait=true
kubectl --context wds1 -n recreate apply -f new.yaml
# Same recreate in one command: kubectl --context wds1 -n recreate replace --force -f new.yaml
# (both methods lead to the same race on the edges, see https://github.com/kubestellar/kubestellar/issues/4062)
kubectl --context wds1 -n recreate get sts broken-sts -o jsonpath='WDS uid after:  {.metadata.uid}{"\n"}'
sleep 60
```

```
WDS uid before: 64b55ae8-08bb-4cf4-b111-73c8f079af04
WDS uid after:  d0245f56-3961-4848-8386-c0e9f8bb3b39
```

**4.3 The edges: still broken (the bug).**

```bash
for E in edge-w1-1 edge-w1-2 edge-w1-3; do
  echo "== $E"
  kubectl --context $E -n recreate get sts broken-sts \
    -o jsonpath='uid={.metadata.uid} generation={.metadata.generation} current={.status.currentRevision} update={.status.updateRevision}{"\n"}'
  kubectl --context $E -n recreate get pods -L controller-revision-hash
done
```

```
== edge-w1-1
uid=0b51c5d3-e82c-4ec6-942e-4a8d96949fd3 generation=2 current=broken-sts-6f88d8c89c update=broken-sts-6977cf6796
broken-sts-0   0/1     Error    5 (87s ago)     3m4s   broken-sts-6f88d8c89c
broken-sts-1   0/1     Error    4 (2m25s ago)   3m3s   broken-sts-6f88d8c89c
```

The WDS has a new StatefulSet, but every edge keeps its old one (now `generation` 2) and is in the state of 3.2, not 3.3: the current revision is the old one and the Pods still crash-loop. Running 4.3 again minutes later shows the same.

**4.4 What the hub reports: success.**

```bash
kubectl --context its1 -n edge-w1-1 get manifestwork \
  -o custom-columns='NAME:.metadata.name,APPLIED:.status.conditions[?(@.type=="Applied")].status,AVAILABLE:.status.conditions[?(@.type=="Available")].status'
```

```
NAME                                                                             APPLIED   AVAILABLE
9704b383-ef03-45fa-aaa0-449ff878f87d-wds1-d0245f56-3961-4848-8386-c0e9f8bb3b39   True      True
```

**4.5 The edge StatefulSets are older than the WDS object they belong to.**

```bash
kubectl --context wds1 -n recreate get sts broken-sts \
  -o jsonpath='WDS        uid={.metadata.uid} created={.metadata.creationTimestamp} generation={.metadata.generation}{"\n"}'
for E in edge-w1-1 edge-w1-2 edge-w1-3; do
  kubectl --context $E -n recreate get sts broken-sts \
    -o jsonpath="$E  uid={.metadata.uid} created={.metadata.creationTimestamp} generation={.metadata.generation}  writes:{range .metadata.managedFields[*]} {.manager}/{.operation}@{.time}{end}{'\n'}"
done
```

```
WDS        uid=d0245f56-3961-4848-8386-c0e9f8bb3b39 created=2026-11-25T18:53:43Z generation=1
edge-w1-1  uid=0b51c5d3-e82c-4ec6-942e-4a8d96949fd3 created=2026-11-25T18:52:32Z generation=2  writes: work-agent/Update@2026-11-25T18:53:45Z kube-controller-manager/Update@2026-11-25T18:55:39Z
edge-w1-2  uid=040b6f17-b301-4709-b097-5b783658483d created=2026-11-25T18:52:32Z generation=2  writes: work-agent/Update@2026-11-25T18:53:45Z kube-controller-manager/Update@2026-11-25T18:55:28Z
edge-w1-3  uid=59933757-4d98-4436-bca6-b317c31a7f08 created=2026-11-25T18:52:33Z generation=2  writes: work-agent/Update@2026-11-25T18:53:46Z kube-controller-manager/Update@2026-11-25T18:55:35Z
```

Each edge StatefulSet was created before the new WDS object, and the work agent wrote the new spec into it afterwards. (Since this is a race, an edge can occasionally get a real recreate; that edge is then fixed, as in 3.3. With three edges, every edge came out in place for us.)

#### Step 5 — Phase C: scaling an unready StatefulSet to 0

`scale_old.yaml` has 3 replicas and a readiness probe on `/tmp/ok`; removing that file makes a Pod unready. `scale_new.yaml` is the same StatefulSet with `replicas: 0`.

**5.1 Control: 3 Pods, made unready.**

```bash
kubectl --context control -n recreate apply -f scale_old.yaml
sleep 30
for P in 0 1 2; do kubectl --context control -n recreate exec unready-sts-$P -- rm /tmp/ok; done
sleep 10
kubectl --context control -n recreate get sts unready-sts \
  -o jsonpath='uid={.metadata.uid} spec.replicas={.spec.replicas} replicas={.status.replicas} ready={.status.readyReplicas}{"\n"}'
kubectl --context control -n recreate get pods -l app=unready-sts
```

3 Pods Running, none Ready.

**5.2 Control: update `replicas` 3 → 0: blocked.**

```bash
kubectl --context control -n recreate apply -f scale_new.yaml
sleep 60
kubectl --context control -n recreate get sts unready-sts \
  -o jsonpath='uid={.metadata.uid} spec.replicas={.spec.replicas} replicas={.status.replicas} ready={.status.readyReplicas}{"\n"}'
kubectl --context control -n recreate get pods -l app=unready-sts
```

```
uid=04708c06-dace-44a8-9563-5c9df1804a77 spec.replicas=0 replicas=3 ready=
unready-sts-0   0/1     Running   0          2m48s
unready-sts-1   0/1     Running   0          2m48s
unready-sts-2   0/1     Running   0          2m47s
```

**5.3 Control: recreate with `replicas: 0`: done.**

```bash
kubectl --context control -n recreate delete -f scale_new.yaml --cascade=foreground --wait=true
kubectl --context control -n recreate apply -f scale_new.yaml
# Same recreate in one command: kubectl --context control -n recreate replace --force -f scale_new.yaml
sleep 40
kubectl --context control -n recreate get sts unready-sts \
  -o jsonpath='uid={.metadata.uid} spec.replicas={.spec.replicas} replicas={.status.replicas} ready={.status.readyReplicas}{"\n"}'
kubectl --context control -n recreate get pods -l app=unready-sts
kubectl --context control -n recreate delete -f scale_new.yaml
```

```
uid=986e5be4-e65d-4afe-9488-30a31285048c spec.replicas=0 replicas=0 ready=
```

A new UID and no Pods left.

**5.4 KubeStellar: 3 Pods on each edge, made unready.**

```bash
kubectl --context wds1 apply -f policy.yaml
kubectl --context wds1 -n recreate apply -f scale_old.yaml
sleep 60
for E in edge-w1-1 edge-w1-2 edge-w1-3; do
  for P in 0 1 2; do kubectl --context $E -n recreate exec unready-sts-$P -- rm /tmp/ok; done
done
sleep 10
for E in edge-w1-1 edge-w1-2 edge-w1-3; do
  echo "== $E"
  kubectl --context $E -n recreate get sts unready-sts \
    -o jsonpath='uid={.metadata.uid} spec.replicas={.spec.replicas} replicas={.status.replicas} ready={.status.readyReplicas}{"\n"}'
done
```

```
== edge-w1-1
uid=04593d78-8fcc-4e82-be61-14f8d1931423 spec.replicas=3 replicas=3 ready=
```

**5.5 KubeStellar: recreate with `replicas: 0` on the WDS, as in 5.3: still blocked (the bug).**

```bash
kubectl --context wds1 -n recreate delete -f scale_new.yaml --cascade=foreground --wait=true
kubectl --context wds1 -n recreate apply -f scale_new.yaml
# Same recreate in one command: kubectl --context wds1 -n recreate replace --force -f scale_new.yaml
# (both methods lead to the same race on the edges, see https://github.com/kubestellar/kubestellar/issues/4062)
sleep 60
for E in edge-w1-1 edge-w1-2 edge-w1-3; do
  echo "== $E"
  kubectl --context $E -n recreate get sts unready-sts \
    -o jsonpath='uid={.metadata.uid} spec.replicas={.spec.replicas} replicas={.status.replicas} ready={.status.readyReplicas}{"\n"}'
  kubectl --context $E -n recreate get pods -l app=unready-sts
done
```

```
== edge-w1-1
uid=04593d78-8fcc-4e82-be61-14f8d1931423 spec.replicas=0 replicas=3 ready=
unready-sts-0   0/1     Running   0          3m2s
unready-sts-1   0/1     Running   0          3m1s
unready-sts-2   0/1     Running   0          3m1s
```

Every edge is in the state of 5.2, not 5.3: the same UID as in 5.4, `spec.replicas=0`, and still 3 Pods (edge-w1-1 shown; the other two are the same).

### Expected Behavior

A recreate on the WDS is a recreate on every edge, so a StatefulSet that a recreate fixes on a plain cluster is fixed on the edges too: in Phase B the Pods run the new revision, and in Phase C no Pods are left.

### Additional Context

We discovered this bug during our research on testing multi-cluster orchestration systems through differential testing.
