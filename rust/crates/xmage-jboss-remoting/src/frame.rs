//! Version-prefixed JBoss Remoting 2 message records.
//!
//! On a persistent JBoss object stream, each message starts with a one-byte
//! version written in block-data mode, followed by TC_RESET, then the serialized
//! request/response object. The stock XMage client uses Remoting 2.2 (22); older
//! peers may use versions 1 or 2. A closing record starts with 254.

use xmage_java_ser::{decode_stream, DecodeLimits, DecodedStream, JavaSerError, StreamItem};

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

#[derive(Clone, Debug, PartialEq)]
pub enum DecodedFrame {
    /// Peer closed this pooled connection using JBoss's 254 marker.
    Closing,
    /// Complete stream containing the version/reset prefix and at least one payload root.
    Message {
        version: u8,
        stream: DecodedStream,
    },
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

    if !stream.items.iter().skip(2).any(|item| matches!(item, StreamItem::Object(_))) {
        return Err(FrameError::MissingPayload);
    }

    Ok(DecodedFrame::Message { version, stream })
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
        let bytes = [
            0xac, 0xed, 0x00, 0x05,
            0x77, 0x02, 0xfe, 0xfe,
        ];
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
            0xac, 0xed, 0x00, 0x05,
            0x77, 0x01, 0x16,
            0x74, 0x00, 0x01, b'x',
        ];
        assert_eq!(
            decode_remoting_stream(&bytes, limits()),
            Err(FrameError::MissingReset)
        );
    }
}
