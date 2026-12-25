//! Runs an app inside XLauncher, which needs none of the app places of a free Apple account, or adds a tweak to one there. Written only from
//! specs/tools/xlauncher-device.md: XLauncher's own source has another licence and must not be read for this.

use crate::{answered, control::{Any, Phone}, end, is_app, processes, program_folder, provider};
use async_zip::{Compression, ZipDateTimeBuilder, ZipEntryBuilder, base::write::ZipFileWriter};
use idevice::{Idevice, IdeviceError, IdeviceService, ReadWrite, RsdService, core_device::AppServiceClient, installation_proxy::InstallationProxyClient, provider::IdeviceProvider};
use std::{borrow::Cow, collections::HashMap, path::{Path, PathBuf}, pin::pin, time::Duration};
use tokio::{io::{AsyncWriteExt, stdout}, time::{Instant, sleep, timeout}};

const XLAUNCHER: &str = "com.example.XLauncher";
const DEVELOPER: &str = "/Library/XLauncher/developer";
const DEBUG: &str = "/Library/XLauncher/debug";
const INBOX: &str = "/Documents/Debug";
const PART: &str = "/Documents/Debug/xide.part";
const IPA: &str = "/Documents/Debug/xide.ipa";
const OPEN: &str = "/Documents/Debug/open";
const DEB: &str = "/Documents/Debug/xide.deb";
const REQUEST: &str = "/Documents/Debug/tweak-request.json";
const ANSWER: &str = "/Documents/Debug/tweak-answer.json";
const APPS: &str = "/Documents/Applications";

const POLL: Duration = Duration::from_millis(400);
/// The memory file is written every 2 seconds; quiet for this long, the app is paused or gone.
const QUIET: Duration = Duration::from_secs(8);
const ASK_AGAIN: Duration = Duration::from_secs(10);

// The operations of AFC, Apple's file service. idevice's own client needs a crate more, and prints to stdout when a run is cut short.
const MAGIC: u64 = u64::from_le_bytes(*b"CFA6LPAA");
const PIECE: usize = 1 << 20;
const STATUS: u64 = 0x01;
const LIST: u64 = 0x03;
const REMOVE: u64 = 0x08;
const MAKE_FOLDER: u64 = 0x09;
const INFO: u64 = 0x0A;
const FILE_OPEN: u64 = 0x0D;
const FILE_READ: u64 = 0x0F;
const FILE_WRITE: u64 = 0x10;
const FILE_SEEK: u64 = 0x11;
const FILE_CLOSE: u64 = 0x14;
const RENAME: u64 = 0x18;

/// XLauncher's container.
struct Files { device: Idevice, sent: u64 }

impl IdeviceService for Files {
    fn service_name() -> Cow<'static, str> { "com.apple.mobile.house_arrest".into() }
    async fn from_stream(device: Idevice) -> Result<Self, IdeviceError> { Ok(Self { device, sent: 0 }) }
    fn get_socket(&mut self) -> Option<&mut Box<dyn ReadWrite>> { None }
}

fn number(bytes: &[u8], at: usize) -> Result<u64, Any> {
    Ok(u64::from_le_bytes(bytes.get(at * 8..at * 8 + 8).ok_or("The iPhone's file service gave a wrong answer.")?.try_into()?))
}

impl Files {
    async fn of(provider: &dyn IdeviceProvider, app: &str) -> Result<Self, Any> {
        timeout(Duration::from_secs(20), async {
            let mut files = Self::connect(provider).await?;
            let request = plist::Dictionary::from_iter([("Command", "VendContainer"), ("Identifier", app)].map(|(k, v)| (k.to_string(), plist::Value::from(v))));
            let mut xml = Vec::new();
            plist::to_writer_xml(&mut xml, &request)?;
            files.device.send_raw(&[&(xml.len() as u32).to_be_bytes()[..], &xml].concat()).await?;
            let size = u32::from_be_bytes(files.device.read_raw(4).await?[..].try_into()?) as usize;
            if size > PIECE { return Err("The iPhone's file service gave a wrong answer.".into()); }
            let answer: plist::Dictionary = plist::from_bytes(&files.device.read_raw(size).await?)?;
            if let Some(e) = answer.get("Error") { return Err(format!("The iPhone does not give access to XLauncher's files ({}).", e.as_string().unwrap_or("no reason given")).into()); }
            Ok(files)
        }).await.map_err(|_| "The iPhone's file service does not answer.")?
    }

    /// The two parts of the answer, or None when there is no such file.
    async fn ask(&mut self, operation: u64, head: &[u8], body: &[u8]) -> Result<Option<(Vec<u8>, Vec<u8>)>, Any> {
        let start = 40 + head.len() as u64;
        let numbers = [MAGIC, start + body.len() as u64, start, self.sent, operation].map(u64::to_le_bytes).concat();
        self.sent += 1;
        let request = [&numbers[..], head, body].concat();
        timeout(Duration::from_secs(20), async {
            self.device.send_raw(&request).await?;
            let answer = self.device.read_raw(40).await?;
            let (whole, start) = (number(&answer, 1)?, number(&answer, 2)?);
            if number(&answer, 0)? != MAGIC || start < 40 || whole < start || whole > 16 << 20 { return Err("The iPhone's file service gave a wrong answer.".into()); }
            let head = self.device.read_raw(start as usize - 40).await?;
            let body = self.device.read_raw((whole - start) as usize).await?;
            match if number(&answer, 4)? == STATUS { number(&head, 0)? } else { 0 } {
                0 => Ok(Some((head, body))),
                8 => Ok(None),
                code => Err(format!("The iPhone's file service refused a request (error {code}).").into()),
            }
        }).await.map_err(|_| "The iPhone's file service does not answer.")?
    }

    /// Size and modification time.
    async fn info(&mut self, path: &str) -> Result<Option<(u64, String)>, Any> {
        let Some((_, body)) = self.ask(INFO, path.as_bytes(), &[]).await? else { return Ok(None) };
        let words = words(&body);
        let value = |key| words.chunks_exact(2).find(|pair| pair[0] == key).map(|pair| pair[1].clone()).ok_or("The iPhone's file service gave a wrong answer.");
        Ok(Some((value("st_size")?.parse()?, value("st_mtime")?)))
    }

    async fn open(&mut self, path: &str, mode: u64) -> Result<Option<[u8; 8]>, Any> {
        let answer = self.ask(FILE_OPEN, &[&mode.to_le_bytes(), path.as_bytes()].concat(), &[]).await?;
        answer.map(|(head, _)| number(&head, 0).map(u64::to_le_bytes)).transpose()
    }

    /// Up to 1 MB from this position on; nothing at the end of the file.
    async fn read(&mut self, path: &str, from: u64) -> Result<Vec<u8>, Any> {
        let Some(file) = self.open(path, 1).await? else { return Ok(Vec::new()) };
        if from > 0 { self.ask(FILE_SEEK, &[file, [0; 8], from.to_le_bytes()].concat(), &[]).await?; }
        let piece = self.ask(FILE_READ, &[file, (PIECE as u64).to_le_bytes()].concat(), &[]).await?;
        self.ask(FILE_CLOSE, &file, &[]).await?;
        Ok(piece.map_or(Vec::new(), |(_, body)| body))
    }

    async fn plist(&mut self, path: &str) -> Result<Option<plist::Dictionary>, Any> { Ok(plist::from_bytes(&self.read(path, 0).await?).ok()) }

    async fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), Any> {
        let file = self.open(path, 3).await?.ok_or("The file could not be copied to XLauncher.")?;
        for piece in bytes.chunks(PIECE) { self.ask(FILE_WRITE, &file, piece).await?; }
        self.ask(FILE_CLOSE, &file, &[]).await?;
        Ok(())
    }

    /// Under another name first, so that XLauncher never sees half a file.
    async fn put(&mut self, path: &str, bytes: &[u8]) -> Result<(), Any> {
        self.write(PART, bytes).await?;
        self.ask(RENAME, format!("{PART}\0{path}\0").as_bytes(), &[]).await?.ok_or("The file could not be copied to XLauncher.")?;
        Ok(())
    }

    /// Takes back what a run left for XLauncher, so that nothing is installed later.
    async fn clear(&mut self) -> Result<(), Any> {
        for path in [OPEN, IPA, REQUEST, DEB, ANSWER, PART] { self.ask(REMOVE, path.as_bytes(), &[]).await?; }
        Ok(())
    }

    /// The folders of the app with this bundle ID, normally one, each with its Info.plist.
    async fn installed(&mut self, id: &str) -> Result<Vec<(String, plist::Dictionary)>, Any> {
        let mut found = Vec::new();
        let apps = self.ask(LIST, APPS.as_bytes(), &[]).await?.map_or(Vec::new(), |(_, body)| words(&body));
        for app in apps.into_iter().filter(|a| a.ends_with(".app")) {
            let Some(info) = self.plist(&format!("{APPS}/{app}/Info.plist")).await? else { continue };
            if info.get("CFBundleIdentifier").and_then(|v| v.as_string()) == Some(id) { found.push((app, info)); }
        }
        Ok(found)
    }

    /// When the output and memory files of the app with this bundle ID changed, by its data folder.
    async fn times(&mut self, id: &str) -> Result<Times, Any> {
        let mut times = Times::new();
        for (app, _) in self.installed(id).await? {
            let Some(data) = self.plist(&format!("{APPS}/{app}/LCAppInfo.plist")).await?.as_ref().and_then(data_folder) else { continue };
            let output = self.info(&output_file(&data)).await?.map(|(_, time)| time);
            let memory = self.info(&memory_file(&data)).await?.map(|(_, time)| time);
            times.insert(data, [output, memory]);
        }
        Ok(times)
    }

    /// Asked once XLauncher is done with what was copied: whether the app opened, but XLauncher had not turned its two files on yet.
    async fn silent(&mut self, data: &str) -> Result<bool, Any> {
        let library = format!("/Documents/Data/Application/{data}/Library");
        Ok(self.info(&library).await?.is_some() && self.info(&format!("{library}/XLauncher-developer.plist")).await?.is_none())
    }
}

type Times = HashMap<String, [Option<String>; 2]>;

fn words(body: &[u8]) -> Vec<String> { body.split(|b| *b == 0).filter(|w| !w.is_empty()).map(|w| String::from_utf8_lossy(w).into_owned()).collect() }
fn output_file(data: &str) -> String { format!("/Documents/Data/Application/{data}/Library/XLauncher-output.log") }
fn memory_file(data: &str) -> String { format!("/Documents/Data/Application/{data}/Library/XLauncher-memory.txt") }

fn data_folder(settings: &plist::Dictionary) -> Option<String> {
    Some(settings.get("LCContainers")?.as_array()?.first()?.as_dictionary()?.get("folderName")?.as_string()?.to_string())
}

/// The data folder of the app that opened: one of its two files is new or has another time.
fn opened(before: &Times, now: &Times) -> Option<String> {
    now.iter().find(|(data, times)| (0..2).any(|i| times[i].is_some() && before.get(*data).is_none_or(|b| b[i] != times[i]))).map(|(data, _)| data.clone())
}

/// XLauncher's answer to the request with this ID: the warnings, or the error. None while there is none.
fn answer(json: &[u8], id: &str) -> Option<Result<Vec<String>, String>> {
    let answer: serde_json::Value = serde_json::from_slice(json).ok()?;
    if answer["id"].as_str() != Some(id) { return None; }
    if let Some(error) = answer["error"].as_str() { return Some(Err(error.to_string())); }
    // Each is one line for the reader.
    Some(Ok(answer["warnings"].as_array().into_iter().flatten().filter_map(|w| w.as_str()).map(|w| w.split_whitespace().collect::<Vec<_>>().join(" ")).collect()))
}

/// Why to stop waiting for the app: the time since XLauncher started, and since it deleted the .ipa or answered.
fn gave_up(tweak: bool, waited: Duration, done: Option<Duration>) -> Option<&'static str> {
    match done {
        Some(done) if done < Duration::from_secs(20) => None,
        None if waited < Duration::from_secs(120) => None,
        Some(_) if tweak => Some("The tweak was added, but the app did not open. Turn the tweak off in XLauncher, in the app's settings."),
        None if tweak => Some("XLauncher did not answer; look at XLauncher on the iPhone."),
        Some(_) => Some("XLauncher could not install or open the app; look at XLauncher on the iPhone, which shows why."),
        None => Some("XLauncher did not install the app, because it is waiting for something, such as its certificate; look at XLauncher on the iPhone."),
    }
}

/// Where to read the output on: from the start when the file shrank, because the app opened again.
fn read_from(position: u64, size: u64) -> Option<u64> {
    if size < position { Some(0) } else { (size > position).then_some(position) }
}

/// The helpers that apps run in, or XLauncher's main process when there is none.
fn app_processes(running: &[(u32, String)]) -> Vec<u32> {
    let pids = |wanted: fn(&str) -> bool| running.iter().filter(|(_, program)| wanted(program)).map(|(pid, _)| *pid).collect::<Vec<_>>();
    let helpers = pids(|p| p.ends_with("/LiveProcess"));
    if helpers.is_empty() { pids(|p| !p.contains("/PlugIns/")) } else { helpers }
}

/// Without noted processes nothing is known, so the app counts as open.
fn ended(noted: &[u32], running: &[(u32, String)]) -> bool { !noted.is_empty() && !running.iter().any(|(pid, _)| noted.contains(pid)) }

#[cfg(unix)]
fn mode(about: &std::fs::Metadata) -> u32 { std::os::unix::fs::MetadataExt::mode(about) }
/// Windows does not note which files are programs, and iOS opens only those marked as such.
#[cfg(windows)]
fn mode(_: &std::fs::Metadata) -> u32 { 0o100755 }

/// The app folder as an .ipa. Not compressed: the cable is fast.
pub async fn pack(app: &Path) -> Result<Vec<u8>, Any> {
    // Without a date the entries would have month 0, which not every reader takes.
    let date = ZipDateTimeBuilder::new().year(1980).month(1).day(1).build();
    let entry = |name: String, mode: u32| ZipEntryBuilder::new(name.into(), Compression::Stored).last_modification_date(date).unix_permissions(mode as u16);
    let unreadable = "A file name in the app is not UTF-8.";
    let mut zip = ZipFileWriter::new(Vec::new());
    let mut folders = vec![(app.to_path_buf(), format!("Payload/{}/", app.file_name().and_then(|n| n.to_str()).ok_or(unreadable)?))];
    while let Some((folder, inside)) = folders.pop() {
        zip.write_entry_whole(entry(inside.clone(), 0o40755), &[]).await?;
        for item in std::fs::read_dir(folder)? {
            let item = item?;
            let (path, name) = (item.path(), format!("{inside}{}", item.file_name().to_str().ok_or(unreadable)?));
            let about = std::fs::metadata(&path)?;
            if about.is_dir() { folders.push((path, name + "/")); } else { zip.write_entry_whole(entry(name, mode(&about)), &std::fs::read(&path)?).await?; }
        }
    }
    Ok(zip.close().await?)
}

/// What to copy: an app's folder on this computer, or a tweak for the app in this folder of XLauncher's.
enum Source { App(PathBuf), Tweak { deb: Vec<u8>, app: String } }

struct App { source: Source, id: String, name: String }

/// The value of a key in an Info.plist, if there is one.
fn text(info: &plist::Dictionary, key: &str) -> Option<String> { info.get(key).and_then(|v| v.as_string()).filter(|v| !v.is_empty()).map(str::to_string) }

/// The app's name: of its folder, without .app, when the Info.plist has none.
fn display_name(info: &plist::Dictionary, folder: &str) -> String {
    text(info, "CFBundleDisplayName").or_else(|| text(info, "CFBundleName")).unwrap_or_else(|| folder.trim_end_matches(".app").to_string())
}

impl App {
    fn at(folder: &str) -> Result<Self, Any> {
        let folder = PathBuf::from(folder);
        let own = folder.file_name().and_then(|n| n.to_str()).filter(|n| n.ends_with(".app")).ok_or(format!("{} is not an .app folder.", folder.display()))?;
        let info: plist::Dictionary = plist::from_file(folder.join("Info.plist")).map_err(|_| format!("{} has no readable Info.plist.", folder.display()))?;
        let id = text(&info, "CFBundleIdentifier").ok_or("The app's Info.plist has no bundle ID.")?;
        Ok(Self { id, name: display_name(&info, own), source: Source::App(folder) })
    }
}

async fn say(bytes: &[u8]) -> Result<(), Any> {
    let mut out = stdout();
    out.write_all(bytes).await?;
    Ok(out.flush().await?)
}

/// The app's data folder, when its output file had changed before it opened, and what XLauncher warned about.
struct Opened { data: String, old: Option<String>, warnings: Vec<String> }

struct Launcher { id: String, folder: String, files: Files, phone: Phone }

impl Launcher {
    async fn connect(provider: &dyn IdeviceProvider) -> Result<Self, Any> {
        let apps = InstallationProxyClient::connect(provider).await?.get_apps(Some("User"), None).await?;
        let (id, details) = apps.iter().find(|(id, _)| is_app(id, XLAUNCHER)).ok_or("XLauncher is not installed on the iPhone.")?;
        let mut files = Files::of(provider, id).await?;
        if files.info(DEVELOPER).await?.is_none() { return Err("Developer is off in XLauncher. Turn it on: Settings, Developer.".into()); }
        if files.info(DEBUG).await?.is_none() { return Err("Debug mode is off in XLauncher. Turn it on: Settings, Developer tools, Debug mode.".into()); }
        Ok(Self { id: id.clone(), folder: program_folder(details)?, files, phone: Phone::connect(provider).await? })
    }

    /// Copies the app or the tweak and waits until the app opened. A new app needs a second time.
    async fn install(&mut self, app: &App, first: bool) -> Result<Opened, Any> {
        let tweak = matches!(app.source, Source::Tweak { .. });
        let (copying, installing) = if tweak { ("[Copying tweak]\n", "[Adding tweak]\n") } else { ("[Copying]\n", "[Installing]\n") };
        if first { say(copying.as_bytes()).await?; }
        self.files.clear().await?;
        if self.files.info(INBOX).await?.is_none() { self.files.ask(MAKE_FOLDER, INBOX.as_bytes(), &[]).await?; }
        let file = |path: &'static str| path.rsplit('/').next().unwrap_or(path);
        let request = uuid::Uuid::new_v4().to_string();
        match &app.source {
            Source::App(folder) => {
                self.files.put(IPA, &pack(folder).await?).await?;
                self.files.write(OPEN, file(IPA).as_bytes()).await?;
            }
            Source::Tweak { deb, app } => {
                self.files.put(DEB, deb).await?;
                self.files.put(REQUEST, serde_json::json!({ "id": request, "action": "install", "app": app, "file": file(DEB) }).to_string().as_bytes()).await?;
            }
        }

        if first { say(installing.as_bytes()).await?; }
        // First, or an app that is still open writes its memory file once more and looks like the new one.
        end(&mut self.phone.adapter, &mut self.phone.services, &self.folder).await?;
        let before = self.files.times(&app.id).await?;
        let launch = answered(async {
            AppServiceClient::connect_rsd(&mut self.phone.adapter, &mut self.phone.services).await?.launch_application(&self.id, &[], true, false, None, None, None).await
        }).await?;
        // 10004: XLauncher started itself again at once.
        if let Err(e) = launch && !format!("{e:?}").contains("10004") { return Err(format!("XLauncher did not open; unlock the iPhone and look at XLauncher on it ({e}).").into()); }
        let (start, mut done, mut warnings) = (Instant::now(), None, Vec::new());
        loop {
            sleep(POLL).await;
            if done.is_none() {
                if !tweak { done = self.files.info(IPA).await?.is_none().then(Instant::now); }
                // shortcut: an answer over 1 MB is not understood; read it in pieces if a tweak's log ever gets that long
                else if let Some(answer) = answer(&self.files.read(ANSWER, 0).await?, &request) {
                    warnings = answer.map_err(|e| format!("XLauncher could not add the tweak: {e}"))?;
                    done = Some(Instant::now());
                }
            }
            let now = self.files.times(&app.id).await?;
            // The answer comes before the app opens, and has the warnings.
            if let Some(data) = opened(&before, &now) && (done.is_some() || !tweak) {
                let old = before.get(&data).and_then(|b| b[0].clone());
                return Ok(Opened { data, old, warnings });
            }
            if first && done.is_some() {
                for data in now.keys() { if self.files.silent(data).await? { return Box::pin(self.install(app, false)).await; } }
            }
            if let Some(why) = gave_up(tweak, start.elapsed(), done.map(|d| d.elapsed())) { return Err(why.into()); }
        }
    }

    /// Prints what the app writes until it ends.
    async fn follow(&mut self, app: &App, Opened { data, old, warnings }: Opened) -> Result<(), Any> {
        say(format!("opened XLauncher:{}\n", app.name).as_bytes()).await?;
        for warning in warnings { say(format!("XLauncher: {warning}\n").as_bytes()).await?; }
        let noted = processes(&mut self.phone.adapter, &mut self.phone.services, &self.folder).await.map_or(Vec::new(), |(_, running)| app_processes(&running));
        let (memory, mut last, mut position) = (memory_file(&data), None, 0);
        let (mut changed, mut asked) = (Instant::now(), Instant::now());
        loop {
            self.print_new(&data, &old, &mut position).await?;
            let now = self.files.info(&memory).await?;
            if now != last { (last, changed) = (now, Instant::now()); }
            if changed.elapsed() >= QUIET && asked.elapsed() >= ASK_AGAIN {
                let running = processes(&mut self.phone.adapter, &mut self.phone.services, &self.folder).await;
                asked = Instant::now();
                if running.is_ok_and(|(_, running)| ended(&noted, &running)) { return self.print_new(&data, &old, &mut position).await; }
            }
            sleep(POLL).await;
        }
    }

    async fn print_new(&mut self, data: &str, old: &Option<String>, position: &mut u64) -> Result<(), Any> {
        let path = output_file(data);
        let Some((size, time)) = self.files.info(&path).await? else { return Ok(()) };
        // Still the output of the time before.
        if old.as_ref() == Some(&time) { return Ok(()); }
        let Some(from) = read_from(*position, size) else { return Ok(()) };
        *position = from;
        loop {
            let piece = self.files.read(&path, *position).await?;
            if piece.is_empty() { return Ok(()); }
            say(&piece).await?;
            *position += piece.len() as u64;
        }
    }
}

pub async fn run(udid: &str, folder: &str, stop: impl Future<Output = ()>) -> Result<(), Any> {
    let app = App::at(folder)?;
    start(udid, async |_| Ok(app), stop).await
}

/// Adds the tweak to the app with this bundle ID, which XLauncher already has, and runs the app.
pub async fn tweak(udid: &str, deb: &str, id: &str, stop: impl Future<Output = ()>) -> Result<(), Any> {
    let deb = std::fs::read(deb).map_err(|e| format!("{deb} cannot be read: {e}."))?;
    start(udid, async |files| {
        let (app, info) = files.installed(id).await?.into_iter().next().ok_or(format!("The app {id} is not in XLauncher. Install it there first."))?;
        Ok(App { id: id.to_string(), name: display_name(&info, &app), source: Source::Tweak { deb, app } })
    }, stop).await
}

/// `find` says what to run, before anything on the iPhone changes.
async fn start(udid: &str, find: impl AsyncFnOnce(&mut Files) -> Result<App, Any>, stop: impl Future<Output = ()>) -> Result<(), Any> {
    let mut stop = pin!(stop);
    let stopped = || -> Any { "The run was stopped.".into() };
    let provider = provider(udid).await?;
    let ready = async {
        let mut launcher = Launcher::connect(&provider).await?;
        let app = find(&mut launcher.files).await?;
        Ok::<_, Any>((launcher, app))
    };
    let (mut launcher, app) = tokio::select! { ready = ready => ready?, _ = &mut stop => return Err(stopped()) };
    let result = tokio::select! { result = launcher.install(&app, true) => result, _ = &mut stop => Err(stopped()) };
    let place = match result {
        Ok(place) => place,
        Err(e) => {
            // Over a new connection: the old one may wait for the answer to a request that was cut short.
            let cleared = timeout(Duration::from_secs(10), async { Files::of(&provider, &launcher.id).await?.clear().await }).await;
            if !matches!(cleared, Ok(Ok(()))) { return Err(format!("{e} The copied file could not be deleted, so XLauncher may still install it.").into()); }
            return Err(e);
        }
    };
    tokio::select! {
        result = launcher.follow(&app, place) => result,
        _ = &mut stop => timeout(Duration::from_secs(3), end(&mut launcher.phone.adapter, &mut launcher.phone.services, &launcher.folder)).await
            .map_err(|_| "XLauncher did not end in time; close it on the iPhone.")?,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::AsyncReadExt;

    fn times(output: Option<&str>, memory: Option<&str>) -> Times { Times::from([("A".to_string(), [output, memory].map(|t| t.map(str::to_string)))]) }

    #[test]
    fn sees_when_the_app_opened() {
        let before = times(Some("1"), Some("1"));
        assert_eq!(opened(&before, &before), None);
        assert_eq!(opened(&before, &times(None, None)), None);
        assert_eq!(opened(&before, &times(Some("1"), Some("2"))), Some("A".into()));
        assert_eq!(opened(&Times::new(), &times(Some("1"), None)), Some("A".into()));
        assert_eq!(opened(&Times::new(), &times(None, None)), None);
    }

    #[test]
    fn says_why_the_app_did_not_open() {
        let s = Duration::from_secs;
        assert!(gave_up(false, s(119), None).is_none() && gave_up(true, s(125), Some(s(19))).is_none());
        assert!(gave_up(false, s(120), None).unwrap().contains("certificate"));
        assert!(gave_up(false, s(30), Some(s(20))).unwrap().contains("could not install"));
        assert!(gave_up(true, s(120), None).unwrap().contains("did not answer"));
        assert!(gave_up(true, s(30), Some(s(20))).unwrap().contains("Turn the tweak off"));
    }

    #[test]
    fn reads_the_answer_about_a_tweak() {
        assert_eq!(answer(b"", "1"), None);
        assert_eq!(answer(br#"{"id":"0","error":"old"}"#, "1"), None);
        assert_eq!(answer(br#"{"id":"1","error":"no certificate"}"#, "1"), Some(Err("no certificate".into())));
        assert_eq!(answer(br#"{"id":"1","error":null,"warnings":["a\nb","c"],"log":["d"]}"#, "1"), Some(Ok(vec!["a b".into(), "c".into()])));
        assert_eq!(answer(br#"{"id":"1"}"#, "1"), Some(Ok(vec![])));
    }

    #[test]
    fn names_an_app_like_xlauncher() {
        let info = |keys: &[&str]| plist::Dictionary::from_iter(keys.iter().map(|k| (k.to_string(), plist::Value::from(*k))));
        assert_eq!(display_name(&info(&["CFBundleName", "CFBundleDisplayName"]), "a.app"), "CFBundleDisplayName");
        assert_eq!(display_name(&info(&["CFBundleName"]), "a.app"), "CFBundleName");
        assert_eq!(display_name(&info(&[]), "a.app"), "a");
    }

    #[test]
    fn follows_the_output() {
        assert_eq!(read_from(0, 5), Some(0));
        assert_eq!(read_from(5, 5), None);
        assert_eq!(read_from(5, 9), Some(5));
        assert_eq!(read_from(5, 2), Some(0));
    }

    #[test]
    fn knows_when_the_app_ended() {
        let main = (1, "/a/X.app/X".to_string());
        let (helper, other) = ((2, "/a/X.app/PlugIns/L.appex/LiveProcess".to_string()), (3, "/a/X.app/PlugIns/W.appex/W".to_string()));
        assert_eq!(app_processes(&[main.clone(), helper.clone(), other.clone()]), [2]);
        assert_eq!(app_processes(&[main.clone(), other.clone()]), [1]);
        assert!(ended(&[2], &[main.clone(), other]) && !ended(&[2], &[main.clone(), helper]) && !ended(&[], &[main]));
    }

    #[tokio::test]
    async fn packs_an_app_and_reads_its_names() {
        let top = std::env::temp_dir().join(format!("xide-pack-{}", uuid::Uuid::new_v4()));
        let app = top.join("My App.app");
        std::fs::create_dir_all(app.join("Sub")).unwrap();
        std::fs::write(app.join("Info.plist"), "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>com.me.a</string><key>CFBundleName</key><string>Mine</string></dict></plist>").unwrap();
        for (name, mode) in [("My App", 0o755), ("Sub/data", 0o644)] {
            std::fs::write(app.join(name), name).unwrap();
            #[cfg(unix)]
            std::fs::set_permissions(app.join(name), std::os::unix::fs::PermissionsExt::from_mode(mode)).unwrap();
            #[cfg(windows)]
            let _ = mode;
        }
        let (read, ipa) = (App::at(&format!("{}/", app.display())), pack(&app).await);
        std::fs::remove_dir_all(top).unwrap();
        let read = read.unwrap();
        assert_eq!((read.id.as_str(), read.name.as_str()), ("com.me.a", "Mine"));
        let zip = async_zip::base::read::mem::ZipFileReader::new(ipa.unwrap()).await.unwrap();
        let mode = |name: &str| zip.file().entries().iter().find(|e| e.filename().as_str().unwrap() == name).and_then(|e| e.unix_permissions());
        assert_eq!(mode("Payload/My App.app/My App"), Some(0o100755));
        assert_eq!(mode("Payload/My App.app/Sub/data"), Some(if cfg!(windows) { 0o100755 } else { 0o100644 }));
        assert_eq!(mode("Payload/My App.app/Sub/"), Some(0o40755));
        let mut text = String::new();
        let at = zip.file().entries().iter().position(|e| e.filename().as_str().unwrap().ends_with("data")).unwrap();
        zip.reader_with_entry(at).await.unwrap().read_to_string_checked(&mut text).await.unwrap();
        assert_eq!(text, "Sub/data");
    }

    #[tokio::test]
    async fn asks_the_file_service() {
        let (here, mut iphone) = tokio::io::duplex(4096);
        let mut files = Files { device: Idevice::new(Box::new(here), "test"), sent: 0 };
        let answer = |operation: u64, head: &[u8], body: &[u8]| {
            let start = 40 + head.len() as u64;
            [&[MAGIC, start + body.len() as u64, start, 0, operation].map(u64::to_le_bytes).concat()[..], head, body].concat()
        };
        iphone.write_all(&answer(2, &[], b"st_size\x005\0st_mtime\x0077\0")).await.unwrap();
        assert_eq!(files.info("/a").await.unwrap(), Some((5, "77".into())));
        let mut request = [0; 42];
        iphone.read_exact(&mut request).await.unwrap();
        assert_eq!(request, answer(INFO, b"/a", &[])[..]);
        for (code, there) in [(0u64, true), (8, false)] {
            iphone.write_all(&answer(STATUS, &code.to_le_bytes(), &[])).await.unwrap();
            assert_eq!(files.ask(REMOVE, b"/a", &[]).await.unwrap().is_some(), there);
        }
        iphone.write_all(&answer(STATUS, &10u64.to_le_bytes(), &[])).await.unwrap();
        assert!(files.ask(REMOVE, b"/a", &[]).await.is_err());

        let (there, missing) = (answer(2, &[], b"st_size\x005\0st_mtime\x0077\0"), answer(STATUS, &8u64.to_le_bytes(), &[]));
        for (answers, silent) in [(vec![&there, &missing], true), (vec![&there, &there], false), (vec![&missing], false)] {
            for a in answers { iphone.write_all(a).await.unwrap(); }
            assert_eq!(files.silent("A").await.unwrap(), silent);
        }
    }
}
