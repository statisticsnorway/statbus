# StatBus on Kubernetes: what we need from the cluster team

The StatBus administrator installs and runs StatBus with the built-in `admin`
role in one namespace. The items below need cluster rights, so the cluster
team does them once per site. Afterwards, send the StatBus administrator the
values marked **Send back**. Background: [install guide](kubernetes-install.md).

## 1. Namespace and access

Create the namespace and a kubeconfig that holds only `admin` in it:

```sh
ops/k8s/namespace-admin-kubeconfig.sh statbus statbus-admin.kubeconfig https://<api-address-they-reach>:6443
```

**Send back:** `statbus-admin.kubeconfig` (the token lasts 30 days; re-run to renew).
If you use your own identity provider instead, bind their group to the `admin` ClusterRole in the namespace.

## 2. GitOps tool objects (Argo CD or Flux)

These live in the tool's namespace (`argocd` or `flux-system`). The StatBus
administrator's install (`install.sh --k8s`) writes them, filled in, to
`statbus-gitops.yaml` and gives you that file. Its header comments give the
other steps:

- the repository credentials Secret (a read-only deploy key on the site
  repository, which the StatBus administrator provides);
- on Argo CD, the Git host's key line in `argocd-ssh-known-hosts-cm`.

## 3. Grants

- **Upgrader grant:** lets StatBus's upgrader refresh and watch the one
  Argo CD Application, nothing more. The StatBus administrator gives you the
  output of `install.sh --k8s` (`statbus-upgrader-grant.yaml`), and you apply it.
- **Database port:** if StatBus must expose PostgreSQL, add the Traefik
  `postgres` entrypoint:
  [`ops/k8s/traefik-postgres-entrypoint.yaml`](../ops/k8s/traefik-postgres-entrypoint.yaml).
- **Traefik routes:** needed only when the StatBus administrator applies the
  chart without a GitOps tool. In that case apply
  [`ops/k8s/namespace-site-grants.yaml`](../ops/k8s/namespace-site-grants.yaml).
  Argo CD and Flux create the routes themselves.

## 4. Kube API address

With restricted outbound traffic (`egressProxy` on), the upgrader's
NetworkPolicy must allow the Kube API by address, and namespace rights cannot
read it:

```sh
kubectl get endpoints kubernetes -n default -o jsonpath='{.subsets[*].addresses[*].ip} {.subsets[*].ports[*].port}'
```

**Send back:** the addresses and port. The StatBus administrator also allows the in-cluster
`kubernetes` Service address on port 443.

## 5. Nodes: registry mirror

If the nodes pull images through a mirror (Harbor, Zot) instead of the
internet:

- **Send back:** the mirror's host name, a pull secret's credentials and,
  if a private CA signs the mirror, that CA certificate.
- Mirror the GitOps tool's own images too. Argo CD uses
  `imagePullPolicy: Always`, so when the internet is blocked a controller
  restart fails with `ImagePullBackOff` unless its images come through the mirror.

## 6. Nodes: AppArmor check

On each node, after a StatBus database pod has started:

```sh
journalctl -k | grep 'apparmor="DENIED" operation="signal"' | grep cri-containerd
```

If this prints any line, PostgreSQL's signals between its own processes are
being denied. Seen on Ubuntu 26.04.1, kernel 7.0, k3s v1.37.2.

**Send back:** "AppArmor denials: yes or no". With "yes", the StatBus
administrator sets `Unconfined` in `appArmorProfiles` for the db, upgrader,
app and worker pods, whose processes signal each other. Proxy and egress
keep `RuntimeDefault`.

## Checklist to return

| Item | Value |
|------|-------|
| kubeconfig for the StatBus administrator | file |
| Argo CD Application, credentials, host key applied | yes |
| `sb k8s grants` output applied | yes |
| Traefik `postgres` entrypoint (if needed) | yes or not needed |
| Kube API addresses and port | `…` |
| Registry mirror host, pull credentials, CA | `…` |
| GitOps tool images mirrored | yes |
| AppArmor signal denials on nodes | yes or no |
