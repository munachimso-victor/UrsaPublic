#!/usr/bin/env bash
# Karmada v1.19.1 on Kind: a host cluster running the Karmada control plane (`karmadactl init`) and two member
# clusters, member1 and member2, registered in Pull mode (`karmadactl register`, karmada-agent on the member).
# Kubernetes v1.36.1 on every Kind node. Everything goes into one kubeconfig, $KCFG, with the contexts
#   karmada-apiserver   (the Karmada API server: create resources and policies here)
#   kind-karmada-host   (the host cluster that runs the Karmada control plane)
#   kind-member1, kind-member2
#
# Needs: docker, kind (>= 0.27), kubectl, karmadactl v1.19.1, e.g.
#   curl -s https://raw.githubusercontent.com/karmada-io/karmada/master/hack/install-cli.sh | sudo INSTALL_CLI_VERSION=1.19.1 bash
#
# Usage:  ./setup_karmada.sh            then  export KUBECONFIG=$HOME/.kube/karmada-repro.config
#         ./setup_karmada.sh teardown   deletes the three Kind clusters and $DATA
set -euo pipefail

NODE_IMAGE=${NODE_IMAGE:-kindest/node:v1.36.1}
KCFG=${KCFG:-$HOME/.kube/karmada-repro.config}
DATA=${DATA:-$HOME/.karmada-repro}
CLUSTERS="karmada-host member1 member2"

if [ "${1:-}" = teardown ]; then
  for c in $CLUSTERS; do kind delete cluster --name "$c" --kubeconfig "$KCFG" || true; done
  rm -rf "$DATA" "$KCFG"
  exit 0
fi

karmadactl version | grep -q 'GitVersion:"v1.19.1"' || { echo "karmadactl v1.19.1 needed"; exit 1; }
mkdir -p "$(dirname "$KCFG")" "$DATA"

for c in $CLUSTERS; do
  kind create cluster --name "$c" --image "$NODE_IMAGE" --kubeconfig "$KCFG" --wait 180s
done

# karmadactl init refuses a node that still carries the not-ready taint, even for a second after `kind --wait`.
kubectl --kubeconfig "$KCFG" --context kind-karmada-host wait --for=condition=Ready node --all --timeout=180s
until [ -z "$(kubectl --kubeconfig "$KCFG" --context kind-karmada-host get nodes \
        -o jsonpath='{.items[*].spec.taints[?(@.key=="node.kubernetes.io/not-ready")].key}')" ]; do sleep 2; done

karmadactl init --kubeconfig "$KCFG" --context kind-karmada-host \
  --karmada-data "$DATA" --karmada-pki "$DATA/pki" --wait-component-ready-timeout=300

# One kubeconfig with the karmada-apiserver context too.
KUBECONFIG="$KCFG:$DATA/karmada-apiserver.config" kubectl config view --flatten > "$KCFG.tmp" && mv "$KCFG.tmp" "$KCFG"

for m in member1 member2; do
  REG=$(karmadactl token create --print-register-command --kubeconfig "$KCFG" --karmada-context karmada-apiserver \
        | grep '^karmadactl register')
  $REG --kubeconfig "$KCFG" --context "kind-$m" --cluster-name "$m"
done

# The agent creates the Cluster object a moment after `karmadactl register` returns: wait for it to exist first.
kubectl --kubeconfig "$KCFG" --context karmada-apiserver wait --for=create cluster/member1 cluster/member2 --timeout=300s
kubectl --kubeconfig "$KCFG" --context karmada-apiserver wait --for=condition=Ready cluster/member1 cluster/member2 --timeout=300s
kubectl --kubeconfig "$KCFG" --context karmada-apiserver get clusters
echo
echo "Ready. Now:  export KUBECONFIG=$KCFG"
