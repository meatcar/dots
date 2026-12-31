//! Run the real service against a private Niri socket and Ardia directory.

use rustix::event::{PollFd, PollFlags, poll};
use serde_json::{Value, json};
use std::{
    env, fs,
    io::{BufRead, BufReader, Write},
    os::unix::net::{UnixListener, UnixStream},
    process::Command,
    time::Duration,
};

const TIMEOUT: Duration = Duration::from_secs(5);

fn accept(listener: &UnixListener) -> BufReader<UnixStream> {
    let mut fds = [PollFd::new(listener, PollFlags::IN)];
    assert_eq!(
        poll(&mut fds, Some(&TIMEOUT.try_into().unwrap())).unwrap(),
        1
    );
    let stream = listener.accept().unwrap().0;
    stream.set_read_timeout(Some(TIMEOUT)).unwrap();
    BufReader::new(stream)
}

fn request(stream: &mut BufReader<UnixStream>) -> Value {
    let mut line = String::new();
    stream.read_line(&mut line).unwrap();
    let request = serde_json::from_str(&line).unwrap();
    writeln!(stream.get_mut(), "{}", json!({"Ok":"Handled"})).unwrap();
    request
}

fn window(id: u64, workspace: u64, floating: bool) -> Value {
    json!({
        "id": id, "workspace_id": workspace, "app_id": "ardia", "pid": 42, "title": "Inbox",
        "is_floating": floating, "is_focused": false, "is_urgent": false,
        "layout": {"tile_size":[0,0], "window_size":[0,0], "window_offset_in_tile":[0,0]}
    })
}

#[test]
fn follows_only_same_output_and_routes_atomic_session_updates() {
    let root = env::temp_dir().join(format!("niri-workspaces-{}", std::process::id()));
    fs::create_dir(&root).unwrap();
    let socket = root.join("niri.sock");
    let listener = UnixListener::bind(&socket).unwrap();
    let mut service = Command::new(env!("CARGO_BIN_EXE_niri-workspaces"))
        .env("NIRI_SOCKET", &socket)
        .env("XDG_DATA_HOME", &root)
        .spawn()
        .unwrap();

    let mut events = accept(&listener);
    assert_eq!(request(&mut events), "EventStream");
    let mut actions = accept(&listener);
    let mut emit = |event| writeln!(events.get_mut(), "{event}").unwrap();
    let ws = |id: u64, output: &str, name: &str| {
        json!({
            "id":id, "idx":1, "name":name, "output":output,
            "is_focused":false, "is_active":false, "is_urgent":false
        })
    };
    emit(json!({"WorkspacesChanged":{"workspaces":[
        ws(10, "A", "me"), ws(11, "A", "work"), ws(12, "B", "other")
    ]}}));
    emit(json!({"WindowsChanged":{"windows":[
        window(1,10,true), window(2,12,true), window(3,999,true), window(4,10,false)
    ]}}));
    emit(json!({"EventFromNewerNiri":{}}));
    let activate = |id| json!({"WorkspaceActivated":{"id":id,"focused":false}});
    emit(activate(999));
    emit(activate(11));
    emit(activate(10));
    let mut expect = |id, reference: Value, focus| {
        assert_eq!(
            request(&mut actions),
            json!({"Action":{"MoveWindowToWorkspace":{
                "window_id":id, "reference":reference, "focus":focus
            }}})
        );
    };
    expect(1, json!({"Id":11}), false);
    expect(1, json!({"Id":10}), false);

    // Ardia wasn't installed at login. The session can appear after the window.
    let dir = root.join("ardia-gpui");
    fs::create_dir(&dir).unwrap();
    fs::write(dir.join("ardia.lock"), "42\n").unwrap();
    let save = |profile| {
        let session = json!({
            "profiles":{"p":{"name":profile}},
            "tabs":[{"id":"t","profileId":"p","title":"Inbox"}],
            "windows":[{"kind":"main","id":"w","profileId":"p","activeTabIds":{"p":"t"}}]
        });
        fs::write(dir.join("session.tmp"), session.to_string()).unwrap();
        fs::rename(dir.join("session.tmp"), dir.join("session.json")).unwrap();
    };
    save("Alipes");
    expect(4, json!({"Name":"work"}), true);
    emit(json!({"WindowOpenedOrChanged":{"window":window(4,12,false)}}));
    emit(activate(11));
    expect(1, json!({"Id":11}), false);
    save("Denys");
    expect(4, json!({"Name":"me"}), true);

    // The replacement window can also arrive *after* a session save.
    emit(json!({"WindowClosed":{"id":4}}));
    emit(json!({"WindowOpenedOrChanged":{"window":window(5,11,false)}}));
    expect(5, json!({"Name":"me"}), true);
    drop(events);
    assert!(
        !service.wait().unwrap().success(),
        "systemd must restart on EOF"
    );
    fs::remove_dir_all(root).unwrap();
}
