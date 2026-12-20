# Changelog

All notable changes to this module. Format: [Keep a Changelog](https://keepachangelog.com); versions follow ADR 0012 (a plan diff of the previous example stack
that replaces or destroys, or an interface change, is a major release). The git tag is `<area>-<name>-v<version>`; the release workflow
(`.github/workflows/release-module.yml`) refuses a version without an entry here.

## [1.0.0] - 2026-12-20

### Added
- First release: EKS cluster with managed node groups (IMDSv2 only, encrypted volumes), managed add-ons (vpc-cni, kube-proxy, coredns, eks-pod-identity-agent), access entries only, envelope encryption of Secrets with a CMK, encrypted control-plane logs, private API endpoint by default (required for `pci`).
