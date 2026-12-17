# Keys that sign Oculus Desktop

`/etc/containers/policy.json` refuses an `os-image` that neither of these signed:

- `oculus-os.pub`: the primary key, its private half is the CI secret `COSIGN_PRIVATE_KEY`.
- `oculus-os-backup.pub`: the backup key, its private half is kept offline. To rotate, sign with it.

The image build fails while either is missing.
