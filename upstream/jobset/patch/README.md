# Patches

Downstream changes to the upstream JobSet source (`../src`) live here as
`*.patch` files. `../build.sh` applies them, in lexical order, before building
the operand image. Use them only for changes that are needed for OpenShift and
cannot be made upstream yet. Each patch must be listed below with the reason it
exists.

There are currently no patches. Every carry in `openshift/kubernetes-sigs-jobset`
was packaging (Dockerfiles, Konflux, vendoring, OWNERS, Makefile tweaks), and that
now lives in this repository instead. See `docs/operand-submodule.md`.

To create a patch:

```sh
cd upstream/jobset/src
# make changes
git diff > ../patch/0001-short-description.patch
git checkout .
```
