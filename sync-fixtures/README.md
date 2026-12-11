# Sync conflict cases (shared by iOS and Android)

Cloud sync plan, section 6, cases C1–C18. Both apps run every file in `cases/` through their own
two-device test runner (iOS `FinovaTests/Sync/SyncFixtureTests.swift`, Android
`app/src/test/.../sync/SyncFixtureTest.kt`). One file, one case. If a case fails on one app only,
the two merge cores differ: fix the code, not the case.

The files are made by a script in the step 4 session; edit them by hand from now on.
No real data in any case.

## Start

| Key | Meaning |
|---|---|
| `devices` | Name → `{account, synced, rows}`. `synced: true`: the device has the `shared` rows and its first full pull is done. `synced: false`: a new device. `rows`: rows made on this device and not sent yet. |
| `cloudAccount` | The account the cloud space belongs to, or `null` for an empty cloud. |
| `shared` | Rows already on the cloud and on every synced device, with one clock from device `0000000c`. |
| `settings` | Optional: `pageSize` (default 500), `pushBatchSize` (default 100). |

A row: `{t, id, v}`. `t` is the wire table name, `v` the field values (numbers, text, true/false, null).

## Time

Every step moves the shared wall clock 1 second ahead (start: `1765300000000` ms).
Device ids: `A` = `0000000a`, `B` = `0000000b`.

## Steps (`op`)

| op | Does |
|---|---|
| `edit` | `on`, `t`, `id`, `set`: change fields. Each gets a new clock and is not sent yet. |
| `insert` | `on`, `t`, `id`, `v`: a new row. |
| `delete` / `undelete` | `on`, `t`, `id`: sets `_deleted` to true / false. |
| `generate` | Like `insert`, but only after the device's first full pull (rule R2). Before it, nothing happens. |
| `seed` | `on`, `t`, `prefix`, `count`: rows `S0001`… with `{title: "Seed n", amount: n}`. |
| `editMany` / `deleteMany` | The first `count` seeded rows of `prefix`. |
| `dedupe` | `on`, `t`, `ids`: keeps the smallest id, deletes the others (iOS duplicate cleanup rule). |
| `sync` | `on`: pull, then send. Options: `confirmDeletes`, `stopAfterPages`, `stopAfterPushBatches` (the app stops there). `result`: expected status, default `ok`. Others: `interrupted`, `needsConfirmation`, `accountMismatch`. |
| `clockOffset` | `on`, `ms`: the device's clock runs this far ahead. |
| `backup` / `restoreAll` | `on`, `name`: a named copy of the device; restore it to all devices. |
| `switchAccount` | `on`, `account`, `rows`: the device signs in to another account (a separate local database). |
| `check` | `expect`, checked at this point. |

## Checks (`expect`)

Each check has `on` (`A`, `B` or `cloud`) and one of:
- `t`, `id`, optional `v` (these fields have these values) and `deleted`.
- `t` and `live` / `all` / `deleted`: row counts. `missing`: this id is not there.
- `backups`: automatic backups taken. `firstPullDone`. `sideJobs`: ids the follow-up jobs saw.
- `pulledRows` / `pulledPages`: received in pulls. `writesBy` (cloud): rows each device sent.
