//! A small plugin that works: a list the person and Nemeka keep together.
use rmcp::{ErrorData, Json, ServerHandler, ServiceExt, handler::server::wrapper::Parameters, schemars, tool, tool_handler, tool_router, transport::stdio};
use std::{env, fs, path::PathBuf};

#[derive(serde::Deserialize, schemars::JsonSchema)]
struct Line {
    text: String,
}

#[derive(serde::Deserialize, schemars::JsonSchema)]
struct Number {
    number: usize,
}

#[derive(serde::Serialize, schemars::JsonSchema)]
struct List {
    result: Vec<String>,
}

#[derive(Clone)]
struct MyPlugin;

type Answer = Result<Json<List>, ErrorData>;

fn wrong(why: impl ToString) -> ErrorData {
    ErrorData::invalid_params(why.to_string(), None)
}

/// The only folder a plugin can write in. It survives updates.
fn file() -> PathBuf {
    PathBuf::from(env::var("NEMEKA_DATA").unwrap_or(".".into())).join("list.json")
}

fn read() -> Result<Vec<String>, ErrorData> {
    match fs::read_to_string(file()) {
        Ok(text) => serde_json::from_str(&text).map_err(wrong),
        Err(_) => Ok(vec![]),
    }
}

fn write(lines: Vec<String>) -> Answer {
    let new = file().with_extension("new");
    fs::write(&new, serde_json::to_string_pretty(&lines).map_err(wrong)?).map_err(wrong)?;
    fs::rename(new, file()).map_err(wrong)?;
    Ok(Json(List { result: lines }))
}

#[tool_router]
impl MyPlugin {
    #[tool(description = "Read the whole list, in order.", annotations(read_only_hint = true))]
    async fn items(&self) -> Answer {
        Ok(Json(List { result: read()? }))
    }

    #[tool(description = "Add one line at the end of the list.")]
    async fn add(&self, Parameters(Line { text }): Parameters<Line>) -> Answer {
        let mut lines = read()?;
        lines.push(text.trim().into());
        write(lines)
    }

    #[tool(description = "Take one line out of the list. The first line is number 1.", annotations(destructive_hint = true))]
    async fn remove(&self, Parameters(Number { number }): Parameters<Number>) -> Answer {
        let mut lines = read()?;
        if number < 1 || number > lines.len() {
            return Err(wrong(format!("There is no line {number}. The list has {}.", lines.len())));
        }
        lines.remove(number - 1);
        write(lines)
    }
}

#[tool_handler]
impl ServerHandler for MyPlugin {}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    MyPlugin.serve(stdio()).await?.waiting().await?;
    Ok(())
}
