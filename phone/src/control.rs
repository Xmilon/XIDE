//! Controls the iPhone: touch, keyboard, buttons, screenshots. Brought over from XLauncher's phone-control by its author.
//! All commands of one run share a connection, so a whole sequence is much faster than one run per command.

use crate::{command::{self, Command, Point, Target}, elements, guard, screen, stream};
use idevice::{
    IdeviceService, ReadWrite, RsdService,
    core_device::{AppServiceClient, GENERAL_PASTEBOARD, PasteboardServiceClient, hid::*},
    core_device_proxy::CoreDeviceProxy,
    cryptexd::{Cryptex1Assets, install_ddi, installed_ddi},
    dvt::{remote_server::RemoteServerClient, screenshot::ScreenshotClient},
    provider::IdeviceProvider,
    rsd::RsdHandshake,
    tcp::handle::{AdapterHandle, UdpSocketHandle},
};
use std::{error::Error, fs::File, sync::Arc, time::Duration};
use tokio::time::{Instant, MissedTickBehavior, interval, sleep, timeout};

pub type Any = Box<dyn Error>;
pub type Stream = Box<dyn ReadWrite>;

/// The phone samples its own touchscreen this often.
const FRAME: Duration = Duration::from_micros(8333);

pub struct Input {
    pub touch: UniversalHidServiceClient<Stream>,
    buttons: IndigoHidClient<Stream>,
    keyboard: Option<MainKeyboardService>,
    screen: idevice::core_device::DisplayServiceClient<Stream>,
    touched: bool,
    /// Where the fingers are while a stroke lasts, to lift them if it is cut short.
    down: Vec<(u8, Point)>,
    /// The screen as H.264 over RTP, for serve; commands throw it away.
    pub video: Arc<UdpSocketHandle>,
    /// The iPhone's sound, for serve too.
    pub audio: Arc<UdpSocketHandle>,
    pub ssrc: u32,
    pub size: (u32, u32),
}

pub struct Phone {
    pub adapter: AdapterHandle,
    pub services: RsdHandshake,
    input: Option<Input>,
    pub watching: bool,
    /// What the commands found out, for whoever asked.
    said: String,
    /// Only for the commands of one run.
    guard: Option<guard::Guard>,
}

// How far a finger has gone after a share of the time.
/// Slow at both ends like a careful finger, so nothing keeps sliding after it lifts.
fn careful(t: f64) -> f64 { t * t * t * (10.0 - 15.0 * t + 6.0 * t * t) }
fn steady(t: f64) -> f64 { t }

impl Phone {
    pub async fn connect(provider: &dyn IdeviceProvider) -> Result<Self, Any> {
        let proxy = CoreDeviceProxy::connect(provider).await?;
        let port = proxy.tunnel_info().server_rsd_port;
        let mut adapter = proxy.create_software_tunnel()?.to_async_handle();
        let mut services = RsdHandshake::new(adapter.connect(port).await?).await?;
        ready(&mut adapter, &mut services).await?;
        Ok(Self { adapter, services, input: None, watching: false, said: String::new(), guard: None })
    }

    pub async fn input(&mut self) -> Result<&mut Input, Any> {
        if self.input.is_none() {
            // iOS ignores touches from a computer that is not also watching the screen.
            let stream = stream::start_screen_media_stream(&mut self.adapter, &mut self.services, 1).await?;
            // Pictures nobody reads pile up in memory: throw them away.
            let (video, audio) = (Arc::new(stream.video_udp), Arc::new(stream.audio_udp));
            if !self.watching {
                let video = video.clone();
                tokio::spawn(async move { while video.recv().await.is_ok() {} });
                let audio = audio.clone();
                tokio::spawn(async move { while audio.recv().await.is_ok() {} });
            }
            sleep(Duration::from_millis(300)).await; // until iOS accepts the new input devices
            self.input = Some(Input {
                touch: UniversalHidServiceClient::connect_rsd(&mut self.adapter, &mut self.services).await?,
                buttons: IndigoHidClient::connect_rsd(&mut self.adapter, &mut self.services).await?,
                keyboard: None,
                screen: stream.client,
                touched: false,
                down: Vec::new(),
                video,
                audio,
                ssrc: stream.ssrc,
                size: stream.size,
            });
        }
        Ok(self.input.as_mut().unwrap())
    }

    /// Touches with one or two fingers: waits `before`, moves for `seconds`, rests for `after`, then lifts.
    async fn stroke(&mut self, fingers: &[(Point, Point)], before: f64, seconds: f64, after: f64, way: fn(f64) -> f64) -> Result<(), Any> {
        self.wake().await?;
        let input = self.input().await?;
        let frame = |way: f64, touching: bool| -> Vec<TouchscreenContact> {
            fingers.iter().enumerate().map(|(i, (from, to))| {
                let at = from.toward(*to, way);
                TouchscreenContact { identity: i as u8, touching, x: at.raw_x(), y: at.raw_y() }
            }).collect()
        };
        let start = Instant::now();
        let mut clock = interval(FRAME);
        clock.set_missed_tick_behavior(MissedTickBehavior::Skip);
        loop {
            clock.tick().await;
            let passed = start.elapsed().as_secs_f64();
            if passed >= before + seconds + after { break; }
            let time = if seconds > 0.0 { ((passed - before) / seconds).clamp(0.0, 1.0) } else { 1.0 };
            input.down = fingers.iter().enumerate().map(|(i, (from, to))| (i as u8, from.toward(*to, way(time)))).collect();
            input.touch.send_multitouch(&frame(way(time), true), None).await?;
        }
        input.touch.send_multitouch(&frame(1.0, false), None).await?;
        input.down.clear();
        Ok(())
    }

    /// iOS often misses the first touch of a connection if it is quick, so first rest a finger in the bottom right corner.
    /// Not just anywhere on the edge: iOS gives a touch to a button close by.
    pub async fn wake(&mut self) -> Result<(), Any> {
        if !self.input().await?.touched {
            self.input().await?.touched = true;
            let corner = Point { x: 1.0, y: 1.0 };
            Box::pin(self.stroke(&[(corner, corner)], 0.0, 0.0, 0.4, steady)).await?;
            sleep(Duration::from_millis(100)).await;
        }
        Ok(())
    }

    async fn press(&mut self, usage: u64, hold: f64) -> Result<(), Any> {
        let buttons = &mut self.input().await?.buttons;
        buttons.send_button(0x0C, usage, ButtonState::Down).await?;
        sleep(Duration::from_secs_f64(hold)).await;
        Ok(buttons.send_button(0x0C, usage, ButtonState::Up).await?)
    }

    async fn keys(&mut self, chords: &[Vec<u16>]) -> Result<(), Any> {
        let input = self.input().await?;
        if input.keyboard.is_none() {
            input.keyboard = Some(input.touch.create_main_keyboard().await?);
            sleep(Duration::from_millis(400)).await; // iOS swaps the on-screen keyboard for the new one
        }
        let keyboard = input.keyboard.as_mut().unwrap();
        let pause = Duration::from_millis(15);
        for chord in chords {
            let usages = chord.iter().map(|k| KeyboardUsage::new(*k)).collect::<Result<Vec<_>, _>>()?;
            // Modifiers first, or a fast app can miss them.
            if usages.len() > 1 {
                input.touch.set_main_keyboard_usages(keyboard, usages[..usages.len() - 1].iter().copied()).await?;
                sleep(pause).await;
            }
            input.touch.set_main_keyboard_usages(keyboard, usages).await?;
            sleep(pause).await;
            input.touch.set_main_keyboard_usages(keyboard, []).await?;
            sleep(pause).await;
        }
        Ok(())
    }

    pub async fn screenshot(&mut self) -> Result<Vec<u8>, Any> {
        for _ in 0..4 {
            if let Ok(picture) = tokio::time::timeout(Duration::from_secs(4), self.try_screenshot()).await { return picture; }
        }
        Err("the iPhone does not send screenshots".into())
    }

    /// A third of the size, as JPEG.
    async fn small_picture(&mut self) -> Result<Vec<u8>, Any> {
        let picture = image::load_from_memory(&self.screenshot().await?)?.to_rgb8();
        let mut jpeg = std::io::Cursor::new(Vec::new());
        image::imageops::resize(&picture, picture.width() / 3, picture.height() / 3, image::imageops::FilterType::Triangle).write_to(&mut jpeg, image::ImageFormat::Jpeg)?;
        Ok(jpeg.into_inner())
    }

    async fn try_screenshot(&mut self) -> Result<Vec<u8>, Any> {
        // A new connection every time: iOS does not answer a second request on the same one.
        let mut camera = RemoteServerClient::connect_rsd(&mut self.adapter, &mut self.services).await?;
        camera.read_message(0).await?;
        Ok(ScreenshotClient::new(&mut camera).await?.take_screenshot().await?)
    }

    /// Looks again until the text is there, for a few seconds. An error stops the whole sequence, so nothing
    /// gets tapped on a screen that is not the expected one.
    async fn find(&mut self, text: &str, whole_only: bool, seconds: f64) -> Result<Vec<Point>, Any> {
        let start = Instant::now();
        loop {
            let picture = self.screenshot().await?;
            let lines = self.read(&picture).await?;
            let found = screen::find(&lines, text, whole_only);
            if !found.is_empty() {
                let (width, height) = image::ImageReader::new(std::io::Cursor::new(&picture)).with_guessed_format()?.into_dimensions()?;
                return Ok(found.into_iter().map(|at| upright(at, width > height)).collect());
            }
            if start.elapsed().as_secs_f64() > seconds { return Err(format!("\"{text}\" is not on the screen: {}", self.place().await.unwrap_or_default()).into()); }
        }
    }

    /// The text on a picture, and on the Home Screen every icon at its place, also those whose name is hard to read.
    pub async fn read(&mut self, picture: &[u8]) -> Result<Vec<screen::Line>, Any> {
        let (lines, page) = tokio::join!(screen::read(picture), elements::here(self));
        let mut lines = lines?;
        // Without the accessibility service the picture alone has to do.
        if let Ok((_, Some(page))) = page { elements::add_icons(&page, &mut lines); }
        Ok(lines)
    }

    async fn place(&mut self) -> Result<String, Any> {
        let (front, page) = elements::here(self).await?;
        Ok(elements::place(&front, page.as_ref()))
    }

    async fn locate(&mut self, target: Target) -> Result<Point, Any> {
        let (text, which) = match target { Target::At(point) => return Ok(point), Target::Text(text, which) => (text, which) };
        // A label may still be on its way while a sentence with the same word is already there.
        let label = self.find(&text, true, 4.0).await;
        let is_label = label.is_ok();
        let found = if is_label || which.is_some() { label? } else { self.find(&text, false, 0.0).await? };
        match which {
            Some(n) => found.get(n - 1).copied().ok_or(format!("\"{text}\" is on the screen only {} times", found.len()).into()),
            None if found.len() == 1 => Ok(found[0]),
            None => Err(format!("\"{text}\" is on the screen {} times; {}: {}", found.len(),
                if is_label { "add #1, #2 and so on, counted from the top" } else { "tap one of these places" }, found.iter().map(|p| format!("{:.2} {:.2}", p.x, p.y)).collect::<Vec<_>>().join(", ")).into()),
        }
    }

    /// Waits until two pictures in a row look the same. False if the screen keeps moving.
    async fn still(&mut self, seconds: f64) -> Result<bool, Any> {
        let start = Instant::now();
        let mut last: Option<Vec<u8>> = None;
        while start.elapsed().as_secs_f64() < seconds {
            let picture = image::load_from_memory(&self.screenshot().await?)?.to_rgb8();
            // Every fourth pixel is plenty, and the clock at the top does not count.
            let mut now = Vec::new();
            for y in (picture.height() / 14..picture.height()).step_by(4) {
                for x in (0..picture.width()).step_by(4) { now.push((picture.get_pixel(x, y).0.iter().map(|c| *c as u32).sum::<u32>() / 3) as u8); }
            }
            if let Some(last) = &last {
                let changed = now.iter().zip(last).filter(|(a, b)| a.abs_diff(**b) > 8).count();
                if now.len() == last.len() && changed * 1000 < now.len() { return Ok(true); }
            }
            last = Some(now);
        }
        Ok(false)
    }

    pub async fn run(&mut self, command: Command) -> Result<(), Any> {
        let Some(mut guard) = self.guard.take() else { return self.perform(command).await };
        let checked = guard::check(&mut guard, self, &command).await;
        let result = match &checked { Ok(_) => self.perform(command).await, Err(_) => Ok(()) };
        guard::ran(&mut guard, checked.as_ref().is_ok_and(|leaves| *leaves));
        self.guard = Some(guard);
        checked.and(result)
    }

    async fn perform(&mut self, command: Command) -> Result<(), Any> {
        match command {
            Command::Guard(whole, apps) => self.guard = Some(guard::Guard::new(whole, apps)),
            Command::Tap(target) => {
                let at = self.locate(target).await?;
                self.stroke(&[(at, at)], 0.0, 0.0, 0.07, steady).await?
            }
            Command::See => {
                let picture = self.screenshot().await?;
                for line in self.read(&picture).await? {
                    let at = screen::center(&line);
                    self.said += &format!("{:.2} {:.2}  {}\n", at.x, at.y, screen::text(&line));
                }
            }
            Command::Where => { let place = self.place().await?; self.said += &(place + "\n"); }
            Command::Tree => { let tree = elements::tree(self).await?; self.said += &tree; }
            Command::Until(text) => { self.find(&text, false, 15.0).await?; }
            Command::Double(at) => for _ in 0..2 {
                self.stroke(&[(at, at)], 0.0, 0.0, 0.05, steady).await?;
                sleep(Duration::from_millis(70)).await;
            },
            Command::Hold(target, seconds) => {
                let at = self.locate(target).await?;
                self.stroke(&[(at, at)], 0.0, 0.0, seconds, steady).await?
            }
            Command::Drag { from, to, seconds, grab } => self.stroke(&[(from, to)], grab, seconds, 0.08 + grab / 4.0, careful).await?,
            Command::Scroll { at, direction, amount } => {
                let mut left = amount;
                while left > 0.001 {
                    let part = left.min(command::LONGEST_SCROLL);
                    self.stroke(&[command::scroll_stroke(at, direction, part)], 0.0, 0.25 + 0.5 * part, 0.08, careful).await?;
                    left -= part;
                }
            }
            Command::Flick { at, direction } => self.stroke(&[command::scroll_stroke(at, direction, 0.35)], 0.0, 0.11, 0.0, steady).await?,
            Command::Pinch { at, spread } => {
                let finger = |distance: f64| Point::new(at.x + distance, at.y + distance / 2.0);
                let (from, to) = if spread { (0.05, 0.3) } else { (0.3, 0.05) };
                self.stroke(&[(finger(-from), finger(-to)), (finger(from), finger(to))], 0.0, 0.5, 0.05, careful).await?
            }
            Command::Keys(chords) => self.keys(&chords).await?,
            Command::Paste(text) => {
                PasteboardServiceClient::connect_rsd(&mut self.adapter, &mut self.services).await?.set_text(&text, GENERAL_PASTEBOARD).await?;
                self.keys(&[vec![command::COMMAND, 0x19]]).await? // Command-V
            }
            Command::Button(usage, hold, times) => for _ in 0..times {
                self.press(usage, hold).await?;
                sleep(Duration::from_millis(90)).await;
            },
            Command::Open(app) => {
                AppServiceClient::connect_rsd(&mut self.adapter, &mut self.services).await?.launch_application(app, &[], false, false, None, None, None).await?;
            }
            Command::Shot(path) => {
                let picture = if path.ends_with(".jpg") { self.small_picture().await? } else { self.screenshot().await? };
                std::fs::write(&path, picture)?;
            }
            Command::Still(seconds) => if !self.still(seconds).await? { eprintln!("The screen was still moving after {seconds} seconds."); },
            Command::Wait(seconds) => sleep(Duration::from_secs_f64(seconds)).await,
        }
        Ok(())
    }

    /// Also after a run that was cut short: a finger left down, or a video stream nobody ended, stays on the iPhone and
    /// can keep the next run from working.
    pub async fn finish(mut self) {
        if let Some(mut input) = self.input.take() {
            if !input.down.is_empty() {
                let up: Vec<_> = input.down.iter().map(|(identity, at)| TouchscreenContact { identity: *identity, touching: false, x: at.raw_x(), y: at.raw_y() }).collect();
                let _ = input.touch.send_multitouch(&up, None).await;
            }
            if let Some(mut keyboard) = input.keyboard.take() { let _ = input.touch.remove_main_keyboard(&mut keyboard).await; }
            let _ = input.screen.stop_media_stream().await;
        }
    }
}

const IMAGE: &str = "https://github.com/doronz88/DeveloperDiskImage/raw/refs/heads/main/PersonalizedImages/Xcode_iOS_DDI_Cryptex";
const IMAGE_FILES: [&str; 5] = ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache", "Image.dmg.cryptex_info", "Image.dmg.root_hash"];

/// The folder for the user's programs' data.
fn data_folder() -> Result<String, std::env::VarError> {
    if cfg!(windows) { std::env::var("LOCALAPPDATA") } else { Ok(format!("{}/.local/share", std::env::var("HOME")?)) }
}

/// The folder with Apple's developer image, downloaded the first time.
async fn developer_image() -> Result<String, Any> {
    let data = std::env::var("XDG_DATA_HOME").ok().filter(|d| !d.is_empty()).unwrap_or(data_folder()?);
    let folder = format!("{data}/xide/developer-image");
    tokio::fs::create_dir_all(&folder).await?;
    for name in IMAGE_FILES {
        let path = format!("{folder}/{name}");
        if tokio::fs::try_exists(&path).await? { continue; }
        eprintln!("Downloading Apple's developer image: {name}");
        let answer = timeout(Duration::from_secs(300), idevice::http::get(format!("{IMAGE}/{name}"))).await??;
        if answer.status != 200 { return Err(format!("Apple's developer image could not be downloaded ({}). Try again later.", answer.status).into()); }
        // In one step: another run may load it at the same time.
        let part = format!("{path}.{}", std::process::id());
        tokio::fs::write(&part, answer.body).await?;
        tokio::fs::rename(&part, &path).await?;
    }
    Ok(folder)
}

/// Loads Apple's developer image when it is missing: opening apps, the screen and touches need it, and a restart of the
/// iPhone removes it. Apple signs it for this iPhone, and iOS refuses a changed one.
pub async fn ready(adapter: &mut AdapterHandle, services: &mut RsdHandshake) -> Result<(), Any> {
    if installed_ddi(adapter, services).await?.is_some() { return Ok(()); }
    let folder = developer_image().await?;
    let done = match Cryptex1Assets::load(&folder).await { Ok(assets) => install_ddi(adapter, services, &assets).await, Err(e) => Err(e) };
    if let Err(e) = done {
        // Another run may have been faster. Otherwise the files may be too old for this iOS: get them again next time.
        if installed_ddi(adapter, services).await?.is_some() { return Ok(()); }
        tokio::fs::remove_dir_all(&folder).await?;
        return Err(format!("Apple's developer image did not load: {e}").into());
    }
    Ok(())
}

/// One run at a time: the iPhone has one screen and one connection for touches. The same lock as XLauncher's tools, so that
/// they and XIDE take turns. Without `wait`, None when someone else has it.
pub async fn lock(wait: bool) -> Result<Option<File>, Any> {
    let folder = std::path::Path::new(&data_folder()?).join("xlauncher-tools");
    std::fs::create_dir_all(&folder)?;
    // Windows locks only a file that is also open for reading.
    let file = File::options().create(true).read(true).append(true).open(folder.join("phone.lock"))?;
    if wait { return Ok(Some(tokio::task::spawn_blocking(move || file.lock().map(|_| file)).await??)); }
    Ok(file.try_lock().ok().map(|_| file))
}

/// Runs the commands in order until one fails or `stop` ends.
pub async fn run(provider: &dyn IdeviceProvider, lines: &[String], stop: impl Future<Output = ()>) -> Result<(), Any> {
    let mut stop = std::pin::pin!(stop);
    let stopped = || -> Any { "The run was stopped.".into() };
    let _turn = tokio::select! { turn = lock(true) => turn?, _ = &mut stop => return Err(stopped()) };
    let mut phone = tokio::select! { phone = Phone::connect(provider) => phone?, _ = &mut stop => return Err(stopped()) };
    let result = tokio::select! { result = run_lines(&mut phone, lines) => result, _ = &mut stop => Err(stopped()) };
    print!("{}", phone.said);
    let _ = timeout(Duration::from_secs(2), phone.finish()).await;
    result
}

async fn run_lines(phone: &mut Phone, lines: &[String]) -> Result<(), Any> {
    // Check everything first: half a sequence could leave the phone anywhere.
    let commands = lines.iter().map(|line| Command::parse(line).map_err(|e| format!("{line}: {e}"))).collect::<Result<Vec<_>, _>>()?;
    for (line, command) in lines.iter().zip(commands) {
        // Longer than any command may take, so a silent iPhone cannot hang this forever.
        match tokio::time::timeout(Duration::from_secs(90), phone.run(command)).await {
            Ok(Ok(())) => {}
            Ok(Err(e)) => return Err(format!("{line}: {e}").into()),
            Err(_) => return Err(format!("{line}: the iPhone stopped answering").into()),
        }
    }
    Ok(())
}

/// A screenshot is taken the way the screen shows it, but touches are counted on the upright iPhone.
/// shortcut: sideways means the USB port on the right, as games turn by default; with the port on the left, taps by text land mirrored.
pub fn upright(at: Point, sideways: bool) -> Point {
    if sideways { Point { x: 1.0 - at.y, y: at.x } } else { at }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    #[ignore = "downloads 17 MB"]
    async fn the_developer_image_can_be_downloaded() { Cryptex1Assets::load(&developer_image().await.unwrap()).await.unwrap(); }
    #[test]
    fn sideways_text_maps_to_the_upright_screen() {
        // Cancel below the middle of a sideways alert: left of the middle on the upright screen, same distance along.
        let at = upright(Point { x: 0.5, y: 0.62 }, true);
        assert!((at.x - 0.38).abs() < 1e-9 && (at.y - 0.5).abs() < 1e-9);
        assert_eq!(upright(Point { x: 0.2, y: 0.3 }, false), Point { x: 0.2, y: 0.3 });
    }
}
