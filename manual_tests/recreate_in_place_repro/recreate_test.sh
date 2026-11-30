#!/bin/bash
# Recreate an object on the WDS ROUNDS times and report, per edge, whether it was recreated or updated in place.
#   usage: ./recreate_test.sh delete+create|replace POLICY.yaml OLD.yaml NEW.yaml [ROUNDS]   (default 10)
# Verdicts: RECREATED (delete then create), IN PLACE (update), PAST LIFE (update then delete).
METHOD=$1; POLICY=$2; OLD=$3; NEW=$4; ROUNDS=${5:-10}
if [[ ! $METHOD =~ ^(delete\+create|replace)$ ]] || [ ! -f "$POLICY" ] || [ ! -f "$OLD" ] || [ ! -f "$NEW" ]; then
  echo "usage: $0 delete+create|replace POLICY.yaml OLD.yaml NEW.yaml [ROUNDS]"; exit 1; fi
NS=${NS:-recreate}
EDGES=$(grep -oE 'name: *edge-[0-9]+' "$POLICY" | awk '{print $2}' | tr '\n' ' ')
OBJS=$(kubectl --context wds1 -n $NS create --dry-run=client -o name -f "$OLD")     # e.g. statefulset.apps/recreate-sts
FIELD=$(cat "$(dirname "$OLD")/field.txt" 2>/dev/null)                              # e.g. .data.VALUE
TMP=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null' EXIT                                             # stop any watch on exit / Ctrl+C
declare -A W0 W1 E0 TALLY

k()       { kubectl --context $1 -n $NS "${@:2}"; }
wds_uid() { k wds1 get $1 -o jsonpath='{.metadata.uid}' 2>/dev/null; }          # wds_uid OBJ
e_uid()   { k $1 get $2 -o jsonpath='{.metadata.uid}' 2>/dev/null; }            # e_uid EDGE OBJ
e_owners(){ k $1 get $2 -o jsonpath='{.metadata.ownerReferences[*].name}' 2>/dev/null; }
say()     { echo "         $(date +%T)  $*"; }
key()     { echo "r${r}_$1_${2//[^a-zA-Z0-9]/_}"; }                              # events file of this round, EDGE, OBJ
# wait_all CHECK : up to 120 s until CHECK EDGE OBJ holds for every edge and object
wait_all() { for i in $(seq 240); do ok=1; for e in $EDGES; do for o in $OBJS; do $1 $e $o || ok=0; done; done
               [ $ok = 1 ] && return 0; sleep 0.5; done; return 1; }
has_old() { [[ "$(e_owners $1 $2)" == *"-wds1-${W0[$2]}"* ]]; }
gone()    { [ -z "$(e_uid $1 $2)" ]; }
# show EVENTS : one line per change of uid / value / owners (status-only updates are skipped)
show() { awk -v f="$FIELD" '{ o = ""; n = split($3, a, ",");
                for (i = 1; i <= n; i++) if (match(a[i], /-wds1-/)) o = o " " substr(a[i], RSTART + 6, 8)
                v = (f != "") ? sprintf("  %s=%s", f, $4) : ""
                key = $2 v o }
              $1 != "MODIFIED" || key != last { printf "        %-9s uid %.8s%s  owners:%s\n", $1, $2, v, o }
              { last = key }' $1; }
# verdict EVENTS OLD_EDGE_UID NEW_WDS_UID
verdict() { awk -v old=$2 -v w1=${3:0:8} '
              $1 == "DELETED" { d = 1 }
              !d && $2 == old && index($3, "-wds1-" w1) { taken = 1 }
              END { if (!d) print "IN PLACE"; else if (taken) print "PAST LIFE"; else print "RECREATED" }' $1; }

k wds1 get namespace $NS >/dev/null 2>&1 || kubectl --context wds1 create namespace $NS >/dev/null
kubectl --context wds1 apply -f "$POLICY" >/dev/null
echo "recreate test: method=$METHOD  rounds=$ROUNDS  policy=$POLICY  edges: $EDGES"
echo "  objects: $(echo $OBJS)  (namespace $NS)   OLD=$OLD  NEW=$NEW${FIELD:+  changed field: $FIELD}"

for r in $(seq $ROUNDS); do
  echo "round $r"
  say "create OLD on the WDS"
  k wds1 apply -f "$OLD" >/dev/null
  for o in $OBJS; do W0[$o]=$(wds_uid $o | cut -c1-8); done
  wait_all has_old || say "not every edge has OLD after 120 s"
  for e in $EDGES; do for o in $OBJS; do E0[$e$o]=$(e_uid $e $o); done; done
  for o in $OBJS; do say "OLD $o: WDS ${W0[$o]}, edges:$(for e in $EDGES; do printf ' %s=%.8s' $e "${E0[$e$o]}"; done)"; done

  for e in $EDGES; do for o in $OBJS; do
    kubectl --context $e -n $NS get $o -w --output-watch-events --no-headers \
      -o custom-columns="EVENT:.type,UID:.object.metadata.uid,OWNERS:.object.metadata.ownerReferences[*].name${FIELD:+,VALUE:.object$FIELD}" \
      > $TMP/$(key $e $o) 2>/dev/null &
  done; done
  sleep 2

  if [ "$METHOD" = delete+create ]; then
    say "recreate on the WDS: delete -f OLD --cascade=foreground --wait=true ; apply -f NEW"
    k wds1 delete -f "$OLD" --cascade=foreground --wait=true >/dev/null
    k wds1 apply -f "$NEW" >/dev/null
  else
    say "recreate on the WDS: replace --force -f NEW"
    k wds1 replace --force -f "$NEW" >/dev/null
  fi
  for o in $OBJS; do W1[$o]=$(wds_uid $o | cut -c1-8); say "NEW $o: WDS ${W0[$o]} -> ${W1[$o]}"; done
  say "wait 45 s"
  sleep 45
  kill $(jobs -p) 2>/dev/null; wait 2>/dev/null

  for e in $EDGES; do for o in $OBJS; do
    V=$(verdict $TMP/$(key $e $o) "${E0[$e$o]}" "${W1[$o]}"); TALLY[$o|$V]=$(( ${TALLY[$o|$V]:-0} + 1 ))
    echo "  $e  $o  -> $V"
    show $TMP/$(key $e $o)
  done; done

  say "clean up: delete on the WDS, wait until every edge is empty"
  k wds1 delete -f "$NEW" --wait=true >/dev/null 2>&1
  wait_all gone || say "not every edge is empty after 120 s"
done

kubectl --context wds1 delete -f "$POLICY" >/dev/null
rm -rf $TMP
N=$(( ROUNDS * $(echo $EDGES | wc -w) ))
echo "TALLY (method=$METHOD, policy=$POLICY, $N edge results per object)"
for o in $OBJS; do
  echo "  $o:$(for v in "IN PLACE" "PAST LIFE" "RECREATED"; do printf ' %s %s,' "$v" "${TALLY[$o|$v]:-0}"; done)"
done
