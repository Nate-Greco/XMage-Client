//! Byte-for-byte compatibility checks against streams emitted by a real JDK.
//!
//! Regenerate the fixture corpus with:
//!   javac tests/java/Fixtures.java
//!   java -cp tests/java Fixtures tests/data/generated
//!
//! The checked-in hex corpus is text so it remains reviewable in code review and
//! can be committed through GitHub's UTF-8 contents API.

use xmage_java_ser::{decode_stream, encode_stream, DecodeLimits};

const GOLDEN_FIXTURES: &str = include_str!("data/golden.hex");

fn fixtures() -> Vec<(&'static str, Vec<u8>)> {
    GOLDEN_FIXTURES
        .lines()
        .filter(|line| !line.trim().is_empty() && !line.starts_with('#'))
        .map(|line| {
            let (name, encoded) = line
                .split_once('=')
                .unwrap_or_else(|| panic!("invalid golden fixture line: {line}"));
            assert_eq!(encoded.len() % 2, 0, "{name}: odd hex length");

            let bytes = encoded
                .as_bytes()
                .chunks_exact(2)
                .map(|pair| {
                    let pair = std::str::from_utf8(pair).expect("fixture hex is ASCII");
                    u8::from_str_radix(pair, 16)
                        .unwrap_or_else(|_| panic!("{name}: invalid hex byte {pair}"))
                })
                .collect();

            (name, bytes)
        })
        .collect()
}

#[test]
fn jdk_golden_fixtures_decode_and_reencode_byte_for_byte() {
    let limits = DecodeLimits::default();
    let cases = fixtures();
    assert!(
        cases.len() >= 15,
        "fixture corpus unexpectedly small: {} cases",
        cases.len()
    );

    for (name, expected_bytes) in cases {
        let decoded = decode_stream(&expected_bytes, limits)
            .unwrap_or_else(|error| panic!("{name}: JDK fixture decode failed: {error:?}"));
        let actual_bytes = encode_stream(&decoded.graph, &decoded.items, limits)
            .unwrap_or_else(|error| panic!("{name}: Rust re-encode failed: {error:?}"));

        assert_eq!(
            actual_bytes, expected_bytes,
            "{name}: Rust serialization differs from the JDK golden bytes"
        );
    }
}

#[test]
fn golden_corpus_covers_identity_cycles_and_complex_values() {
    let names: Vec<_> = fixtures().into_iter().map(|(name, _)| name).collect();

    for required in [
        "string",
        "arraylist",
        "hashmap",
        "linkedhashmap",
        "enum",
        "customenum",
        "intarray",
        "stringarray",
        "hashset",
        "sharedrefs",
        "inheritance",
        "cycle",
    ] {
        assert!(
            names.contains(&required),
            "missing required JDK fixture: {required}"
        );
    }
}
