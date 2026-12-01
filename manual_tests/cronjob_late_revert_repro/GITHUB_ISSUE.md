# GitHub-ready text for kubestellar/kubestellar

**Suggested title:**

`[Bug]: Late state reconciliation lets a CronJob launch a Job from an edge change that blocks the CronJob for good`

### Describe the bug

Hi KubeStellar Maintainers,

Good Evening!

We noticed a behaviour similar to #4068, where KubeStellar does not immediately revert a change made on an edge, and this lets the edge's controllers take irreversible actions in the meantime. The time gap of about 20 seconds to 5 minutes that KubeStellar takes to revert a change is harmful with a CronJob, because a CronJob is time-sensitive: whatever its template on the edge says at the scheduled minute is what runs, and a Job, once started, is not undone by reverting the template. So a revert has to be immediate to matter.

We show this with two samples in our reproduction of the bug: a short-lived Job that completes and does its irreversible damage, and a long-lived Job that blocks the corrected Job from running (when `concurrencyPolicy` is set to `Forbid`). For as long as the long-running Job runs, the corrected template does not matter.

### Details

**Why it happens.** The work agent re-applies the objects it manages periodically, not when they change on the edge, so a change made on the edge lives until the next re-apply. A CronJob controller creates each Job from the job template that is current at the scheduled time, and the Job is a separate object that KubeStellar did not downsync: reverting the CronJob's template does not touch it. This causes two kinds of harm. First, whatever a Job launched from the changed template does, it does in full, even if it is short (deleting data, writing to a database, calling another system): the revert changes the CronJob, not the actions of a Job that already ran. Second, with `concurrencyPolicy: Forbid` the controller skips a scheduled run while a Job of the CronJob is still running, so a Job that never ends blocks all later runs. Our reproduction shows the second, because it is visible and lasts.

In our reproduction, the CronJob (`concurrencyPolicy: Forbid`) runs every minute, and we show both harms. First we change its script on `edge-1` to a short one (`echo edge-script ran`): a Job runs it to completion before KubeStellar reverts the template, and its log stays as proof that the edge's script ran. Then we change the script to `sleep infinity`: the next run creates a Job that never ends, KubeStellar reverts the template later, and no Job runs the WDS's `echo ok` again, while the Work reports success.

**Related.** The same late revert, with a StatefulSet that is left broken for good, is our issue #4068.

The standard Kubernetes approach for controllers is to open a watch on the objects they manage, so that when a change occurs it can be reverted immediately. If the work agent watched the objects it applied, it would see the drift and revert it at once, before the CronJob controller launches any Job from the changed template, short or long. Karmada, another multi-cluster orchestrator, does this: it watches the objects it propagated to a member cluster and reverts a change to them immediately, which prevents this kind of bug.

### Steps To Reproduce

Self-contained bundle (same layout as the previous issues):

`manual_tests/cronjob_late_revert_repro/`

Test folder: [cronjob_late_revert_repro](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/cronjob_late_revert_repro)

Sample Log: [cronjob_late_revert_repro Sample log](https://github.com/munachimso-victor/UrsaPublic/tree/main/manual_tests/cronjob_late_revert_repro/sample_log.txt)

Full copy/paste steps: `REPRO.txt` in that folder.

**Repro shape:** Ursa's seed objects (`cronjob_seed.yaml`): a namespace `ursa-namespace-template` and a CronJob `ursa-cronjob-basic` (`busybox:1.36`, command `sh -c "echo ok"`, `concurrencyPolicy: Forbid`, history limits 1, here scheduled every minute), downsynced to `edge-1` (`cronjob_policy.yaml`). On `edge-1` the script is changed twice, each time waiting for KubeStellar's revert: first to a short script (`echo edge-script ran`), then to `sleep infinity`.

#### Step 1 — Host prereqs

```bash
cd /path/to/manual_tests/cronjob_late_revert_repro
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

#### Step 3 — Create the CronJob on the WDS and downsync it

```bash
kubectl --context wds1 apply -f cronjob_seed.yaml
kubectl --context wds1 apply -f cronjob_policy.yaml

kubectl --context edge-1 wait --for=create -n ursa-namespace-template cronjob/ursa-cronjob-basic --timeout=120s
```

```
namespace/ursa-namespace-template created
cronjob.batch/ursa-cronjob-basic created
bindingpolicy.control.kubestellar.io/cronjob-late-revert created
cronjob.batch/ursa-cronjob-basic condition met
```

#### Step 4 — Watch the CronJob and its Jobs on the edge

In a second terminal, leave this running (one block every 20 s: the CronJob's script, its running Jobs and last successful run, then each Job with its creation time, script and state):

```bash
while true; do
  # the script of the CronJob's template (third element of the command), the Jobs it counts as running, its last success
  echo "$(date +%T)  $(kubectl --context edge-1 -n ursa-namespace-template get cronjob ursa-cronjob-basic \
    -o jsonpath='CronJob script: {.spec.jobTemplate.spec.template.spec.containers[0].command[2]}  active: {.status.active[*].name}  lastSuccessfulTime: {.status.lastSuccessfulTime}')"
  # one line per Job: name, creation time, its script, active / succeeded counts
  kubectl --context edge-1 -n ursa-namespace-template get jobs \
    -o jsonpath='{range .items[*]}            job {.metadata.name}  created {.metadata.creationTimestamp}  script {.spec.template.spec.containers[0].command[2]}  active {.status.active}  succeeded {.status.succeeded}{"\n"}{end}'
  sleep 20
done
```

Wait until at least one Job with the script `echo ok` has succeeded.

#### Step 5 — A short script changed on the edge runs in full

In the first terminal, shortly after a full minute (so the next scheduled run is about a minute away):

```bash
date +%T; kubectl --context edge-1 -n ursa-namespace-template patch cronjob ursa-cronjob-basic --type=json \
  -p '[{"op":"replace","path":"/spec/jobTemplate/spec/template/spec/containers/0/command/2","value":"echo edge-script ran"}]'
```

```
11:11:59
cronjob.batch/ursa-cronjob-basic patched
```

In the watch (our run): at the next three full minutes (11:12, 11:13, 11:14) a Job with the script `echo edge-script ran` is created and succeeds; KubeStellar reverts the script to `echo ok` only between 11:14:42 and 11:15:02, about 3 minutes after the change. If the script is back before the next full minute (no Job with the edge's script), run Step 5 again.

```
11:11:41  CronJob script: echo ok  active:   lastSuccessfulTime: 2026-12-01T17:11:03Z
            job ursa-cronjob-basic-29935751  created 2026-12-01T17:11:00Z  script echo ok  active   succeeded 1
11:12:01  CronJob script: echo edge-script ran  active: ursa-cronjob-basic-29935752  lastSuccessfulTime: 2026-12-01T17:11:03Z
            job ursa-cronjob-basic-29935751  created 2026-12-01T17:11:00Z  script echo ok  active   succeeded 1
            job ursa-cronjob-basic-29935752  created 2026-12-01T17:12:00Z  script echo edge-script ran  active 1  succeeded
11:12:21  CronJob script: echo edge-script ran  active:   lastSuccessfulTime: 2026-12-01T17:12:03Z
            job ursa-cronjob-basic-29935752  created 2026-12-01T17:12:00Z  script echo edge-script ran  active   succeeded 1
...
11:14:42  CronJob script: echo edge-script ran  active:   lastSuccessfulTime: 2026-12-01T17:14:03Z
            job ursa-cronjob-basic-29935754  created 2026-12-01T17:14:00Z  script echo edge-script ran  active   succeeded 1
11:15:02  CronJob script: echo ok  active: ursa-cronjob-basic-29935755  lastSuccessfulTime: 2026-12-01T17:14:03Z
            job ursa-cronjob-basic-29935754  created 2026-12-01T17:14:00Z  script echo edge-script ran  active   succeeded 1
            job ursa-cronjob-basic-29935755  created 2026-12-01T17:15:00Z  script echo ok  active 1  succeeded
11:15:23  CronJob script: echo ok  active:   lastSuccessfulTime: 2026-12-01T17:15:03Z
            job ursa-cronjob-basic-29935755  created 2026-12-01T17:15:00Z  script echo ok  active   succeeded 1
```

The edge's script ran in full three times: whatever it did cannot be undone by the revert.

#### Step 6 — A script that never ends blocks the CronJob for good

Again in the first terminal, shortly after a full minute:

```bash
date +%T; kubectl --context edge-1 -n ursa-namespace-template patch cronjob ursa-cronjob-basic --type=json \
  -p '[{"op":"replace","path":"/spec/jobTemplate/spec/template/spec/containers/0/command/2","value":"sleep infinity"}]'
```

```
11:16:07
cronjob.batch/ursa-cronjob-basic patched
```

In the watch (our run): at 11:17 a Job with the script `sleep infinity` is created and keeps running; KubeStellar reverts the script to `echo ok` between 11:19:45 and 11:20:05, but that Job is still active, no new Job is created at any following minute, and `lastSuccessfulTime` stays at 17:16:03Z (11:16:03). If the script is back before the next full minute (no Job with `sleep infinity`), run Step 6 again.

```
11:16:03  CronJob script: echo ok  active:   lastSuccessfulTime: 2026-12-01T17:16:03Z
            job ursa-cronjob-basic-29935756  created 2026-12-01T17:16:00Z  script echo ok  active   succeeded 1
11:16:23  CronJob script: sleep infinity  active:   lastSuccessfulTime: 2026-12-01T17:16:03Z
            job ursa-cronjob-basic-29935756  created 2026-12-01T17:16:00Z  script echo ok  active   succeeded 1
11:17:03  CronJob script: sleep infinity  active: ursa-cronjob-basic-29935757  lastSuccessfulTime: 2026-12-01T17:16:03Z
            job ursa-cronjob-basic-29935756  created 2026-12-01T17:16:00Z  script echo ok  active   succeeded 1
            job ursa-cronjob-basic-29935757  created 2026-12-01T17:17:00Z  script sleep infinity  active 1  succeeded
...
11:19:45  CronJob script: sleep infinity  active: ursa-cronjob-basic-29935757  lastSuccessfulTime: 2026-12-01T17:16:03Z
            job ursa-cronjob-basic-29935756  created 2026-12-01T17:16:00Z  script echo ok  active   succeeded 1
            job ursa-cronjob-basic-29935757  created 2026-12-01T17:17:00Z  script sleep infinity  active 1  succeeded
11:20:05  CronJob script: echo ok  active: ursa-cronjob-basic-29935757  lastSuccessfulTime: 2026-12-01T17:16:03Z
            job ursa-cronjob-basic-29935756  created 2026-12-01T17:16:00Z  script echo ok  active   succeeded 1
            job ursa-cronjob-basic-29935757  created 2026-12-01T17:17:00Z  script sleep infinity  active 1  succeeded
...
11:26:28  CronJob script: echo ok  active: ursa-cronjob-basic-29935757  lastSuccessfulTime: 2026-12-01T17:16:03Z
            job ursa-cronjob-basic-29935756  created 2026-12-01T17:16:00Z  script echo ok  active   succeeded 1
            job ursa-cronjob-basic-29935757  created 2026-12-01T17:17:00Z  script sleep infinity  active 1  succeeded
```

#### Step 7 — The state on the edge after the revert

```bash
# the CronJob's template is the WDS's again; the Job it still counts as running; its last success
kubectl --context edge-1 -n ursa-namespace-template get cronjob ursa-cronjob-basic \
  -o jsonpath='CronJob script: {.spec.jobTemplate.spec.template.spec.containers[0].command[2]}{"\n"}active: {.status.active[*].name}{"\n"}lastScheduleTime: {.status.lastScheduleTime}{"\n"}lastSuccessfulTime: {.status.lastSuccessfulTime}{"\n"}'

# the Jobs on the edge, with the script each one runs
kubectl --context edge-1 -n ursa-namespace-template get jobs \
  -o custom-columns='NAME:.metadata.name,CREATED:.metadata.creationTimestamp,SCRIPT:.spec.template.spec.containers[0].command[2],ACTIVE:.status.active,SUCCEEDED:.status.succeeded'

# the last writes to the CronJob: the work agent's revert and when it happened
kubectl --context edge-1 -n ursa-namespace-template get cronjob ursa-cronjob-basic --show-managed-fields \
  -o jsonpath='{range .metadata.managedFields[*]}{.manager} {.operation} {.time}{"\n"}{end}'

# the Work for the CronJob
WORK=$(kubectl --context its1 -n edge-1 get manifestworks \
  -o jsonpath='{range .items[?(@.spec.workload.manifests[0].kind=="CronJob")]}{.metadata.name}{end}')
kubectl --context its1 -n edge-1 get manifestwork $WORK \
  -o jsonpath='{range .status.conditions[*]}Work status for edge-1: {.type}={.status} {.message}{"\n"}{end}'
```

```
CronJob script: echo ok
active: ursa-cronjob-basic-29935757
lastScheduleTime: 2026-12-01T17:17:00Z
lastSuccessfulTime: 2026-12-01T17:16:03Z

NAME                          CREATED                SCRIPT           ACTIVE   SUCCEEDED
ursa-cronjob-basic-29935756   2026-12-01T17:16:00Z   echo ok          <none>   1
ursa-cronjob-basic-29935757   2026-12-01T17:17:00Z   sleep infinity   1        <none>

kube-controller-manager Update 2026-12-01T17:17:00Z
work-agent Update 2026-12-01T17:19:54Z

Work status for edge-1: Applied=True Apply manifest work complete
Work status for edge-1: Available=True All resources are available
```

The CronJob's script is `echo ok` again, and the work agent's revert is its last write (`work-agent Update` at 17:19:54Z = 11:19:54 local, 3 min 47 s after the change), but the Job with `sleep infinity` is still active, `lastScheduleTime` is 17:17:00Z (no run has been scheduled since that Job), and `lastSuccessfulTime` is 17:16:03Z, from before the change. The Work reports `Applied=True` and `Available=True`. The watch above shows the same state through 11:26:28: no Job has run the WDS's script since 11:16.

Clean up: `kubectl --context wds1 delete -f cronjob_policy.yaml -f cronjob_seed.yaml`

### Expected Behavior

A change made on the edge to a downsynced CronJob is reverted when it happens, before the CronJob controller launches a Job from it, so every Job on `edge-1` runs the WDS's script `echo ok` and the CronJob keeps running every minute.

### Additional Context

We discovered this bug during our research on testing multi-cluster orchestration systems through differential testing.

KubeStellar snapshot of our run (`kubestellar-snapshot.sh -K ~/.kube/kubeflex -V -Y -L`): `kubestellar-snapshot-late-cronjob.tar.gz` in the bundle; the full terminal log of the run: `sample_log.txt`.
