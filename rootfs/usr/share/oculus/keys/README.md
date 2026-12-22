# Keys that sign Oculus Desktop

`/etc/containers/policy.json` refuses an `os-image` that neither of these signed:

- `oculus-os.pub`: the primary key, its private half is the CI secret `COSIGN_PRIVATE_KEY`.
- `oculus-os-backup.pub`: the backup key, its private half is kept offline. To rotate, sign with it.

The image build fails while either is missing.

## Package signing key

- `oculus-packages.gpg`: the public key that signs every RPM and the repodata of `pantheon-repo` (the Oculus Pantheon
  packages). The image build reads it from this checkout (`ci/write-pantheon-repo.sh`) and builds with `gpgcheck=1` and
  `repo_gpgcheck=1`, so an unsigned or foreign package fails the build. Its private half is the CI secret
  `RPM_SIGNING_KEY` of `oculus-desktop/packages` (signing subkey only). See `docs/adr/0034-signed-packages.md`.
