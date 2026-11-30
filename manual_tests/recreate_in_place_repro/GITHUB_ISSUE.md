# GitHub-ready text for kubestellar/kubestellar

**Suggested title:**

`[Bug]: A recreate on the WDS (delete, then create) is delivered to the edges as an in-place update (Race Condition)`

### Describe the bug

Hi KubeStellar Maintainers,

Hope you are doing well!

We noticed a behaviour we believe to be a bug, concerning objects that are deleted and created again on the WDS (referred to below as a *recreate*).

A recreate is the standard way for Kubernetes users to ask for a fresh object instead of an update to the existing one, most often because a field they need to change is immutable. It is done either with `kubectl delete` followed by `kubectl apply`, or in a single command with `kubectl replace --force`. On a plain cluster both always produce a new object (new UID, new `creationTimestamp`, `generation` 1), even when nothing in the spec changed.

We noticed that KubeStellar does not consistently carry this through to the edges. Instead, it is a race between three possible outcomes, as seen by a watch on the edge object (owners shown as the WDS object's UID):

An actual recreate (create → delete → create):

```
ADDED     uid 8c68ed99  .spec.template.spec.containers[0].env[0].value=one  owners: f1cc55d4
DELETED   uid 8c68ed99  .spec.template.spec.containers[0].env[0].value=one  owners: f1cc55d4
ADDED     uid 0e7290cb  .spec.template.spec.containers[0].env[0].value=two  owners: cfd70e04
```

An update before the recreate (create → update → delete → create):

```
ADDED     uid d53d8ba3  .spec.template.spec.containers[0].env[0].value=one  owners: bb897697
MODIFIED  uid d53d8ba3  .spec.template.spec.containers[0].env[0].value=two  owners: bb897697 b71936a8
DELETED   uid d53d8ba3  .spec.template.spec.containers[0].env[0].value=two  owners: bb897697 b71936a8
ADDED     uid 60af70dc  .spec.template.spec.containers[0].env[0].value=two  owners: b71936a8
```

Or only an update (create → update → update):

```
ADDED     uid 10436879  .spec.template.spec.containers[0].env[0].value=one  owners: cc12c429
MODIFIED  uid 10436879  .spec.template.spec.containers[0].env[0].value=two  owners: cc12c429 d6251f8c
MODIFIED  uid 10436879  .spec.template.spec.containers[0].env[0].value=two  owners: d6251f8c
```

This is not consistent with KubeStellar's promise that it "continually strives to achieve what you are currently asking it to do" ([user-guide-intro.md](https://github.com/kubestellar/kubestellar/blob/v0.29.0/docs/content/direct/user-guide-intro.md?plain=1#L46)): after a recreate, the user is asking for a new object, and the edges possibly keep the old one.

We go into the details, the mechanism and examples below.

### Details

**How KubeStellar delivers an object.** KubeStellar updates objects on the edges through a ManifestWork on the ITS, which the work agent on each edge pulls and applies. The agent then attaches an owner reference (to its AppliedManifestWork) to every object it manages through that ManifestWork.

**A recreate becomes two ManifestWorks for the same edge object.** KubeStellar keys a ManifestWork by the WDS object's UID (`…-wds1-<WDS UID>`), not by the object's name. A recreate gives the WDS object a new UID, so it ends up as two separate ManifestWorks managing the same object on the edge:
- The delete marks the old ManifestWork for deletion on the ITS. We believe it is only removed once the work agent has actually deleted its objects on the edge.
- The create produces a new ManifestWork, which the agent applies to the edge as well.

**The two are not queued: the old one's delete races the new one's apply.** The three outcomes above follow from which one reaches the edge object first:

| outcome | what happens on the edge |
|---|---|
| create → delete → create (a real recreate) | the delete reaches the edge first and completes before the new ManifestWork is applied, which then creates a new object |
| create → update → update (in place) | the new ManifestWork's apply beats the delete: it updates the existing object and attaches itself as a second owner. When the delete reaches the edge, the work agent sees that another ManifestWork owns the object and only removes its own owner reference (the second update). The old object survives, with the same UID |
| create → update → delete → create (past life) | we believe the delete has already started when the new ManifestWork's apply lands and updates the old copy. The deletion then goes ahead, and the work agent creates the object again from the new ManifestWork. We call this "past life" in our logs, since the old copy runs the new spec before it is deleted |

**A real recreate is guaranteed only when the changed field is immutable.** With a RoleBinding's `roleRef`, the new ManifestWork's update reaches the edge but is refused, so it cannot take the object over. The delete then removes the object, and since KubeStellar keeps re-applying the new ManifestWork, the object is created again once the delete has completed. This was the outcome in 120 of 120 edge results.

**The results of the race.** To understand the race better, we sampled 4 objects and performed the recreate 10 times for each, with both methods (`delete` + `apply` and `replace --force`), on one KubeStellar setup with a BindingPolicy selecting 1, 2 or 3 edges. The results per edge, as counts of update / update then delete / delete then create:

| object | method | 1 edge (of 10) | 2 edges (of 20) | 3 edges (of 30) |
|---|---|---|---|---|
| StatefulSet | delete + apply | 0 / 3 / 7 | **18** / 2 / 0 | **30** / 0 / 0 |
| | replace --force | 0 / 2 / 8 | **18** / 1 / 1 | **30** / 0 / 0 |
| ConfigMap | delete + apply | 1 / 6 / 3 | **17** / 1 / 2 | **30** / 0 / 0 |
| | replace --force | 0 / 6 / 4 | **17** / 2 / 1 | **30** / 0 / 0 |
| RoleBinding, label change | delete + apply | 0 / 5 / 5 | **20** / 0 / 0 | **30** / 0 / 0 |
| | replace --force | 1 / 4 / 5 | **16** / 3 / 1 | **30** / 0 / 0 |
| RoleBinding, `roleRef` change (immutable) | delete + apply | 0 / 0 / 10 | 0 / 0 / 20 | 0 / 0 / 30 |
| | replace --force | 0 / 0 / 10 | 0 / 0 / 20 | 0 / 0 / 30 |

Only the immutable change guaranteed the recreate. For mutable changes, as the number of edges increases, the outcome moves away from the expected delete and create, towards a pure update that never deletes the object.

**Why it matters.** One could argue that this is cosmetic, since the case that matters most, an immutable change, always ends in a recreate. We believe it is not. A recreate is how a user asks for a fresh object rather than an update, and this race is a correctness issue: when the edges get an update instead, it can cause further problems that are much less obvious. To keep this issue focused, we are opening the specific cases where it causes a problem as sub-issues, which can be closed once a fix for this race is confirmed to resolve them.

### Steps To Reproduce

Self-contained bundle (same layout as the previous issues):

`manual_tests/recreate_in_place_repro/`

Test folder: [recreate_in_place_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/recreate_in_place_repro)

Sample Log: [recreate_in_place_repro Sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/recreate_in_place_repro/sample_log.txt)

Full copy/paste steps: `REPRO.txt` in that folder.

**Repro shape:** Phase A is the control: a StatefulSet recreated on a plain Kind cluster, once with a fast `delete` + `apply` and once with `replace --force`, gives a new object every time. Phase B does the same recreate on the WDS, delivered to 1, 2 or 3 edges. Since it is a race, Phase B is a script that runs 10 rounds per run with a watch on every edge, for four objects (a StatefulSet, a ConfigMap, and a RoleBinding with a mutable and an immutable change), three edge counts and both methods.

#### Step 1 — Host prereqs

```bash
cd /path/to/manual_tests/recreate_in_place_repro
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

# check: edge-1, edge-2, edge-3 accepted, joined and available
kubectl --context its1 get managedclusters -L name
```

#### Step 3 — Phase A: the control on a plain cluster (no KubeStellar)

```bash
kind create cluster --name control --kubeconfig ~/.kube/kubeflex
kubectl config rename-context kind-control control
kubectl --context control create namespace recreate

# create OLD
kubectl --context control -n recreate apply -f sts/old.yaml
kubectl --context control -n recreate get statefulset recreate-sts \
  -o jsonpath='uid={.metadata.uid} created={.metadata.creationTimestamp} generation={.metadata.generation} value={.spec.template.spec.containers[0].env[0].value}{"\n"}'

# recreate as NEW with a fast delete + apply
kubectl --context control -n recreate delete -f sts/old.yaml --cascade=foreground --wait=true
kubectl --context control -n recreate apply -f sts/new.yaml
kubectl --context control -n recreate get statefulset recreate-sts \
  -o jsonpath='uid={.metadata.uid} created={.metadata.creationTimestamp} generation={.metadata.generation} value={.spec.template.spec.containers[0].env[0].value}{"\n"}'

# recreate as OLD again with replace --force
kubectl --context control -n recreate replace --force -f sts/old.yaml
kubectl --context control -n recreate get statefulset recreate-sts \
  -o jsonpath='uid={.metadata.uid} created={.metadata.creationTimestamp} generation={.metadata.generation} value={.spec.template.spec.containers[0].env[0].value}{"\n"}'

kubectl --context control delete namespace recreate
```

Three different UIDs and creationTimestamps, `generation` 1 each time. Our run:

```
uid=71fa32a3-ced0-4842-848d-62fdc6cc680e created=2026-11-26T00:09:49Z generation=1 value=one
uid=9079d1ee-bcca-46c9-95f1-f32b7ee3483b created=2026-11-26T00:10:32Z generation=1 value=two
uid=758a1028-a8b0-4001-ab78-7773aa438b2f created=2026-11-26T00:11:15Z generation=1 value=one
```

#### Step 4 — Phase B: the same recreate through KubeStellar (the bug)

`recreate_test.sh METHOD POLICY OLD NEW [ROUNDS]` applies the policy, then for each round creates OLD on the WDS, waits until every selected edge has it, starts a watch on every edge, recreates the object on the WDS as NEW, waits 45 s, and prints each edge's events and verdict. At the end it prints a tally per object.

```bash
chmod +x recreate_test.sh
for S in sts cm rb_label rb_roleref; do
  for P in policy_edge1 policy_edge12 policy_edge123; do
    ./recreate_test.sh delete+create $S/$P.yaml $S/old.yaml $S/new.yaml
    ./recreate_test.sh replace       $S/$P.yaml $S/old.yaml $S/new.yaml
  done
done
```

(24 runs of 10 rounds, about 4 h in total; any single line can be run on its own.)

Our results from all 24 runs are in the [sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/recreate_in_place_repro/sample_log.txt); the summary table is above, under Details.

In the events, owners are shown as the WDS UID they come from. A round from our run (StatefulSet, two edges, `delete` + `apply`) in which both edges got a wrong outcome, each a different one:

```
round 1
         11:59:18  OLD statefulset.apps/recreate-sts: WDS b3b53dc7, edges: edge-1=5962f166 edge-2=ab2ba1d3
         11:59:20  recreate on the WDS: delete -f OLD --cascade=foreground --wait=true ; apply -f NEW
         11:59:21  NEW statefulset.apps/recreate-sts: WDS b3b53dc7 -> b681ea14
  edge-1  statefulset.apps/recreate-sts  -> IN PLACE
        ADDED     uid 5962f166  .spec.template.spec.containers[0].env[0].value=one  owners: b3b53dc7
        MODIFIED  uid 5962f166  .spec.template.spec.containers[0].env[0].value=two  owners: b3b53dc7 b681ea14
        MODIFIED  uid 5962f166  .spec.template.spec.containers[0].env[0].value=two  owners: b681ea14
  edge-2  statefulset.apps/recreate-sts  -> PAST LIFE
        ADDED     uid ab2ba1d3  .spec.template.spec.containers[0].env[0].value=one  owners: b3b53dc7
        MODIFIED  uid ab2ba1d3  .spec.template.spec.containers[0].env[0].value=two  owners: b3b53dc7 b681ea14
        DELETED   uid ab2ba1d3  .spec.template.spec.containers[0].env[0].value=two  owners: b3b53dc7 b681ea14
        ADDED     uid 310cdf73  .spec.template.spec.containers[0].env[0].value=two  owners: b681ea14
```

The WDS object changed from `b3b53dc7` to `b681ea14`. On edge-1 the old object was taken over by the new WDS object and never deleted (update). On edge-2 the old object first ran the new spec and was only then deleted and created again (update then delete). Neither edge did what Phase A shows: delete, then create.

**Bug:** the edges are updated in place (or past life) instead of recreated. The `TALLY` line at the end of each run counts the outcomes; our tallies are the table under Details.

### Expected Behavior

A recreate on the WDS is a recreate on every edge: the edge object is deleted and a new one is created, as on a plain cluster (Phase A), whatever the number of edges and whichever of the two methods is used. If an object cannot be recreated on an edge, that should be visible on the WDS side.

### Additional Context

We discovered this bug during our research on testing multi-cluster orchestration systems through differential testing.
