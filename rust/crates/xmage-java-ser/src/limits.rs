//! Resource budgets for untrusted serialized streams and compressed payloads.

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct DecodeLimits {
    pub max_message_bytes: usize,
    pub max_decompressed_bytes: usize,
    pub max_compression_ratio: usize,
    pub max_nodes: usize,
    pub max_handles: usize,
    pub max_collection_elements: usize,
    pub max_depth: usize,
    pub max_total_string_bytes: usize,
    pub max_total_field_name_bytes: usize,
}

impl Default for DecodeLimits {
    fn default() -> Self {
        Self {
            max_message_bytes: 16 * 1024 * 1024,
            max_decompressed_bytes: 64 * 1024 * 1024,
            max_compression_ratio: 128,
            max_nodes: 1_000_000,
            max_handles: 1_000_000,
            max_collection_elements: 1_000_000,
            max_depth: 128,
            max_total_string_bytes: 32 * 1024 * 1024,
            max_total_field_name_bytes: 2 * 1024 * 1024,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DecodeError {
    MessageTooLarge {
        limit: usize,
        actual: usize,
    },
    DecompressedTooLarge {
        limit: usize,
        actual: usize,
    },
    CompressionRatioExceeded {
        limit: usize,
        compressed: usize,
        decompressed: usize,
    },
    NodeLimitExceeded {
        limit: usize,
    },
    HandleLimitExceeded {
        limit: usize,
    },
    CollectionLimitExceeded {
        limit: usize,
        actual: usize,
    },
    DepthLimitExceeded {
        limit: usize,
        actual: usize,
    },
    StringBudgetExceeded {
        limit: usize,
    },
    FieldNameBudgetExceeded {
        limit: usize,
    },
    ArithmeticOverflow,
}

/// Per-message accounting. The parser calls these methods before allocating or
/// appending data; checked arithmetic prevents hostile declared lengths from
/// wrapping into small allocations.
#[derive(Clone, Debug)]
pub struct DecodeBudget {
    limits: DecodeLimits,
    nodes: usize,
    handles: usize,
    collection_elements: usize,
    string_bytes: usize,
    field_name_bytes: usize,
}

impl DecodeBudget {
    pub fn new(limits: DecodeLimits) -> Self {
        Self {
            limits,
            nodes: 0,
            handles: 0,
            collection_elements: 0,
            string_bytes: 0,
            field_name_bytes: 0,
        }
    }

    pub fn limits(&self) -> DecodeLimits {
        self.limits
    }

    pub fn check_message_bytes(&self, actual: usize) -> Result<(), DecodeError> {
        if actual > self.limits.max_message_bytes {
            return Err(DecodeError::MessageTooLarge {
                limit: self.limits.max_message_bytes,
                actual,
            });
        }
        Ok(())
    }

    pub fn check_decompressed_bytes(
        &self,
        compressed: usize,
        decompressed: usize,
    ) -> Result<(), DecodeError> {
        if decompressed > self.limits.max_decompressed_bytes {
            return Err(DecodeError::DecompressedTooLarge {
                limit: self.limits.max_decompressed_bytes,
                actual: decompressed,
            });
        }

        let ratio_exceeded = if compressed == 0 {
            decompressed > 0
        } else {
            let maximum = compressed
                .checked_mul(self.limits.max_compression_ratio)
                .ok_or(DecodeError::ArithmeticOverflow)?;
            decompressed > maximum
        };

        if ratio_exceeded {
            return Err(DecodeError::CompressionRatioExceeded {
                limit: self.limits.max_compression_ratio,
                compressed,
                decompressed,
            });
        }
        Ok(())
    }

    pub fn charge_node(&mut self) -> Result<(), DecodeError> {
        self.nodes = self
            .nodes
            .checked_add(1)
            .ok_or(DecodeError::ArithmeticOverflow)?;
        if self.nodes > self.limits.max_nodes {
            return Err(DecodeError::NodeLimitExceeded {
                limit: self.limits.max_nodes,
            });
        }
        Ok(())
    }

    pub fn charge_handle(&mut self) -> Result<(), DecodeError> {
        self.handles = self
            .handles
            .checked_add(1)
            .ok_or(DecodeError::ArithmeticOverflow)?;
        if self.handles > self.limits.max_handles {
            return Err(DecodeError::HandleLimitExceeded {
                limit: self.limits.max_handles,
            });
        }
        Ok(())
    }

    pub fn charge_collection(&mut self, elements: usize) -> Result<(), DecodeError> {
        self.collection_elements = self
            .collection_elements
            .checked_add(elements)
            .ok_or(DecodeError::ArithmeticOverflow)?;
        if self.collection_elements > self.limits.max_collection_elements {
            return Err(DecodeError::CollectionLimitExceeded {
                limit: self.limits.max_collection_elements,
                actual: self.collection_elements,
            });
        }
        Ok(())
    }

    pub fn charge_string_bytes(&mut self, bytes: usize) -> Result<(), DecodeError> {
        self.string_bytes = self
            .string_bytes
            .checked_add(bytes)
            .ok_or(DecodeError::ArithmeticOverflow)?;
        if self.string_bytes > self.limits.max_total_string_bytes {
            return Err(DecodeError::StringBudgetExceeded {
                limit: self.limits.max_total_string_bytes,
            });
        }
        Ok(())
    }

    pub fn charge_field_name_bytes(&mut self, bytes: usize) -> Result<(), DecodeError> {
        self.field_name_bytes = self
            .field_name_bytes
            .checked_add(bytes)
            .ok_or(DecodeError::ArithmeticOverflow)?;
        if self.field_name_bytes > self.limits.max_total_field_name_bytes {
            return Err(DecodeError::FieldNameBudgetExceeded {
                limit: self.limits.max_total_field_name_bytes,
            });
        }
        Ok(())
    }

    pub fn check_depth(&self, depth: usize) -> Result<(), DecodeError> {
        if depth > self.limits.max_depth {
            return Err(DecodeError::DepthLimitExceeded {
                limit: self.limits.max_depth,
                actual: depth,
            });
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn message_and_decompression_budgets_are_enforced() {
        let limits = DecodeLimits {
            max_message_bytes: 16,
            max_decompressed_bytes: 32,
            max_compression_ratio: 4,
            ..DecodeLimits::default()
        };
        let budget = DecodeBudget::new(limits);

        assert!(budget.check_message_bytes(16).is_ok());
        assert_eq!(
            budget.check_message_bytes(17),
            Err(DecodeError::MessageTooLarge {
                limit: 16,
                actual: 17
            })
        );
        assert!(budget.check_decompressed_bytes(8, 32).is_ok());
        assert_eq!(
            budget.check_decompressed_bytes(8, 33),
            Err(DecodeError::DecompressedTooLarge {
                limit: 32,
                actual: 33
            })
        );
        assert_eq!(
            budget.check_decompressed_bytes(1, 5),
            Err(DecodeError::CompressionRatioExceeded {
                limit: 4,
                compressed: 1,
                decompressed: 5,
            })
        );
    }

    #[test]
    fn aggregate_string_and_node_budgets_are_enforced() {
        let limits = DecodeLimits {
            max_nodes: 1,
            max_total_string_bytes: 4,
            ..DecodeLimits::default()
        };
        let mut budget = DecodeBudget::new(limits);
        budget.charge_node().unwrap();
        assert_eq!(
            budget.charge_node(),
            Err(DecodeError::NodeLimitExceeded { limit: 1 })
        );
        budget.charge_string_bytes(3).unwrap();
        assert_eq!(
            budget.charge_string_bytes(2),
            Err(DecodeError::StringBudgetExceeded { limit: 4 })
        );
    }
}
