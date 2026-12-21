# Trying StatBus on Kubernetes by hand

A walkthrough for a developer who wants to see StatBus on Kubernetes with
their own eyes: a throwaway cluster on Hetzner, a site installed on it the
way an operator installs one, the GitOps tool's view, the site in a
browser, and an upgrade. It uses the `manual` box, which is kept apart from
the test boxes the gates use (`argo`, `flux`), so trying things never
disturbs a gate run.

What an operator does is in [StatBus on Kubernetes](kubernetes-install.md);
what the cluster team does is in
[what we need from the cluster team](kubernetes-cluster-admin.md). This page
plays both parts on one box.

You need a Hetzner Cloud token as `HCLOUD_TOKEN` in the file
`STATBUS_CREDENTIALS_FILE` names (default `.env.credentials`; the gates use
`tmp/k8s-prototype/hcloud.env`), and
`kubectl`, `helm`, `sops`, `age`, `jq` and `tmux` on the laptop. Commands run
from the root of a StatBus checkout.

## 1. The cluster (about 3 minutes)

```sh
ops/k8s-box.sh manual up                      # k3s, Traefik, Argo CD (as a partner runs it)
# or: K8S_BOX_STACK=flux ops/k8s-box.sh manual up   (k3s, Flux, Caddy as the LoadBalancer)
ops/k8s-box.sh manual show                    # address and stack
eval "$(ops/k8s-box.sh manual env)"           # kubectl, helm, sops, argocd now reach the box
kubectl get nodes
```

The box is a cx43 (8 cores, 16 GB), about EUR 0.03 an hour, billed by the
hour; when Hetzner has no cx43 left in `hel1` (`resource_unavailable`), run
`up` with `K8S_BOX_LOCATION=fsn1`. `up` also starts Soft Serve on the box, standing in for the site's Git
host, and writes its address and deploy key into the env file
(`STATBUS_SITE_REPO_URL`, `STATBUS_SITE_DEPLOY_KEY`,
`STATBUS_SITE_KNOWN_HOSTS`), together with the age key that seals the site's
secrets (`SOPS_AGE_KEY_FILE`, `SOPS_AGE_RECIPIENTS`).

On the Argo CD stack, `ops/k8s-box.sh manual ui` opens the Argo CD UI on
`https://localhost:38080` through the box's tunnel; the password is in
`tmp/statbus-k8s-manual/env`. Nothing is installed in it yet: the box is a
bare cluster with the GitOps tool, as the cluster team has it before
StatBus (its sync timeout is theirs to set, in step 3).

## 2. The site folder

A site is a StatBus checkout at the version it runs, with its settings. Pick
a commit whose images CI has built (the `Images` workflow is green for it),
for example the branch tip:

```sh
v=$(git rev-parse --short=8 HEAD)
gh run list --commit "$(git rev-parse HEAD)" --workflow Images --json conclusion -q '.[0].conclusion'   # success
git clone -q . ~/statbus-try && git -C ~/statbus-try checkout -q "$v"
(cd ~/statbus-try && ./dev.sh build-sb)
```

Its answers, as `./sb install` would ask them on a server. The site's name
is filled in from the box's address in the next step:

```sh
cat > ~/statbus-try/.env.config <<'EOF'
CADDY_DEPLOYMENT_MODE=standalone
SITE_DOMAIN=statbus.example.org
STATBUS_URL=https://statbus.example.org
BROWSER_REST_URL=https://statbus.example.org
DEPLOYMENT_SLOT_NAME=Try
DEPLOYMENT_SLOT_CODE=try
DB_MEM_LIMIT=8G
EOF
cat > ~/statbus-try/.users.yml <<'EOF'
- display_name: Try Admin
  email: admin@try.statbus.test
  password: choose-one
  role: admin_user
EOF
```

`DB_MEM_LIMIT=8G` suits the cx43 (half its memory); a box sized like a real
instance (cx53, 32 GB) takes 12G.

## 3. The install

```sh
ops/k8s/site-up.sh manual ~/statbus-try "$v" 2>&1 | tee tmp/try-site-up.log
```

`site-up.sh` prepares three things a real site has in its own way, plays
the cluster team's part, then runs the operator's own install:

1. The site's name: `statbus.<box-address>.sslip.io`, which public DNS
   resolves to the box, written into `.env.config`.
2. The certificate: issued by a test authority kept for the box
   (`tmp/statbus-k8s-manual/ca/ca.crt`), so no Let's Encrypt limits apply.
   A real site brings its own certificate or uses ACME.
3. The box's chart values (`values-site.yaml` in `~/statbus-try-repo`):
   AppArmor `Unconfined` for the Ubuntu 26.04 node, and on the Argo CD
   stack Caddy behind Traefik with PostgreSQL passed through.
4. The cluster team's part, `sb k8s cluster-setup`, with the box's root
   kubeconfig standing for their rights
   ([what we need from the cluster team](kubernetes-cluster-admin.md)): it
   shows the plan and applies the namespace, the site administrator's
   account, the GitOps tool's repository credentials and objects, the
   upgrader's grant, on Argo CD the sync timeout and Traefik's `postgres`
   entrypoint; then it checks the cluster and writes the send-back
   directory `~/statbus-try-repo-send-back/` (checklist and kubeconfig).
5. `./sb install --k8s`, exactly as `install.sh --k8s` runs it on an
   operator's workstation: settings, the sealed site repository pushed to
   Soft Serve, the namespace's Secrets, a check that the cluster team's
   objects are in place, and then it waits until the site answers through
   its name on 443 and 5432.

It ends with the site answering and the administrator logging in, in about
10 minutes. Meanwhile, watch it arrive:

```sh
kubectl -n statbus get pods -w                # db, statbus-upgrader, then app, rest, worker, proxy
kubectl -n statbus logs -f deploy/statbus-upgrader
```

In the Argo CD UI the application `statbus` appears and syncs.

## 4. Look around

- **The site:** open the `https://statbus.<box-address>.sslip.io` that
  `site-up.sh` printed. The browser warns about the test authority; accept
  it, or import `tmp/statbus-k8s-manual/ca/ca.crt` as trusted. Log in with
  the `.users.yml` address and password.
- **The database:** pgAdmin or DBeaver on the same name, port 5432, SSL
  mode `verify-full` with that CA file, as on a server.
- **The site repository:** `git -C ~/statbus-try-repo log --oneline` shows
  the install's commit (`StatBus <version>`); every later change, upgrades
  included, adds commits there.
- **The volumes:** `kubectl -n statbus get pvc`: `db-data`, `db-snapshots`,
  `db-backups`, `upgrader-home`, `maintenance` and `proxy-data`.
- **The health reading:** `https://statbus.<box-address>.sslip.io/monitor`,
  as on a server; its disk check names the fullest of the upgrader's
  volumes. A new site reads `critical` with "no backups yet" until its
  first backup, as a new server does.
- **The upgrader:** `kubectl -n statbus exec -it deploy/statbus-upgrader --
  bash`, then `cd ~/statbus && ./sb upgrade list`, as on a server. The list
  fills at the next check for new versions (`UPGRADE_CHECK_INTERVAL`, 6 h).

## 5. An upgrade

Schedule a newer commit or release from the site's Admin page, or in the
upgrader pod as on a server, with the version's 8-character commit short or
its release tag:

```sh
kubectl -n statbus exec -it deploy/statbus-upgrader -c statbus-upgrader -- bash
cd ~/statbus
./sb upgrade register <commit_short>    # a commit is registered first; a release tag is found by the check
./sb upgrade schedule <commit_short>    # asks an operator name for the audit log (Enter skips)
./sb upgrade list
```

The upgrader commits each step to the site repository and the GitOps tool
applies it: maintenance page, snapshot, new images, migrations, back up.
Follow it in the browser (the maintenance page with its live progress log,
as on a server), in
`kubectl -n statbus get pods -w`, and in the Argo CD UI.

## 6. Done

```sh
ops/k8s-box.sh manual down                    # deletes the box; billing stops
rm -rf ~/statbus-try ~/statbus-try-repo
```

`ops/k8s-box.sh manual rebuild` wipes the box back to a blank Ubuntu and
provisions it again, keeping the same server (and with `K8S_BOX_STACK`,
another stack).
