//! `docdazi`: what an AI calls (cli.rs). A program of its own, because the app has no console to write to.

fn main() {
    std::process::exit(docdazi_lib::cli())
}
