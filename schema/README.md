# XMage 1.4.64-V1 wire schema

These generated files are the checked-in wire contract for the pinned
XMage 1.4.64-V1 release.

- xmage-wire-1.4.64-V1.json: full extractor output, including class
  descriptors, callback payload hints, MageServer method signatures,
  skipped types, and SHA-256 digests for every input JAR.
- xmage-wire-1.4.64-V1.rs: static Rust descriptor tables generated from
  that JSON. Runtime consumers do not need to parse the JSON.
- xmage-wire-1.4.64-V1.rs.sha256: checksum for the static Rust descriptor file.

The schema was extracted from the exact release archive recorded in
rust/upstream-xmage.toml and validated in Rust. It contains 161 serializable
classes, 70 MageServer methods, 43 callback enum values, and zero extraction
errors. The archive and all server-library JAR digests are pinned for review.

## Regenerate

Run the XMage schema compatibility GitHub Actions workflow from the
feat/rust-network-core branch. It downloads the pinned release archive,
checks the published archive SHA-256, runs the Java extractor, validates the
JSON with xmage-protocol, generates the static Rust descriptors, compiles
them, and uploads all outputs as an Actions artifact.

For an intentional XMage version upgrade:

1. Change the release tag, commit, distribution URL and archive SHA-256 in
   rust/upstream-xmage.toml.
2. Regenerate the files with the compatibility workflow.
3. Review changes to JAR hashes, class serial UIDs, field signatures,
   superclasses, callback entries and MageServer methods.
4. Commit the resulting JSON, Rust descriptor source and checksum together
   with the updated upstream pin.

Do not hand-edit generated files or reuse another XMage version's schema.
Unknown runtime classes remain representable through the lossless
xmage-java-ser object graph even when they are not in this metadata.
