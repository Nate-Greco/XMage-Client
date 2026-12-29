# Generated XMage protocol schema

xmage-wire.json is generated from the pinned XMage server jars by
tools/schema-extract. It is not hand-edited.

To regenerate after deliberately changing the upstream pin:

1. Fetch/build the exact release in rust/upstream-xmage.toml.
2. Run the schema extractor against that distribution's mage-server/lib.
3. Review jar SHA-256 values, serialization UIDs, field descriptors,
   superclasses, callback enum entries and MageServer method changes.
4. Regenerate Rust metadata and keep the upstream pin and generated schema in
   the same change.

A schema generated from another version is not wire-compatibility evidence.
