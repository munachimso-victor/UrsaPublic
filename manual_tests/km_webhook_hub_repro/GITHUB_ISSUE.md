# GitHub-ready text for karmada-io/karmada (Bug Report template)

**Suggested title:**

`A MutatingWebhookConfiguration created on the Karmada API server for propagation is enforced by the Karmada API server itself, which then rejects the objects it covers`

---

Hi Karmada Maintainers,

**What happened**:

When a user creates a `MutatingWebhookConfiguration` on the Karmada API server, together with its backend Deployment and Service, and propagates them to the members, the Karmada API server does not just store the webhook: it enforces it on itself.

The webhook's backend Pod never exists on the Karmada API server, as it runs no workloads. With `failurePolicy: Fail`, creating a Pod the webhook covers on the Karmada API server then fails: not because the webhook rejects it, but because the Karmada API server calls a Service that has no backend (`failed calling webhook ... context deadline exceeded`). So the Pod can never be propagated, while on the members the same webhook (propagated by Karmada and running there) admits the same Pod.

The same applies to a `ValidatingWebhookConfiguration`.

**What you expected to happen**:

The webhook configuration is stored and propagated like any other resource and enforced only on the members, where its backend runs; the Karmada API server does not call it. (Karmada cannot simply disable the webhook admission plugins on its API server, since `karmada-webhook` relies on them; it would have to leave user webhook configurations out of its own admission.)

**How to reproduce it (as minimally and precisely as possible)**:

Bundle: [km_webhook_hub_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/km_webhook_hub_repro) (`seed.yaml`, `policy.yaml`, `victim_pod.yaml`, `setup_karmada.sh`, `run.sh`, `sample_log.txt`).

`seed.yaml`: a namespace, a TLS Secret with a fixed self-signed test certificate, the webhook backend (Kubernetes' e2e test image `agnhost webhook`, whose `/add-label` handler adds the label `added-label=yes`) and its Service, and a `MutatingWebhookConfiguration` for Pod `CREATE`/`UPDATE` in that namespace for Pods labelled `ursa-workload=webhook-victim` (`failurePolicy: Fail`, timeout 5 s). `policy.yaml` propagates them to `member1` and `member2`.

```bash
./setup_karmada.sh                                   # Karmada v1.19.1, two Kind members, Pull mode
export KUBECONFIG=$HOME/.kube/karmada-repro.config
kubectl --context karmada-apiserver apply -f seed.yaml -f policy.yaml
kubectl --context kind-member1 -n ursa-webhook-namespace rollout status deploy/ursa-webhook-server --timeout=300s

kubectl --context karmada-apiserver -n ursa-webhook-namespace get pods
kubectl --context karmada-apiserver apply -f victim_pod.yaml
kubectl --context kind-member1 apply -f victim_pod.yaml
kubectl --context kind-member1 -n ursa-webhook-namespace get pod ursa-webhook-victim-add -o jsonpath='added-label={.metadata.labels.added-label}{"\n"}'
```

```
deployment "ursa-webhook-server" successfully rolled out
No resources found in ursa-webhook-namespace namespace.
Error from server (InternalError): error when creating "victim_pod.yaml": Internal error occurred: failed calling webhook "add-label.ursa.test": failed to call webhook: Post "https://ursa-webhook.ursa-webhook-namespace.svc:443/add-label?timeout=5s": context deadline exceeded
pod/ursa-webhook-victim-add created
added-label=yes
```

The backend runs on `member1`, the Karmada API server has no Pod behind the Service, the Pod is refused on the Karmada API server, and the same Pod is admitted on `member1` with the webhook's label. Clean up: `kubectl --context kind-member1 delete -f victim_pod.yaml`, then `kubectl --context karmada-apiserver delete -f policy.yaml -f seed.yaml`.

**Anything else we need to know?**:

Found by differential testing against plain Kubernetes (Karmada v1.19.1, Pull mode). Not the same as #4416 (cert-manager's cainjector and Karmada fighting over a propagated webhook's `caBundle` on the member).

**Environment**:
- Karmada version: v1.19.1 (`karmadactl init`, members via `karmadactl register`, Pull mode)
- karmadactl version: v1.19.1 (GitCommit c64ba38cf7083c99bedaeed6acbdd1a8597fded1)
- Others: Kind v0.34.0-alpha, Kubernetes v1.36.1
