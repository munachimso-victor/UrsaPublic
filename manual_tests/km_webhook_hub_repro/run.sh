#!/usr/bin/env bash
# Runs the repro non-interactively and prints each command before its output (used to record sample_log.txt).
export KUBECONFIG=${KUBECONFIG:-$HOME/.kube/karmada-repro.config}
K="kubectl --context karmada-apiserver"; M1="kubectl --context kind-member1"
run(){ echo "\$ $*"; eval "$@" 2>&1; echo; }
echo "######## webhook-on-karmada-apiserver  $(date '+%F %T')"
run karmadactl version
run $K get clusters
run $K apply -f seed.yaml -f policy.yaml
echo "== the webhook backend runs on member1 and the webhook configuration is there"
run "timeout 120 bash -c 'until $M1 -n ursa-webhook-namespace get deploy ursa-webhook-server >/dev/null 2>&1; do sleep 2; done'"
run $M1 -n ursa-webhook-namespace rollout status deploy/ursa-webhook-server --timeout=300s
run $M1 get mutatingwebhookconfiguration ursa-add-label-webhook
echo "== on the Karmada API server the same webhook is live, but its Service has no backend"
run $K get mutatingwebhookconfiguration ursa-add-label-webhook
run $K -n ursa-webhook-namespace get pods
run $K -n ursa-webhook-namespace get endpointslices
echo "== create an ordinary Pod the webhook covers, on the Karmada API server"
run "date +%T; $K apply -f victim_pod.yaml; date +%T"
echo "== the same Pod applied directly on member1: admitted, and the webhook adds its label"
run $M1 apply -f victim_pod.yaml
run "$M1 -n ursa-webhook-namespace get pod ursa-webhook-victim-add -o jsonpath='added-label={.metadata.labels.added-label}{\"\\n\"}'"
echo "== the Karmada API server's admission plugins"
run "kubectl --context kind-karmada-host -n karmada-system get deploy karmada-apiserver -o jsonpath='{.spec.template.spec.containers[0].command}' | tr ',' '\\n' | grep -i admission"
echo "== clean up"
run $M1 delete -f victim_pod.yaml --ignore-not-found
run $K delete -f policy.yaml -f seed.yaml --ignore-not-found
