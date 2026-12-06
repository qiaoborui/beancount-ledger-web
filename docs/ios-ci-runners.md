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

`ci.yml`'s plan job picks the runner. While a runner labelled
`ledger-ios-local` is online, every iOS job of that run goes to it (one at a
time, on its warm cache); otherwise they go to any `ledger-ios` runner. The
choice appears as a notice and in the plan summary.

- Reading runner status needs the secret `RUNNER_STATUS_TOKEN`: a fine-grained
  token for this repository with **Administration: read-only** and nothing
  else. Without it the plan falls back to `ledger-ios`, as before.
- Set the repository variable `MAC_RUNNER_PREFERENCE=any` to stop preferring
  the maintainer's Mac without removing the label.
- The pick happens when the run starts. If the Mac goes offline after that, its
  queued jobs wait for it: re-run the workflow, which picks again.

Release jobs sign, hold secrets and must not stop halfway, so they never run on a
laptop that can sleep or be switched off. Do not add `ledger-ios-release` to a
laptop.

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
