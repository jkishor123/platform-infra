# payments-deploy

The deploy repository of the **payments** team (ADR 0020). It holds one folder per service, each with a `values.yaml`. Nothing else deploys your
services: write access to this repository is the only way to release, and only the payments team can write here.

```
<service>/values.yaml     # image tag, env, replicas, secrets mapping (the golden-path chart is read from platform-infra)
```

- A release is one line: `image.tag` in `<service>/values.yaml` (your CI opens that pull request).
- Argo CD syncs each folder into the `payments` namespace as the Application `payments-<folder>`. Project, namespace and repository are fixed by the
  platform team; a value in a file here cannot change them.
- Roll back with `git revert` of the release commit.
- Do not add manifests: only `values.yaml` files are read.
