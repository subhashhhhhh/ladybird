/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// FORK: Scriptlet resources from uBlock Origin's sources (LAD-25).
//
// uBlock Origin keeps its scriptlets as ES modules: top-level functions (and a few classes), each made a scriptlet by a
// call such as `registerScriptlet(setConstant, { name: 'set-constant.js', aliases: [...], dependencies: [...] })`, or
// `builtinScriptlets.push({ name: ..., fn: ..., dependencies: [...] })`. adblock-rust wants a list of resources whose
// content is such a function. The sources are read here, and never run: a tokenizer that knows enough of JavaScript to
// skip over comments, strings, templates and regular expressions finds the top-level declarations and the literal
// objects that make them scriptlets, and the source text of each function is cut out of the file.

use std::collections::HashMap;

#[derive(Clone, Debug, PartialEq)]
enum TokenKind {
    Name(String),
    String(String),
    Punctuator(char),
    Other,
}

#[derive(Clone, Debug)]
struct Token {
    kind: TokenKind,
    start: usize,
    end: usize,
}

impl Token {
    fn is_name(&self, name: &str) -> bool {
        matches!(&self.kind, TokenKind::Name(n) if n == name)
    }

    fn is_punctuator(&self, punctuator: char) -> bool {
        self.kind == TokenKind::Punctuator(punctuator)
    }

    fn name(&self) -> Option<&str> {
        match &self.kind {
            TokenKind::Name(name) => Some(name),
            _ => None,
        }
    }
}

fn is_name_character(c: char) -> bool {
    c.is_alphanumeric() || c == '_' || c == '$' || c as u32 > 0x7f
}

// The words after which a slash starts a regular expression, not a division.
const KEYWORDS_BEFORE_EXPRESSION: &[&str] = &[
    "return", "typeof", "case", "do", "else", "in", "of", "new", "delete", "void", "throw", "instanceof", "yield", "await",
];

struct Tokenizer<'a> {
    source: &'a str,
    bytes: &'a [u8],
    position: usize,
    tokens: Vec<Token>,
    // For each template whose substitution is open, how deep in braces the substitution is.
    template_substitutions: Vec<usize>,
    brace_depth: usize,
}

impl<'a> Tokenizer<'a> {
    fn new(source: &'a str) -> Self {
        Self {
            source,
            bytes: source.as_bytes(),
            position: 0,
            tokens: Vec::new(),
            template_substitutions: Vec::new(),
            brace_depth: 0,
        }
    }

    fn peek(&self, offset: usize) -> Option<u8> {
        self.bytes.get(self.position + offset).copied()
    }

    fn push(&mut self, kind: TokenKind, start: usize) {
        self.tokens.push(Token {
            kind,
            start,
            end: self.position,
        });
    }

    fn slash_starts_regular_expression(&self) -> bool {
        let Some(previous) = self.tokens.last() else {
            return true;
        };
        match &previous.kind {
            TokenKind::Punctuator(c) => *c != ')' && *c != ']',
            TokenKind::Name(name) => KEYWORDS_BEFORE_EXPRESSION.contains(&name.as_str()),
            TokenKind::String(_) | TokenKind::Other => false,
        }
    }

    // Skips a quoted string, with the position on its opening quote, and gives its value where it has no escapes
    // other than simple ones.
    fn string(&mut self) -> Option<String> {
        let quote = self.bytes[self.position];
        self.position += 1;
        let mut value = String::new();
        while let Some(c) = self.peek(0) {
            if c == quote {
                self.position += 1;
                return Some(value);
            }
            if c == b'\\' {
                let escaped = self.peek(1)?;
                value.push(match escaped {
                    b'n' => '\n',
                    b't' => '\t',
                    b'r' => '\r',
                    other => other as char,
                });
                self.position += 2;
                continue;
            }
            if c == b'\n' {
                return None;
            }
            let character = self.source[self.position..].chars().next()?;
            value.push(character);
            self.position += character.len_utf8();
        }
        None
    }

    // Skips the text of a template, from after its backtick or the brace that ends a substitution, to its end or the
    // start of its next substitution.
    fn template_text(&mut self) -> Option<()> {
        while let Some(c) = self.peek(0) {
            match c {
                b'\\' => self.position += 2,
                b'`' => {
                    self.position += 1;
                    return Some(());
                }
                b'$' if self.peek(1) == Some(b'{') => {
                    self.position += 2;
                    self.template_substitutions.push(self.brace_depth);
                    self.brace_depth += 1;
                    return Some(());
                }
                _ => self.position += 1,
            }
        }
        None
    }

    fn regular_expression(&mut self) -> Option<()> {
        self.position += 1;
        let mut in_class = false;
        while let Some(c) = self.peek(0) {
            match c {
                b'\\' => self.position += 2,
                b'[' => {
                    in_class = true;
                    self.position += 1;
                }
                b']' => {
                    in_class = false;
                    self.position += 1;
                }
                b'/' if !in_class => {
                    self.position += 1;
                    while self.peek(0).is_some_and(|c| c.is_ascii_alphabetic()) {
                        self.position += 1;
                    }
                    return Some(());
                }
                b'\n' => return None,
                _ => self.position += 1,
            }
        }
        None
    }

    fn tokenize(mut self) -> Option<Vec<Token>> {
        while let Some(c) = self.peek(0) {
            let start = self.position;
            match c {
                b' ' | b'\t' | b'\n' | b'\r' => self.position += 1,
                b'/' if self.peek(1) == Some(b'/') => {
                    while self.peek(0).is_some_and(|c| c != b'\n') {
                        self.position += 1;
                    }
                }
                b'/' if self.peek(1) == Some(b'*') => {
                    let end = self.source[self.position + 2..].find("*/")?;
                    self.position += 2 + end + 2;
                }
                b'/' if self.slash_starts_regular_expression() => {
                    self.regular_expression()?;
                    self.push(TokenKind::Other, start);
                }
                b'\'' | b'"' => {
                    let value = self.string()?;
                    self.push(TokenKind::String(value), start);
                }
                b'`' => {
                    self.position += 1;
                    self.template_text()?;
                    self.push(TokenKind::Other, start);
                }
                b'{' => {
                    self.position += 1;
                    self.brace_depth += 1;
                    self.push(TokenKind::Punctuator('{'), start);
                }
                b'}' => {
                    self.position += 1;
                    self.brace_depth = self.brace_depth.checked_sub(1)?;
                    if self.template_substitutions.last() == Some(&self.brace_depth) {
                        self.template_substitutions.pop();
                        self.template_text()?;
                        self.push(TokenKind::Other, start);
                    } else {
                        self.push(TokenKind::Punctuator('}'), start);
                    }
                }
                _ => {
                    let character = self.source[self.position..].chars().next()?;
                    if is_name_character(character) {
                        let length = self.source[self.position..]
                            .find(|c: char| !is_name_character(c))
                            .unwrap_or(self.source.len() - self.position);
                        self.position += length;
                        let word = &self.source[start..self.position];
                        let kind = if word.starts_with(|c: char| c.is_ascii_digit()) {
                            // NB: A number such as 1.5e+3 leaves its dot and sign as punctuators, which is harmless.
                            TokenKind::Other
                        } else {
                            TokenKind::Name(word.to_string())
                        };
                        self.push(kind, start);
                    } else {
                        self.position += character.len_utf8();
                        self.push(TokenKind::Punctuator(character), start);
                    }
                }
            }
        }
        if self.brace_depth != 0 || !self.template_substitutions.is_empty() {
            return None;
        }
        Some(self.tokens)
    }
}

/// The index of the token that closes the bracket at `open`.
fn matching_bracket(tokens: &[Token], open: usize) -> Option<usize> {
    let mut depth = 0usize;
    for (index, token) in tokens.iter().enumerate().skip(open) {
        match token.kind {
            TokenKind::Punctuator('{' | '(' | '[') => depth += 1,
            TokenKind::Punctuator('}' | ')' | ']') => {
                depth = depth.checked_sub(1)?;
                if depth == 0 {
                    return Some(index);
                }
            }
            _ => {}
        }
    }
    None
}

#[derive(Debug, PartialEq)]
enum Value {
    String(String),
    Name(String),
    Boolean(bool),
    List(Vec<Value>),
    Unknown,
}

/// Reads the literal object whose opening brace is at `open`: its properties whose values are strings, names, booleans
/// or lists of those.
fn object_literal(tokens: &[Token], open: usize) -> Option<HashMap<String, Value>> {
    let close = matching_bracket(tokens, open)?;
    let mut properties = HashMap::new();
    let mut index = open + 1;
    while index < close {
        let key = match &tokens[index].kind {
            TokenKind::Name(name) => name.clone(),
            TokenKind::String(string) => string.clone(),
            _ => return None,
        };
        if !tokens.get(index + 1)?.is_punctuator(':') {
            return None;
        }
        index += 2;
        let (value, next) = value(tokens, index)?;
        properties.insert(key, value);
        index = next;
        if tokens[index].is_punctuator(',') {
            index += 1;
        } else if index != close {
            return None;
        }
    }
    Some(properties)
}

/// The value that starts at `index`, and the index of the token after it.
fn value(tokens: &[Token], index: usize) -> Option<(Value, usize)> {
    let token = tokens.get(index)?;
    match &token.kind {
        TokenKind::String(string) => Some((Value::String(string.clone()), index + 1)),
        TokenKind::Name(name) if name == "true" || name == "false" => Some((Value::Boolean(name == "true"), index + 1)),
        TokenKind::Name(name) if !tokens.get(index + 1)?.is_punctuator('.') && !tokens.get(index + 1)?.is_punctuator('(') => {
            Some((Value::Name(name.clone()), index + 1))
        }
        TokenKind::Punctuator('[') => {
            let close = matching_bracket(tokens, index)?;
            let mut items = Vec::new();
            let mut item_index = index + 1;
            while item_index < close {
                let (item, next) = value(tokens, item_index)?;
                items.push(item);
                item_index = next;
                if tokens[item_index].is_punctuator(',') {
                    item_index += 1;
                } else if item_index != close {
                    return None;
                }
            }
            Some((Value::List(items), close + 1))
        }
        _ => {
            // Anything else is skipped to the comma or the brace that ends it.
            let mut depth = 0usize;
            let mut next = index;
            loop {
                let token = tokens.get(next)?;
                match token.kind {
                    TokenKind::Punctuator('{' | '(' | '[') => depth += 1,
                    TokenKind::Punctuator('}' | ')' | ']') if depth == 0 => break,
                    TokenKind::Punctuator('}' | ')' | ']') => depth -= 1,
                    TokenKind::Punctuator(',') if depth == 0 => break,
                    _ => {}
                }
                next += 1;
            }
            Some((Value::Unknown, next))
        }
    }
}

struct Registration {
    function: String,
    properties: HashMap<String, Value>,
}

#[derive(Default)]
struct Declarations {
    // A top-level function or class, by name, and its source text.
    sources: HashMap<String, String>,
    // A name that is another's: `const A = B;` and `import { B as A }`.
    aliases: HashMap<String, String>,
    registrations: Vec<Registration>,
}

impl Declarations {
    fn read(&mut self, source: &str) -> Option<()> {
        let tokens = Tokenizer::new(source).tokenize()?;
        let mut index = 0;
        while index < tokens.len() {
            let token = &tokens[index];
            let next = |offset: usize| tokens.get(index + offset);

            // `function name(...) {...}`, `async function`, `function*`.
            if token.is_name("function") || (token.is_name("async") && next(1).is_some_and(|t| t.is_name("function"))) {
                let mut cursor = index + if token.is_name("async") { 2 } else { 1 };
                if tokens.get(cursor).is_some_and(|t| t.is_punctuator('*')) {
                    cursor += 1;
                }
                // NB: A function without a name is an expression, which is read over like anything else.
                let Some(name) = tokens.get(cursor).and_then(Token::name).map(str::to_string) else {
                    index += 1;
                    continue;
                };
                let parameters_close = matching_bracket(&tokens, cursor + 1)?;
                if !tokens.get(parameters_close + 1)?.is_punctuator('{') {
                    return None;
                }
                let body_close = matching_bracket(&tokens, parameters_close + 1)?;
                self.sources.insert(name, source[token.start..tokens[body_close].end].to_string());
                index = body_close + 1;
                continue;
            }

            // `class Name [extends ...] {...}`.
            if token.is_name("class") {
                let Some(name) = next(1).and_then(Token::name).map(str::to_string) else {
                    index += 1;
                    continue;
                };
                let open = (index + 2..tokens.len()).find(|&i| tokens[i].is_punctuator('{'))?;
                let close = matching_bracket(&tokens, open)?;
                self.sources.insert(name, source[token.start..tokens[close].end].to_string());
                index = close + 1;
                continue;
            }

            // `import { a, b as c } from '...';`.
            if token.is_name("import") && next(1).is_some_and(|t| t.is_punctuator('{')) {
                let close = matching_bracket(&tokens, index + 1)?;
                let mut cursor = index + 2;
                while cursor < close {
                    let imported = tokens[cursor].name();
                    if tokens.get(cursor + 1).is_some_and(|t| t.is_name("as")) {
                        if let (Some(imported), Some(local)) = (imported, tokens.get(cursor + 2).and_then(Token::name)) {
                            self.aliases.insert(local.to_string(), imported.to_string());
                        }
                        cursor += 3;
                    } else {
                        cursor += 1;
                    }
                    if tokens.get(cursor).is_some_and(|t| t.is_punctuator(',')) {
                        cursor += 1;
                    }
                }
                index = close + 1;
                continue;
            }

            // `const A = B;`.
            if (token.is_name("const") || token.is_name("let") || token.is_name("var"))
                && next(2).is_some_and(|t| t.is_punctuator('='))
                && next(4).is_some_and(|t| t.is_punctuator(';'))
            {
                if let (Some(alias), Some(name)) = (next(1).and_then(Token::name), next(3).and_then(Token::name)) {
                    self.aliases.insert(alias.to_string(), name.to_string());
                }
            }

            // `registerScriptlet(fn, {...})`.
            if token.is_name("registerScriptlet")
                && next(1).is_some_and(|t| t.is_punctuator('('))
                && next(3).is_some_and(|t| t.is_punctuator(','))
                && next(4).is_some_and(|t| t.is_punctuator('{'))
            {
                let function = next(2)?.name()?.to_string();
                let properties = object_literal(&tokens, index + 4)?;
                self.registrations.push(Registration { function, properties });
            }

            // `builtinScriptlets.push({...})`.
            if token.is_name("builtinScriptlets")
                && next(1).is_some_and(|t| t.is_punctuator('.'))
                && next(2).is_some_and(|t| t.is_name("push"))
                && next(3).is_some_and(|t| t.is_punctuator('('))
                && next(4).is_some_and(|t| t.is_punctuator('{'))
            {
                let properties = object_literal(&tokens, index + 4)?;
                if let Some(Value::Name(function)) = properties.get("fn") {
                    let function = function.clone();
                    self.registrations.push(Registration { function, properties });
                }
            }

            // Anything else in braces is skipped as a whole, so that only the top level is read.
            if token.is_punctuator('{') {
                index = matching_bracket(&tokens, index)? + 1;
                continue;
            }
            index += 1;
        }
        Some(())
    }

    fn resolve<'b>(&'b self, mut name: &'b str) -> &'b str {
        for _ in 0..8 {
            match self.aliases.get(name) {
                Some(original) => name = original,
                None => break,
            }
        }
        name
    }
}

fn strings(value: Option<&Value>) -> Vec<String> {
    match value {
        Some(Value::String(string)) => vec![string.clone()],
        Some(Value::List(items)) => items
            .iter()
            .filter_map(|item| match item {
                Value::String(string) => Some(string.clone()),
                _ => None,
            })
            .collect(),
        _ => Vec::new(),
    }
}

fn base64(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let n = (chunk[0] as u32) << 16 | (*chunk.get(1).unwrap_or(&0) as u32) << 8 | *chunk.get(2).unwrap_or(&0) as u32;
        out.push(ALPHABET[(n >> 18) as usize & 63] as char);
        out.push(ALPHABET[(n >> 12) as usize & 63] as char);
        out.push(if chunk.len() > 1 { ALPHABET[(n >> 6) as usize & 63] as char } else { '=' });
        out.push(if chunk.len() > 2 { ALPHABET[n as usize & 63] as char } else { '=' });
    }
    out
}

/// The permission of a scriptlet that uBlock Origin gives only to its own lists. None of ours has it.
pub const TRUSTED_SCRIPTLET_PERMISSION: u8 = 0b1000_0000;

/// The scriptlets of uBlock Origin's sources, as a JSON list of adblock-rust resources, and how many of them there are.
/// None when a source is not one that can be read.
pub fn resources_from_sources<'s>(sources: impl IntoIterator<Item = &'s str>) -> Option<(String, usize)> {
    let mut declarations = Declarations::default();
    for source in sources {
        declarations.read(source)?;
    }

    // A dependency may be named by its function, whose registration gives its name.
    let mut names_by_function = HashMap::new();
    for registration in &declarations.registrations {
        if let Some(Value::String(name)) = registration.properties.get("name") {
            names_by_function.insert(declarations.resolve(&registration.function).to_string(), name.clone());
        }
    }

    let mut resources = Vec::new();
    for registration in &declarations.registrations {
        let Some(Value::String(name)) = registration.properties.get("name") else {
            continue;
        };
        let Some(source) = declarations.sources.get(declarations.resolve(&registration.function)) else {
            continue;
        };
        let dependencies: Vec<String> = match registration.properties.get("dependencies") {
            Some(Value::List(items)) => items
                .iter()
                .filter_map(|item| match item {
                    Value::String(name) => Some(name.clone()),
                    Value::Name(function) => names_by_function.get(declarations.resolve(function)).cloned(),
                    _ => None,
                })
                .collect(),
            _ => Vec::new(),
        };
        let requires_trust = registration.properties.get("requiresTrust") == Some(&Value::Boolean(true));
        let mime = if name.ends_with(".fn") { "fn/javascript" } else { "application/javascript" };

        let mut resource = serde_json::json!({
            "name": name,
            "aliases": strings(registration.properties.get("aliases")),
            "kind": { "mime": mime },
            "content": base64(source.as_bytes()),
            "dependencies": dependencies,
        });
        if requires_trust {
            resource["permission"] = serde_json::json!(TRUSTED_SCRIPTLET_PERMISSION);
        }
        resources.push(resource);
    }

    let count = resources.len();
    Some((serde_json::Value::Array(resources).to_string(), count))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_registrations_and_skips_tricky_tokens() {
        let base = "export const registerScriptlet = (fn, details) => { details.fn = fn; };";
        let source = r#"
import { registerScriptlet } from './base.js';
import { Other as __Other__ } from '../other.js';
export const Other = __Other__;
registerScriptlet(Other, { name: 'other.fn' });
/* a { comment */
// another {
export function safeSelf() {
    const re = /[}{]\/`/g;
    const t = `a ${ `b ${ '}' }` } {`;
    return { re, t, d: 4 / 2 };
}
registerScriptlet(safeSelf, { name: 'safe-self.fn' });
export function setConstant(a = '', b = '') {
    safeSelf();
}
registerScriptlet(setConstant, {
    name: 'set-constant.js',
    aliases: [ 'set.js', ],
    dependencies: [ safeSelf, 'other.fn' ],
    world: 'ISOLATED',
});
builtinScriptlets.push({
    name: 'trusted-thing.js',
    requiresTrust: true,
    fn: trustedThing,
    dependencies: [ 'safe-self.fn' ],
});
function trustedThing() { if (x) { return '}'; } }
"#;
        let other = "export class Other { method() { return '{'; } }";
        let (json, count) = resources_from_sources([base, source, other]).unwrap();
        assert_eq!(count, 4);
        let list: serde_json::Value = serde_json::from_str(&json).unwrap();
        let by_name = |name: &str| list.as_array().unwrap().iter().find(|r| r["name"] == name).unwrap().clone();
        let set_constant = by_name("set-constant.js");
        assert_eq!(set_constant["aliases"], serde_json::json!(["set.js"]));
        assert_eq!(set_constant["dependencies"], serde_json::json!(["safe-self.fn", "other.fn"]));
        assert_eq!(set_constant["content"], base64(b"function setConstant(a = '', b = '') {\n    safeSelf();\n}"));
        assert_eq!(by_name("safe-self.fn")["kind"]["mime"], "fn/javascript");
        assert!(by_name("safe-self.fn")["content"].as_str().is_some());
        assert_eq!(by_name("other.fn")["content"], base64(other.trim_start_matches("export ").as_bytes()));
        assert_eq!(by_name("trusted-thing.js")["permission"], serde_json::json!(TRUSTED_SCRIPTLET_PERMISSION));
        assert!(by_name("set-constant.js").get("permission").is_none());
    }

    #[test]
    fn base64_matches_known_values() {
        assert_eq!(base64(b""), "");
        assert_eq!(base64(b"f"), "Zg==");
        assert_eq!(base64(b"fo"), "Zm8=");
        assert_eq!(base64(b"foo"), "Zm9v");
        assert_eq!(base64(b"foobar"), "Zm9vYmFy");
    }
}
