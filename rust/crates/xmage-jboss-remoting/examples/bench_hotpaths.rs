use std::hint::black_box;
use std::time::{Duration, Instant};

use xmage_java_ser::{
    ClassData, ClassDescriptor, ClassField, DecodeLimits, FieldValue, GraphBuilder, JavaString,
    ValueNode, decode_stream, encode_objects, encode_stream,
};
use xmage_jboss_remoting::{action_frame, decode_next_callback_record};

const FIXTURES: &str = include_str!("../../xmage-java-ser/tests/data/golden.hex");
const ITERATIONS: usize = 10_000;
const SAMPLES: usize = 3;

fn fixture(name: &str) -> Vec<u8> {
    let line = FIXTURES
        .lines()
        .find(|line| line.starts_with(&format!("{name}=")))
        .unwrap_or_else(|| panic!("missing fixture {name}"));
    let encoded = line.split_once('=').unwrap().1;
    encoded
        .as_bytes()
        .chunks_exact(2)
        .map(|pair| {
            let byte = std::str::from_utf8(pair).unwrap();
            u8::from_str_radix(byte, 16).unwrap()
        })
        .collect()
}

fn measure(name: &str, iterations: usize, mut operation: impl FnMut()) -> Duration {
    for _ in 0..iterations.min(1_000) {
        operation();
    }

    let mut samples = Vec::with_capacity(SAMPLES);
    for _ in 0..SAMPLES {
        let start = Instant::now();
        for _ in 0..iterations {
            operation();
        }
        samples.push(start.elapsed());
    }
    samples.sort_unstable();
    let median = samples[SAMPLES / 2];
    let nanos_per_op = median.as_nanos() / iterations as u128;
    println!(
        "{name}: {nanos_per_op} ns/op (median of {SAMPLES} x {iterations})"
    );
    median
}

fn bench_fixture(name: &str, bytes: &[u8], limits: DecodeLimits) {
    let decoded = decode_stream(bytes, limits).unwrap();
    measure(&format!("decode/{name}"), ITERATIONS, || {
        black_box(decode_stream(black_box(bytes), limits).unwrap());
    });
    measure(&format!("encode/{name}"), ITERATIONS, || {
        black_box(encode_stream(
            black_box(&decoded.graph),
            black_box(&decoded.items),
            limits,
        ).unwrap());
    });
}

fn descriptor_heavy_fixture() -> Vec<u8> {
    const OBJECTS: usize = 512;
    const FIELDS: usize = 256;

    let mut builder = GraphBuilder::new();
    let class = builder
        .add_class(ClassDescriptor {
            name: "benchmark.WideRecord".into(),
            serial_version_uid: 1,
            flags: 0x02,
            fields: (0..FIELDS)
                .map(|index| ClassField {
                    name: format!("field{index}"),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                })
                .collect(),
            proxy_interfaces: Vec::new(),
            annotations: Vec::new(),
            superclass: None,
        })
        .unwrap();
    let shared_text = builder.reserve_node().unwrap();
    builder
        .define_node(
            shared_text,
            ValueNode::String(JavaString::from("shared descriptor-heavy payload")),
        )
        .unwrap();

    for _ in 0..OBJECTS {
        let object = builder.reserve_node().unwrap();
        builder
            .define_node(
                object,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class,
                        fields: (0..FIELDS)
                            .map(|_| FieldValue::Reference(Some(shared_text)))
                            .collect(),
                        custom_data: Vec::new(),
                    }],
                },
            )
            .unwrap();
        builder.add_root(object).unwrap();
    }

    let graph = builder.finish().unwrap();
    encode_objects(&graph, DecodeLimits::default()).unwrap()
}

fn main() {
    let limits = DecodeLimits::default();
    let fixtures = [
        ("linkedhashmap", fixture("linkedhashmap")),
        ("hashmap", fixture("hashmap")),
        ("inheritance", fixture("inheritance")),
        ("sharedrefs", fixture("sharedrefs")),
        ("cycle", fixture("cycle")),
    ];

    let mut string_body = fixture("string");
    assert_eq!(&string_body[..4], &[0xac, 0xed, 0x00, 0x05]);
    let mut callback_record = vec![0x77, 0x01, 0x16, 0x79];
    callback_record.extend_from_slice(&string_body.split_off(4));

    println!("Rust optimization microbenchmarks (release mode)");
    for (name, bytes) in &fixtures {
        bench_fixture(name, bytes, limits);
    }

    let wide_objects = descriptor_heavy_fixture();
    let wide_decoded = decode_stream(&wide_objects, limits).unwrap();
    measure("decode/descriptor-heavy-512x256", 100, || {
        black_box(decode_stream(black_box(&wide_objects), limits).unwrap());
    });
    measure("encode/descriptor-heavy-512x256", 100, || {
        black_box(encode_stream(&wide_decoded.graph, &wide_decoded.items, limits).unwrap());
    });

    measure("decode/callback-record", ITERATIONS, || {
        black_box(
            decode_next_callback_record(black_box(&callback_record), limits).unwrap(),
        );
    });

    measure("encode/bisocket-action-frame", ITERATIONS * 10, || {
        black_box(action_frame(2, "12345678-1234-1234-1234-123456789abc").unwrap());
    });

    // Sanity-check that the callback benchmark is a real application callback,
    // not a transport ACK or closing record.
    assert!(matches!(
        decode_next_callback_record(&callback_record, limits).unwrap(),
        xmage_jboss_remoting::CallbackRecord::Message { .. }
    ));
    assert_eq!(fixtures[0].0, "linkedhashmap");
    assert_eq!(fixtures[0].1.first(), Some(&0xac));
}
