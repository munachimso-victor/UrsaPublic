#!/bin/bash
# Recreate an object on the WDS (OLD -> NEW), cut each edge off from the hub the moment the new spec first lands on it,
# keep it cut CUT_S seconds (default 720: two ~5-min agent resyncs), reconnect, and watch AFTER_S more (default 120).
#   usage: ./fight_test.sh OLD.yaml NEW.yaml [ROUNDS]   (default 1; edges and namespace come from policy.yaml)
#   FIELD (env): the field that changes (default .spec.template.spec.containers[0].image)
OLD=$1; NEW=$2; ROUNDS=${3:-1}
[ -f "$OLD" ] && [ -f "$NEW" ] || { echo "usage: $0 OLD.yaml NEW.yaml [ROUNDS]"; exit 1; }
POLICY=$(dirname "$0")/policy.yaml; NS=${NS:-fight}; HUB=${HUB:-kubeflex-w1}
CUT_S=${CUT_S:-720}; AFTER_S=${AFTER_S:-120}; LANDING_S=60; WATCH_S=$((LANDING_S + CUT_S + AFTER_S))
FIELD=${FIELD:-.spec.template.spec.containers[0].image}
EDGES=$(grep -oE 'name: *edge-[a-z0-9-]+' $POLICY | awk '{print $2}')
dry() { kubectl --context wds1 -n $NS create --dry-run=client -f "$1" "${@:2}"; }
OBJ=$(dry "$OLD" -o name); OLD_V=$(dry "$OLD" -o jsonpath="{$FIELD}"); NEW_V=$(dry "$NEW" -o jsonpath="{$FIELD}")
PODS=$(dry "$OLD" -o go-template='{{range $k, $v := .spec.selector.matchLabels}}{{$k}}={{$v}},{{end}}' 2>/dev/null); PODS=${PODS%,}
read -r IP4 IP6 <<< "$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{.GlobalIPv6Address}}{{end}}' $HUB-control-plane)"
TMP=$(mktemp -d)

# cut / reconnect one edge: drop its traffic to and from the hub, inside the edge's Kind node
linkdown() { docker exec -u 0 -i $1-control-plane sh -s >/dev/null 2>&1 <<EOF
for T in iptables ${IP6:+ip6tables}; do \$T -N REPRO_CUT 2>/dev/null; \$T -C FORWARD -j REPRO_CUT 2>/dev/null || \$T -I FORWARD 1 -j REPRO_CUT; done
iptables -A REPRO_CUT -d $IP4 -j DROP; iptables -A REPRO_CUT -s $IP4 -j DROP
${IP6:+ip6tables -A REPRO_CUT -d $IP6 -j DROP; ip6tables -A REPRO_CUT -s $IP6 -j DROP}
conntrack -F 2>/dev/null; true
EOF
}
linkup() { docker exec -u 0 -i $1-control-plane sh -s >/dev/null 2>&1 <<'EOF'
for T in iptables ip6tables; do $T -D FORWARD -j REPRO_CUT 2>/dev/null; $T -F REPRO_CUT 2>/dev/null; $T -X REPRO_CUT 2>/dev/null; done
conntrack -F 2>/dev/null; true
EOF
}
trap 'for e in $EDGES; do linkup $e; done; kill $(jobs -p) 2>/dev/null' EXIT
say() { echo "         $(date +%T)  $*"; }
val() { kubectl --context $1 -n $NS get $OBJ -o jsonpath="{$FIELD}" 2>/dev/null; }

# watch one edge for the whole round; cut it on the first event that carries the new value, reconnect CUT_S later
watch_edge() { local e=$1 f=$2 cut=0
  timeout $WATCH_S kubectl --context $e -n $NS get $OBJ -w --output-watch-events --no-headers \
    -o custom-columns="EV:.type,UID:.object.metadata.uid,OWNERS:.object.metadata.ownerReferences[*].name,VALUE:.object$FIELD" |
  { while read -r ev uid owners v; do
      echo "$(date +%T) $ev $uid $owners $v" >> $f
      if [ $cut = 0 ] && [ "$v" = "$NEW_V" ]; then
        cut=1; linkdown $e; echo "$(date +%T) CUT" >> $f; say "CUT $e on its first landing ($ev, uid ${uid:0:8})"
        ( sleep $CUT_S; linkup $e; echo "$(date +%T) RECONNECT" >> $f; say "RECONNECT $e" ) &
      fi
    done; wait; }; }

# watch one edge's Pods (when the object selects Pods): creations and deletions, with their image
watch_pods() { [ -n "$PODS" ] || return
  timeout $WATCH_S kubectl --context $1 -n $NS get pods -l "$PODS" -w --output-watch-events --no-headers \
    -o custom-columns='EV:.type,NAME:.object.metadata.name,IMAGE:.object.spec.containers[0].image' |
  while read -r ev pod image; do [ "$ev" = MODIFIED ] || echo "$(date +%T) POD $ev $pod $image" >> $2; done; }

# print an edge's events: owners as WDS UIDs, repeated status-only MODIFIED lines dropped
show() { awk '$2=="CUT"||$2=="RECONNECT" { printf "        %s  ---- %s ----\n", $1, ($2=="CUT" ? "link cut" : "link restored"); next }
              $2=="POD" { printf "        %s    Pod %-8s %-36s image=%s\n", $1, ($3=="ADDED" ? "created" : "deleted"), $4, $5; next }
              { o = ""; n = split($4, a, ","); for (i = 1; i <= n; i++) if (match(a[i], /-wds1-/)) o = o " " substr(a[i], RSTART + 6, 8)
                key = $2 $3 $5 o; if ($2 == "MODIFIED" && key == last) next; last = key
                printf "        %s  %-9s uid %.8s  value=%-13s owners:%s\n", $1, $2, $3, $5, o }' $1; }

kubectl --context wds1 create namespace $NS >/dev/null 2>&1
kubectl --context wds1 apply -f $POLICY >/dev/null
echo "fight test: $OBJ  edges: $(echo $EDGES)  $FIELD: $OLD_V -> $NEW_V  rounds=$ROUNDS  cut ${CUT_S}s"
for r in $(seq $ROUNDS); do
  echo "round $r"
  kubectl --context wds1 -n $NS apply -f "$OLD" >/dev/null
  for i in $(seq 120); do ok=1; for e in $EDGES; do [ "$(val $e)" = "$OLD_V" ] || ok=0; done; [ $ok = 1 ] && break; sleep 1; done
  say "OLD on every edge"
  for e in $EDGES; do : > $TMP/r${r}_$e; watch_edge $e $TMP/r${r}_$e & watch_pods $e $TMP/r${r}_$e & done
  sleep 2
  kubectl --context wds1 -n $NS delete -f "$OLD" --cascade=foreground --wait=true >/dev/null
  kubectl --context wds1 -n $NS apply -f "$NEW" >/dev/null
  say "recreated on the WDS: delete -f $OLD, apply -f $NEW"
  wait
  for e in $EDGES; do
    v=$(awk '$2=="POD" { if ($3 == "ADDED" && landed && $5 == old) oldpods++; next }
             $2!="CUT" && $2!="RECONNECT" && $2!="DELETED" { if ($5 == new) landed = 1; if (prev == new && $5 == old) back++; prev = $5 }
             END { printf "%s", (back ? "FIGHT: back to the old value " back " time(s) after the new one landed" : "no fight")
                   if (oldpods) printf "; old-image Pods created after the new value landed: %d", oldpods }' old="$OLD_V" new="$NEW_V" $TMP/r${r}_$e)
    echo "  $e  -> $v"
    show $TMP/r${r}_$e
  done
  kubectl --context wds1 -n $NS delete -f "$NEW" --wait=true >/dev/null
  for i in $(seq 120); do ok=1; for e in $EDGES; do [ -z "$(val $e)" ] || ok=0; done; [ $ok = 1 ] && break; sleep 1; done
done
kubectl --context wds1 delete -f $POLICY >/dev/null
echo "done $(date +%T)"
