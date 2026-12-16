// tmux starts this plugin with run-shell, once on every config reload.
use serde_json::json;
use std::{
    collections::HashMap,
    env,
    fs::{self, File, TryLockError},
    io,
    os::unix::fs::OpenOptionsExt,
    path::PathBuf,
    process::{Command, Stdio},
    thread,
    time::{Duration, SystemTime},
};

const BUCKET: &str = "aw-watcher-tmux";
const HEADER: &str = "#{pid}\t#{host}\t#{@aw-watcher-tmux-host}\t#{@aw-watcher-tmux-port}\t#{@aw-watcher-tmux-poll-interval}\t#{@aw-watcher-tmux-pulsetime}";
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

#[derive(Debug, PartialEq)]
struct Config {
    hostname: String,
    bucket: String,
    interval: Duration,
    pulse: f64,
}

impl Config {
    fn parse(header: &str, pid: &str) -> Result<Self> {
        let fields: Vec<_> = header.split('\t').collect();
        let [server, hostname, host, port, interval, pulse] = fields[..] else {
            return Err("invalid tmux configuration".into());
        };
        if server != pid {
            return Err("tmux server changed".into());
        }
        let host = if host.is_empty() { "localhost" } else { host };
        let port: u16 = if port.is_empty() { 5600 } else { port.parse()? };
        let interval = if interval.is_empty() {
            10.0
        } else {
            interval.parse()?
        };
        let interval = Duration::try_from_secs_f64(interval)?;
        let pulse: f64 = if pulse.is_empty() {
            120.0
        } else {
            pulse.parse()?
        };
        if interval.is_zero() || !pulse.is_finite() || pulse <= 0.0 {
            return Err("poll interval and pulsetime must be positive".into());
        }
        Ok(Self {
            hostname: hostname.into(),
            bucket: format!("http://{host}:{port}/api/0/buckets/{BUCKET}"),
            interval,
            pulse,
        })
    }
}

// The n: modifier counts bytes. Length-prefix each field, since arbitrary
// window titles and paths can contain delimiters, backslashes and newlines.
fn session_format() -> String {
    [
        "session_id",
        "session_activity",
        "session_name",
        "window_name",
        "pane_title",
        "pane_current_command",
        "pane_current_path",
    ]
    .iter()
    .map(|key| format!("#{{n:#{{{key}}}}}:#{{{key}}}"))
    .collect()
}

fn field<'a>(input: &mut &'a [u8]) -> Result<&'a [u8]> {
    let sep = input
        .iter()
        .position(|&b| b == b':')
        .ok_or("missing field length")?;
    let len = str::from_utf8(&input[..sep])?.parse()?;
    let (value, rest) = input[sep + 1..]
        .split_at_checked(len)
        .ok_or("short tmux field")?;
    *input = rest;
    Ok(value)
}

struct Session<'a> {
    id: &'a str,
    activity: u64,
    name: &'a [u8],
    window: &'a [u8],
    title: &'a [u8],
    command: &'a [u8],
    path: &'a [u8],
}

impl<'a> Session<'a> {
    fn parse(input: &mut &'a [u8]) -> Result<Self> {
        let session = Self {
            id: str::from_utf8(field(input)?)?,
            activity: str::from_utf8(field(input)?)?.parse()?,
            name: field(input)?,
            window: field(input)?,
            title: field(input)?,
            command: field(input)?,
            path: field(input)?,
        };
        *input = input
            .strip_prefix(b"\n")
            .ok_or("missing record terminator")?;
        Ok(session)
    }

    fn payload(&self) -> String {
        let name = String::from_utf8_lossy(self.name);
        json!({
            "timestamp": humantime::format_rfc3339_seconds(SystemTime::now()).to_string(),
            "duration": 0,
            "data": {
                "title": name,
                "session_name": name,
                "window_name": String::from_utf8_lossy(self.window),
                "pane_title": String::from_utf8_lossy(self.title),
                "pane_current_command": String::from_utf8_lossy(self.command),
                "pane_current_path": String::from_utf8_lossy(self.path),
            }
        })
        .to_string()
    }
}

#[derive(Default)]
struct Watcher {
    last: HashMap<String, u64>,
    ready: bool,
}

impl Watcher {
    fn poll(&mut self, agent: &ureq::Agent, cfg: &Config, mut rows: &[u8]) -> Result<()> {
        let mut sessions = Vec::new();
        while !rows.is_empty() {
            sessions.push(Session::parse(&mut rows)?);
        }
        self.last
            .retain(|id, _| sessions.iter().any(|s| s.id == id));
        if !self.ready {
            match agent.get(&cfg.bucket).call() {
                Ok(response) if response.status().is_success() => (),
                Ok(response) => return Err(format!("unexpected HTTP {}", response.status()).into()),
                Err(ureq::Error::StatusCode(404)) => {
                    let bucket =
                        json!({"client":BUCKET, "type":"tmux.sessions", "hostname":cfg.hostname});
                    post(agent, &cfg.bucket, bucket.to_string())?;
                }
                Err(e) => return Err(e.into()),
            }
            self.ready = true;
        }
        let mut result = Ok(());
        for s in sessions {
            if s.activity > self.last.get(s.id).copied().unwrap_or(0) {
                let url = format!("{}/heartbeat?pulsetime={}", cfg.bucket, cfg.pulse);
                if let Err(err) = post(agent, &url, s.payload()) {
                    // Retry a rejected event without starving later sessions.
                    // A transport failure affects the whole server.
                    if !matches!(err.downcast_ref(), Some(ureq::Error::StatusCode(_))) {
                        return Err(err);
                    }
                    result = Err(err);
                    continue;
                }
                self.last.insert(s.id.into(), s.activity);
            }
        }
        result
    }
}

fn post(agent: &ureq::Agent, url: &str, body: String) -> Result<()> {
    let mut response = agent
        .post(url)
        .content_type("application/json")
        .send(body)?;
    if !response.status().is_success() {
        return Err(format!("unexpected HTTP {}", response.status()).into());
    }
    // Let the agent reuse the connection for the next active session.
    io::copy(&mut response.body_mut().as_reader(), &mut io::sink())?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_and_invalid_options() {
        let config = Config::parse("123\thost\t\t\t\t", "123").unwrap();
        assert_eq!(
            config.bucket,
            "http://localhost:5600/api/0/buckets/aw-watcher-tmux"
        );
        assert_eq!(config.interval, Duration::from_secs(10));
        assert_eq!(config.pulse, 120.0);
        assert!(Config::parse("123\thost\t\t\t\t", "456").is_err());
        assert!(Config::parse("123\thost\t\t\t0\t", "123").is_err());
        assert!(Config::parse("123\thost\t\t\t1\tNaN", "123").is_err());
    }

    #[test]
    fn arbitrary_bytes_and_record_boundaries() {
        let mut rows = b"2:$12:421:s1:w4:a\n\t:1:c2:/\xff\n2:$2".as_slice();
        let session = Session::parse(&mut rows).unwrap();
        let data = serde_json::from_str::<serde_json::Value>(&session.payload()).unwrap();
        assert_eq!(session.activity, 42);
        assert_eq!(data["data"]["pane_title"], "a\n\t:");
        assert_eq!(data["data"]["pane_current_path"], "/\u{fffd}");
        assert_eq!(rows, b"2:$2");
        assert!(Session::parse(&mut rows).is_err());
    }
}

fn watch(socket: &str, pid: &str) -> Result<()> {
    let agent = ureq::Agent::config_builder()
        .proxy(None)
        .max_redirects(0)
        .timeout_global(Some(Duration::from_secs(5)))
        .build()
        .new_agent();
    let format = session_format();
    let mut watcher = Watcher::default();
    let mut previous: Option<Config> = None;
    let mut failing = false;
    loop {
        let output = Command::new(option_env!("TMUX_BIN").unwrap_or("tmux"))
            .args([
                "-N",
                "-S",
                socket,
                "display-message",
                "-p",
                HEADER,
                ";",
                "list-sessions",
                "-F",
                &format,
            ])
            .output()?;
        if !output.status.success() {
            if !std::path::Path::new(socket).exists() {
                return Ok(());
            }
            return Err(String::from_utf8_lossy(&output.stderr).into());
        }
        let (header, rows) = output.stdout.split_at(
            output
                .stdout
                .iter()
                .position(|&b| b == b'\n')
                .ok_or("missing tmux header")?,
        );
        let cfg = Config::parse(str::from_utf8(header)?, pid)?;
        if previous
            .as_ref()
            .is_some_and(|old| old.bucket != cfg.bucket)
        {
            watcher = Watcher::default();
        }
        match watcher.poll(&agent, &cfg, &rows[1..]) {
            Ok(()) => failing = false,
            Err(e) => {
                watcher.ready = false;
                if !failing {
                    eprintln!("aw-watcher-tmux: {e}, retrying on next poll");
                }
                failing = true;
            }
        }
        let interval = cfg.interval;
        previous = Some(cfg);
        thread::sleep(interval);
    }
}

fn main() -> Result<()> {
    let tmux = env::var("TMUX")?;
    let mut parts = tmux.rsplitn(3, ',');
    let _session = parts.next();
    let pid = parts.next().ok_or("missing tmux server PID")?;
    let socket = parts.next().ok_or("missing tmux socket")?;
    if env::args().nth(1).as_deref() == Some("--watch") {
        return watch(socket, pid);
    }

    // run-shell captures output until all writers close. Detach completely and
    // keep the lock on stderr through exec, so reloads cannot double-report.
    let dir = env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .or_else(|| env::var_os("HOME").map(|h| PathBuf::from(h).join(".cache")))
        .ok_or("no runtime or home directory")?
        .join(BUCKET);
    fs::create_dir_all(&dir)?;
    let log = File::options()
        .create(true)
        .truncate(false)
        .write(true)
        .mode(0o600)
        .open(dir.join(format!("{}.log", pid.parse::<u32>()?)))?;
    match log.try_lock() {
        Ok(()) => (),
        Err(TryLockError::WouldBlock) => return Ok(()),
        Err(TryLockError::Error(e)) => return Err(e.into()),
    }
    log.set_len(0)?;
    Command::new(env::current_exe()?)
        .arg("--watch")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(log)
        .spawn()?;
    Ok(())
}
