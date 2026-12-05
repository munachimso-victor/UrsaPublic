#!/usr/bin/env bash
# Runs the repro non-interactively and prints each command before its output (used to record sample_log.txt).
export KUBECONFIG=${KUBECONFIG:-$HOME/.kube/karmada-repro.config}
K="kubectl --context karmada-apiserver"; M1="kubectl --context kind-member1"; M2="kubectl --context kind-member2"
run(){ echo "\$ $*"; eval "$@" 2>&1; echo; }
echo "######## pvc-protection  $(date '+%F %T')"
run karmadactl version
run $K get clusters
run $K apply -f seed.yaml -f policy.yaml
for m in member1 member2; do   # wait until both PVCs are on the member
  run "timeout 120 bash -c 'until kubectl --context kind-$m -n km-repro get pvc km-pvc km-pvc-control >/dev/null 2>&1; do sleep 2; done'; kubectl --context kind-$m -n km-repro get pvc -o custom-columns=NAME:.metadata.name,FINALIZERS:.metadata.finalizers"
done
run "$K -n km-repro get pvc -o custom-columns=NAME:.metadata.name,FINALIZERS:.metadata.finalizers"
echo "== delete both PVCs on the Karmada API server"
run "date +%T; $K -n km-repro delete pvc km-pvc km-pvc-control --timeout=60s; date +%T"
sleep 60
for c in karmada-apiserver kind-member1 kind-member2; do
  run "kubectl --context $c -n km-repro get pvc -o custom-columns=NAME:.metadata.name,DELETING:.metadata.deletionTimestamp,FINALIZERS:.metadata.finalizers"
done
echo "== the Karmada kube-controller-manager's controllers"
run "kubectl --context kind-karmada-host -n karmada-system get deploy kube-controller-manager -o jsonpath='{.spec.template.spec.containers[0].command}' | grep -o -- '--controllers=[^\\\"]*'"
echo "== clean up: removing the finalizer by hand lets the delete finish, and the member copies go too"
run "$K -n km-repro patch pvc km-pvc --type=merge -p '{\"metadata\":{\"finalizers\":null}}'"
run $M1 wait --for=delete -n km-repro pvc/km-pvc --timeout=120s
run $K delete -f policy.yaml -f seed.yaml --ignore-not-found
