# GitHub-ready text for kubestellar/kubestellar

**Suggested title:**

`[Bug]: A MutatingWebhookConfiguration created on the WDS for downsync is enforced by the WDS itself, which then rejects the objects it covers`

### Describe the bug

Hi KubeStellar Maintainers,

Good Evening!

We noticed a behaviour we believe to be a bug, concerning admission webhooks that are created on the WDS to be downsynced.

When a user creates a `MutatingWebhookConfiguration` on the WDS, together with its backend Deployment and Service, and binds them to an edge, the WDS's API server does not just store the webhook: it enforces it on the WDS itself.

However, the backend Pod that the webhook forwards requests to never exists on the WDS, because the WDS does not run the Deployment. With `failurePolicy: Fail`, creating Pods on the WDS then fails: not because the created object is rejected by the webhook, but because the WDS calls a Service whose backend cannot run there (`failed calling webhook ... context deadline exceeded`).

A webhook should be stripped of its function on the WDS and only be active on the edge, since that is where it can work.

The same problem applies to a `ValidatingWebhookConfiguration`.

### Details

**Why it happens.** The WDS is a full Kubernetes API server (KubeFlex control plane type `k8s`) with the default admission plugins, which include `ValidatingAdmissionWebhook` and `MutatingAdmissionWebhook`. So a webhook configuration stored in the WDS is live admission configuration of the WDS. But the WDS is a description space: it "stores the definitions of workloads in their native Kubernetes format" ([wds.md at v0.29.0](https://github.com/kubestellar/kubestellar/blob/v0.29.0/docs/content/direct/wds.md?plain=1#L14-L19)), and it "does not execute workloads, such as pods" ([kubeflex-intro.md](https://github.com/kubestellar/kubestellar/blob/v0.29.0/docs/content/direct/kubeflex-intro.md?plain=1#L12-L16)). The webhook's backend Deployment is stored there too, but never gets a Pod (`0/1`, no endpoints), so the WDS calls a Service that has no backend.

In our reproduction, a plain Pod in the covered namespace can no longer be created on the WDS, so it can never be downsynced, while on the edge the same webhook (delivered by KubeStellar, running there) admits the same Pod.

**Related, not the same.** #1637 (a MutatingWebhookConfiguration on the WDS was not copied to the WEC: the klusterlet work agent had no RBAC for webhook configurations, fixed in OCM by open-cluster-management-io/ocm#401 and picked up in #2126) is about delivering webhooks; we found no issue about the WDS enforcing them.

**A path to a fix.** Run the WDS's API server with the webhook admission plugins disabled (`--disable-admission-plugins=ValidatingAdmissionWebhook,MutatingAdmissionWebhook`), so webhook configurations are stored and downsynced like any other description.

### Steps To Reproduce

Self-contained bundle (same layout as the previous issues):

`manual_tests/webhook_on_hub_repro/`

Test folder: [webhook_on_hub_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/webhook_on_hub_repro)

Sample Log: [webhook_on_hub_repro Sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/webhook_on_hub_repro/sample_log.txt)

Full copy/paste steps: `REPRO.txt` in that folder.

**Repro shape:** Ursa's webhook seed objects (`webhook_seed.yaml`): a namespace `ursa-webhook-namespace` labelled `ursa-webhook=enabled`, a TLS Secret with a fixed self-signed test certificate, the webhook backend (Kubernetes' own e2e test image, `agnhost webhook`, whose `/add-label` handler adds the label `added-label=yes`) and its Service, and a `MutatingWebhookConfiguration` for Pod `CREATE`/`UPDATE` in that namespace for Pods labelled `ursa-workload=webhook-victim` (`failurePolicy: Fail`, timeout 5 s, the certificate inline as `caBundle`). All carry `app.kubernetes.io/managed-by=ursa-testing` and are bound to `edge-1` (`webhook_policy.yaml`). Then an ordinary Pod the webhook covers (`victim_pod.yaml`) is created.

#### Step 1 — Host prereqs

```bash
cd /path/to/manual_tests/webhook_on_hub_repro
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

#### Step 3 — Create the webhook and its backend on the WDS, bound to edge-1

```bash
kubectl --context wds1 apply -f webhook_seed.yaml
kubectl --context wds1 apply -f webhook_policy.yaml

# the backend runs on edge-1 and the webhook configuration is delivered there ...
kubectl --context edge-1 wait --for=create -n ursa-webhook-namespace deploy/ursa-webhook-server --timeout=120s
kubectl --context edge-1 -n ursa-webhook-namespace rollout status deploy/ursa-webhook-server --timeout=300s
kubectl --context edge-1 wait --for=create mutatingwebhookconfiguration/ursa-add-label-webhook --timeout=120s
kubectl --context edge-1 -n ursa-webhook-namespace get deploy,pods
# ... while on the WDS the same Deployment never gets a Pod
kubectl --context wds1 -n ursa-webhook-namespace get deploy,pods
```

The backend runs on `edge-1` (1/1) and the webhook configuration is delivered there; on the WDS the same Deployment stays `0/1`:

```
deployment.apps/ursa-webhook-server condition met
deployment "ursa-webhook-server" successfully rolled out
mutatingwebhookconfiguration.admissionregistration.k8s.io/ursa-add-label-webhook condition met
NAME                                  READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/ursa-webhook-server   1/1     1            1           6s

NAME                                       READY   STATUS    RESTARTS   AGE
pod/ursa-webhook-server-7d79695d8d-lg58p   1/1     Running   0          6s
NAME                                  READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/ursa-webhook-server   0/1     0            0           9s
```

#### Step 4 — Create an ordinary Pod the webhook covers, on the WDS

```bash
date +%T; kubectl --context wds1 apply -f victim_pod.yaml; date +%T
kubectl --context wds1 -n ursa-webhook-namespace get pods
```

The WDS calls the webhook, waits the 5 s timeout and rejects the Pod:

```
07:50:47
Error from server (InternalError): error when creating "victim_pod.yaml": Internal error occurred: failed calling webhook "add-label.ursa.test": failed to call webhook: Post "https://ursa-webhook.ursa-webhook-namespace.svc:443/add-label?timeout=5s": context deadline exceeded
07:50:52
No resources found in ursa-webhook-namespace namespace.
```

#### Step 5 — The same webhook works on edge-1

The same Pod, created directly on `edge-1`, is admitted, and the webhook adds its label `added-label=yes`:

```bash
kubectl --context edge-1 apply -f victim_pod.yaml
kubectl --context edge-1 -n ursa-webhook-namespace get pod ursa-webhook-victim-add -L added-label
kubectl --context edge-1 delete -f victim_pod.yaml
```

```
pod/ursa-webhook-victim-add created
NAME                      READY   STATUS    RESTARTS   AGE   ADDED-LABEL
ursa-webhook-victim-add   1/1     Running   0          26s   yes
pod "ursa-webhook-victim-add" deleted from ursa-webhook-namespace namespace
```

#### Step 6 — What KubeStellar downsyncs: no Pod

```bash
kubectl --context wds1 get bindings.control.kubestellar.io webhook-on-hub \
  -o jsonpath='{range .spec.workload.clusterScope[*]}Binding workload: {.resource} {.name}{"\n"}{end}{range .spec.workload.namespaceScope[*]}Binding workload: {.resource} {.namespace}/{.name}{"\n"}{end}'
```

The Binding holds the webhook, its backend, Secret, Service and namespace, but no Pod:

```
Binding workload: namespaces ursa-webhook-namespace
Binding workload: mutatingwebhookconfigurations ursa-add-label-webhook
Binding workload: secrets ursa-webhook-namespace/ursa-webhook-tls
Binding workload: services ursa-webhook-namespace/ursa-webhook
Binding workload: deployments ursa-webhook-namespace/ursa-webhook-server
```

Clean up:

```bash
kubectl --context wds1 delete -f webhook_policy.yaml
kubectl --context wds1 delete -f webhook_seed.yaml
```

### Expected Behavior

The WDS stores the webhook configuration as a description and does not enforce it: the Pod is created on the WDS and downsynced to `edge-1`, where the delivered webhook admits it, as it does when the Pod is created on `edge-1` directly.

### Additional Context

We discovered this bug during our research on testing multi-cluster orchestration systems through differential testing.

KubeStellar snapshot of our run (`kubestellar-snapshot.sh -K ~/.kube/kubeflex -V -Y -L`): `kubestellar-snapshot-webhook.tar.gz` in the bundle; the full terminal log of the run: `sample_log.txt`.
