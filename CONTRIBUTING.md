# Contributing

Thank you for contributing! Please follow these guidelines to keep builds reproducible and reviewable.

## Workflow

1. Fork the repository and create a topic branch from `main`.
2. Make your changes using the container (`docker/Dockerfile`) or an isolated `env.fish` workspace.
3. Verify that no generated artifacts (`build/`, `sources/`, `tools/`, `images/`) are staged in Git.
4. Test your changes locally in QEMU before opening a pull request.

## Pull Request Checklist

- [ ] Changes are scoped to a single package, script, or config area.
- [ ] Reproducible build succeeds inside `docker/Dockerfile`.
- [ ] Commit messages are concise and imperative (e.g., `kernel: enable virtio-net`).
