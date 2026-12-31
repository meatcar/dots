mod ardia;

use niri_ipc::{
    Action, Event, Reply, Request, Response, Window, Workspace, WorkspaceReferenceArg as Target,
    socket::{SOCKET_PATH_ENV, Socket},
};
use rustix::{
    event::{PollFd, PollFlags, poll},
    fs::inotify::{self, CreateFlags, ReadFlags, WatchFlags},
    io::Errno,
};
use std::{
    collections::HashMap,
    env,
    io::{self, BufRead, BufReader, Write},
    mem::MaybeUninit,
    os::{fd::OwnedFd, unix::net::UnixStream},
    path::{Path, PathBuf},
};

#[derive(Default)]
struct Desktop {
    workspaces: HashMap<u64, Workspace>,
    windows: HashMap<u64, Window>,
    ardia: ardia::Router,
}

type Move<'a> = dyn FnMut(u64, Target, bool) -> io::Result<bool> + 'a;

impl Desktop {
    fn event(&mut self, event: Event, send: &mut Move<'_>) -> io::Result<()> {
        match event {
            Event::WorkspacesChanged { workspaces } => {
                self.workspaces = workspaces.into_iter().map(|w| (w.id, w)).collect();
            }
            Event::WindowsChanged { windows } => {
                self.windows = windows.into_iter().map(|w| (w.id, w)).collect();
            }
            Event::WindowOpenedOrChanged { window } => {
                self.windows.insert(window.id, window);
            }
            Event::WindowClosed { id } => {
                self.windows.remove(&id);
            }
            Event::WorkspaceActivated { id, .. } => return self.follow(id, send),
            _ => return Ok(()),
        }
        // A session save and the matching Wayland map can arrive in either order.
        self.route(send)
    }

    fn route(&mut self, send: &mut Move<'_>) -> io::Result<()> {
        self.ardia.route(&self.windows, |w, name| {
            let Some(ws) = w.workspace_id.and_then(|id| self.workspaces.get(&id)) else {
                return Ok(false);
            };
            if ws.name.as_deref() == Some(name) {
                return Ok(true);
            }
            if !self
                .workspaces
                .values()
                .any(|w| w.name.as_deref() == Some(name))
            {
                return Ok(false);
            }
            send(w.id, Target::Name(name.into()), true)
        })
    }

    // UPSTREAM(niri#932): remove when niri supports pinned windows.
    fn follow(&mut self, id: u64, send: &mut Move<'_>) -> io::Result<()> {
        let Some(output) = self.workspaces.get(&id).and_then(|w| w.output.as_ref()) else {
            return Ok(());
        };
        for w in self.windows.values_mut() {
            if !w.is_floating || w.workspace_id == Some(id) {
                continue;
            }
            let source = w.workspace_id.and_then(|id| self.workspaces.get(&id));
            if source.and_then(|ws| ws.output.as_ref()) == Some(output)
                && send(w.id, Target::Id(id), false)?
            {
                // The next activation may already be queued ahead of the move event.
                w.workspace_id = Some(id);
            }
        }
        Ok(())
    }
}

struct Watch {
    fd: OwnedFd,
    directory: PathBuf,
    waiting_for_dir: bool,
}

impl Watch {
    fn new(directory: PathBuf) -> io::Result<Self> {
        let mut watch = Self {
            fd: inotify::init(CreateFlags::CLOEXEC | CreateFlags::NONBLOCK)?,
            directory,
            waiting_for_dir: false,
        };
        watch.attach()?;
        Ok(watch)
    }

    fn attach(&mut self) -> io::Result<()> {
        // Watch the directory because session.json is atomically replaced.
        // Before Ardia's first run, listen for the missing directory instead.
        let mut path = self.directory.as_path();
        loop {
            self.waiting_for_dir = path != self.directory;
            let flags = if self.waiting_for_dir {
                WatchFlags::CREATE | WatchFlags::MOVED_TO
            } else {
                WatchFlags::MOVE | WatchFlags::CLOSE_WRITE | WatchFlags::DELETE
            };
            match inotify::add_watch(
                &self.fd,
                path,
                flags | WatchFlags::MOVE_SELF | WatchFlags::DELETE_SELF,
            ) {
                Ok(_) => return Ok(()),
                Err(Errno::NOENT) if path.parent().is_some() => path = path.parent().unwrap(),
                Err(e) => return Err(e.into()),
            }
        }
    }

    fn changed(&mut self) -> io::Result<bool> {
        let mut buf = [MaybeUninit::uninit(); 4096];
        let mut reader = inotify::Reader::new(&self.fd, &mut buf);
        let mut changed = false;
        loop {
            let event = match reader.next() {
                Ok(event) => event,
                Err(Errno::AGAIN) => return Ok(changed),
                Err(e) => return Err(e.into()),
            };
            if event.events().intersects(
                ReadFlags::IGNORED
                    | ReadFlags::MOVE_SELF
                    | ReadFlags::DELETE_SELF
                    | ReadFlags::QUEUE_OVERFLOW,
            ) || (self.waiting_for_dir && event.events().contains(ReadFlags::ISDIR))
            {
                *self = Self::new(self.directory.clone())?;
                return Ok(true);
            }
            changed |= matches!(
                event.file_name().map(|name| name.to_bytes()),
                Some(b"session.json" | b"ardia.lock")
            );
        }
    }
}

// Niri dedicates the subscription socket to events. Keep a second connection
// for actions and poll the event fd together with inotify, with no idle timer.
fn subscribe(path: &Path) -> io::Result<BufReader<UnixStream>> {
    let mut events = BufReader::new(UnixStream::connect(path)?);
    writeln!(
        events.get_mut(),
        "{}",
        serde_json::to_string(&Request::EventStream)?
    )?;
    let mut line = String::new();
    events.read_line(&mut line)?;
    match serde_json::from_str::<Reply>(&line)? {
        Ok(Response::Handled) => Ok(events),
        reply => Err(io::Error::other(format!(
            "Niri event subscription failed: {reply:?}"
        ))),
    }
}

fn main() -> io::Result<()> {
    let path =
        env::var_os(SOCKET_PATH_ENV).ok_or_else(|| io::Error::other("NIRI_SOCKET is unset"))?;
    let mut events = subscribe(Path::new(&path))?;
    let mut socket = Socket::connect_to(path)?;
    let mut send = move |id, reference, focus| {
        let action = Action::MoveWindowToWorkspace {
            window_id: Some(id),
            reference,
            focus,
        };
        match socket.send(Request::Action(action))? {
            Ok(Response::Handled) => Ok(true),
            reply => {
                eprintln!("Cannot move Niri window {id}: {reply:?}");
                Ok(false)
            }
        }
    };

    let data = env::var_os("XDG_DATA_HOME")
        .filter(|s| !s.is_empty())
        .map(PathBuf::from)
        .or_else(|| env::var_os("HOME").map(|s| PathBuf::from(s).join(".local/share")))
        .ok_or_else(|| io::Error::other("HOME and XDG_DATA_HOME are unset"))?;
    let mut watch = Watch::new(data.join("ardia-gpui"))?;
    let mut desktop = Desktop::default();
    desktop.ardia.reload(&watch.directory);
    let mut line = String::new();
    loop {
        if events.buffer().is_empty() {
            let mut fds = [
                PollFd::new(events.get_ref(), PollFlags::IN),
                PollFd::new(&watch.fd, PollFlags::IN),
            ];
            match poll(&mut fds, None) {
                Err(Errno::INTR) => continue,
                result => result?,
            };
            let has_event = !fds[0].revents().is_empty();
            if !fds[1].revents().is_empty() && watch.changed()? {
                desktop.ardia.reload(&watch.directory);
                desktop.route(&mut send)?;
            }
            if !has_event {
                continue;
            }
        }
        line.clear();
        if events.read_line(&mut line)? == 0 {
            // systemd restarts the service and requests fresh snapshots.
            return Err(io::Error::other("Niri event stream ended"));
        }
        // Each Niri release may add events, and new sessions replay some of them.
        match serde_json::from_str(&line) {
            Ok(event) => desktop.event(event, &mut send)?,
            Err(e) => eprintln!("Skipping unreadable Niri event: {e}"),
        }
    }
}
