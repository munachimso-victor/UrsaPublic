# GitHub-ready text for kubestellar/kubestellar

**Suggested title:**

`[Bug]: Objects of some kinds are silently never downsynced, with no condition, event or log`

### Describe the bug

Hi KubeStellar Maintainers,

Good Evening!

We noticed a behaviour we believe to be a bug, concerning objects that a BindingPolicy selects but KubeStellar never downsyncs.

KubeStellar drops objects of some kinds without any alarm or clue: the BindingPolicy and the Binding have no condition, there is no event, and the controller log never names the object. The objects simply never appear on the edges, and the user is left to find out why. We only found the reason by troubleshooting our missing objects and reading the source.

### Details

**Why it happens.** KubeStellar does not watch some kinds at all, so it never sees objects of those kinds and cannot downsync or report them. The kinds are excluded by a hard-coded list ([`binding-controller.go` L89-108 at v0.29.0](https://github.com/kubestellar/kubestellar/blob/v0.29.0/pkg/binding/binding-controller.go#L89-L108)): every kind in the API groups `discovery.k8s.io` (`EndpointSlice`), `flowcontrol.apiserver.k8s.io` (`FlowSchema`, `PriorityLevelConfiguration`), `apiregistration.k8s.io` (`APIService`) and `coordination.k8s.io` (`Lease`), and the resources named `events`, `nodes`, `endpoints`, `csistoragecapacities` and `csinodes`. The names are matched without their group, so a user's custom resource whose plural is `events`, `nodes` or `endpoints` is dropped as well. We found no mention of the list in the documentation.

**Nothing reports it.** The [binding documentation](https://github.com/kubestellar/kubestellar/blob/v0.29.0/docs/content/direct/binding.md) says the `Binding` "shows which workload objects and which WECs matched the predicates in the `BindingPolicy` and so is also useful as feedback to the user". The excluded objects are left out of the Binding without a reason, so it looks as if the selector did not match them. The BindingPolicy and the Binding carry no condition, there is no event, and even at `-v=5` no log line names the selected objects.

**Some of these kinds are sent by popular applications.** Most of them are created at runtime by controllers, but some are shipped in manifests:

- [metrics-server](https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.7.2/components.yaml) registers its API with an `APIService` (`v1beta1.metrics.k8s.io`). Delivered through KubeStellar, it arrives on the edges without it, so `kubectl top` and CPU/memory HorizontalPodAutoscalers do not work there.
- [KEDA](https://github.com/kedacore/keda/releases/download/v2.16.0/keda-2.16.0.yaml) registers its external metrics API with an `APIService` (`v1beta1.external.metrics.k8s.io`). Without it, KEDA cannot scale anything on the edges.
- [kube-prometheus-stack](https://github.com/prometheus-community/helm-charts/blob/main/charts/kube-prometheus-stack/templates/exporters/kube-controller-manager/endpoints.yaml) creates `Endpoints` for the control-plane components when their addresses are configured. Without them, those Services have no backends and Prometheus cannot scrape them.

**A path to a fix.** Report the exclusion where the user looks (a condition on the BindingPolicy or the Binding naming the selected objects that will not be downsynced, and an event), and document the list. The kinds that applications ship, such as `APIService` and `Endpoints`, could also be allowed, and the resource names matched together with their group so user CRDs are not caught.

### Steps To Reproduce

Self-contained bundle (same layout as the previous issues):

`manual_tests/undelivered_kinds_repro/`

Test folder: [undelivered_kinds_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/undelivered_kinds_repro)

Sample Log: [undelivered_kinds_repro Sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/undelivered_kinds_repro/sample_log.txt)

Full copy/paste steps: `REPRO.txt` in that folder.

**Repro shape:** Ursa's seed objects (`undelivered_seed.yaml`): a Namespace `ursa-namespace-template` and a ConfigMap in it (a control, delivered), and one object of each of the five kinds Ursa found never delivered: an `Endpoints`, an `EndpointSlice`, an `APIService`, a `PriorityLevelConfiguration` and a `FlowSchema`. One BindingPolicy selects all seven objects for `edge-1`, by kind and name (`undelivered_policy.yaml`).

#### Step 1 — Host prereqs

```bash
cd /path/to/manual_tests/undelivered_kinds_repro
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

#### Step 3 — Create the objects on the WDS

```bash
kubectl --context wds1 apply -f undelivered_seed.yaml

# list the seven objects on the WDS, to show they exist there:
# the Namespace; the ConfigMap and Endpoints in it; the EndpointSlice (namespace default); the three cluster-scoped ones
kubectl --context wds1 get namespace/ursa-namespace-template
kubectl --context wds1 -n ursa-namespace-template get configmap/ursa-configmap-template endpoints/ursa-endpoints-template
kubectl --context wds1 -n default get endpointslice.discovery.k8s.io/eps-group-3
kubectl --context wds1 get apiservice/v1alpha1.testing.example.com prioritylevelconfiguration/system-express-lane flowschema/system-traffic-rule
```

All seven exist on the WDS (kubectl's discovery warnings about `testing.example.com/v1alpha1`, the API the APIService registers but nothing serves, are left out here and below):

```
namespace/ursa-namespace-template created
configmap/ursa-configmap-template created
endpoints/ursa-endpoints-template created
endpointslice.discovery.k8s.io/eps-group-3 created
apiservice.apiregistration.k8s.io/v1alpha1.testing.example.com created
prioritylevelconfiguration.flowcontrol.apiserver.k8s.io/system-express-lane created
flowschema.flowcontrol.apiserver.k8s.io/system-traffic-rule created
NAME                      STATUS   AGE
ursa-namespace-template   Active   0s
NAME                                DATA   AGE
configmap/ursa-configmap-template   1      0s

NAME                                ENDPOINTS          AGE
endpoints/ursa-endpoints-template   10.244.1.5:24007   0s
NAME          ADDRESSTYPE   PORTS   ENDPOINTS   AGE
eps-group-3   IPv4          80      10.0.0.2    0s
NAME                                                             SERVICE                        AVAILABLE                 AGE
apiservice.apiregistration.k8s.io/v1alpha1.testing.example.com   default/my-extension-service   False (ServiceNotFound)   0s

NAME                                                                          TYPE      NOMINALCONCURRENCYSHARES   QUEUES   HANDSIZE   QUEUELENGTHLIMIT   AGE
prioritylevelconfiguration.flowcontrol.apiserver.k8s.io/system-express-lane   Limited   200                        64       6          50                 0s

NAME                                                          PRIORITYLEVEL         MATCHINGPRECEDENCE   DISTINGUISHERMETHOD   AGE   MISSINGPL
flowschema.flowcontrol.apiserver.k8s.io/system-traffic-rule   system-express-lane   100                  <none>                0s    False
```

#### Step 4 — Downsync them to edge-1 and look at what arrived

```bash
kubectl --context wds1 apply -f undelivered_policy.yaml

# wait until the ConfigMap is on edge-1, then give the rest a minute
kubectl --context edge-1 wait --for=create -n ursa-namespace-template configmap/ursa-configmap-template --timeout=120s
sleep 60

# look for the same seven objects on edge-1
kubectl --context edge-1 -n ursa-namespace-template get configmap/ursa-configmap-template endpoints/ursa-endpoints-template
kubectl --context edge-1 -n default get endpointslice.discovery.k8s.io/eps-group-3
kubectl --context edge-1 get apiservice/v1alpha1.testing.example.com prioritylevelconfiguration/system-express-lane flowschema/system-traffic-rule
```

Only the ConfigMap (and its Namespace) is on `edge-1`; the five others are not found:

```
bindingpolicy.control.kubestellar.io/undelivered-kinds created
configmap/ursa-configmap-template condition met
Warning: v1 Endpoints is deprecated in v1.33+; use discovery.k8s.io/v1 EndpointSlice
NAME                      DATA   AGE
ursa-configmap-template   1      109s
Error from server (NotFound): endpoints "ursa-endpoints-template" not found
Error from server (NotFound): endpointslices.discovery.k8s.io "eps-group-3" not found
Error from server (NotFound): apiservices.apiregistration.k8s.io "v1alpha1.testing.example.com" not found
Error from server (NotFound): prioritylevelconfigurations.flowcontrol.apiserver.k8s.io "system-express-lane" not found
Error from server (NotFound): flowschemas.flowcontrol.apiserver.k8s.io "system-traffic-rule" not found
```

#### Step 5 — Look for any report of the five missing objects

```bash
# the BindingPolicy's status: any condition about objects it selected but will not downsync?
kubectl --context wds1 get bindingpolicy undelivered-kinds -o jsonpath='BindingPolicy undelivered-kinds status: {.status}{"\n"}'

# the Binding: the list of objects KubeStellar resolved from the BindingPolicy and will downsync, then its status
kubectl --context wds1 get bindings.control.kubestellar.io undelivered-kinds \
  -o jsonpath='{range .spec.workload.clusterScope[*]}Binding workload: {.resource} {.name}{"\n"}{end}{range .spec.workload.namespaceScope[*]}Binding workload: {.resource} {.namespace}/{.name}{"\n"}{end}Binding status: {.status}{"\n"}'

# any warning event on the WDS
kubectl --context wds1 get events -A --field-selector type=Warning

# the controller log (setup_kubestellar.sh sets verbosity 5): how often each object is named,
# leaving out the line that logs the BindingPolicy itself (it lists the object names)
kubectl --context kind-kubeflex -n wds1-system logs deploy/kubestellar-controller-manager -c manager > ks-controller.log
for o in ursa-configmap-template ursa-endpoints-template eps-group-3 v1alpha1.testing.example.com system-express-lane system-traffic-rule; do
  echo "controller log lines naming $o: $(grep $o ks-controller.log | grep -vc 'Noted BindingPolicy')"
done
# the only trace of the exclusions: one line per excluded API group, at startup
grep 'Ignoring APIResourceList' ks-controller.log | cut -c1-160
```

```
BindingPolicy undelivered-kinds status: {"observedGeneration":1}

Binding workload: namespaces ursa-namespace-template
Binding workload: configmaps ursa-namespace-template/ursa-configmap-template
Binding status: {"observedGeneration":1}

No resources found

controller log lines naming ursa-configmap-template: 9
controller log lines naming ursa-endpoints-template: 0
controller log lines naming eps-group-3: 0
controller log lines naming v1alpha1.testing.example.com: 0
controller log lines naming system-express-lane: 0
controller log lines naming system-traffic-rule: 0

I1201 06:10:20.860045       1 binding-controller.go:410] "Ignoring APIResourceList" logger="Binding" groupVersion="apiregistration.k8s.io/v1"
I1201 06:10:20.863535       1 binding-controller.go:410] "Ignoring APIResourceList" logger="Binding" groupVersion="coordination.k8s.io/v1"
I1201 06:10:20.864113       1 binding-controller.go:410] "Ignoring APIResourceList" logger="Binding" groupVersion="discovery.k8s.io/v1"
I1201 06:10:20.864136       1 binding-controller.go:410] "Ignoring APIResourceList" logger="Binding" groupVersion="flowcontrol.apiserver.k8s.io/v1"
I1201 06:10:20.864168       1 binding-controller.go:410] "Ignoring APIResourceList" logger="Binding" groupVersion="flowcontrol.apiserver.k8s.io/v1beta3"
I1201 06:10:20.864182       1 binding-controller.go:410] "Ignoring APIResourceList" logger="Binding" groupVersion="control.kubestellar.io/v1alpha1"
```

The BindingPolicy and the Binding have no condition, the Binding silently leaves the five objects out, there is no event, and the controller log names only the ConfigMap. The only trace of the exclusions is the startup lines for the excluded API groups; the excluded resource name `endpoints` does not appear at all.

Clean up:

```bash
kubectl --context wds1 delete -f undelivered_policy.yaml -f undelivered_seed.yaml
rm -f ks-controller.log
```

### Expected Behavior

Every object the BindingPolicy selects is downsynced to `edge-1`. If KubeStellar does not downsync some kinds by design, the list is documented, and a selected object that will not be downsynced is reported where the user looks (the BindingPolicy or Binding status, or an event), naming the object and the reason.

### Additional Context

We discovered this bug during our research on testing multi-cluster orchestration systems through differential testing.

KubeStellar snapshot of our run (`kubestellar-snapshot.sh -K ~/.kube/kubeflex -V -Y -L`): `kubestellar-snapshot-undelivered.tar.gz` in the bundle; the full terminal log of the run: `sample_log.txt`.
