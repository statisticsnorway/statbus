# StatBus on Kubernetes: what we need from the cluster team

The StatBus administrator installs and runs StatBus with the built-in
`admin` role in one namespace. What needs cluster rights, the cluster team
does once per site with one command, then sends back what it writes.
Background: [install guide](kubernetes-install.md).

StatBus on Kubernetes is deployed by a GitOps tool, Argo CD or Flux, from a
site repository; its upgrades are commits the tool applies.

## Run this, then send back its directory

From the StatBus administrator you get the site repository's URL, a
read-only deploy key on it, and the Git host's `known_hosts` line. With
your own cluster rights (`./sb` runs on Linux, macOS, and Windows under WSL):

```sh
./sb k8s cluster-setup -n statbus \
  --repo-url ssh://git.example.org/statbus-site.git \
  --deploy-key statbus-deploy-key --known-hosts statbus-known_hosts
```

It shows the plan (every object, in order), asks before changing anything,
applies on yes, checks the cluster, and writes `statbus-send-back/`:
`checklist.md` and `statbus-admin.kubeconfig` (a 30-day token; run it
again to renew). Send that directory back. It asks for your decisions
when no flag gives them: the GitOps tool (when both or neither is
installed), Argo CD's sync timeout (`--sync-timeout`, more than the
longest migration), the StorageClass (`--storage-class`), and whether
k3s's Traefik gets a `postgres` entrypoint on 5432
(`--postgres-entrypoint yes|no`).

What it applies: the namespace, ConfigMap `statbus-cluster` in it (the
GitOps tool and Traefik's address, which the StatBus administrator's
`install --k8s` reads), the `statbus-site-admin` account with
`admin` in it, the GitOps tool's repository credentials and objects (Argo
CD: Application, known hosts, sync timeout then a controller restart;
Flux: GitRepository and HelmRelease), and the upgrader's grant: get and
patch on exactly those objects.

- `--write DIR` writes the same objects as YAML only, one file each with a
  README giving the order, for `kubectl apply`, a UI's Import YAML (Argo
  CD, Rancher, OpenShift) or your own GitOps repository.
- `--check` runs the checks alone and exits non-zero naming each fault:
  the objects; Argo CD's sync timeout; the StorageClass (two test pods on
  one node share a ReadWriteOnce volume, which StatBus's upgrader needs,
  and whether the class enforces sizes); AppArmor (a test pod checks that
  one process may signal another, as PostgreSQL's do). The test pods use
  `--check-image` (default busybox) and are removed afterwards. It also
  reads the Kube API's addresses into the checklist, which a site with
  `egressProxy` on needs.

## By hand: registry mirror on the nodes

If the nodes pull images through a mirror (Harbor, Zot) instead of the
internet:

- **Send back:** the mirror's host name, a pull secret's credentials and,
  if a private CA signs the mirror, that CA certificate.
- Mirror the GitOps tool's own images too. Argo CD uses
  `imagePullPolicy: Always`, so when the internet is blocked a controller
  restart fails with `ImagePullBackOff` unless its images come through the mirror.

### Optional: a Git mirror of the StatBus repository

With a mirror of the StatBus repository on your own Git host, the site
reaches nothing on github.com. The upgrader clones and fetches StatBus from
the mirror, and takes each release's images, `./sb` included, from the
registry mirror. A mirror cannot slip in code: the upgrader refuses any
version that no trusted signer has signed.

- Mirror `https://github.com/statisticsnorway/statbus.git` with its tags,
  for example Soft Serve's `soft repo import --mirror statbus
  https://github.com/statisticsnorway/statbus.git`, or GitLab's pull
  mirroring (a GitLab Premium feature; on GitLab Free, a scheduled CI job
  that fetches from GitHub and pushes branches and tags does the same). It
  must allow anonymous read access, or the URL must carry read access.
- **Send back:** the mirror's clone URL as the cluster reaches it (`https://`
  or `http://` inside the cluster). The StatBus administrator sets it as
  `STATBUS_REPOSITORY` for `./sb install --k8s`, which writes
  `upgrader.statbusRepository` in the site repository. The egress proxy
  then allows that host in place of GitHub. A mirror inside the cluster
  is reached directly and also goes in `egressProxy.upgraderEgress`.
