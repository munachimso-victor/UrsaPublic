# GitHub-ready text for kubestellar/kubestellar

**Suggested title:**

`[Bug]: A recreate on the WDS caught by a disconnect makes the edge object flip between the old and the new spec (sub-issue of #4062)`

Sub-issue of: #4062 (a recreate on the WDS is delivered to the edges as an in-place update)

### Describe the bug

Hi KubeStellar Maintainers,

Good Evening!

This is a sub-issue of #4062, where a recreate on the WDS (delete, then create) often reaches the edges as an in-place update. Here we show how that race causes problems during an unforeseen disconnect: a disconnect that catches an edge in the middle of the recreate makes the edge object loop between the old and the new spec for as long as the disconnect lasts.

KubeStellar lists among its advantages the "capability to run applications on the edge, including in disconnected environments" ([README](https://github.com/kubestellar/kubestellar/blob/v0.29.0/README.md)). During a disconnect, we would expect an edge to keep either the state from before the recreate or the state after it, and to catch up once the link is back.

Instead, when the disconnect catches an edge after the new delivery has taken the object over, but before the old delivery's delete, the edge object has two owners for the whole disconnect, and the work agent keeps applying both. At every agent resync (about every 5 minutes) the object flips between the old and the new spec, and the Deployment controller on the edge rolls the workload with it: the edge's Pods are replaced with old-image Pods, then with new-image Pods, then with old-image Pods again, all while the edge is disconnected. One edge from our run:

```
23:21:07  ADDED     uid 73b72b55  value=busybox:1.36  owners: 9fa57ea6
23:21:12  MODIFIED  uid 73b72b55  value=busybox:1.37  owners: 9fa57ea6 beef830b
23:21:12    Pod created  fight-deploy-6789c78f4-kb9g4         image=busybox:1.37
23:21:12  ---- link cut ----
23:21:12    Pod created  fight-deploy-6789c78f4-t58f4         image=busybox:1.37
23:21:15    Pod deleted  fight-deploy-577869f799-r2hns        image=busybox:1.36
23:21:15    Pod deleted  fight-deploy-577869f799-zmqhm        image=busybox:1.36
23:21:29  MODIFIED  uid 73b72b55  value=busybox:1.36  owners: 9fa57ea6 beef830b
23:21:29    Pod created  fight-deploy-577869f799-srzqq        image=busybox:1.36
23:21:30    Pod created  fight-deploy-577869f799-wpf2c        image=busybox:1.36
23:21:33    Pod deleted  fight-deploy-6789c78f4-t58f4         image=busybox:1.37
23:21:34    Pod deleted  fight-deploy-6789c78f4-kb9g4         image=busybox:1.37
23:26:29  MODIFIED  uid 73b72b55  value=busybox:1.37  owners: 9fa57ea6 beef830b
23:26:29    Pod created  fight-deploy-6789c78f4-zn74n         image=busybox:1.37
23:26:30    Pod created  fight-deploy-6789c78f4-crf55         image=busybox:1.37
23:26:33    Pod deleted  fight-deploy-577869f799-srzqq        image=busybox:1.36
23:26:34    Pod deleted  fight-deploy-577869f799-wpf2c        image=busybox:1.36
23:31:29  MODIFIED  uid 73b72b55  value=busybox:1.36  owners: 9fa57ea6 beef830b
23:31:29    Pod created  fight-deploy-577869f799-m2qzp        image=busybox:1.36
23:31:30    Pod created  fight-deploy-577869f799-bhrhl        image=busybox:1.36
23:31:33    Pod deleted  fight-deploy-6789c78f4-zn74n         image=busybox:1.37
23:31:34    Pod deleted  fight-deploy-6789c78f4-crf55         image=busybox:1.37
23:33:12  ---- link restored ----
23:33:15  MODIFIED  uid 73b72b55  value=busybox:1.37  owners: beef830b
23:33:15    Pod created  fight-deploy-6789c78f4-c92mt         image=busybox:1.37
23:33:16    Pod created  fight-deploy-6789c78f4-bttsf         image=busybox:1.37
23:33:19    Pod deleted  fight-deploy-577869f799-m2qzp        image=busybox:1.36
23:33:19    Pod deleted  fight-deploy-577869f799-bhrhl        image=busybox:1.36
```

(owners are shown as the WDS object's UID; the WDS only holds the new object, `beef830b`)

This goes on until the link is back. Then the old delivery's delete only drops its owner, and the edge settles on the new spec with the same UID: the recreate was never carried out.

### Details

**Two deliveries own the edge object during the disconnect.** As described in #4062, a recreate gives the WDS object a new UID, so KubeStellar creates a new ManifestWork for it and deletes the old one. If the new one is applied to the edge first, it takes the existing object over and adds itself as a second owner. If the edge is then disconnected before the old ManifestWork's delete reaches it, the work agent still holds both: it cannot learn from the hub that the old one is gone.

**The work agent keeps re-applying both.** At each resync the agent applies every ManifestWork it holds. Both write the same object, one with the old spec and one with the new, so the object goes back and forth. The order varies: usually the old spec is applied first and the new one right after, but when the order comes out the other way, the edge stays on the old spec until the next resync, 5 minutes later.

**The results.** We recreated a Deployment (`busybox:1.36` → `busybox:1.37`) on the WDS 5 times, delivered to 3 edges, cutting each edge from the hub the moment the new spec first landed on it, for 12 minutes (two resyncs):

| round | edges that fought | flips back to the old image | edges whose Pods were rolled back to the old image | old-image Pods created |
|---|---|---|---|---|
| 1 | 3 / 3 | 8 | 1 | 4 |
| 2 | 3 / 3 | 7 | 2 | 6 |
| 3 | 3 / 3 | 9 | 1 | 2 |
| 4 | 3 / 3 | 7 | 1 | 2 |
| 5 | 3 / 3 | 6 | 1 | 2 |
| **total** | **15 / 15** | **37** | **6** | **16** |

When the old spec is applied first and the new one right after, the old spec only flashes. When the order comes out the other way, the edge runs the old spec until the next resync (up to 5 minutes), long enough for the Deployment to roll every Pod back to the old image.

**Why it matters.** Disconnected edges are exactly where an edge has to run on what it last received. Here an edge that already had the new spec goes back to the old one, repeatedly, and rolls its workload back and forth with it, while nobody can see it from the hub; and then it ends up with the old object anyway.

### Steps To Reproduce

Self-contained bundle (same layout as the previous issues):

`manual_tests/recreate_disconnect_fight_repro/`

Test folder: [recreate_disconnect_fight_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/recreate_disconnect_fight_repro)

Sample Log: [recreate_disconnect_fight_repro Sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/recreate_disconnect_fight_repro/sample_log.txt)

Full copy/paste steps: `REPRO.txt` in that folder.

**Repro shape:** there is no plain-cluster control, since a single cluster has no disconnect. `fight_test.sh OLD.yaml NEW.yaml [ROUNDS]` recreates the Deployment on the WDS, cuts each edge from the hub the moment the new spec first lands on it, keeps it cut 12 minutes (two agent resyncs), reconnects it, and prints each edge's events (Deployment and Pods) and verdict. The cut is an iptables rule inside the edge's Kind node that drops all traffic to and from the hub's Kind node. This bundle names the hub `kubeflex-w1` (port 9444) and the edges `edge-w1-1/2/3`, as in the sample log.

#### Step 1 — Host prereqs

```bash
cd /path/to/manual_tests/recreate_disconnect_fight_repro
chmod +x install_requirements.sh
./install_requirements.sh
```

#### Step 2 — KubeStellar cluster setup

```bash
export KUBECONFIG=~/.kube/kubeflex-w1
chmod +x setup_kubestellar.sh
./setup_kubestellar.sh --name edge-w1 --host-name kubeflex-w1 --port 9444 --kubeconfig ~/.kube/kubeflex-w1

kubectl --context edge-w1-1 apply -f fix-klusterlet-rbac.yaml
kubectl --context edge-w1-2 apply -f fix-klusterlet-rbac.yaml
kubectl --context edge-w1-3 apply -f fix-klusterlet-rbac.yaml

# check: edge-w1-1/2/3 accepted, joined and available
kubectl --context its1 get managedclusters -L name
```

#### Step 3 — Recreate the Deployment with a disconnect in the middle (the bug)

```bash
chmod +x fight_test.sh
./fight_test.sh old.yaml new.yaml 5
# fight_test.sh recreates with delete + apply; kubectl replace --force does the same in one command
# (both methods lead to the same race on the edges, see https://github.com/kubestellar/kubestellar/issues/4062)
```

(about 15 minutes per round)

**Bug:** edges caught with two owners flip between the old and the new image during the cut, and their Pods are rolled back and forth with it. One edge from our run:

```
  edge-w1-2  -> FIGHT: back to the old value 2 time(s) after the new one landed; old-image Pods created after the new value landed: 4
        23:21:07  ADDED     uid 73b72b55  value=busybox:1.36  owners: 9fa57ea6
        23:21:12  MODIFIED  uid 73b72b55  value=busybox:1.37  owners: 9fa57ea6 beef830b
        23:21:12    Pod created  fight-deploy-6789c78f4-kb9g4         image=busybox:1.37
        23:21:12  ---- link cut ----
        23:21:12    Pod created  fight-deploy-6789c78f4-t58f4         image=busybox:1.37
        23:21:15    Pod deleted  fight-deploy-577869f799-r2hns        image=busybox:1.36
        23:21:15    Pod deleted  fight-deploy-577869f799-zmqhm        image=busybox:1.36
        23:21:29  MODIFIED  uid 73b72b55  value=busybox:1.36  owners: 9fa57ea6 beef830b
        23:21:29    Pod created  fight-deploy-577869f799-srzqq        image=busybox:1.36
        23:21:30    Pod created  fight-deploy-577869f799-wpf2c        image=busybox:1.36
        23:21:33    Pod deleted  fight-deploy-6789c78f4-t58f4         image=busybox:1.37
        23:21:34    Pod deleted  fight-deploy-6789c78f4-kb9g4         image=busybox:1.37
        23:26:29  MODIFIED  uid 73b72b55  value=busybox:1.37  owners: 9fa57ea6 beef830b
        23:26:29    Pod created  fight-deploy-6789c78f4-zn74n         image=busybox:1.37
        23:26:30    Pod created  fight-deploy-6789c78f4-crf55         image=busybox:1.37
        23:26:33    Pod deleted  fight-deploy-577869f799-srzqq        image=busybox:1.36
        23:26:34    Pod deleted  fight-deploy-577869f799-wpf2c        image=busybox:1.36
        23:31:29  MODIFIED  uid 73b72b55  value=busybox:1.36  owners: 9fa57ea6 beef830b
        23:31:29    Pod created  fight-deploy-577869f799-m2qzp        image=busybox:1.36
        23:31:30    Pod created  fight-deploy-577869f799-bhrhl        image=busybox:1.36
        23:31:33    Pod deleted  fight-deploy-6789c78f4-zn74n         image=busybox:1.37
        23:31:34    Pod deleted  fight-deploy-6789c78f4-crf55         image=busybox:1.37
        23:33:12  ---- link restored ----
        23:33:15  MODIFIED  uid 73b72b55  value=busybox:1.37  owners: beef830b
        23:33:15    Pod created  fight-deploy-6789c78f4-c92mt         image=busybox:1.37
        23:33:16    Pod created  fight-deploy-6789c78f4-bttsf         image=busybox:1.37
        23:33:19    Pod deleted  fight-deploy-577869f799-m2qzp        image=busybox:1.36
        23:33:19    Pod deleted  fight-deploy-577869f799-bhrhl        image=busybox:1.36
```

### Expected Behavior

During a disconnect, an edge keeps either the state from before the recreate or the state after it, and once the link is back it carries out the recreate: the old object is deleted and a new one created. It does not go back to a spec the WDS no longer holds.

### Additional Context

We discovered this bug during our research on testing multi-cluster orchestration systems through differential testing.
