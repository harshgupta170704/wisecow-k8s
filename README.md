# Wisecow on Kubernetes

[![CI/CD](https://github.com/harshgupta170704/wisecow-k8s/actions/workflows/ci-cd.yml/badge.svg)](https://github.com/harshgupta170704/wisecow-k8s/actions/workflows/ci-cd.yml)

My solution to the AccuKnox DevOps Trainee practical assessment.

Wisecow is a tiny web server that replies with a random fortune said by a cow. The app
itself (`wisecow.sh`) comes from [nyrahul/wisecow](https://github.com/nyrahul/wisecow) and is
used here unchanged under its Apache 2.0 license. Everything around it (container image,
Kubernetes manifests, TLS, CI/CD and the scripts for Problem Statement 2) is my work.

## What's in the repo

| Path | What it is |
|---|---|
| `wisecow.sh` | The app, copied from the upstream repo |
| `Dockerfile` | Container image for the app |
| `k8s/` | Namespace, Deployment, Service and Ingress |
| `k8s/tls/` | cert-manager setup for TLS (private CA for local clusters, Let's Encrypt example for a real domain) |
| `k8s/kind-config.yaml` | kind cluster used by CI, with ports 80 and 443 mapped to the ingress controller |
| `ci/` | Scripts the pipeline uses to install add-ons, deploy and test over HTTPS |
| `.github/workflows/ci-cd.yml` | The CI/CD pipeline |
| `scripts/` | Problem Statement 2 scripts |

## Problem Statement 1

### Container image

The image is based on `debian:bookworm-slim` with `fortune-mod`, `cowsay` and
`netcat-openbsd` (the script uses `nc -lN`). Debian puts fortune and cowsay in `/usr/games`,
so that folder is added to `PATH`. The container runs as a non-root user (uid 10001) and
listens on port 4499.

```bash
docker build -t wisecow .
docker run --rm -p 4499:4499 wisecow
curl http://localhost:4499
```

### Kubernetes

- `k8s/deployment.yaml` runs 2 replicas with TCP readiness and liveness probes on port 4499,
  CPU and memory requests and limits, and a locked-down security context: non-root,
  read-only root filesystem, no privilege escalation, all capabilities dropped, seccomp
  `RuntimeDefault`. The namespace enforces the `restricted` Pod Security Standard.
  `wisecow.sh` creates a named pipe in its working directory, so the pod mounts a small
  `emptyDir` at `/work` and runs from there.
- `k8s/service.yaml` exposes the pods inside the cluster as the `wisecow` service on port 80.
- `k8s/ingress.yaml` exposes the service outside the cluster at `wisecow.local` through
  ingress-nginx, with TLS and an HTTP to HTTPS redirect.

### TLS

cert-manager issues the certificate. On a local cluster a public CA can't reach the
cluster, so `k8s/tls/selfsigned-ca.yaml` creates a small private CA inside cert-manager and
`k8s/tls/certificate.yaml` asks that CA for a certificate for `wisecow.local`. cert-manager
stores it in the `wisecow-tls` secret, the ingress serves it, and cert-manager renews it
before it expires.

For a cluster with a real domain, `k8s/tls/letsencrypt-issuer.example.yaml` has a Let's
Encrypt issuer (HTTP-01 through ingress-nginx). The steps to switch are in the comments at
the top of that file.

### CI/CD

`.github/workflows/ci-cd.yml` runs on every push to `main`:

1. **scripts**: runs shellcheck and tests both Problem Statement 2 scripts, including the
   failure cases (an alert from the health monitor, a DOWN from the health checker).
2. **build**: builds the image, starts it and checks that it serves a cow on port 4499, then
   pushes it to GitHub Container Registry as `ghcr.io/harshgupta170704/wisecow-k8s` with two
   tags: the commit SHA and `latest`.
3. **deploy-kind** (continuous deployment): pulls the image that was just pushed, creates a
   kind cluster on the runner, installs ingress-nginx and cert-manager, deploys the
   manifests with the new image tag and waits for the rollout. It then checks that:
   - the deployment is running the image for this exact commit,
   - `https://wisecow.local` answers with a cow, with the certificate verified against the
     cluster's CA (curl runs without `-k`),
   - plain `http://` is redirected to `https://`,
   - the health checker from Problem Statement 2 reports the app as UP.
4. **deploy-cluster**: deploys the same image to a real cluster when the repository has a
   `KUBECONFIG` secret (a base64 kubeconfig). Without the secret it skips itself.

Pull requests run the scripts and build jobs only, without pushing or deploying.

Note for a real cluster: GHCR packages start out private. Either make the
`wisecow-k8s` package public in its package settings or add an image pull secret to the
deployment.

### Run it locally

With [kind](https://kind.sigs.k8s.io/):

```bash
kind create cluster --name wisecow --config k8s/kind-config.yaml
docker build -t ghcr.io/harshgupta170704/wisecow-k8s:dev .
kind load docker-image ghcr.io/harshgupta170704/wisecow-k8s:dev --name wisecow
./ci/install-addons.sh
./ci/deploy.sh ghcr.io/harshgupta170704/wisecow-k8s:dev
./ci/verify.sh            # HTTPS test against wisecow.local on 127.0.0.1
```

With minikube, run `minikube addons enable ingress`, install only cert-manager from
`ci/install-addons.sh`, then run `./ci/deploy.sh` and use `minikube ip` as the second
argument of `./ci/verify.sh`.

To open it in a browser, add `127.0.0.1 wisecow.local` to your hosts file and trust the CA
from `kubectl -n cert-manager get secret wisecow-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d`,
or accept the browser warning.

## Problem Statement 2

I picked objectives 1 and 4.

### 1. System health monitoring: `scripts/system_health.sh`

Checks CPU usage (over a 1 second window from `/proc/stat`), memory usage (based on
`MemAvailable`), how full each mounted filesystem is, and the number of running processes.
Every result goes to the console. Anything over its threshold is also written to a log file
as an `ALERT`, with the top processes for CPU and memory alerts.

```bash
./scripts/system_health.sh                                  # defaults: 80% CPU/mem/disk, 500 processes
./scripts/system_health.sh --cpu 90 --disk 85 --log /var/log/health.log
./scripts/system_health.sh --interval 60                    # keep checking every minute
```

Exit code 0 means healthy and 1 means at least one alert, so it can also be used from
cron or another monitoring tool.

### 4. Application health checker: `scripts/app_health_check.py`

Python 3, standard library only. It requests one or more URLs and reports each as `UP` when
the HTTP status is in the expected range (200 to 399 by default) or `DOWN` on any other
status, a timeout, a refused connection or a TLS error. It retries a few times before
saying DOWN so one dropped request doesn't cause a false alarm.

```bash
python3 scripts/app_health_check.py https://example.com
python3 scripts/app_health_check.py https://wisecow.local --cafile wisecow-ca.crt --retries 5
python3 scripts/app_health_check.py http://localhost:4499 --expect 200 --interval 30 --log app.log
```

Exit code 0 means every URL is up and 1 means at least one is down.

## Credits

Wisecow app by [nyrahul](https://github.com/nyrahul/wisecow), Apache 2.0 (see `LICENSE`).
