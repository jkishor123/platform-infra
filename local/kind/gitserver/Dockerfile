# The in-cluster git server of the kind demo (ADR 0018): git:// over TCP 9418, unauthenticated, reachable only inside the cluster
# (and by kubectl port-forward). Non-root, no writable root filesystem (the pod mounts emptyDirs on /srv/git and /tmp).
FROM alpine:3.22
RUN apk add --no-cache git git-daemon && adduser -D -u 10001 git
USER 10001
ENV HOME=/tmp
EXPOSE 9418
ENTRYPOINT ["sh", "-c", "git config --global --add safe.directory '*' && { [ -d /srv/git/repo.git ] || git init -q --bare -b main /srv/git/repo.git; } && exec git daemon --reuseaddr --base-path=/srv/git --export-all --enable=receive-pack --verbose /srv/git"]
