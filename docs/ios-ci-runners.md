# iOS CI runners

The iOS jobs run on self-hosted Mac runners. GitHub has no runner priority: a job
goes to any idle runner whose labels include all of the job's `runs-on` labels,
and which one is not specified. Control placement with labels instead.

| Label | Jobs | Runners |
|---|---|---|
| `ledger-ios` | every iOS job in `ci.yml` when the maintainer's Mac is off | the always-on Mac and any laptop a maintainer switches on |
| `ledger-ios-local` | every iOS job in `ci.yml` while that runner is online | the maintainer's own Mac only |
| `ledger-ios-release` | the IPA build and the TestFlight upload in `ios-release.yml` | the always-on Mac only |

## Preferring the maintainer's Mac

`ci.yml` asks the maintainer's Mac first. The `mac_probe` job, a single `echo`,
waits for the `ledger-ios-local` runner while `mac_pick` watches the run's jobs
for up to 45 seconds with the workflow's own token. If the probe starts, the
Mac is online and idle, and every iOS job of the run goes to it, one at a time
on its warm cache. Otherwise (the Mac is off, asleep or busy) they go to any
`ledger-ios` runner. The choice appears as a notice and in the job summary. No
extra token or setting is needed.

- A probe the Mac never picks up stays queued until the Mac comes back (it
  then runs the `echo`) or the run is cancelled. `Gate` does not wait for it.
- Set the repository variable `MAC_RUNNER_PREFERENCE=any` to skip the probe
  and let any `ledger-ios` runner take the jobs.
- "Re-run failed jobs" keeps the earlier choice. If that Mac is now off,
  re-run all jobs so the probe runs again.

## Adding a laptop runner

Register it with the label `ledger-ios` only, in its own directory, and do not run
`./svc.sh install`: it should not start at login.

```bash
./config.sh --url https://github.com/<owner>/<repo> --token <registration token> \
  --name <hostname> --labels ledger-ios --unattended
./run.sh    # start; Ctrl+C to stop
```

A runner that is off simply leaves its jobs to the other one. Each machine keeps
its own `ledger-ci-cache` (DerivedData, the LedgerCore and Beancount frameworks),
so the first job on a laptop builds cold. Keep the same Xcode as the always-on
Mac, since `select-xcode.sh` picks the newest one installed.

## Slim simulators

Before each iOS job, `.github/scripts/slim-simulator.sh` uses
[simslim](https://github.com/MobAI-App/simslim) to switch off the simulator's
background services the app does not need, with the profile in
`e2e/simulator-profile.json`, so the simulator uses about 0.7 GB instead of 2.5
GB. Runners need no setup: the script builds the pinned simslim version with
`go install` into `ledger-ci-cache/tools/` the first time a runner needs it (a
few seconds), and reuses it after that. To move to a new simslim, change
`simslim_version` in the script. If the build fails, the job keeps a stock
simulator and still passes.
