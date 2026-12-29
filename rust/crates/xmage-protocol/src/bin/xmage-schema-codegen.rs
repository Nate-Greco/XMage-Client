use std::env;
use std::fs;
use std::path::PathBuf;
use std::process::ExitCode;

use xmage_protocol::{WireSchema, codegen::generate_rust};

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let mut arguments = env::args_os().skip(1);
    let input = arguments.next().map(PathBuf::from);
    let output = arguments.next().map(PathBuf::from);

    if input.is_none() || output.is_none() || arguments.next().is_some() {
        return Err(
            "usage: cargo run -p xmage-protocol --bin xmage-schema-codegen -- <schema.json> <output.rs>"
                .into(),
        );
    }

    let input = input.expect("checked above");
    let output = output.expect("checked above");
    let input_bytes = fs::read(&input)?;
    let schema = WireSchema::parse(&input_bytes)?;
    let generated = generate_rust(&schema)?;

    if let Some(parent) = output.parent() {
        fs::create_dir_all(parent)?;
    }
    fs::write(&output, generated)?;

    eprintln!(
        "generated {} classes, {} MageServer methods and {} callbacks into {}",
        schema.classes.len(),
        schema.mage_server.len(),
        schema.callback_methods.len(),
        output.display()
    );
    Ok(())
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("xmage-schema-codegen: {error}");
            ExitCode::FAILURE
        }
    }
}
