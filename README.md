# hybrid-infra-lab

A self-contained lab that reproduces a small **hybrid production platform**
on a laptop: a Kubernetes cluster running a stateless API, a **highly available
MySQL tier outside the cluster** (the way databases often stay on bare metal),
and the monitoring around both. Everything is code: **Terraform** provisions it,
**Ansible** configures MySQL replication, **Helm** packages the application,
**Prometheus/Grafana** observe it and **GitHub Actions** checks every change.

```
             ┌─────────────── kind cluster (1 control plane + 2 workers) ───────────────┐
 browser ──► │  API (FastAPI, 2 replicas) ──► Redis (cache)                              │
  :8088      │      │ writes               │ reads                                       │
             │      ▼                      ▼                                             │
             │  Service mysql-writer   Service mysql-reader   (selector-less Services +  │
             │      │                      │                  EndpointSlices)            │
             │  kube-prometheus-stack (Prometheus, Grafana :3000, Alertmanager)          │
             │  mysqld_exporter × 2 ── ServiceMonitors ── PrometheusRules                │
             └──────┼──────────────────────┼────────────────────────────────────────────┘
                    ▼                      ▼
              ┌───────────┐  GTID + TLS  ┌───────────┐
              │  mysql-1  │ ───────────► │  mysql-2  │     MySQL 8.4, outside Kubernetes
              │  primary  │  replication │  replica  │     (super_read_only)
              └───────────┘              └───────────┘
```

## Run it

The only requirement is **Docker** (Docker Desktop on Windows/macOS). Terraform,
Ansible, Helm, kubectl and kind run inside a pinned *toolbox* container.

```bash
./scripts/lab.sh up          # Linux / macOS / Git Bash
.\scripts\lab.ps1 up         # Windows PowerShell
```

`up` provisions everything, configures replication, waits for the rollout and
runs a smoke test (write on the primary → read from the replica → read from cache).

| What | Where |
|---|---|
| API | http://localhost:8088/notes |
| Grafana (user `admin`) | http://localhost:3000, dashboard *Hybrid infra lab - API & MySQL* |
| Prometheus | http://localhost:9090 (Status → Targets, Alerts) |
| kubectl from the host | `kubectl --kubeconfig .kube/config get pods -A` |

After a Docker Desktop restart, run `restart`: Docker may give the MySQL
containers new IPs, and `restart` re-applies Terraform so the EndpointSlices
follow them, then runs the smoke test.

Other targets: `status`, `restart`, `configure`, `smoke`, `failover`, `failover-finish`, `lint`, `down`
(`./scripts/lab.sh help`).

## What each layer does

### Terraform – `terraform/`
- Creates the **kind** cluster (3 nodes, NodePorts mapped to the host).
- Creates the two **MySQL 8.4** nodes with binlog + GTID on the same Docker network
  as the cluster, with health checks and persistent volumes.
- Generates every credential with `random_password` (nothing hard-coded, nothing
  committed) and writes the Ansible inventory (`0600`, git-ignored).
- Installs **kube-prometheus-stack** and one **mysqld_exporter** per node with Helm.
- Builds the API image, tags it with a hash of the source (a code change ⇒ new
  tag ⇒ rolling update), loads it into the nodes and deploys the chart.

### Ansible – `ansible/`
- `site.yml` – idempotent MySQL setup:
  - primary: replication, application and monitoring users, each with the
    **least privilege** it needs (the app only gets DML/DDL on its own schema);
  - replica: GTID auto-positioning over **TLS**, then `read_only` + `super_read_only`;
  - users and schema are only created on the primary and reach the replica
    *through replication*, so both nodes stay identical;
  - finishes with an **end-to-end check**: writes a marker on the primary and
    waits until the replica returns it.
- `failover.yml` – **planned failover**: freezes the primary, waits until the
  replica has applied the primary's whole GTID set (`GTID_SUBSET`, so no
  transaction is lost), then promotes it.

### Helm – `helm/api/`
- Deployment with **liveness** (`/healthz`, process only) and **readiness**
  (`/readyz`, MySQL writer + reader + Redis) probes: a pod only gets traffic
  when its dependencies answer.
- Zero-downtime rollouts (`maxUnavailable: 0`), **PodDisruptionBudget**,
  pod anti-affinity across nodes, optional HPA.
- Hardened pods: non-root, read-only root filesystem, no capabilities, seccomp.
- The external MySQL tier is exposed in-cluster as `mysql-writer` /
  `mysql-reader` (Services without selector + **EndpointSlices**): a failover
  changes an IP in the release, not the application.
- **ServiceMonitor**, **PrometheusRules** (API error rate, no ready pod, MySQL
  down, replication lag, replication broken) and a Grafana dashboard
  provisioned as a ConfigMap.

### Replication monitoring – heartbeat
Replication delay is measured the way `pt-heartbeat` does it: a MySQL event on
the primary stamps `heartbeat.heartbeat` every second (only while the node is
writable), and `mysqld_exporter --collect.heartbeat` exposes the stamp seen by
each node. The recording rule `mysql:replication_delay_seconds` keeps the
freshest stamp per node, so it follows the current primary after a failover.
Unlike `Seconds_Behind_Source`, it also catches a stopped or broken replica.

### API – `app/`
A small FastAPI service so the platform has something real to run: writes go to
the primary, reads to the replica, cached in Redis for 10 s. It exposes
Prometheus metrics labelled by route template (bounded cardinality). Unit
tested with pytest.

### CI – `.github/workflows/ci.yml`
API tests and ruff · `terraform fmt`/`validate` · `ansible-lint` (production
profile) · `helm lint` + **kubeconform** schema validation · image build and
**Trivy** scan · an **end-to-end job** that runs the whole lab on the runner,
then a failover.

## Planned failover

```bash
./scripts/lab.sh failover                          # promote mysql-2
./scripts/lab.sh failover-finish WRITER=mysql-2    # repoint the app, mysql-1 becomes the replica
```

`failover-finish` re-applies Terraform with the new writer (EndpointSlices and
inventory change), re-runs `site.yml` so the old primary replicates from the new
one, then runs the smoke test again.

## Tested

Run end to end on Docker Desktop (Windows, 8 GB for Docker):

- `up`: cluster, MySQL, monitoring and API deployed; replication check
  `mysql-1 -> mysql-2` OK; smoke test: write on the primary, read from the
  replica, then from the Redis cache; `/readyz` green.
- `configure` run twice: `changed=0` on both nodes (idempotent).
- Prometheus: API and both exporters `up`, all rules healthy, replication delay
  under 1 s, only the Watchdog alert firing.
- `failover` + `failover-finish WRITER=mysql-2`: replica promoted with no lost
  write, replication rebuilt `mysql-2 -> mysql-1`, application repointed and
  ready.
- `lint`: Terraform valid, ansible-lint *production* profile with 0 warnings,
  Helm lint and kubeconform OK; API unit tests 7/7.

## Problems hit while building it

| Symptom | Cause | Fix |
|---|---|---|
| `kubeadm init` fails when Terraform creates the cluster | the `tehcyx/kind` provider embeds an older kind library than the node image it pulls by default | drive the pinned kind CLI from Terraform (`terraform_data` + destroy provisioner), node image pinned by digest |
| Helm release times out on a slow connection | Terraform waited for every monitoring image to be pulled | `wait = false` for the monitoring stack; readiness is checked where it matters (API rollout in the smoke test) |
| `Plugin 'mysql_native_password' is not loaded` | MySQL 8.4 no longer loads it, and the Ansible module defaulted to it | create users with `caching_sha2_password`; replication over TLS |
| Ansible reported changes on every run | passwords cannot be compared, replication restarted each time | `update_password: on_create`; start replication only when it is not running |
| Replication metrics silently missing | `mysqld_exporter` runs `SHOW SLAVE STATUS`, removed in MySQL 8.4: the collector "succeeds" with no data | heartbeat table + `collect.heartbeat` |
| API pods not ready after restarting Docker Desktop | Docker reassigns the MySQL container IPs; the EndpointSlices still hold the old ones | `restart` target: `terraform apply` reads the new IPs and updates the release |
| Chart edits not deployed by `terraform apply` | the Helm provider does not diff the files of a local chart | pass a hash of the chart files as a value |

## What I would add for production

- Secrets from **Vault** (or SOPS / External Secrets) instead of Terraform state
  and a local file; a remote, encrypted, locked Terraform state.
- An internal **PKI** (cert-manager + Vault) for MySQL replication and service TLS.
- Automatic failover (Orchestrator or MySQL InnoDB Cluster / Group Replication)
  and **ProxySQL** in front of MySQL instead of static EndpointSlices.
- Backups with **Percona XtraBackup** / binlog shipping, and restore tests.
- GitOps delivery (Argo CD) and a container registry instead of `kind load`.
