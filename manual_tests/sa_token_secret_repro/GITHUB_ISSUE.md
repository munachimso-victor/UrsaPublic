# GitHub-ready text for kubestellar/kubestellar

**Suggested title:**

`[Bug]: A service-account-token Secret is deleted on the edges and re-created at every resync: KubeStellar ships the WDS's UID annotation and token`

### Describe the bug

Hi KubeStellar Maintainers,

Good Evening!

We noticed a behaviour we believe to be a bug, concerning Secrets of type `kubernetes.io/service-account-token`.

When a ServiceAccount and a token Secret for it are created on the WDS and downsynced, the Secret is consistently deleted by the edge, and KubeStellar keeps creating it. This is because the WDS's token controller stamps it with the UID of the WDS's ServiceAccount, KubeStellar ships it with that UID, and the edge's token controller deletes it because the edge's ServiceAccount has a different UID. The work agent re-creates it at every resync and the edge deletes it again, indefinitely; the Work reports `Available=False`. The WDS's token being copied to the edges also breaks least privilege, as the edges do not need it.

### Details

**What Kubernetes does in a single cluster.** When a user creates a ServiceAccount and a Secret of type `kubernetes.io/service-account-token` that names it (annotation `kubernetes.io/service-account.name`), the cluster's token controller fills the Secret in: it adds the annotation `kubernetes.io/service-account.uid` with the ServiceAccount's UID, and the data keys `token`, `ca.crt` and `namespace`. The UID ties the Secret to that exact ServiceAccount object, not just to its name. If the controller later finds a token Secret whose UID does not match the current ServiceAccount of that name (for example, the ServiceAccount was deleted and created again), it deletes the Secret, so that a token issued for an old ServiceAccount cannot keep working for a new one with the same name ([`syncSecret`](https://github.com/kubernetes/kubernetes/blob/v1.36.1/pkg/controller/serviceaccount/tokens_controller.go#L310-L324), UID check in [`getServiceAccount`](https://github.com/kubernetes/kubernetes/blob/v1.36.1/pkg/controller/serviceaccount/tokens_controller.go#L491-L521)). In a single cluster this is correct and works.

**Why it breaks with KubeStellar.** When the user creates the same two objects on the WDS and downsyncs them, the WDS's own token controller fills the Secret in first, with the UID of the **WDS's** ServiceAccount and a token issued by the WDS. KubeStellar then ships the Secret to the edges as the WDS stores it, including those fields (the transport filters Jobs and Services, but not these Secrets: [filtering/ at v0.29.0](https://github.com/kubestellar/kubestellar/tree/v0.29.0/pkg/transport/generic/filtering)). On the edge, the downsynced ServiceAccount is a different object with a different UID. To the edge's token controller, the Secret belongs to a ServiceAccount that does not exist there, so it deletes it at once, exactly as it should. At the next resync the work agent creates the Secret again, and the edge deletes it again, indefinitely. The Secret never exists on the edge for more than a moment, and the Work for it reports `Available=False`.

**A second consequence: the WDS's token leaves the WDS.** The `token` in the Secret is a credential for the WDS's API server: anyone who holds it can call the WDS as that ServiceAccount, with whatever permissions it has there. Tokens of this kind do not expire. Because KubeStellar ships the Secret as stored, this credential is written into the ManifestWork on the ITS and, at every resync, onto each edge the Secret is bound to. Anyone who can read ManifestWorks on the ITS, or Secrets in that namespace on an edge, can obtain a working credential for the WDS. It is of no use on the edge itself (the edge's API server does not accept the WDS's tokens), so it is exposure without any benefit.

**A path to a fix.** For Secrets of type `kubernetes.io/service-account-token`, drop the annotation `kubernetes.io/service-account.uid` and the data keys `token`, `ca.crt` and `namespace` before wrapping, so each edge's token controller fills them in for its own ServiceAccount, as it does for a Secret created there directly. This also keeps the WDS's token on the WDS.

### Steps To Reproduce

Self-contained bundle (same layout as the previous issues):

`manual_tests/sa_token_secret_repro/`

Test folder: [sa_token_secret_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/sa_token_secret_repro)

Sample Log: [sa_token_secret_repro Sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/sa_token_secret_repro/sample_log.txt)

Full copy/paste steps: `REPRO.txt` in that folder.

**Repro shape:** a Namespace `sa-token`, a ServiceAccount `tom` and a Secret `tom-token` of type `kubernetes.io/service-account-token` (`sa_token_seed.yaml`) are created on the WDS and downsynced to `edge-1` (`sa_token_policy.yaml`). The commands below never print token values, only the data keys.

#### Step 1 — Host prereqs

```bash
cd /path/to/manual_tests/sa_token_secret_repro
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

kubectl --context its1 get managedclusters -L name
```

#### Step 3 — Create the objects on the WDS and look at what its token controller wrote

```bash
kubectl --context wds1 apply -f sa_token_seed.yaml

# the WDS's ServiceAccount UID, and the UID + data keys its token controller put into the Secret
kubectl --context wds1 -n sa-token get sa tom -o jsonpath='WDS ServiceAccount tom uid: {.metadata.uid}{"\n"}'
kubectl --context wds1 -n sa-token get secret tom-token \
  -o jsonpath='WDS Secret tom-token service-account.uid: {.metadata.annotations.kubernetes\.io/service-account\.uid}{"\n"}'
kubectl --context wds1 -n sa-token get secret tom-token \
  -o go-template='WDS Secret tom-token data keys: {{range $k, $v := .data}}{{$k}} {{end}}{{"\n"}}'
```

The Secret's `kubernetes.io/service-account.uid` equals the WDS ServiceAccount's UID; the data keys are `ca.crt namespace token`.

```
WDS ServiceAccount tom uid: 23e14fb2-60c1-4927-92e8-0b57127868be
WDS Secret tom-token service-account.uid: 23e14fb2-60c1-4927-92e8-0b57127868be
WDS Secret tom-token data keys: ca.crt namespace token
```

#### Step 4 — Watch the Secret on the edge, then downsync

In a second terminal, start the watch first and leave it running for about 10 minutes (two work-agent resyncs):

```bash
kubectl --context edge-1 -n sa-token get secrets -w --output-watch-events \
  --field-selector metadata.name=tom-token \
  -o custom-columns='EVENT:.type,UID:.object.metadata.uid,SA-UID:.object.metadata.annotations.kubernetes\.io/service-account\.uid'
```

Then, in the first terminal:

```bash
kubectl --context wds1 apply -f sa_token_policy.yaml

# the edge's ServiceAccount of the same name has another UID (wait for the namespace to arrive first)
kubectl --context edge-1 wait --for=create ns/sa-token --timeout=120s
kubectl --context edge-1 wait --for=create -n sa-token sa/tom --timeout=120s
kubectl --context edge-1 -n sa-token get sa tom -o jsonpath='edge-1 ServiceAccount tom uid: {.metadata.uid}{"\n"}'
```

```
edge-1 ServiceAccount tom uid: b1602bb2-70e7-449b-952a-76a6737e71de
```

In the watch: an `ADDED` immediately followed by `DELETED`, the `SA-UID` column showing the WDS's UID; the pair repeats at every resync (about every 5 minutes).

```
EVENT     UID                                    SA-UID
ADDED     f4414c29-d50c-4ff6-a08e-6220eb289944   23e14fb2-60c1-4927-92e8-0b57127868be
DELETED   f4414c29-d50c-4ff6-a08e-6220eb289944   23e14fb2-60c1-4927-92e8-0b57127868be
ADDED     130cdbc3-ca91-4400-a014-a5e6ecd3c6a7   23e14fb2-60c1-4927-92e8-0b57127868be
DELETED   130cdbc3-ca91-4400-a014-a5e6ecd3c6a7   23e14fb2-60c1-4927-92e8-0b57127868be
ADDED     f07c3a00-0445-4776-8c91-42f6e9897768   23e14fb2-60c1-4927-92e8-0b57127868be
DELETED   f07c3a00-0445-4776-8c91-42f6e9897768   23e14fb2-60c1-4927-92e8-0b57127868be
...
```

Every new Secret on `edge-1` (a new UID each time) carries the WDS's ServiceAccount UID `23e14fb2-...`, while `edge-1`'s ServiceAccount `tom` is `b1602bb2-...`.

#### Step 5 — The Secret's state on the edge, the Work, and the token in the ManifestWork

```bash
echo "Secret tom-token on edge-1:"; kubectl --context edge-1 -n sa-token get secret tom-token     # NotFound between resyncs

WORK=$(kubectl --context its1 -n edge-1 get manifestworks \
  -o jsonpath='{range .items[?(@.spec.workload.manifests[0].kind=="Secret")]}{.metadata.name}{"\n"}{end}')
kubectl --context its1 -n edge-1 get manifestwork "$WORK" \
  -o jsonpath='{range .status.resourceStatus.manifests[*].conditions[*]}Work status for edge-1: {.type}={.status} {.message}{"\n"}{end}'

# what the ManifestWork carries for the Secret: the WDS's UID annotation and the data keys (values not printed)
kubectl --context its1 -n edge-1 get manifestwork "$WORK" \
  -o go-template='{{range .spec.workload.manifests}}ManifestWork Secret service-account.uid: {{index .metadata.annotations "kubernetes.io/service-account.uid"}}{{"\n"}}ManifestWork Secret data keys: {{range $k, $v := .data}}{{$k}} {{end}}{{"\n"}}{{end}}'
```

```
Error from server (NotFound): secrets "tom-token" not found
Work status for edge-1: Applied=True Apply manifest complete
Work status for edge-1: Available=False Resource is not available
Work status for edge-1: StatusFeedbackSynced=True
ManifestWork Secret service-account.uid: 23e14fb2-60c1-4927-92e8-0b57127868be
ManifestWork Secret data keys: ca.crt namespace token
```

The Work shows `Applied=True` and `Available=False`; the ManifestWork holds the WDS's UID and the keys `ca.crt namespace token`.

Clean up: `kubectl --context wds1 delete -f sa_token_policy.yaml -f sa_token_seed.yaml`

### Expected Behavior

The token Secret exists on the edge, filled in by the edge's own token controller for the edge's ServiceAccount, as when the same two objects are created on a plain cluster. The WDS's token is not copied to other clusters.

### Additional Context

We discovered this bug during our research on testing multi-cluster orchestration systems through differential testing.

KubeStellar snapshot of our run (`kubestellar-snapshot.sh -K ~/.kube/kubeflex -V -Y -L`): `kubestellar-snapshot-sa-secret.tar.gz` in the bundle; the full terminal log of the run: `sample_log.txt`.
