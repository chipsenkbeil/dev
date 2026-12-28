//! A fake HTTP server for the Lua suites.
//!
//! `fake_http ROUTES [--log FILE]` binds a free port on 127.0.0.1, prints the port on one line,
//! and serves one connection at a time until it is killed. ROUTES is read again on every request,
//! so a suite can rewrite it between calls. A line holds up to seven tab-separated fields and the
//! first line that matches wins.
//!
//! 1. method, or `*` for any
//! 2. a pattern for the path without its query, or for the whole target when it holds a `?`; `*`
//!    stands for any run of bytes and `#` for one lowercase hex digit or dash
//! 3. status, 0 to close the connection without an answer, or -1 to stop listening and then reset
//!    the connection, so every later connect is refused
//! 4. headers as `Name: value` joined by `|`, or `-`
//! 5. body file, relative to ROUTES, or `-` for an empty body
//! 6. a text the request target, headers or body must contain, or `-` for no condition (optional)
//! 7. `SRC>DEST` to copy the file SRC over DEST when the route answers, or `-` (optional)
//!
//! A request that no line matches gets a 404. With `--log`, each request appends a line
//! `METHOD PATH?QUERY body=BODY` with newlines in BODY written as `\n`, then one `  Name: value`
//! line per request header, with each word of the name capitalised.
//!
//! With `--log FILE`, the server also appends to a sibling `FILE.events`, which suites never parse
//! as requests. It holds an `accepted` line at each accept, before the request is read, and an
//! `exit` line when a status -1 route stops the server. On unix it holds `signal SIGTERM` or
//! `signal SIGHUP` when that signal ends the server, which then exits with 128 plus the signal, and
//! it watches for both before it prints the port. A server that is gone with no `exit` line was
//! killed or crashed.
//!
//! Every connection closed without an answer prints one line on standard error that names the
//! method and target, or `- -` when the request line never arrived, and the step that failed, and
//! a failed accept prints a line and the server keeps serving. A read on an accepted connection
//! waits at most `READ_TIMEOUT_SECS` (2 seconds), so a client that connects and sends nothing is
//! dropped with such a line and does not block the next connection.

use std::fs::{self, OpenOptions};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Duration;

/// How long to wait after a failed accept before trying again.
const ACCEPT_RETRY_MILLIS: u64 = 10;

/// How long a read on an accepted connection waits before the connection is dropped.
const READ_TIMEOUT_SECS: u64 = 2;

/// One request as the server read it.
struct Request {
    /// The request method.
    method: String,
    /// The request target, with its query.
    target: String,
    /// The header lines.
    headers: Vec<String>,
    /// The body, lossily decoded.
    body: String,
}

/// One answer picked from the routes file.
struct Answer {
    /// The status code.
    status: i32,
    /// The headers to send.
    headers: Vec<String>,
    /// The body bytes.
    body: Vec<u8>,
}

/// Why a connection was closed before its request was read in full.
struct Unread {
    /// The method and target read so far, `- -` for a part that never arrived.
    request: String,
    /// The step that failed, with its error.
    step: String,
}

fn read_request(stream: &TcpStream) -> Result<Request, Unread> {
    let unread = |request: &str, step: &str, error: &dyn std::fmt::Display| Unread {
        request: request.to_owned(),
        step: format!("{step}: {error}"),
    };
    stream
        .set_read_timeout(Some(Duration::from_secs(READ_TIMEOUT_SECS)))
        .map_err(|e| unread("- -", "read timeout", &e))?;
    let mut reader = BufReader::new(stream.try_clone().map_err(|e| unread("- -", "clone", &e))?);
    let mut line = String::new();
    reader
        .read_line(&mut line)
        .map_err(|e| unread("- -", "request line", &e))?;
    let mut words = line.split_whitespace();
    let (Some(method), Some(target)) = (words.next(), words.next()) else {
        return Err(unread("- -", "request line", &format!("got {line:?}")));
    };
    let (method, target) = (method.to_owned(), target.to_owned());
    let named = format!("{method} {target}");
    let mut headers = Vec::new();
    let mut length = 0_usize;
    loop {
        let mut header = String::new();
        reader
            .read_line(&mut header)
            .map_err(|e| unread(&named, "header", &e))?;
        let header = header.trim_end().to_owned();
        if header.is_empty() {
            break;
        }
        if let Some(value) = header.to_lowercase().strip_prefix("content-length:") {
            length = value
                .trim()
                .parse()
                .map_err(|e| unread(&named, "content-length", &e))?;
        }
        headers.push(header);
    }
    let mut body = vec![0_u8; length];
    reader
        .read_exact(&mut body)
        .map_err(|e| unread(&named, "body", &e))?;
    Ok(Request {
        method,
        target,
        headers,
        body: String::from_utf8_lossy(&body).into_owned(),
    })
}

/// Matches `text` against `pattern`, where `*` stands for any run of bytes and `#` for one byte of
/// a lowercase hex digit or a dash.
fn glob(pattern: &[u8], text: &[u8]) -> bool {
    let (mut p, mut t) = (0, 0);
    let mut resume: Option<(usize, usize)> = None;
    while t < text.len() {
        match pattern.get(p) {
            Some(b'*') => {
                resume = Some((p, t));
                p += 1;
            }
            Some(b'#') if text[t].is_ascii_digit() || matches!(text[t], b'a'..=b'f' | b'-') => {
                p += 1;
                t += 1;
            }
            Some(&byte) if byte != b'#' && byte == text[t] => {
                p += 1;
                t += 1;
            }
            _ => match resume {
                Some((star, at)) => {
                    resume = Some((star, at + 1));
                    p = star + 1;
                    t = at + 1;
                }
                None => return false,
            },
        }
    }
    pattern[p..].iter().all(|&byte| byte == b'*')
}

/// Answers 500 with the reason a matched route could not be served.
fn failure(reason: String) -> Option<Answer> {
    Some(Answer {
        status: 500,
        headers: Vec::new(),
        body: reason.into_bytes(),
    })
}

fn route(routes: &Path, request: &Request) -> Option<Answer> {
    let text = fs::read_to_string(routes).ok()?;
    let path = request.target.split('?').next().unwrap_or("");
    for line in text.lines().filter(|line| !line.trim().is_empty()) {
        let fields: Vec<&str> = line.split('\t').collect();
        if fields.len() < 5 {
            continue;
        }
        let method_ok = fields[0] == "*" || fields[0] == request.method;
        let subject = if fields[1].contains('?') {
            request.target.as_str()
        } else {
            path
        };
        let path_ok = glob(fields[1].as_bytes(), subject.as_bytes());
        let needle = fields.get(5).copied().unwrap_or("-");
        let body_ok = needle == "-"
            || request.body.contains(needle)
            || request.target.contains(needle)
            || request.headers.iter().any(|header| header.contains(needle));
        if !(method_ok && path_ok && body_ok) {
            continue;
        }
        let headers = match fields[3] {
            "-" => Vec::new(),
            joined => joined.split('|').map(str::to_owned).collect(),
        };
        let body = match fields[4] {
            "-" => Vec::new(),
            name => match fs::read(routes.parent().unwrap_or(Path::new(".")).join(name)) {
                Ok(bytes) => bytes,
                Err(error) => return failure(format!("body file {name}: {error}")),
            },
        };
        let Ok(status) = fields[2].parse() else {
            return failure(format!("bad status {}", fields[2]));
        };
        if let Some((from, to)) = fields.get(6).and_then(|copy| copy.split_once('>')) {
            let staged = format!("{to}.tmp");
            if fs::copy(from, &staged).is_ok() {
                let _ = fs::rename(&staged, to);
            }
        }
        return Some(Answer {
            status,
            headers,
            body,
        });
    }
    None
}

/// Writes the name of a header line with a capital after each dash, as `If-Owner-Fence`.
fn canonical(header: &str) -> String {
    let Some((name, value)) = header.split_once(':') else {
        return header.to_owned();
    };
    let name: Vec<String> = name
        .split('-')
        .map(|word| {
            let mut chars = word.chars();
            match chars.next() {
                Some(first) => first
                    .to_uppercase()
                    .chain(chars.flat_map(char::to_lowercase))
                    .collect(),
                None => String::new(),
            }
        })
        .collect();
    format!("{}:{value}", name.join("-"))
}

fn record(log: &Path, request: &Request) {
    let mut text = format!(
        "{} {} body={}\n",
        request.method,
        request.target,
        request.body.replace('\n', "\\n")
    );
    for header in &request.headers {
        text.push_str(&format!("  {}\n", canonical(header)));
    }
    append(log, &text);
}

/// Appends `text` to the file at `path`, creating it first.
fn append(path: &Path, text: &str) {
    if let Ok(mut file) = OpenOptions::new().create(true).append(true).open(path) {
        let _ = file.write_all(text.as_bytes());
    }
}

/// Returns the events file that goes with a request log, which is the log path plus `.events`.
fn events_path(log: &Path) -> PathBuf {
    let mut name = log.as_os_str().to_owned();
    name.push(".events");
    PathBuf::from(name)
}

/// Appends one line to the events file, when there is one.
fn event(events: Option<&Path>, line: &str) {
    if let Some(events) = events {
        append(events, &format!("{line}\n"));
    }
}

/// Writes one line to standard error with a single write call, to keep a reader that polls the
/// stream from seeing half of it (`eprintln!` writes each piece of the line on its own).
fn report(line: &str) {
    let _ = std::io::stderr()
        .lock()
        .write_all(format!("{line}\n").as_bytes());
}

/// Logs a `signal SIGTERM` or `signal SIGHUP` line from a thread of its own and exits with 128 plus
/// the signal, as a process the signal killed would.
#[cfg(unix)]
fn log_signals(events: PathBuf) {
    use signal_hook::consts::{SIGHUP, SIGTERM};
    use signal_hook::iterator::Signals;

    let Ok(mut signals) = Signals::new([SIGTERM, SIGHUP]) else {
        report("Cannot watch for signals.");
        return;
    };
    std::thread::spawn(move || {
        if let Some(signal) = signals.forever().next() {
            let name = if signal == SIGTERM {
                "SIGTERM"
            } else {
                "SIGHUP"
            };
            event(Some(&events), &format!("signal {name}"));
            std::process::exit(128 + signal);
        }
    });
}

/// Answers one connection, or hands it back unanswered when its route says to stop.
fn serve(mut stream: TcpStream, routes: &Path, log: Option<&Path>) -> Option<TcpStream> {
    let request = match read_request(&stream) {
        Ok(request) => request,
        Err(unread) => {
            report(&format!(
                "fake_http: closed without an answer: {}, {}",
                unread.request, unread.step
            ));
            return None;
        }
    };
    if let Some(log) = log {
        record(log, &request);
    }
    let answer = route(routes, &request).unwrap_or_else(|| Answer {
        status: 404,
        headers: Vec::new(),
        body: b"no route".to_vec(),
    });
    if answer.status < 0 {
        return Some(stream);
    }
    if answer.status == 0 {
        report(&format!(
            "fake_http: closed without an answer: {} {}, route status 0",
            request.method, request.target
        ));
        return None;
    }
    let mut head = format!(
        "HTTP/1.1 {} X\r\nContent-Length: {}\r\nConnection: close\r\n",
        answer.status,
        answer.body.len()
    );
    for header in &answer.headers {
        head.push_str(header);
        head.push_str("\r\n");
    }
    head.push_str("\r\n");
    let _ = stream.write_all(head.as_bytes());
    let _ = stream.write_all(&answer.body);
    None
}

fn main() -> ExitCode {
    let mut args = std::env::args().skip(1);
    let Some(routes) = args.next().map(PathBuf::from) else {
        report("usage: fake_http ROUTES [--log FILE]");
        return ExitCode::from(2);
    };
    let log = match (args.next().as_deref(), args.next()) {
        (Some("--log"), Some(file)) => Some(PathBuf::from(file)),
        _ => None,
    };
    let listener = match TcpListener::bind("127.0.0.1:0") {
        Ok(listener) => listener,
        Err(error) => {
            report(&format!("fake_http: {error}"));
            return ExitCode::FAILURE;
        }
    };
    let events = log.as_deref().map(events_path);
    #[cfg(unix)]
    if let Some(events) = &events {
        log_signals(events.clone());
    }
    if let Ok(address) = listener.local_addr() {
        println!("{}", address.port());
        let _ = std::io::stdout().flush();
    }
    loop {
        let stream = match listener.accept() {
            Ok((stream, _)) => stream,
            Err(error) => {
                report(&format!("fake_http: accept failed: {error}"));
                std::thread::sleep(Duration::from_millis(ACCEPT_RETRY_MILLIS));
                continue;
            }
        };
        event(events.as_deref(), "accepted");
        if let Some(stream) = serve(stream, &routes, log.as_deref()) {
            event(events.as_deref(), "exit");
            drop(listener);
            #[cfg(unix)]
            let _ = rustix::net::sockopt::set_socket_linger(&stream, Some(Duration::ZERO));
            drop(stream);
            return ExitCode::SUCCESS;
        }
    }
}
