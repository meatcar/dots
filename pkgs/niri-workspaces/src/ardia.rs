//! Ardia's Wayland windows share a PID and app ID. Only use titles to
//! establish identity, never to override an existing placement.

use niri_ipc::Window;
use serde::Deserialize;
use std::{collections::HashMap, fs, io, path::Path};

#[derive(Deserialize)]
struct Session {
    profiles: HashMap<String, Profile>,
    tabs: Vec<Tab>,
    windows: Vec<SessionWindow>,
}

#[derive(Deserialize)]
struct Profile {
    name: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Tab {
    id: String,
    profile_id: String,
    custom_title: Option<String>,
    title: String,
    #[serde(default)]
    url: String,
}

impl Tab {
    // Ardia 0.2.51 Tab::display_title
    fn label(&self) -> &str {
        if let Some(title) = self.custom_title.as_deref().filter(|t| !t.is_empty()) {
            return title;
        }
        if !self.title.is_empty() {
            return &self.title;
        }
        let url = self
            .url
            .split_once("://")
            .map_or(self.url.as_str(), |(_, url)| url);
        let url = url.strip_prefix("www.").unwrap_or(url);
        match url.strip_suffix('/').unwrap_or(url) {
            "" => "New Tab",
            label => label,
        }
    }
}

#[derive(Deserialize)]
#[serde(tag = "kind")]
enum SessionWindow {
    #[serde(rename = "main", rename_all = "camelCase")]
    Main {
        id: String,
        profile_id: String,
        active_tab_ids: HashMap<String, String>,
    },
    #[serde(other)]
    Other,
}

pub struct Active {
    pub target: Option<&'static str>,
    pub title: String,
}

impl Session {
    fn active(self) -> HashMap<String, Active> {
        let tabs: HashMap<_, _> = self.tabs.iter().map(|t| (&t.id, t)).collect();
        let mut active = HashMap::new();
        for window in self.windows {
            let SessionWindow::Main {
                id,
                profile_id,
                active_tab_ids,
            } = window
            else {
                continue;
            };
            let Some(tab) = active_tab_ids.get(&profile_id).and_then(|id| tabs.get(id)) else {
                continue;
            };
            if tab.profile_id != profile_id {
                continue;
            }
            let target = match self.profiles.get(&profile_id).map(|p| p.name.as_str()) {
                Some("Denys") => Some("me"),
                Some("Alipes") => Some("work"),
                _ => None,
            };
            // Unmapped profiles must still participate in ambiguity checks.
            active.insert(
                id,
                Active {
                    target,
                    title: tab.label().into(),
                },
            );
        }
        active
    }
}

#[derive(Default)]
pub struct Router {
    pid: i32,
    active: HashMap<String, Active>,
    assigned: HashMap<String, (&'static str, u64)>,
}

impl Router {
    pub fn reload(&mut self, dir: &Path) {
        if let Err(err) = self.read(dir) {
            // Never route using stale titles. Keep identities across a partial write.
            self.active.clear();
            if err.kind() != io::ErrorKind::NotFound {
                eprintln!("Cannot read Ardia state at {}: {err}", dir.display());
            }
        }
    }

    fn read(&mut self, dir: &Path) -> io::Result<()> {
        let pid = fs::read_to_string(dir.join("ardia.lock"))?
            .trim()
            .parse::<i32>()
            .map_err(|_| io::Error::other("invalid PID in ardia.lock"))?;
        let session: Session = serde_json::from_slice(&fs::read(dir.join("session.json"))?)?;
        self.update(pid, session.active());
        Ok(())
    }

    fn update(&mut self, pid: i32, active: HashMap<String, Active>) {
        if self.pid != pid {
            self.assigned.clear();
        }
        self.assigned
            .retain(|key, _| active.get(key).is_some_and(|w| w.target.is_some()));
        self.active = active;
        self.pid = pid;
    }

    pub fn route(
        &mut self,
        windows: &HashMap<u64, Window>,
        mut place: impl FnMut(&Window, &str) -> io::Result<bool>,
    ) -> io::Result<()> {
        // Incognito and little windows can have the same title. Preserve a
        // known ID through a manual float toggle, but never route a float.
        let owns = |w: &Window| w.pid == Some(self.pid) && w.app_id.as_deref() == Some("ardia");
        self.assigned
            .retain(|_, (_, id)| windows.get(id).is_some_and(owns));

        for (key, active) in &self.active {
            let Some(target) = active.target else {
                continue;
            };
            let window = if let Some(&(previous, id)) = self.assigned.get(key) {
                if previous == target || windows[&id].is_floating {
                    continue;
                }
                &windows[&id]
            } else {
                if self.active.iter().any(|(other, w)| {
                    other != key && !self.assigned.contains_key(other) && w.title == active.title
                }) {
                    continue;
                }
                let mut candidates = windows.values().filter(|w| {
                    owns(w)
                        && !w.is_floating
                        && w.title.as_ref() == Some(&active.title)
                        && !self.assigned.values().any(|&(_, id)| id == w.id)
                });
                let Some(w) = candidates.next() else { continue };
                if candidates.next().is_some() {
                    continue;
                }
                w
            };
            if place(window, target)? {
                self.assigned.insert(key.clone(), (target, window.id));
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn only_the_active_profile_and_tab_supply_the_display_title() {
        let mut session = json!({
            "profiles": {"p": {"name": "Denys"}, "a": {"name": "Alipes"}},
            "windows": [
                {"kind": "main", "id": "w", "profileId": "a", "activeTabIds": {"p": "t", "a": "u"}},
                {"kind": "little", "id": "peek"}
            ],
            "tabs": [
                {"id": "t", "profileId": "p", "title": "Personal"},
                {"id": "u", "profileId": "a", "title": "", "url": "https://www.example.org/"}
            ],
        });
        let active = |data| serde_json::from_value::<Session>(data).unwrap().active();
        let windows = active(session.clone());
        assert_eq!(windows.len(), 1);
        assert_eq!(windows["w"].target, Some("work"));
        assert_eq!(windows["w"].title, "example.org");
        session["tabs"][1]["url"] = json!("");
        assert_eq!(active(session.clone())["w"].title, "New Tab");
        session["tabs"][1]["title"] = json!("Page");
        assert_eq!(active(session.clone())["w"].title, "Page");
        session["tabs"][1]["customTitle"] = json!("Inbox");
        assert_eq!(active(session.clone())["w"].title, "Inbox");
        session["windows"][0]["activeTabIds"]["a"] = json!("t");
        assert!(active(session).is_empty());
    }

    fn window(id: u64) -> Window {
        serde_json::from_value(json!({
            "id": id, "app_id": "ardia", "pid": 42, "workspace_id": 1, "title": "Inbox",
            "is_floating": false, "is_focused": false, "is_urgent": false,
            "layout": {"tile_size":[0,0], "window_size":[0,0], "window_offset_in_tile":[0,0]}
        }))
        .unwrap()
    }

    fn inbox(target: Option<&'static str>) -> Active {
        Active {
            title: "Inbox".into(),
            target,
        }
    }

    #[test]
    fn duplicate_titles_wait_for_unique_matches_and_preserve_known_ids() {
        let mut router = Router::default();
        let mut windows = HashMap::from([(9, window(9))]);
        let a = || ("a".into(), inbox(Some("work")));
        let b = || ("b".into(), inbox(Some("me")));
        for other in [Some("me"), None] {
            router.update(42, HashMap::from([a(), ("b".into(), inbox(other))]));
            router
                .route(&windows, |_, _| panic!("ambiguous session"))
                .unwrap();
        }
        windows.insert(4, window(4));
        router.update(42, HashMap::from([a()]));
        router
            .route(&windows, |_, _| panic!("ambiguous Niri windows"))
            .unwrap();
        windows.remove(&4);
        router.route(&windows, |w, _| Ok(w.id == 9)).unwrap();
        router.update(42, HashMap::from([a(), b()]));
        windows.insert(4, window(4));
        router
            .route(&windows, |w, target| {
                assert_eq!((w.id, target), (4, "me"));
                Ok(true)
            })
            .unwrap();
        assert_eq!(router.assigned.len(), 2);
    }

    #[test]
    fn only_move_on_open_and_profile_switch() {
        let mut windows = HashMap::from([(1, window(1)), (2, window(2)), (3, window(3))]);
        windows.get_mut(&1).unwrap().pid = Some(44);
        windows.get_mut(&2).unwrap().app_id = Some("ardia-little".into());
        windows.get_mut(&3).unwrap().is_floating = true;
        let mut router = Router::default();
        let mut moves = Vec::new();
        let mut place = |w: &Window, target: &str| {
            moves.push((w.id, target.to_string()));
            Ok(true)
        };
        router.update(42, HashMap::from([("a".into(), inbox(Some("work")))]));
        router.route(&windows, &mut place).unwrap();
        windows.insert(4, window(4));
        router.route(&windows, &mut place).unwrap();
        let win = windows.get_mut(&4).unwrap();
        win.title = Some("Tasks".into());
        win.workspace_id = Some(3);
        router.active.get_mut("a").unwrap().title = "Tasks".into();
        router.route(&windows, &mut place).unwrap();
        router.active.get_mut("a").unwrap().target = Some("me");
        router.route(&windows, &mut place).unwrap();
        router.update(44, HashMap::from([("a".into(), inbox(Some("me")))]));
        router.route(&windows, &mut place).unwrap();
        assert_eq!(
            moves,
            [(4, "work".into()), (4, "me".into()), (1, "me".into())]
        );
    }
}
