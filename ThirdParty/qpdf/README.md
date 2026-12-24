# qpdf

PageBay changes PDF files with [qpdf](https://github.com/qpdf/qpdf) by Jay Berkenbilt and Manfred Holger. It is
built from this source when the app builds and runs as a separate program in `PageBay.app/Contents/Helpers/qpdf`,
inside a sandbox without network access that lets it write only to the folder of the job at hand.

| | |
|---|---|
| Version | 12.4.4 |
| File | `qpdf-12.4.4.tar.gz`, unmodified |
| SHA-256 | `a01a144904e591f075ffb9e9e559efb52996279badd88ac46d662d3bbc5e36ef` |
| From | <https://github.com/qpdf/qpdf/releases/tag/v12.4.4> |
| License | Apache License 2.0 ([LICENSE.txt](LICENSE.txt)), with the notices in [NOTICE.md](NOTICE.md) |

qpdf reads JPEG pictures with libjpeg-turbo, whose source is in [../libjpeg-turbo](../libjpeg-turbo/README.md), and
unpacks data with the zlib of macOS. Encryption is qpdf's own; no other library goes in.

## How it is built

`scripts/build-qpdf.sh`, run by the app target's **Build qpdf** phase: it checks both SHA-256 sums, unpacks the sources
into a temporary folder, builds them with CMake for each architecture of the build and joins the results with `lipo`.
Xcode signs the program when it copies it into the app.

## Updating

Before each PageBay release, read qpdf's [release notes](https://qpdf.readthedocs.io/en/stable/release-notes.html) and
libjpeg-turbo's [change log](https://github.com/libjpeg-turbo/libjpeg-turbo/blob/main/ChangeLog.md) for security fixes.
To move to a new version:

1. Download the source from the GitHub release and check its SHA-256 against the published one.
2. Replace the file here, and update this table and the license files from the source.
3. Update the file name and the sum in `scripts/build-qpdf.sh`, and the input path of the **Build qpdf** phase.
4. Build, run the tests of the app and of `PageBayCore`, and update `PageBayApp/Resources/ThirdPartyNotices.txt`.
