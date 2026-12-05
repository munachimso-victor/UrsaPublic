# GitHub-ready text for kubestellar/kubestellar

**Suggested title:**

`[Bug]: Deleting a VolumeAttributesClass on the WDS never completes: held back by the finalizer the WDS applies`

### Describe the bug

Hi KubeStellar Maintainers,

Good Evening!

We noticed a behaviour we believe to be a bug, concerning the deletion of a `VolumeAttributesClass` on the WDS.

The WDS adds the finalizer `kubernetes.io/vac-protection` to every `VolumeAttributesClass`, but the WDS's kube-controller-manager does not run the controller that removes it. So when a user deletes a `VolumeAttributesClass` on the WDS, it stays there forever with a `deletionTimestamp`, and KubeStellar never removes it from the edges.

This matters because a `VolumeAttributesClass` cannot be updated (`parameters: Forbidden: updates to parameters are forbidden`): the only way to change a storage class tier, e.g. raise its IOPS, is to delete it and create it again. On the WDS the delete never finishes, so the class can be neither retired nor changed, and the edges keep the old one.

### Details

**Why it happens.** The WDS's API server adds `kubernetes.io/vac-protection` on create, as on any cluster. On a normal cluster, kube-controller-manager's `volumeattributesclass-protection-controller` removes it once no PersistentVolumeClaim uses the class. KubeFlex starts the WDS's kube-controller-manager with a fixed controller list that has `pv-protection` and `pvc-protection` but not the VolumeAttributesClass one ([`deployment.go` L321 at KubeFlex v0.9.1](https://github.com/kubestellar/kubeflex/blob/v0.9.1/pkg/reconcilers/k8s/deployment.go#L321)):

```
--controllers=csrapproving,csrcleaner,csrsigning,namespace,root-ca-cert-publisher,serviceaccount,serviceaccount-token,bootstrapsigner,tokencleaner,garbagecollector,pv-protection,pvc-protection
```

**A path to a fix.** Add `volumeattributesclass-protection-controller` to that list, as was done for `pv-protection` and `pvc-protection`.

### Steps To Reproduce

Self-contained bundle (same layout as the previous issues):

`manual_tests/vac_hub_delete_stuck_repro/`

Test folder: [vac_hub_delete_stuck_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/vac_hub_delete_stuck_repro)

Sample Log: [vac_hub_delete_stuck_repro Sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/vac_hub_delete_stuck_repro/sample_log.txt)

Full copy/paste steps: `REPRO.txt` in that folder.

**Repro shape:** one `VolumeAttributesClass` with no finalizer in its manifest (`vac_seed.yaml`), bound to `edge-w1-1` (`vac_policy.yaml`), then deleted on the WDS. This bundle names the hub `kubeflex-w1` and the edges `edge-w1-1/2/3`, as in the sample log.

#### Step 1 — Host prereqs

```bash
cd /path/to/manual_tests/vac_hub_delete_stuck_repro
chmod +x install_requirements.sh
./install_requirements.sh
```

#### Step 2 — KubeStellar cluster setup

```bash
export KUBECONFIG=~/.kube/kubeflex-w1
./setup_kubestellar.sh --name edge-w1 --host-name kubeflex-w1 --port 9444 --kubeconfig ~/.kube/kubeflex-w1

kubectl --context edge-w1-1 apply -f fix-klusterlet-rbac.yaml
kubectl --context edge-w1-2 apply -f fix-klusterlet-rbac.yaml
kubectl --context edge-w1-3 apply -f fix-klusterlet-rbac.yaml

kubectl --context its1 get managedclusters -L name
```

#### Step 3 — Create the VolumeAttributesClass on the WDS, bound to edge-w1-1

```bash
kubectl --context wds1 apply -f vac_seed.yaml -f vac_policy.yaml
kubectl --context edge-w1-1 wait --for=create volumeattributesclass/ursa-volumeattributesclass-template --timeout=120s
kubectl --context wds1 get volumeattributesclass ursa-volumeattributesclass-template -o jsonpath='WDS:       finalizers={.metadata.finalizers}{"\n"}'
```

```
WDS:       finalizers=["kubernetes.io/vac-protection"]
```

#### Step 4 — Delete it on the WDS

```bash
kubectl --context wds1 delete volumeattributesclass ursa-volumeattributesclass-template --timeout=60s
sleep 60
kubectl --context wds1 get volumeattributesclass ursa-volumeattributesclass-template -o jsonpath='WDS:       deletionTimestamp={.metadata.deletionTimestamp} finalizers={.metadata.finalizers}{"\n"}'
kubectl --context edge-w1-1 get volumeattributesclass ursa-volumeattributesclass-template
```

The delete times out; two minutes later the WDS still holds the object, and `edge-w1-1` still has it:

```
volumeattributesclass.storage.k8s.io "ursa-volumeattributesclass-template" deleted
error: timed out waiting for the condition on volumeattributesclasses/ursa-volumeattributesclass-template
WDS:       deletionTimestamp=2026-12-05T01:25:07Z finalizers=["kubernetes.io/vac-protection"]
NAME                                  DRIVERNAME              AGE
ursa-volumeattributesclass-template   rancher.io/local-path   2m1s
```

#### Step 5 — Control: the same object on a plain cluster

```bash
kubectl --context edge-w1-2 apply -f vac_seed.yaml
kubectl --context edge-w1-2 delete volumeattributesclass ursa-volumeattributesclass-template --timeout=60s
```

On `edge-w1-2` (not bound) the same finalizer is added (see the sample log), and the delete completes within a second:

```
volumeattributesclass.storage.k8s.io/ursa-volumeattributesclass-template created
volumeattributesclass.storage.k8s.io "ursa-volumeattributesclass-template" deleted
```

Clean up (removing the finalizer by hand lets the delete finish, and KubeStellar then removes the edge copy):

```bash
kubectl --context wds1 patch volumeattributesclass ursa-volumeattributesclass-template --type=merge -p '{"metadata":{"finalizers":null}}'
kubectl --context wds1 delete -f vac_policy.yaml
```

### Expected Behavior

Deleting a `VolumeAttributesClass` on the WDS completes, as on any cluster, and KubeStellar removes it from the edges.

### Additional Context

We discovered this bug during our research on testing multi-cluster orchestration systems through differential testing.

KubeStellar snapshot of our run (`kubestellar-snapshot.sh -K ~/.kube/kubeflex-w1 -V -Y -L`): `kubestellar-snapshot-vac.tar.gz` in the bundle; the full terminal log of the run: `sample_log.txt`.
