//! Limits a run to some apps, for a program that lets an AI agent use the iPhone (XIDE). "only ID ..." allows these apps alone;
//! "careful ID ..." also allows the Home Screen and Apple's apps, except private ones that are not named. Other apps must be named:
//! iOS does not say which of them is a bank. Before each command the app in front is looked up, and when
//! that fails nothing happens. This stops mistakes, not an attacker: whoever can run xide-phone can also run it without a guard.

use crate::{command::Command, control::{Any, Phone}, elements, screen};
use idevice::{RsdService, installation_proxy::InstallationProxyClient};
use std::time::Duration;
use tokio::time::{Instant, sleep};

const SETTINGS: &str = "com.apple.Preferences";
/// Apple's apps with accounts, money, messages or the iPhone's own settings.
const PRIVATE: &[&str] = &[
    SETTINGS, "com.apple.AppStore", "com.apple.MobileStore", "com.apple.Passbook", "com.apple.Passwords", "com.apple.mobilemail", "com.apple.MobileSMS",
    "com.apple.mobilephone", "com.apple.facetime", "com.apple.Health", "com.apple.shortcuts",
];
/// The buttons that install iOS, in English and Italian, without spaces and in lower case.
const UPDATE: &[&str] = &["downloadandinstall", "updatenow", "updatetonight", "installnow", "installtonight", "scaricaeinstalla", "aggiornaora", "aggiornastanotte", "installaora", "installastanotte"];

#[derive(Default)]
pub struct Guard {
    /// Also the Home Screen and Apple's apps that are not private.
    whole: bool,
    allowed: Vec<String>,
    /// Where each app is on the iPhone, and its ID.
    apps: Vec<(String, String)>,
    /// When the last command that may have left the app ended.
    left: Option<Instant>,
}

/// iOS goes on naming the app before for this long after it left the screen.
const STALE: Duration = Duration::from_secs(3);

/// Home, the app switcher, another app, and swipes from the top or bottom edge.
fn may_leave(command: &Command) -> bool {
    match command {
        Command::Button(..) | Command::Open(_) => true,
        Command::Drag { from, .. } => from.y > 0.93 || from.y < 0.07,
        _ => false,
    }
}

impl Guard {
    pub fn new(whole: bool, allowed: Vec<String>) -> Self { Self { whole, allowed, ..Self::default() } }
}

/// iOS gives the same folder with and without /private.
fn plain(path: &str) -> &str { path.strip_prefix("/private").unwrap_or(path).trim_end_matches('/') }

fn owner<'a>(apps: &'a [(String, String)], program: &str) -> Option<&'a str> {
    let program = plain(program);
    apps.iter().find(|(folder, _)| !folder.is_empty() && program.strip_prefix(folder.as_str()).is_some_and(|rest| rest.starts_with('/'))).map(|(_, id)| id.as_str())
}

fn offers_update(text: &str) -> bool {
    let text: String = text.to_lowercase().chars().filter(|c| c.is_alphanumeric()).collect();
    UPDATE.iter().any(|words| text.contains(words))
}

fn permits(guard: &Guard, id: &str) -> bool {
    guard.allowed.iter().any(|a| a == id) || guard.whole && id.starts_with("com.apple.") && !PRIVATE.contains(&id)
}

fn refuse(id: &str) -> Any { format!("guard: ask {id}").into() }

/// What allows an app inside XLauncher: iOS knows only its name. Without spaces, because they separate the names in "only".
fn inside(name: &str) -> String { format!("XLauncher:{}", name.split_whitespace().collect::<String>()) }

/// After a command.
pub fn ran(guard: &mut Guard, leaves: bool) { guard.left = leaves.then(Instant::now).or(guard.left); }

/// Fails unless the command may run now. The guard is taken out of the phone meanwhile, so that looking does not guard itself.
/// True when the command may leave the app.
pub async fn check(guard: &mut Guard, phone: &mut Phone, command: &Command) -> Result<bool, Any> {
    allow(guard, phone, command).await.map(|()| may_leave(command))
}

async fn allow(guard: &mut Guard, phone: &mut Phone, command: &Command) -> Result<(), Any> {
    match command {
        Command::Wait(_) => return Ok(()),
        Command::Open(id) => return permit(guard, id),
        // The way out of a system screen.
        Command::Button(..) if guard.whole => return Ok(()),
        _ => {}
    }
    if let Some(left) = guard.left { sleep(STALE.saturating_sub(left.elapsed())).await; }
    let (front, page) = elements::here(phone).await.map_err(|e| format!("guard: the app in front is not known ({e})"))?;
    if front.system {
        if !guard.whole { return Err("guard: the Home Screen or a system screen is in front, not the app".into()); }
        // A system alert asks the user something, such as access to the camera.
        return page.map(|_| ()).ok_or("guard: a system screen or alert is in front; only the user may answer it".into());
    }
    if front.inside { return permit(guard, &inside(&front.name)); }
    if guard.apps.is_empty() {
        let mut service = InstallationProxyClient::connect_rsd(&mut phone.adapter, &mut phone.services).await?;
        let path = |app: &plist::Value| Some(plain(app.as_dictionary()?.get("Path")?.as_string()?).to_string());
        guard.apps = service.get_apps(Some("Any"), None).await?.into_iter().filter_map(|(id, app)| Some((path(&app)?, id))).collect();
    }
    let id = owner(&guard.apps, &front.path).ok_or("guard: the app in front is not known")?.to_string();
    permit(guard, &id)?;
    if id == SETTINGS { no_update(phone).await?; }
    Ok(())
}

fn permit(guard: &Guard, id: &str) -> Result<(), Any> { if permits(guard, id) { Ok(()) } else { Err(refuse(id)) } }

/// iOS must never be updated by an agent.
async fn no_update(phone: &mut Phone) -> Result<(), Any> {
    let picture = phone.screenshot().await?;
    let text = phone.read(&picture).await?.iter().map(|line| screen::text(line)).collect::<Vec<_>>().join("\n");
    if offers_update(&text) { Err("guard: this screen can update iOS, which is never allowed".into()) } else { Ok(()) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_the_app_of_a_program() {
        let apps = vec![("/var/a/Notes.app".to_string(), "x.notes".to_string()), ("/var/a/Note.app".into(), "x.note".into())];
        assert_eq!(owner(&apps, "/private/var/a/Note.app/Note"), Some("x.note"));
        assert_eq!(owner(&apps, "/var/a/Notes.app/PlugIns/Share.appex/Share"), Some("x.notes"));
        assert_eq!(owner(&apps, "/var/a/Notes.apple/Notes"), None);
        assert_eq!(owner(&apps, ""), None);
    }

    #[test]
    fn knows_what_leaves_the_app() {
        for line in ["home", "switcher", "open x.y", "drag 0.5 1 0.5 0.4", "notifications"] { assert!(may_leave(&Command::parse(line).unwrap()), "{line}"); }
        for line in ["tap 0.5 0.5", "scroll down", "type Hi"] { assert!(!may_leave(&Command::parse(line).unwrap()), "{line}"); }
    }

    #[test]
    fn asks_for_private_and_unknown_apps() {
        let (only, careful) = (Guard::new(false, vec!["x.mine".into()]), Guard::new(true, vec!["x.mine".into()]));
        for id in [SETTINGS, "com.apple.MobileSMS", "x.other"] { assert!(!permits(&only, id) && !permits(&careful, id), "{id}"); }
        assert!(permits(&only, "x.mine") && permits(&careful, "x.mine"));
        assert!(!permits(&only, "com.apple.calculator") && permits(&careful, "com.apple.calculator"));
    }

    #[test]
    fn allows_only_the_named_app_inside_xlauncher() {
        let guard = Guard::new(false, vec!["XLauncher:MyApp".into()]);
        assert!(permits(&guard, &inside("My App")) && !permits(&guard, &inside("My Bank")));
        assert!(!permits(&Guard::new(true, vec![]), &inside("com.apple.calculator")));
    }

    #[test]
    fn knows_the_update_buttons() {
        assert!(offers_update("iOS 27.3\nDownload and Install") && offers_update("Aggiorna  ora"));
        assert!(!offers_update("General\nSoftware Update\nAirDrop"));
    }
}
