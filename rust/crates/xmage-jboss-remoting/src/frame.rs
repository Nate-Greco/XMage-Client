//! Version-prefixed JBoss Remoting 2 message records.
//!
//! On a persistent JBoss object stream, each message starts with a one-byte
//! version written in block-data mode, followed by TC_RESET, then the serialized
//! request/response object. The stock XMage client uses Remoting 2.2 (22); older
//! peers may use versions 1 or 2. A closing record starts with 254.

use xmage_java_ser::{
    DecodeError, DecodeLimits, DecodedPrefix, DecodedStream, JavaSerError, NodeId, StreamItem,
    decode_prefix_items, decode_stream,
};

pub const REMOTING_VERSION_2_2: u8 = 22;
pub const LEGACY_VERSIONS: [u8; 2] = [1, 2];
pub const REMOTING_CLOSING: u8 = 254;

const TC_BLOCKDATA: u8 = 0x77;
const TC_RESET: u8 = 0x79;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum FrameError {
    Serialization(JavaSerError),
    MissingVersionBlock,
    EmptyVersionBlock,
    UnsupportedVersion(u8),
    InvalidVersionBlock,
    MissingReset,
    MissingPayload,
    InvalidClosingMarker,
}

impl From<JavaSerError> for FrameError {
    fn from(value: JavaSerError) -> Self {
        Self::Serialization(value)
    }
}

/// One record decoded from an already-open persistent ObjectInputStream body.
#[derive(Clone, Debug, PartialEq)]
pub enum RemotingRecord {
    Closing {
        bytes_consumed: usize,
    },
    Message {
        version: u8,
        payload: NodeId,
        decoded: DecodedPrefix,
    },
}

/// One record on a client callback socket. JBoss sends standalone transport
/// ACK blocks on this channel before the next callback invocation.
#[derive(Clone, Debug, PartialEq)]
pub enum CallbackRecord {
    TransportAck {
        bytes_consumed: usize,
    },
    Closing {
        bytes_consumed: usize,
    },
    Message {
        version: u8,
        payload: NodeId,
        decoded: DecodedPrefix,
    },
}

#[derive(Clone, Debug, PartialEq)]
pub enum DecodedFrame {
    /// Peer closed this pooled connection using JBoss's 254 marker.
    Closing,
    /// Complete stream containing the version/reset prefix and at least one payload root.
    Message { version: u8, stream: DecodedStream },
}

/// Decode a complete Java ObjectOutputStream containing one or more remoting
/// records. This is a fixture/record codec; incremental socket reads are owned
/// by the future connection layer.
pub fn decode_remoting_stream(
    bytes: &[u8],
    limits: DecodeLimits,
) -> Result<DecodedFrame, FrameError> {
    let stream = decode_stream(bytes, limits)?;
    let Some(StreamItem::BlockData(version_block)) = stream.items.first() else {
        return Err(FrameError::MissingVersionBlock);
    };
    let Some(&version) = version_block.first() else {
        return Err(FrameError::EmptyVersionBlock);
    };

    if version == REMOTING_CLOSING {
        if version_block == &[REMOTING_CLOSING, REMOTING_CLOSING] && stream.items.len() == 1 {
            return Ok(DecodedFrame::Closing);
        }
        return Err(FrameError::InvalidClosingMarker);
    }

    if version != REMOTING_VERSION_2_2 && !LEGACY_VERSIONS.contains(&version) {
        return Err(FrameError::UnsupportedVersion(version));
    }
    if version_block.len() != 1 {
        return Err(FrameError::InvalidVersionBlock);
    }

    if stream.items.get(1) != Some(&StreamItem::Reset) {
        return Err(FrameError::MissingReset);
    }

    if !stream
        .items
        .iter()
        .skip(2)
        .any(|item| matches!(item, StreamItem::Object(_)))
    {
        return Err(FrameError::MissingPayload);
    }

    Ok(DecodedFrame::Message { version, stream })
}

fn check_record_size(bytes_consumed: usize, limits: DecodeLimits) -> Result<(), FrameError> {
    if bytes_consumed > limits.max_message_bytes {
        return Err(FrameError::Serialization(JavaSerError::Budget(
            DecodeError::MessageTooLarge {
                limit: limits.max_message_bytes,
                actual: bytes_consumed,
            },
        )));
    }
    Ok(())
}

/// Decode one record from a persistent ObjectInputStream body. The stream
/// header is not part of this buffer; it is exchanged once when the socket is
/// initialized. The returned byte count lets the caller retain subsequent
/// records already read from the TCP socket.
pub fn decode_next_remoting_record(
    bytes: &[u8],
    limits: DecodeLimits,
) -> Result<RemotingRecord, FrameError> {
    let first = decode_prefix_items(bytes, limits, 1)?;
    let Some(StreamItem::BlockData(version_block)) = first.items.first() else {
        return Err(FrameError::MissingVersionBlock);
    };
    let Some(&version) = version_block.first() else {
        return Err(FrameError::EmptyVersionBlock);
    };

    if version == REMOTING_CLOSING {
        if version_block == &[REMOTING_CLOSING, REMOTING_CLOSING] {
            check_record_size(first.bytes_consumed, limits)?;
            return Ok(RemotingRecord::Closing {
                bytes_consumed: first.bytes_consumed,
            });
        }
        return Err(FrameError::InvalidClosingMarker);
    }

    if version != REMOTING_VERSION_2_2 && !LEGACY_VERSIONS.contains(&version) {
        return Err(FrameError::UnsupportedVersion(version));
    }
    if version_block.len() != 1 {
        return Err(FrameError::InvalidVersionBlock);
    }

    let decoded = decode_prefix_items(bytes, limits, 3)?;
    if decoded.items.get(1) != Some(&StreamItem::Reset) {
        return Err(FrameError::MissingReset);
    }
    let Some(StreamItem::Object(payload)) = decoded.items.get(2) else {
        return Err(FrameError::MissingPayload);
    };
    check_record_size(decoded.bytes_consumed, limits)?;

    Ok(RemotingRecord::Message {
        version,
        payload: *payload,
        decoded,
    })
}

/// Decode one record from a callback socket using this client's negotiated
/// Remoting 2.2 stream version. The standalone Bisocket ACK block is [1], which
/// would collide with a legacy Remoting-v1 version block if the negotiated
/// version were not considered explicitly.
pub fn decode_next_callback_record(
    bytes: &[u8],
    limits: DecodeLimits,
) -> Result<CallbackRecord, FrameError> {
    decode_next_callback_record_for_version(bytes, limits, REMOTING_VERSION_2_2)
}

/// Version-aware callback decoder. When the negotiated stream version is 1,
/// [1] is a valid message prefix and must not be consumed as a standalone ACK.
/// The current XMage client sends Remoting 2.2, so its default entry point above
/// reserves [1] for Bisocket transport acknowledgements.
pub fn decode_next_callback_record_for_version(
    bytes: &[u8],
    limits: DecodeLimits,
    remoting_version: u8,
) -> Result<CallbackRecord, FrameError> {
    let first = decode_prefix_items(bytes, limits, 1)?;
    let Some(StreamItem::BlockData(version_block)) = first.items.first() else {
        return Err(FrameError::MissingVersionBlock);
    };
    if remoting_version != 1 && version_block.as_slice() == [1] {
        check_record_size(first.bytes_consumed, limits)?;
        return Ok(CallbackRecord::TransportAck {
            bytes_consumed: first.bytes_consumed,
        });
    }

    match decode_next_remoting_record(bytes, limits)? {
        RemotingRecord::Closing { bytes_consumed } => {
            Ok(CallbackRecord::Closing { bytes_consumed })
        }
        RemotingRecord::Message {
            version,
            payload,
            decoded,
        } => Ok(CallbackRecord::Message {
            version,
            payload,
            decoded,
        }),
    }
}

/// Bytes to write immediately after an ObjectOutputStream header and before
/// writing the serialized request/response object.
pub const fn message_prefix(version: u8) -> Result<[u8; 4], FrameError> {
    if version == REMOTING_VERSION_2_2 || version == 1 || version == 2 {
        Ok([TC_BLOCKDATA, 1, version, TC_RESET])
    } else {
        Err(FrameError::UnsupportedVersion(version))
    }
}

/// The block-data closing record used when a pooled JBoss connection is closed.
pub const fn closing_block() -> [u8; 4] {
    [TC_BLOCKDATA, 2, REMOTING_CLOSING, REMOTING_CLOSING]
}

#[cfg(test)]
mod tests {
    use super::*;

    fn limits() -> DecodeLimits {
        DecodeLimits::default()
    }

    #[test]
    fn recognizes_standalone_callback_transport_acknowledgements() {
        let ack = [
            0x77, 0x01, 0x01, 0x77, 0x01, 0x16, 0x79, 0x74, 0x00, 0x01, b'x',
        ];
        assert_eq!(
            decode_next_callback_record(&ack, limits()),
            Ok(CallbackRecord::TransportAck { bytes_consumed: 3 })
        );

        let rest = &ack[3..];
        assert!(matches!(
            decode_next_callback_record(rest, limits()),
            Ok(CallbackRecord::Message { version: 22, .. })
        ));
    }

    #[test]
    fn version_one_callback_messages_are_not_consumed_as_transport_acks() {
        let legacy_message = [0x77, 0x01, 0x01, 0x79, 0x74, 0x00, 0x01, b'x'];

        assert!(matches!(
            decode_next_callback_record_for_version(&legacy_message, limits(), 1),
            Ok(CallbackRecord::Message {
                version: 1,
                decoded,
                ..
            }) if decoded.bytes_consumed == legacy_message.len()
        ));

        assert_eq!(
            decode_next_callback_record(&legacy_message, limits()),
            Err(FrameError::Serialization(JavaSerError::UnexpectedEof))
        );
    }

    #[test]
    fn decodes_xmage_remoting_2_2_message_prefix() {
        let bytes = [
            0xac, 0xed, 0x00, 0x05, // ObjectOutputStream header
            0x77, 0x01, 0x16, // TC_BLOCKDATA: version 22
            0x79, // TC_RESET
            0x74, 0x00, 0x05, b'h', b'e', b'l', b'l', b'o',
        ];

        let DecodedFrame::Message { version, stream } =
            decode_remoting_stream(&bytes, limits()).unwrap()
        else {
            panic!("expected remoting message");
        };

        assert_eq!(version, REMOTING_VERSION_2_2);
        assert_eq!(stream.items[0], StreamItem::BlockData(vec![22]));
        assert_eq!(stream.items[1], StreamItem::Reset);
        assert_eq!(stream.graph.roots().len(), 1);
    }

    #[test]
    fn decodes_one_message_from_a_persistent_stream_and_reports_consumed_bytes() {
        let mut bytes = vec![
            0x77, 0x01, 0x16, // version 22
            0x79, // reset
            0x74, 0x00, 0x01, b'x', 0x77, 0x01, 0x16, // next record is already buffered
            0x79, 0x74, 0x00, 0x01, b'y',
        ];

        let RemotingRecord::Message {
            version,
            payload,
            decoded,
        } = decode_next_remoting_record(&bytes, limits()).unwrap()
        else {
            panic!("expected first record");
        };
        assert_eq!(version, REMOTING_VERSION_2_2);
        assert_eq!(decoded.bytes_consumed, 8);
        assert_eq!(decoded.graph.roots(), &[payload]);

        bytes.drain(..decoded.bytes_consumed);
        let RemotingRecord::Message {
            payload: second,
            decoded: decoded_second,
            ..
        } = decode_next_remoting_record(&bytes, limits()).unwrap()
        else {
            panic!("expected second record");
        };
        assert_eq!(decoded_second.bytes_consumed, 8);
        assert_eq!(decoded_second.graph.roots(), &[second]);
    }

    #[test]
    fn persistent_decoder_applies_message_limit_to_each_record_not_the_coalesced_buffer() {
        let mut bytes = vec![
            0x77, 0x01, 0x16, 0x79, 0x74, 0x00, 0x01, b'x',
            0x77, 0x01, 0x16, 0x79, 0x74, 0x00, 0x01, b'y',
        ];
        let constrained = DecodeLimits {
            max_message_bytes: 8,
            ..limits()
        };

        let first = decode_next_remoting_record(&bytes, constrained).unwrap();
        let RemotingRecord::Message { decoded, .. } = first else {
            panic!("expected first remoting message");
        };
        assert_eq!(decoded.bytes_consumed, 8);
        bytes.drain(..decoded.bytes_consumed);

        let second = decode_next_remoting_record(&bytes, constrained).unwrap();
        let RemotingRecord::Message { decoded, .. } = second else {
            panic!("expected second remoting message");
        };
        assert_eq!(decoded.bytes_consumed, 8);
    }

    #[test]
    fn persistent_decoder_rejects_one_record_larger_than_the_message_budget() {
        let mut bytes = vec![0x77, 0x01, 0x16, 0x79, 0x74, 0x00, 0x0a];
        bytes.extend_from_slice(b"0123456789");
        let constrained = DecodeLimits {
            max_message_bytes: 16,
            ..limits()
        };

        assert_eq!(
            decode_next_remoting_record(&bytes, constrained),
            Err(FrameError::Serialization(JavaSerError::Budget(
                DecodeError::MessageTooLarge {
                    limit: 16,
                    actual: 17,
                }
            )))
        );
    }

    #[test]
    fn incremental_decoder_returns_incomplete_on_partial_payload() {
        let bytes = [0x77, 0x01, 0x16, 0x79, 0x74, 0x00];
        assert_eq!(
            decode_next_remoting_record(&bytes, limits()),
            Err(FrameError::Serialization(JavaSerError::UnexpectedEof))
        );
    }

    #[test]
    fn incremental_decoder_handles_close_record_without_a_payload() {
        let bytes = [0x77, 0x02, 0xfe, 0xfe, 0x77, 0x01, 0x16];
        assert_eq!(
            decode_next_remoting_record(&bytes, limits()),
            Ok(RemotingRecord::Closing { bytes_consumed: 4 })
        );
    }

    #[test]
    fn accepts_legacy_versions_but_rejects_unknown_versions() {
        for version in LEGACY_VERSIONS {
            let mut bytes = vec![0xac, 0xed, 0x00, 0x05, 0x77, 0x01, version, 0x79];
            bytes.extend_from_slice(&[0x74, 0x00, 0x00]);
            assert!(matches!(
                decode_remoting_stream(&bytes, limits()),
                Ok(DecodedFrame::Message { version: found, .. }) if found == version
            ));
        }

        assert_eq!(message_prefix(99), Err(FrameError::UnsupportedVersion(99)));
    }

    #[test]
    fn decodes_connection_closing_marker() {
        let bytes = [0xac, 0xed, 0x00, 0x05, 0x77, 0x02, 0xfe, 0xfe];
        assert_eq!(
            decode_remoting_stream(&bytes, limits()).unwrap(),
            DecodedFrame::Closing
        );
        assert_eq!(closing_block(), [0x77, 0x02, 0xfe, 0xfe]);
    }

    #[test]
    fn rejects_extra_bytes_in_version_block() {
        let bytes = [
            0xac, 0xed, 0x00, 0x05, 0x77, 0x02, 0x16, 0x00, 0x79, 0x74, 0x00, 0x00,
        ];
        assert_eq!(
            decode_remoting_stream(&bytes, limits()),
            Err(FrameError::InvalidVersionBlock)
        );
    }

    #[test]
    fn rejects_a_missing_reset_before_the_payload() {
        let bytes = [
            0xac, 0xed, 0x00, 0x05, 0x77, 0x01, 0x16, 0x74, 0x00, 0x01, b'x',
        ];
        assert_eq!(
            decode_remoting_stream(&bytes, limits()),
            Err(FrameError::MissingReset)
        );
    }
}
