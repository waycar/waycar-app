//! Hermes: the marked `hooks:` block of config.yaml and what the allowlist
//! needs to know about each command (agent-hooks.js).

use std::ops::Range;
use std::os::unix::fs::MetadataExt;
use std::path::Path;

use crate::js_date::iso_string;
use crate::js_json::{Json, parse, quote};
use crate::jsx;

use super::entries::{HERMES_ENTRIES, HOOK_TIMEOUT_SEC};
use super::groups::hook_command;

pub const HERMES_BLOCK_BEGIN: &str = "# >>> waycar hooks: managed by `waycar hooks install`; `waycar hooks uninstall` removes this block";
pub const HERMES_BLOCK_END: &str = "# <<< waycar hooks";

/// Our marked `hooks:` block for config.yaml, ending in a newline.
pub fn hermes_block(plugin_root: &Path) -> String {
    let mut lines = vec![HERMES_BLOCK_BEGIN.to_string(), "hooks:".to_string()];
    for (event, _, status) in HERMES_ENTRIES {
        // A JSON string is a valid YAML double-quoted scalar.
        let command = quote(&hook_command(plugin_root, "hermes", status, event));
        lines.push(format!("  {event}:"));
        lines.push(format!("    - command: {command}"));
        lines.push(format!("      timeout: {HOOK_TIMEOUT_SEC}"));
    }
    lines.push(HERMES_BLOCK_END.to_string());
    lines.push(String::new());
    lines.join("\n")
}

/// config.yaml split into our block (or none) and the rest. Install puts one
/// blank line before the block; the split takes it out again, so uninstall
/// restores the file as it was.
pub fn split_hermes_config(text: Option<&str>) -> (Option<String>, String) {
    let source = text.unwrap_or("");
    let lines: Vec<&str> = source.split('\n').collect();
    let Some(begin) = lines.iter().position(|line| *line == HERMES_BLOCK_BEGIN) else {
        return (None, source.to_string());
    };
    let Some(end) = lines[begin..]
        .iter()
        .position(|line| *line == HERMES_BLOCK_END)
        .map(|at| begin + at)
    else {
        return (None, source.to_string());
    };
    let mut before = lines[..begin].to_vec();
    if before.len() >= 2 && before.last() == Some(&"") {
        before.pop();
    }
    let block = format!("{}\n", lines[begin..=end].join("\n"));
    before.extend_from_slice(&lines[end + 1..]);
    (Some(block), before.join("\n"))
}

/// `/^hooks[ \t]*:/m`: a top-level `hooks:` key. `^` of a multiline JS regex
/// also matches after U+2028 and U+2029, and after a lone `\r`.
pub fn has_top_level_hooks(text: &str) -> bool {
    let mut starts = vec![0];
    for (at, c) in text.char_indices() {
        if matches!(c, '\n' | '\r' | '\u{2028}' | '\u{2029}') {
            starts.push(at + c.len_utf8());
        }
    }
    starts.into_iter().any(|start| {
        text[start..]
            .strip_prefix("hooks")
            .is_some_and(|rest| rest.trim_start_matches([' ', '\t']).starts_with(':'))
    })
}

/// Recover only the block-style subset emitted for our hooks, including YAML
/// writers' indentless lists and folded scalars. This is deliberately not
/// a general YAML merge: unknown fields, flow syntax and foreign commands stay
/// untouched. The returned byte span excludes surrounding keys and comments.
pub fn unmarked_hermes_hooks(text: &str) -> Result<Option<Range<usize>>, String> {
    let mut offset = 0;
    let lines: Vec<(usize, &str)> = text
        .split_inclusive('\n')
        .map(|line| {
            let start = offset;
            offset += line.len();
            (start, line)
        })
        .collect();
    let starts: Vec<usize> = lines
        .iter()
        .enumerate()
        .filter(|(_, (_, line))| has_top_level_hooks(line))
        .map(|(at, _)| at)
        .collect();
    let Some(&start) = starts.first() else {
        return Ok(None);
    };
    if starts.len() != 1 {
        return Err("hooks handler 0 field hooks".into());
    }
    let mut end = start;
    for (at, (_, line)) in lines.iter().enumerate().skip(start + 1) {
        let content = line.trim();
        if content.is_empty() || content.starts_with('#') {
            continue;
        }
        if !line.starts_with(' ') {
            break;
        }
        end = at;
    }
    let content: Vec<&str> = lines[start..=end]
        .iter()
        .map(|(_, line)| line.trim_end())
        .collect();
    let header = content[0];
    let header = match header.split_once('#') {
        Some((key, _)) if key.ends_with(' ') || key.ends_with('\t') => key.trim_end(),
        _ => header,
    };
    if header
        .strip_suffix(':')
        .is_none_or(|key| key.trim_end() != "hooks")
    {
        return Err("hooks handler 0 field hooks".into());
    }
    let mut event = None;
    let mut handler_indent = None;
    let mut handler_index = 0;
    let mut commands = 0;
    let mut foreign = Vec::new();
    let mut remaining = content[1..].iter().peekable();
    while let Some(line) = remaining.next() {
        let trimmed = line.trim_start();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let indent = line.len() - trimmed.len();
        if let Some(name) = trimmed.strip_suffix(':')
            && !name.is_empty()
            && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
            && event.is_none_or(|(_, event_indent)| indent == event_indent)
        {
            if let Some((previous, _)) = event
                && handler_indent.is_none()
            {
                foreign.push(format!("{previous} handler 0 field handlers"));
            }
            event = Some((name, indent));
            handler_indent = None;
            handler_index = 0;
            continue;
        }
        let name = event.map_or("hooks", |(name, _)| name);
        if trimmed == "-" || trimmed.starts_with("- ") {
            handler_index += 1;
        }
        if let Some(value) = trimmed.strip_prefix("- command: ")
            && event.is_some_and(|(_, event_indent)| indent >= event_indent)
            && handler_indent.is_none_or(|previous| indent == previous)
        {
            handler_indent = Some(indent);
            commands += 1;
            let mut value = value.to_string();
            while let Some(next) = remaining.peek() {
                let continuation = next.trim_start();
                let continuation_indent = next.len() - continuation.len();
                // `command` starts two columns after the list item's dash.
                // Plain and quoted YAML scalars fold these line breaks alike.
                if continuation_indent <= indent + 2
                    || continuation.is_empty()
                    || continuation.starts_with('#')
                    || yaml_key_or_list(continuation)
                {
                    break;
                }
                value.push(' ');
                value.push_str(continuation);
                remaining.next();
            }
            if !yaml_command(&value).is_some_and(|command| owned_hermes_command(&command)) {
                foreign.push(format!("{name} handler {handler_index} field command"));
            }
        } else if let Some(timeout) = trimmed.strip_prefix("timeout: ")
            && handler_indent == indent.checked_sub(2)
            && timeout.parse::<u64>().is_ok()
        {
            // The only other field written by Waycar or a YAML rewrite.
        } else {
            foreign.push(format!(
                "{name} handler {handler_index} field {}",
                yaml_field(trimmed)
            ));
        }
    }
    if let Some((name, _)) = event
        && handler_indent.is_none()
    {
        foreign.push(format!("{name} handler 0 field handlers"));
    }
    if commands == 0 && foreign.is_empty() {
        foreign.push("hooks handler 0 field handlers".into());
    }
    if !foreign.is_empty() {
        return Err(foreign.join("; "));
    }
    Ok(Some(lines[start].0..lines[end].0 + lines[end].1.len()))
}

/// Diagnostics may name fields, never their values or whole source lines.
fn yaml_field(line: &str) -> &str {
    let line = line.strip_prefix("- ").unwrap_or(line);
    line.split_once(':')
        .map(|(field, _)| field)
        .filter(|field| {
            !field.is_empty()
                && field
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'_')
        })
        .unwrap_or("unknown")
}

fn yaml_key_or_list(line: &str) -> bool {
    line == "-"
        || line.starts_with("- ")
        || line.split_once(':').is_some_and(|(_, value)| {
            value.is_empty() || value.starts_with(' ') || value.starts_with('\t')
        })
}

/// JSON double quotes are a YAML subset; YAML single quotes double embedded
/// quotes. Plain values need no unescaping; ownership checks reject other syntax.
fn yaml_command(value: &str) -> Option<String> {
    if value.starts_with('"') {
        return match parse(value).ok()? {
            Json::Str(command) => Some(command),
            _ => None,
        };
    }
    if let Some(quoted) = value.strip_prefix('\'') {
        let inner = quoted.strip_suffix('\'')?;
        let mut command = String::new();
        let mut chars = inner.chars();
        while let Some(c) = chars.next() {
            if c == '\'' && chars.next() != Some('\'') {
                return None;
            }
            command.push(c);
        }
        return Some(command);
    }
    Some(value.to_string())
}

fn owned_hermes_command(command: &str) -> bool {
    let Some(words) = simple_shell_words(command) else {
        return false;
    };
    match words.as_slice() {
        [program, agent, status] => {
            program.starts_with('/')
                && program.ends_with("/bin/waycar-hook")
                && *agent == "hermes"
                && HERMES_ENTRIES
                    .iter()
                    .any(|(_, _, expected)| expected == status)
        }
        [program, subcommand, agent, event] => {
            program.starts_with('/')
                && program.ends_with("/bin/waycar")
                && *subcommand == "hook-session"
                && *agent == "hermes"
                && HERMES_ENTRIES.iter().any(|(expected, _, status)| {
                    *status == super::entries::SESSION && expected == event
                })
        }
        _ => false,
    }
}

/// Ownership accepts only a simple invocation with real argument separators.
/// A single-quoted word is literal, with only shell_quote's apostrophe escape
/// allowed between quoted runs. Bare words cannot contain shell syntax.
/// Do not use Hermes's permissive mtime tokenizer below to decide ownership.
fn simple_shell_words(command: &str) -> Option<Vec<String>> {
    let mut rest = command;
    let mut words = Vec::new();
    loop {
        rest = rest.trim_start_matches([' ', '\t']);
        if rest.is_empty() {
            return Some(words);
        }
        let (word, tail) = if let Some(mut quoted) = rest.strip_prefix('\'') {
            let mut word = String::new();
            loop {
                let end = quoted.find('\'')?;
                word.push_str(&quoted[..end]);
                if let Some(next) = quoted[end..].strip_prefix(r"'\''") {
                    word.push('\'');
                    quoted = next;
                } else {
                    break (word, &quoted[end + 1..]);
                }
            }
        } else {
            let end = rest.find([' ', '\t']).unwrap_or(rest.len());
            let word = &rest[..end];
            if word.chars().any(|c| "'\"\\;&|$`<>(){}[]*?~#!".contains(c)) {
                return None;
            }
            (word.to_string(), &rest[end..])
        };
        if word.chars().any(char::is_control)
            || (!tail.is_empty() && !tail.starts_with([' ', '\t']))
        {
            return None;
        }
        words.push(word);
        rest = tail;
    }
}

/// The words of a shell command as Hermes reads them: `'quoted'` runs (with
/// `'\''` inside) and bare runs of non-white-space, `/'((?:[^']|'\\'')*)'|(\S+)/g`.
fn shell_words(command: &str) -> Vec<String> {
    let chars: Vec<char> = command.chars().collect();
    let mut words = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        if chars[i] == '\''
            && let Some(close) = quoted_end(&chars, i + 1)
        {
            words.push(chars[i + 1..close].iter().collect::<String>());
            i = close + 1;
        } else if !jsx::is_js_space(chars[i]) {
            let end = chars[i..]
                .iter()
                .position(|c| jsx::is_js_space(*c))
                .map_or(chars.len(), |at| i + at);
            words.push(chars[i..end].iter().collect());
            i = end;
        } else {
            i += 1;
        }
    }
    words
        .into_iter()
        .map(|word| word.replace("'\\''", "'"))
        .collect()
}

/// Where the closing quote of a quoted run starting at `start` is, as the
/// backtracking `(?:[^']|'\\'')*'` finds it: `'\''` is taken as content while
/// it can be, and given back (ending the run at its first quote) when the
/// input ends without a closing quote.
fn quoted_end(chars: &[char], start: usize) -> Option<usize> {
    let mut at = start;
    let mut last_escape = None;
    while at < chars.len() {
        if chars[at] != '\'' {
            at += 1;
        } else if chars[at + 1..].starts_with(&['\\', '\'', '\'']) {
            last_escape = Some(at);
            at += 4;
        } else {
            return Some(at);
        }
    }
    last_escape
}

const SCRIPT_EXTENSIONS: [&str; 13] = [
    "sh", "bash", "zsh", "fish", "py", "pyw", "rb", "pl", "lua", "js", "mjs", "cjs", "ts",
];

fn is_script(word: &str) -> bool {
    // `/\.(sh|bash|…|ts)$/i`: ASCII case folding only, as JS does without `u`.
    word.rsplit_once('.').is_some_and(|(_, ext)| {
        SCRIPT_EXTENSIONS
            .iter()
            .any(|known| ext.eq_ignore_ascii_case(known))
    })
}

/// Hermes's own ISO form of a script's mtime (`script_mtime_iso`), or `None`.
pub fn script_mtime(command: &str) -> Option<String> {
    let words = shell_words(command);
    let path = words
        .iter()
        .find(|word| is_script(word))
        .or_else(|| words.iter().find(|word| word.contains('/')))?;
    let meta = std::fs::metadata(path).ok()?;
    let nanos = i128::from(meta.mtime()) * 1_000_000_000 + i128::from(meta.mtime_nsec());
    let micros = (nanos + 500) / 1000;
    let ms = i64::try_from(micros / 1000).ok()?;
    let seconds = &iso_string(ms)?[..19];
    let fraction = micros % 1_000_000;
    Some(if fraction == 0 {
        format!("{seconds}Z")
    } else {
        format!("{seconds}.{:0>6}Z", fraction.to_string())
    })
}

#[cfg(test)]
mod tests {
    use std::ffi::CString;
    use std::fs;

    use super::*;

    #[test]
    fn the_block_is_marked_and_quotes_each_command_as_json() {
        let block = hermes_block(Path::new("/p"));
        assert!(block.starts_with(&format!("{HERMES_BLOCK_BEGIN}\nhooks:\n  pre_llm_call:\n")));
        assert!(block.ends_with(&format!("{HERMES_BLOCK_END}\n")));
        assert!(block.contains(
            "  pre_llm_call:\n    - command: \"'/p/bin/waycar' hook-session hermes pre_llm_call\"\n      timeout: 10\n"
        ));
        assert!(block.contains(
            "  on_human_input_request:\n    - command: \"'/p/bin/waycar-hook' hermes blocked\"\n"
        ));
        // A quote in the root is escaped for YAML (a JSON string) on top of the shell.
        let odd = hermes_block(Path::new("/it's \"q\"/x"));
        assert!(
            odd.contains(r#"command: "'/it'\\''s \"q\"/x/bin/waycar-hook' hermes blocked""#),
            "{odd}"
        );
    }

    #[test]
    fn splitting_takes_the_blank_line_install_added_back_out() {
        let block = hermes_block(Path::new("/p"));
        let (found, rest) = split_hermes_config(Some(&format!("model: x\n\n{block}")));
        assert_eq!(found.as_deref(), Some(block.as_str()));
        assert_eq!(rest, "model: x\n");
        let (found, rest) = split_hermes_config(Some(&format!("{block}tail: 1\n")));
        assert_eq!(found.as_deref(), Some(block.as_str()));
        assert_eq!(rest, "tail: 1\n");
        // A begin marker without its end, and no marker, split nothing.
        let broken = format!("a: 1\n{HERMES_BLOCK_BEGIN}\nhooks:\n");
        assert_eq!(split_hermes_config(Some(&broken)), (None, broken.clone()));
        assert_eq!(split_hermes_config(None), (None, String::new()));
        // One line before the block is not a blank separator.
        let (_, rest) = split_hermes_config(Some(&format!("\n{block}")));
        assert_eq!(rest, "\n");
        let (_, rest) = split_hermes_config(Some(&format!("\n\n{block}")));
        assert_eq!(rest, "\n");
    }

    #[test]
    fn a_top_level_hooks_key_is_found_the_way_a_multiline_js_regex_finds_it() {
        for yes in [
            "hooks:",
            "a: 1\nhooks :\n",
            "a: 1\r\nhooks:\r\n",
            "x\u{2028}hooks\t:",
            "hooks  : []",
        ] {
            assert!(has_top_level_hooks(yes), "{yes:?}");
        }
        for no in [
            "",
            "# hooks:",
            "  hooks:",
            "a:\n  hooks:\n",
            "hooksx:",
            "hooks",
            "ahooks:",
            "hooks x:",
        ] {
            assert!(!has_top_level_hooks(no), "{no:?}");
        }
    }

    #[test]
    fn shell_words_read_quoted_runs_and_bare_runs() {
        assert_eq!(
            shell_words(r"'/a b/node.sh' '/it'\''s/x.js' hermes  pre_llm_call"),
            ["/a b/node.sh", "/it's/x.js", "hermes", "pre_llm_call"]
        );
        // An unclosed quote reads as a bare run; an escape with no closing
        // quote gives its first quote back, and the rest is a bare run.
        assert_eq!(shell_words("'abc def"), ["'abc", "def"]);
        assert_eq!(shell_words(r"'a'\''b"), ["a", r"\''b"]);
        assert_eq!(shell_words("\t\n x\u{a0}y\u{3000}z "), ["x", "y", "z"]);
        assert_eq!(shell_words(""), Vec::<String>::new());
    }

    #[test]
    fn the_script_is_the_first_word_with_a_script_extension_else_the_first_path() {
        assert!(
            is_script("/x/node.sh")
                && is_script("a.PY")
                && is_script("a.b.Ts")
                && is_script("x.mjs")
        );
        assert!(
            !is_script("/x/waycar-hook")
                && !is_script("sh")
                && !is_script("a.shx")
                && !is_script("a.ſh")
        );
    }

    fn set_mtime(path: &Path, secs: i64, nanos: i64) {
        let times = [
            libc::timespec {
                tv_sec: secs,
                tv_nsec: nanos,
            },
            libc::timespec {
                tv_sec: secs,
                tv_nsec: nanos,
            },
        ];
        let c_path = CString::new(path.as_os_str().as_encoded_bytes()).unwrap();
        // SAFETY: the path and the two timespecs are valid for the call.
        assert_eq!(
            unsafe { libc::utimensat(libc::AT_FDCWD, c_path.as_ptr(), times.as_ptr(), 0) },
            0
        );
    }

    #[test]
    fn the_mtime_has_microseconds_unless_it_is_whole_seconds() {
        let dir = std::env::temp_dir().join(format!("wc-hermes-mtime-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let script = dir.join("hook-session.js");
        fs::write(&script, "").unwrap();
        let command = format!("'{}' hermes x", script.display());
        // 2026-01-02T03:04:05Z
        set_mtime(&script, 1_767_323_045, 0);
        assert_eq!(
            script_mtime(&command).as_deref(),
            Some("2026-01-02T03:04:05Z")
        );
        // Nanoseconds round to the nearest microsecond.
        set_mtime(&script, 1_767_323_045, 123_456_789);
        assert_eq!(
            script_mtime(&command).as_deref(),
            Some("2026-01-02T03:04:05.123457Z")
        );
        set_mtime(&script, 1_767_323_045, 123_456_400);
        assert_eq!(
            script_mtime(&command).as_deref(),
            Some("2026-01-02T03:04:05.123456Z")
        );
        set_mtime(&script, 1_767_323_045, 999_999_700);
        assert_eq!(
            script_mtime(&command).as_deref(),
            Some("2026-01-02T03:04:06Z")
        );
        set_mtime(&script, 1_767_323_045, 1_000);
        assert_eq!(
            script_mtime(&command).as_deref(),
            Some("2026-01-02T03:04:05.000001Z")
        );
        // The first script wins over a later path; a path stands in for none.
        let other = dir.join("waycar-hook");
        fs::write(&other, "").unwrap();
        let command = format!("'{}' '{}' hermes x", other.display(), script.display());
        assert_eq!(
            script_mtime(&command).as_deref(),
            Some("2026-01-02T03:04:05.000001Z")
        );
        set_mtime(&other, 1_767_323_045, 0);
        assert_eq!(
            script_mtime(&format!("'{}' hermes blocked", other.display())).as_deref(),
            Some("2026-01-02T03:04:05Z")
        );
        // Nothing to stat is null.
        assert_eq!(script_mtime("hermes blocked"), None);
        assert_eq!(script_mtime("'/no/such/hook-session.js' hermes"), None);
        fs::remove_dir_all(&dir).unwrap();
    }
}
