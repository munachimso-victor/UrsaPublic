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

Bundle: [km_webhook_hub_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/km_webhook_hub_repro). Files:

| file | content |
|---|---|
| `setup_karmada.sh` | Karmada v1.19.1 on a Kind host cluster (`karmadactl init`) with two Kind members `member1` and `member2` registered in Pull mode; writes `$HOME/.kube/karmada-repro.config` |
| `seed.yaml` | the webhook and its backend: namespace `ursa-webhook-namespace`; TLS Secret `ursa-webhook-tls` (fixed self-signed test certificate); Deployment `ursa-webhook-server` running Kubernetes' e2e test image `agnhost webhook`, whose `/add-label` handler adds the label `added-label=yes`; Service `ursa-webhook`; `MutatingWebhookConfiguration` `ursa-add-label-webhook` for Pod `CREATE`/`UPDATE` in that namespace, Pods labelled `ursa-workload=webhook-victim` only, `failurePolicy: Fail`, `timeoutSeconds: 5`, the certificate inline as `caBundle` |
| `policy.yaml` | propagates all of it to `member1` and `member2` (a ClusterPropagationPolicy for the Namespace and the MutatingWebhookConfiguration, a PropagationPolicy for the Secret, Deployment and Service) |
| `victim_pod.yaml` | an ordinary Pod the webhook covers (label `ursa-workload=webhook-victim`, image `pause`) |
| `run.sh` | runs steps 2-6 below in one go; `sample_log.txt` is its output |

**1. Set up Karmada** (skip if you have Karmada with two members):

```bash
./setup_karmada.sh
export KUBECONFIG=$HOME/.kube/karmada-repro.config
kubectl --context karmada-apiserver get clusters
```
```
NAME      VERSION   MODE   READY   AGE
member1   v1.36.1   Pull   True    20h
member2   v1.36.1   Pull   True    20h
```

**2. Create the webhook, its backend and the policies on the Karmada API server:**

```bash
kubectl --context karmada-apiserver apply -f seed.yaml -f policy.yaml
```
```
namespace/ursa-webhook-namespace created
secret/ursa-webhook-tls created
deployment.apps/ursa-webhook-server created
service/ursa-webhook created
mutatingwebhookconfiguration.admissionregistration.k8s.io/ursa-add-label-webhook created
clusterpropagationpolicy.policy.karmada.io/km-webhook-repro created
propagationpolicy.policy.karmada.io/km-webhook-repro created
```

**3. On the member, the webhook works as intended:** Karmada propagated the backend and the configuration, and the backend runs there.

```bash
kubectl --context kind-member1 -n ursa-webhook-namespace rollout status deploy/ursa-webhook-server --timeout=300s
kubectl --context kind-member1 get mutatingwebhookconfiguration ursa-add-label-webhook
```
```
deployment "ursa-webhook-server" successfully rolled out
NAME                     WEBHOOKS   AGE
ursa-add-label-webhook   1          57s
```

**4. On the Karmada API server, the same webhook configuration is live, but nothing serves it:** the Karmada API server runs no workloads, so the Deployment has no Pod and the Service has no endpoints there.

```bash
kubectl --context karmada-apiserver get mutatingwebhookconfiguration ursa-add-label-webhook
kubectl --context karmada-apiserver -n ursa-webhook-namespace get pods
kubectl --context karmada-apiserver -n ursa-webhook-namespace get endpointslices
```
```
NAME                     WEBHOOKS   AGE
ursa-add-label-webhook   1          60s
No resources found in ursa-webhook-namespace namespace.
No resources found in ursa-webhook-namespace namespace.
```

**5. Create a Pod the webhook covers on the Karmada API server, to propagate it: refused.** The Karmada API server calls the webhook itself, waits the 5 s timeout and, with `failurePolicy: Fail`, rejects the Pod. The Pod is never stored, so it is never propagated.

```bash
kubectl --context karmada-apiserver apply -f victim_pod.yaml
```
```
Error from server (InternalError): error when creating "victim_pod.yaml": Internal error occurred: failed calling webhook "add-label.ursa.test": failed to call webhook: Post "https://ursa-webhook.ursa-webhook-namespace.svc:443/add-label?timeout=5s": context deadline exceeded
```

**6. The same Pod applied directly on `member1`: admitted, and the webhook adds its label.** This is the behaviour the propagated webhook is meant to have.

```bash
kubectl --context kind-member1 apply -f victim_pod.yaml
kubectl --context kind-member1 -n ursa-webhook-namespace get pod ursa-webhook-victim-add -o jsonpath='added-label={.metadata.labels.added-label}{"\n"}'
```
```
pod/ursa-webhook-victim-add created
added-label=yes
```

Which Pods are affected depends on the webhook's rules and selectors: here only Pods labelled `ursa-workload=webhook-victim` in one namespace; a propagated webhook that matches every Pod (e.g. sidecar injection, policy engines) with `failurePolicy: Fail` blocks every Pod it matches on the Karmada API server. The webhook admission plugins of the Karmada API server are enabled (`karmada-apiserver` only has `--disable-admission-plugins=StorageObjectInUseProtection`).

**Clean up:**

```bash
kubectl --context kind-member1 delete -f victim_pod.yaml
kubectl --context karmada-apiserver delete -f policy.yaml -f seed.yaml
```

**Anything else we need to know?**:

Found by differential testing against plain Kubernetes (Karmada v1.19.1, Pull mode). Not the same as #4416 (cert-manager's cainjector and Karmada fighting over a propagated webhook's `caBundle` on the member).

**Environment**:
- Karmada version: v1.19.1 (`karmadactl init`, members via `karmadactl register`, Pull mode)
- karmadactl version: v1.19.1 (GitCommit c64ba38cf7083c99bedaeed6acbdd1a8597fded1)
- Others: Kind v0.34.0-alpha, Kubernetes v1.36.1
